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
                             taps: Counter) -> GeminiLiveVoiceCoordinator {
        let coordinator = GeminiLiveVoiceCoordinator(session: session, audioCapture: capture,
            audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector(),
            pushToTalkTap: .summon, pushToTalkNow: { clock.now })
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
}

private final class Counter: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}
