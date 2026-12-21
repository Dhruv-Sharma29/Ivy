import Foundation
import os
import Testing
@testable import IvyCore

// Every buffer here is synthetic (generated tones); nothing is recorded from a microphone.

/// 16 kHz 16-bit mono sine: amplitude 8000 is speech to the level detector, 200 is silence.
private func tone(amplitude: Double, samples: Int = 1600) -> Data {
    var data = Data(capacity: samples * 2)
    for i in 0..<samples {
        let value = Int16(amplitude * sin(2 * .pi * 220 * Double(i) / 16000))
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    return data
}

/// Press time the test moves by hand.
private final class PressClock: Sendable {
    private let start = ContinuousClock.now
    private let offset = OSAllocatedUnfairLock(initialState: Duration.zero)
    var now: ContinuousClock.Instant { start + offset.withLock { $0 } }
    func advance(_ duration: Duration) { offset.withLock { $0 += duration } }
}

@Suite("UI v2 - tap the voice shortcut to summon, hold it to talk")
@MainActor
struct PushToTalkTapTests {
    @Test("a tap is a release within 0.35 s with no speech heard",
          arguments: [(0, false, true), (200, false, true), (350, false, true), (360, false, false),
                      (300, true, false), (1_000, false, false)])
    func tapRule(heldMilliseconds: Int, heardSpeech: Bool, isTap: Bool) {
        #expect(PushToTalkTap.summon.isTap(heldFor: .milliseconds(heldMilliseconds), heardSpeech: heardSpeech) == isTap)
        #expect(!PushToTalkTap.off.isTap(heldFor: .milliseconds(heldMilliseconds), heardSpeech: heardSpeech),
                "with taps off every press is push-to-talk")
    }

    @Test("production push-to-talk recognises a 350 ms tap")
    func productionTap() {
        let production = GeminiLiveVoiceCoordinator(credentials: FixedCredentialProvider([:]), toolRegistry: ToolRegistry(tools: []))
        #expect(production.pushToTalkTap == .summon && PushToTalkTap.summon.window == .milliseconds(350))
    }

    private func coordinator(session: any GeminiLiveSession, capture: MockAudioCapture, clock: PressClock,
                             taps: Counter, hotkey: MockGlobalHotkeyManager? = nil,
                             poll: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(5)) })
        -> GeminiLiveVoiceCoordinator {
        let coordinator = GeminiLiveVoiceCoordinator(session: session, audioCapture: capture,
            audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector(), hotkeyManager: hotkey,
            pushToTalkPoll: poll, pushToTalkTap: .summon, pushToTalkNow: { clock.now })
        coordinator.onPushToTalkTap = { taps.increment() }
        return coordinator
    }

    @Test("a tap sends nothing on the wire: no audio, no activityStart or activityEnd, and the socket closes")
    func tapSendsNothing() async throws {
        let transport = MockWebSocketTransport()
        let client = GeminiLiveClient(apiKey: "fixture", webSocketFactory: { _ in transport })
        let capture = MockAudioCapture()
        let clock = PressClock()
        let taps = Counter()
        let coordinator = coordinator(session: client, capture: capture, clock: clock, taps: taps)
        await coordinator.beginPushToTalk()
        transport.enqueueReceiveString("{\"setupComplete\":{}}")
        try #require(await waitUntil { client.isConnected && coordinator.state == .listening })
        capture.simulateAudioChunk(tone(amplitude: 200))
        capture.simulateAudioChunk(tone(amplitude: 200))
        try #require(await waitUntil { coordinator.pushToTalkCapturedBytes == 6_400 }, "the microphone was open and heard the room")
        clock.advance(.milliseconds(200))
        await coordinator.endPushToTalk()

        let sent = try transport.sentMessages.map { message -> BidiClientMessage in
            guard case .string(let json) = message else { throw LiveError.audioEncodingFailed }
            return try JSONDecoder().decode(BidiClientMessage.self, from: Data(json.utf8))
        }
        #expect(sent.count == 1 && sent.first?.setup != nil, "only the setup handshake went out")
        #expect(sent.allSatisfy { $0.realtimeInput == nil })
        #expect(!client.isConnected && !capture.isCapturing && coordinator.state == .idle)
        #expect(taps.value == 1)
    }

    @Test("with a mock session a tap sends no audio and no end marker, then asks for Summon")
    func tapWithMockSession() async throws {
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        let clock = PressClock()
        let taps = Counter()
        let coordinator = coordinator(session: session, capture: capture, clock: clock, taps: taps)
        await coordinator.beginPushToTalk()
        try #require(await waitUntil { coordinator.state == .listening && session.isConnected })
        capture.simulateAudioChunk(tone(amplitude: 200))
        try #require(await waitUntil { coordinator.pushToTalkCapturedBytes == 3_200 })
        clock.advance(.milliseconds(340))
        await coordinator.endPushToTalk()
        #expect(session.sentAudioChunks.isEmpty && session.audioInputEndCount == 0 && !session.isConnected)
        #expect(coordinator.state == .idle && taps.value == 1)
    }

    @Test("a 0.3 s press with speech is a request, not a tap")
    func quickHoldWithSpeechSubmits() async throws {
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        let clock = PressClock()
        let taps = Counter()
        let coordinator = coordinator(session: session, capture: capture, clock: clock, taps: taps)
        await coordinator.beginPushToTalk()
        try #require(await waitUntil { coordinator.state == .listening })
        let speech = tone(amplitude: 8000)
        capture.simulateAudioChunk(speech)
        try #require(await waitUntil { session.sentAudioChunks == [speech] }, "speech is streamed at once")
        clock.advance(.milliseconds(300))
        await coordinator.endPushToTalk()
        #expect(session.audioInputEndCount == 1 && coordinator.state == .thinking)
        #expect(taps.value == 0)
        await coordinator.shutdown()
    }

    @Test("audio held for a possible tap is sent, in order, once the press outlasts the window")
    func heldAudioFollowsAHold() async throws {
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        let clock = PressClock()
        let taps = Counter()
        let coordinator = coordinator(session: session, capture: capture, clock: clock, taps: taps)
        await coordinator.beginPushToTalk()
        try #require(await waitUntil { coordinator.state == .listening })
        let first = tone(amplitude: 200)
        capture.simulateAudioChunk(first)
        try #require(await waitUntil { coordinator.pushToTalkCapturedBytes == 3_200 })
        #expect(session.sentAudioChunks.isEmpty, "inside the tap window the room isn't sent")
        clock.advance(.milliseconds(400))
        let second = tone(amplitude: 200)
        capture.simulateAudioChunk(second)
        try #require(await waitUntil { session.sentAudioChunks.count == 2 })
        #expect(session.sentAudioChunks == [first, second])
        await coordinator.endPushToTalk()
        // Still the old rule for a short silent hold: dropped without a turn, and it is not a tap.
        #expect(session.audioInputEndCount == 0 && coordinator.state == .idle && taps.value == 0)
    }

    /// A voice session waiting on an approval card (the gate asked; nobody has answered).
    private func pendingVoiceApproval(_ coordinator: GeminiLiveVoiceCoordinator) async throws -> (ConfirmationRequest, Task<Bool, Never>) {
        await coordinator.startSession()
        try #require(await waitUntil { coordinator.state == .listening })
        let request = ConfirmationRequest(toolName: "run_shell", title: "Run a command", prompt: "Fixture only", detail: "date")
        let answer = Task { await coordinator.handleConfirmation(request) }
        try #require(await waitUntil { coordinator.pendingConfirmation?.id == request.id && coordinator.state == .toolConfirmation })
        return (request, answer)
    }

    @Test("a press while a voice approval waits never denies it: a tap opens Summon, a hold does nothing")
    func pressDuringApproval() async throws {
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        let clock = PressClock()
        let taps = Counter()
        let coordinator = coordinator(session: session, capture: capture, clock: clock, taps: taps)
        let (request, answer) = try await pendingVoiceApproval(coordinator)

        await coordinator.beginPushToTalk()
        clock.advance(.milliseconds(100))
        await coordinator.endPushToTalk()
        #expect(taps.value == 1, "a tap opens Summon, which says an approval is waiting")
        #expect(coordinator.pendingConfirmation?.id == request.id && coordinator.state == .toolConfirmation && session.isConnected)

        await coordinator.beginPushToTalk()
        #expect(!coordinator.isPushToTalkActive, "the press doesn't own the session")
        clock.advance(.seconds(2))
        await coordinator.endPushToTalk()
        await coordinator.endPushToTalk() // a duplicate key-up changes nothing either
        #expect(taps.value == 1, "a hold does nothing")
        #expect(coordinator.pendingConfirmation?.id == request.id && coordinator.state == .toolConfirmation)
        #expect(session.audioInputEndCount == 0 && session.sentToolResponses.isEmpty)

        // Only the card's own answer resolves it.
        coordinator.respondToPendingConfirmation(id: request.id, approved: false)
        #expect(await answer.value == false)
        await coordinator.shutdown()
    }

    @Test("a press that outlives the session it left alone still opens Summon on a tap")
    func passivePressOutlivesSession() async throws {
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        let clock = PressClock()
        let taps = Counter()
        let coordinator = coordinator(session: session, capture: capture, clock: clock, taps: taps)
        let (request, answer) = try await pendingVoiceApproval(coordinator)
        await coordinator.beginPushToTalk()
        coordinator.respondToPendingConfirmation(id: request.id, approved: false)
        #expect(await answer.value == false)
        await coordinator.stopSession()
        clock.advance(.milliseconds(100))
        await coordinator.endPushToTalk()
        #expect(taps.value == 1 && coordinator.state == .idle)
    }

    @Test("if the release monitor fails during a press that left an approval alone, the approval still waits")
    func passivePressMonitorFailure() async throws {
        let session = MockGeminiLiveSession()
        let clock = PressClock()
        let taps = Counter()
        let failing = Flag()
        let hotkey = MockGlobalHotkeyManager()
        let coordinator = coordinator(session: session, capture: MockAudioCapture(), clock: clock, taps: taps, hotkey: hotkey) {
            try await Task.sleep(for: .milliseconds(5))
            if failing.value { throw LiveError.serverError("fixture monitor failure") }
        }
        try coordinator.registerHotkey()
        hotkey.setShortcutHeld(true)
        let (request, answer) = try await pendingVoiceApproval(coordinator)
        await coordinator.beginPushToTalk()
        failing.set()
        try #require(await waitUntil { !coordinator.hasPushToTalkPress }, "the monitor's failure ends the press")
        #expect(coordinator.pendingConfirmation?.id == request.id && coordinator.state == .toolConfirmation && session.isConnected)
        await coordinator.endPushToTalk()
        #expect(taps.value == 0, "the press was already ended by the failure")
        coordinator.respondToPendingConfirmation(id: request.id, approved: false)
        #expect(await answer.value == false)
        await coordinator.shutdown()
    }

    @Test("a tap still opens Summon when its session can't start (microphone denied)", arguments: [false, true])
    func tapWithMicrophoneDenied(registered: Bool) async throws {
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        capture.setPermissionGranted(false)
        let clock = PressClock()
        let taps = Counter()
        let hotkey = MockGlobalHotkeyManager()
        let coordinator = coordinator(session: session, capture: capture, clock: clock, taps: taps,
                                      hotkey: registered ? hotkey : nil)
        if registered {
            try coordinator.registerHotkey()
            hotkey.setShortcutHeld(true)
        }
        await coordinator.beginPushToTalk()
        guard case .error = coordinator.state else { Issue.record("the session should have failed to start"); return }
        clock.advance(.milliseconds(150))
        await coordinator.endPushToTalk()
        #expect(taps.value == 1)
        await coordinator.endPushToTalk()
        #expect(taps.value == 1, "a duplicate key-up doesn't open it twice")

        // A hold that fails the same way is not a tap.
        await coordinator.beginPushToTalk()
        clock.advance(.seconds(1))
        await coordinator.endPushToTalk()
        #expect(taps.value == 1 && !session.isConnected)
        await coordinator.shutdown()
    }

    @Test("a second press while a tap's session is still closing owns the shortcut: Summon doesn't open over it")
    func secondPressDuringTeardown() async throws {
        let session = GatedDisconnectSession()
        let capture = MockAudioCapture()
        let clock = PressClock()
        let taps = Counter()
        let coordinator = coordinator(session: session, capture: capture, clock: clock, taps: taps)
        await coordinator.beginPushToTalk()
        try #require(await waitUntil { coordinator.state == .listening })
        clock.advance(.milliseconds(100))
        session.arm()
        let tap = Task { await coordinator.endPushToTalk() }
        try #require(await waitUntil { session.isHolding }, "the tap's session is closing")
        let second = Task { await coordinator.beginPushToTalk() }
        try #require(await waitUntil { coordinator.isPushToTalkActive })
        session.release()
        await tap.value
        await second.value
        #expect(taps.value == 0, "press B is a hold in progress")
        #expect(coordinator.isPushToTalkActive && coordinator.wasSessionStartedByPushToTalk,
                "press B's session is push-to-talk, not hands-free, so its release closes the microphone")
        try #require(await waitUntil { coordinator.state == .listening })
        clock.advance(.seconds(1))
        await coordinator.endPushToTalk()
        #expect(!capture.isCapturing && taps.value == 0)
        await coordinator.shutdown()
    }

    @Test("a tap during a hands-free or \"Hey Ivy\" session opens Summon and leaves the turn alone")
    func tapDuringHandsFree() async throws {
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        let clock = PressClock()
        let taps = Counter()
        let coordinator = coordinator(session: session, capture: capture, clock: clock, taps: taps)
        await coordinator.startSession()
        try #require(await waitUntil { coordinator.state == .listening && session.isConnected })
        let speech = tone(amplitude: 8000)
        capture.simulateAudioChunk(speech)
        try #require(await waitUntil { session.sentAudioChunks == [speech] })
        await coordinator.beginPushToTalk()
        clock.advance(.milliseconds(200))
        await coordinator.endPushToTalk()
        #expect(taps.value == 1)
        #expect(coordinator.state == .listening && session.isConnected && session.audioInputEndCount == 0,
                "the turn isn't ended and nothing extra is sent")
        capture.simulateAudioChunk(speech)
        try #require(await waitUntil { session.sentAudioChunks.count == 2 }, "the session keeps streaming as before")
        // A hold does nothing to it either.
        await coordinator.beginPushToTalk()
        clock.advance(.seconds(1))
        await coordinator.endPushToTalk()
        #expect(taps.value == 1 && coordinator.state == .listening && session.audioInputEndCount == 0)
        await coordinator.shutdown()
    }

    @Test("a live session counts as a request only once a press is past the tap window")
    func liveRequestWaitsForTheTapWindow() async throws {
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        let clock = PressClock()
        let taps = Counter()
        let coordinator = coordinator(session: session, capture: capture, clock: clock, taps: taps)
        #expect(!coordinator.isLiveRequest)
        await coordinator.beginPushToTalk()
        try #require(await waitUntil { coordinator.state == .listening })
        #expect(!coordinator.isLiveRequest, "may still be a tap")
        clock.advance(.milliseconds(400))
        #expect(coordinator.isLiveRequest)
        await coordinator.endPushToTalk()
        await coordinator.startSession()
        try #require(await waitUntil { coordinator.state == .listening })
        #expect(coordinator.isLiveRequest, "hands-free is a request at once")
        await coordinator.shutdown()
        #expect(!coordinator.isLiveRequest)
    }
}

private final class Flag: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)
    var value: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
}

/// A mock session whose next `disconnect` waits until the test releases it, so a press can land mid-teardown.
private final class GatedDisconnectSession: GeminiLiveSession {
    private let base = MockGeminiLiveSession()
    private let gate = OSAllocatedUnfairLock(initialState: (armed: false, waiter: CheckedContinuation<Void, Never>?.none))
    var isHolding: Bool { gate.withLock { $0.waiter != nil } }
    func arm() { gate.withLock { $0.armed = true } }
    func release() { gate.withLock { s in s.waiter?.resume(); s.waiter = nil } }

    func connect() async throws { try await base.connect() }
    func sendAudio(_ data: Data) async throws { try await base.sendAudio(data) }
    func endAudioInput() async throws { try await base.endAudioInput() }
    func sendToolResponses(_ responses: [FunctionResponse]) async throws { try await base.sendToolResponses(responses) }
    func receiveEvents() -> AsyncThrowingStream<LiveEvent, Error> { base.receiveEvents() }
    func disconnect() async {
        await withCheckedContinuation { continuation in
            let wait = gate.withLock { s -> Bool in
                guard s.armed else { return false }
                s.armed = false
                s.waiter = continuation
                return true
            }
            if !wait { continuation.resume() }
        }
        await base.disconnect()
    }
}

private final class Counter: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}
