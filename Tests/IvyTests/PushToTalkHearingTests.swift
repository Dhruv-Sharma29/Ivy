import AVFoundation
import Foundation
import os
import Testing
@testable import IvyCore

// Every buffer here is synthetic (generated tones); nothing is recorded from a microphone.

/// 16 kHz 16-bit mono sine, continuing from `startSample` so consecutive chunks join without a seam.
private func sinePCM(amplitude: Double, samples: Int, startSample: Int = 0, frequency: Double = 220) -> Data {
    var data = Data(capacity: samples * 2)
    for i in 0..<samples {
        let value = Int16(amplitude * sin(2 * .pi * frequency * Double(startSample + i) / 16000))
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    return data
}

/// One float tap buffer at the device's rate; `channelSignal` says which channels carry the tone.
private func floatBuffer(sampleRate: Double, channels: AVAudioChannelCount, frames: AVAudioFrameCount,
                         startFrame: Int, amplitude: Float = 0.5, channelSignal: Set<Int> = [0]) throws -> AVAudioPCMBuffer {
    let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels, interleaved: false))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    let data = try #require(buffer.floatChannelData)
    for channel in 0..<Int(channels) {
        for i in 0..<Int(frames) {
            let tone = amplitude * Float(sin(2 * .pi * 440 * Double(startFrame + i) / sampleRate))
            data[channel][i] = channelSignal.contains(channel) ? tone : 0
        }
    }
    return buffer
}

private func samples(_ data: Data) -> [Int16] {
    data.withUnsafeBytes { raw in
        (0..<(raw.count / 2)).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
    }
}

/// Runs `count` consecutive tap buffers through the capture conversion, as the tap would.
private func convertStream(sampleRate: Double, channels: AVAudioChannelCount = 1, frames: AVAudioFrameCount, count: Int,
                           voiceProcessed: Bool = false, amplitude: Float = 0.5, channelSignal: Set<Int> = [0]) throws -> [Int16] {
    let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels, interleaved: false))
    let converter = try SystemAudioCapture.makeConverter(from: format, voiceProcessed: voiceProcessed)
    var out: [Int16] = []
    for index in 0..<count {
        let buffer = try floatBuffer(sampleRate: sampleRate, channels: channels, frames: frames, startFrame: index * Int(frames),
                                     amplitude: amplitude, channelSignal: channelSignal)
        out += samples(try SystemAudioCapture.convert(buffer, with: converter, to: converter.outputFormat))
    }
    return out
}

@Suite("Capture conversion keeps every sample of the user's voice")
struct CaptureConversionTests {
    @Test("Tap buffers whose 16 kHz size is fractional lose no samples and stay continuous",
          arguments: [(48_000.0, AVAudioFrameCount(1024)), (44_100.0, 512), (24_000.0, 512), (48_000.0, 256)])
    func fractionalBuffers(sampleRate: Double, frames: AVAudioFrameCount) throws {
        let count = Int(10 * sampleRate) / Int(frames) // ten seconds
        let out = try convertStream(sampleRate: sampleRate, frames: frames, count: count)
        let expected = Int(Double(count) * Double(frames) * 16_000 / sampleRate)
        // Only the converter's filter history (a few frames) may still be held at the end.
        #expect(expected - out.count < 32, "lost \(expected - out.count) samples")
        // A clean 440 Hz tone at half scale bends by at most ~500 per sample; a dropped sample is a jump far above.
        var worstBend = 0
        for i in 100..<(out.count - 2) {
            worstBend = max(worstBend, abs(Int(out[i]) - 2 * Int(out[i - 1]) + Int(out[i - 2])))
        }
        #expect(worstBend < 1_000, "discontinuity of \(worstBend)")
    }

    @Test("Float voice becomes Int16 at the same loudness, and overdrive clips instead of wrapping")
    func scaling() throws {
        let half = try convertStream(sampleRate: 48_000, frames: 4800, count: 5)
        let peak = half.map { abs(Int($0)) }.max() ?? 0
        #expect(abs(peak - 16_384) < 400)

        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let converter = try SystemAudioCapture.makeConverter(from: format, voiceProcessed: false)
        let loud = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        loud.frameLength = 4800
        let channel = try #require(loud.floatChannelData)[0]
        for i in 0..<4800 { channel[i] = 1.5 }
        let out = samples(try SystemAudioCapture.convert(loud, with: converter, to: converter.outputFormat))
        #expect(out.dropFirst(100).allSatisfy { $0 > 30_000 }, "an over-full-scale input must saturate, never flip sign")
    }

    @Test("A plain stereo device with the mic on its second channel is not captured as silence")
    func plainStereoMixesDown() throws {
        let out = try convertStream(sampleRate: 48_000, channels: 2, frames: 4800, count: 5, channelSignal: [1])
        #expect((out.map { abs(Int($0)) }.max() ?? 0) > 4_000)
    }

    @Test("Echo-cancelled input still uses only its processed channel 0")
    func voiceProcessedUsesChannelZero() throws {
        let processed = try convertStream(sampleRate: 48_000, channels: 2, frames: 4800, count: 5,
                                          voiceProcessed: true, channelSignal: [0])
        #expect((processed.map { abs(Int($0)) }.max() ?? 0) > 15_000, "channel 0 at full level, not halved by a mix")
        let other = try convertStream(sampleRate: 48_000, channels: 2, frames: 4800, count: 5,
                                      voiceProcessed: true, channelSignal: [1])
        #expect(other.allSatisfy { $0 == 0 }, "the reference channels never reach Gemini")
    }

    @Test("An empty tap buffer converts to nothing")
    func emptyBuffer() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let converter = try SystemAudioCapture.makeConverter(from: format, voiceProcessed: false)
        let empty = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64))
        #expect(try SystemAudioCapture.convert(empty, with: converter, to: converter.outputFormat).isEmpty)
    }

    @Test("The microphone remembers the input mode for its next start")
    func systemCaptureRemembersMode() {
        let capture = SystemAudioCapture(audioEngine: AVAudioEngine(), voiceProcessing: true)
        #expect(!capture.isPushToTalkInput)
        capture.configurePushToTalkInput(true)
        #expect(capture.isPushToTalkInput)
        capture.configurePushToTalkInput(false)
        #expect(!capture.isPushToTalkInput)
    }

    @Test("Push-to-talk captures without voice processing; hands-free keeps the user's echo setting")
    func voiceProcessingChoice() {
        #expect(!SystemAudioCapture.usesVoiceProcessing(echoCancellation: true, pushToTalk: true))
        #expect(SystemAudioCapture.usesVoiceProcessing(echoCancellation: true, pushToTalk: false))
        #expect(!SystemAudioCapture.usesVoiceProcessing(echoCancellation: false, pushToTalk: false))
        #expect(!SystemAudioCapture.usesVoiceProcessing(echoCancellation: false, pushToTalk: true))
    }
}

/// A one-shot latch the test opens; `isWaiting` is readable synchronously for polling.
private final class Latch: Sendable {
    private struct State {
        var isOpen = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var isWaiting: Bool { state.withLock { !$0.waiters.isEmpty } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { s -> Bool in
                if s.isOpen { return true }
                s.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.isOpen = true
            defer { s.waiters = [] }
            return s.waiters
        }
        waiters.forEach { $0.resume() }
    }
}

/// A Live session whose connect holds until the test opens it: a slow network.
private final class SlowConnectSession: GeminiLiveSession, Sendable {
    let inner = MockGeminiLiveSession()
    let connectGate = Latch()
    func connect() async throws {
        await connectGate.wait()
        try await inner.connect()
    }
    func sendAudio(_ data: Data) async throws { try await inner.sendAudio(data) }
    func endAudioInput() async throws { try await inner.endAudioInput() }
    func sendToolResponses(_ responses: [FunctionResponse]) async throws { try await inner.sendToolResponses(responses) }
    func receiveEvents() -> AsyncThrowingStream<LiveEvent, Error> { inner.receiveEvents() }
    func disconnect() async { await inner.disconnect() }
}

@Suite("Push-to-talk hears the whole utterance")
@MainActor
struct PushToTalkHearingTests {
    private func messages(_ transport: MockWebSocketTransport) throws -> [BidiClientMessage] {
        try transport.sentMessages.compactMap { message in
            guard case .string(let json) = message else { return nil }
            return try JSONDecoder().decode(BidiClientMessage.self, from: Data(json.utf8))
        }
    }

    @Test("Speech in the release tail is sent before activityEnd")
    func releaseTailKeepsLastSyllable() async throws {
        let transport = MockWebSocketTransport()
        let client = GeminiLiveClient(apiKey: "fixture", webSocketFactory: { _ in transport })
        let capture = MockAudioCapture()
        let tail = Latch()
        let coordinator = GeminiLiveVoiceCoordinator(session: client, audioCapture: capture,
            audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector(),
            pushToTalkReleaseTail: .milliseconds(300), releaseTailWait: { _ in await tail.wait() })
        await coordinator.beginPushToTalk()
        transport.enqueueReceiveString("{\"setupComplete\":{}}")
        try #require(await waitUntil { client.isConnected && coordinator.state == .listening })
        let speech = sinePCM(amplitude: 8000, samples: 1600)
        let lastSyllable = sinePCM(amplitude: 8000, samples: 1600, startSample: 1600)
        capture.simulateAudioChunk(speech)
        try #require(await waitUntil { (try? messages(transport).count) == 3 })

        let release = Task { await coordinator.endPushToTalk() }
        try #require(await waitUntil { tail.isWaiting }, "release must keep the mic open for the tail")
        #expect(capture.isCapturing)
        capture.simulateAudioChunk(lastSyllable)
        try #require(await waitUntil { (try? messages(transport).count) == 4 })
        tail.open()
        await release.value

        let inputs = try messages(transport).compactMap(\.realtimeInput)
        #expect(inputs.compactMap(\.audio?.data) == [speech.base64EncodedString(), lastSyllable.base64EncodedString()])
        #expect(inputs.last?.activityEnd != nil)
        #expect(!capture.isCapturing && coordinator.state == .thinking)
        await coordinator.shutdown()
    }

    @Test("A real (short) release tail keeps the mic open, then submits")
    func realReleaseTail() async throws {
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        let coordinator = GeminiLiveVoiceCoordinator(session: session, audioCapture: capture,
            audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector(),
            pushToTalkReleaseTail: .milliseconds(20))
        await coordinator.beginPushToTalk()
        try #require(await waitUntil { coordinator.state == .listening })
        capture.simulateAudioChunk(sinePCM(amplitude: 8000, samples: 1600))
        try #require(await waitUntil { session.sentAudioChunks.count == 1 })
        await coordinator.endPushToTalk()
        #expect(session.audioInputEndCount == 1 && !capture.isCapturing)
        await coordinator.shutdown()
    }

    @Test("If the tail wait itself fails, the mic is released at once rather than left open")
    func failedTailReleasesNow() async throws {
        struct WaitFailed: Error {}
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        let coordinator = GeminiLiveVoiceCoordinator(session: session, audioCapture: capture,
            audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector(),
            pushToTalkReleaseTail: .seconds(60), releaseTailWait: { _ in throw WaitFailed() })
        await coordinator.beginPushToTalk()
        try #require(await waitUntil { coordinator.state == .listening })
        capture.simulateAudioChunk(sinePCM(amplitude: 8000, samples: 1600))
        try #require(await waitUntil { session.sentAudioChunks.count == 1 })
        await coordinator.endPushToTalk()
        #expect(!capture.isCapturing && session.audioInputEndCount == 1)
        #expect(coordinator.state == .thinking)
        await coordinator.shutdown()
    }

    @Test("Stop during the release tail ends the session; the tail never submits afterwards")
    func stopDuringTail() async throws {
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        let tail = Latch()
        let coordinator = GeminiLiveVoiceCoordinator(session: session, audioCapture: capture,
            audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector(),
            pushToTalkReleaseTail: .milliseconds(300), releaseTailWait: { _ in await tail.wait() })
        await coordinator.beginPushToTalk()
        try #require(await waitUntil { coordinator.state == .listening })
        capture.simulateAudioChunk(sinePCM(amplitude: 8000, samples: 1600))
        try #require(await waitUntil { session.sentAudioChunks.count == 1 })
        let release = Task { await coordinator.endPushToTalk() }
        try #require(await waitUntil { tail.isWaiting })
        await coordinator.stopSession()
        tail.open()
        await release.value
        #expect(coordinator.state == .idle && session.audioInputEndCount == 0)
    }

    @Test("Production push-to-talk keeps a 300 ms release tail")
    func productionTail() {
        let production = GeminiLiveVoiceCoordinator(credentials: FixedCredentialProvider([:]), toolRegistry: ToolRegistry(tools: []))
        #expect(production.pushToTalkReleaseTail == .milliseconds(300))
    }

    @Test("A deliberate press with quiet speech is submitted, not discarded")
    func quietSpeechIsSubmitted() async throws {
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        let coordinator = GeminiLiveVoiceCoordinator(session: session, audioCapture: capture,
            audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
        await coordinator.beginPushToTalk()
        try #require(await waitUntil { coordinator.state == .listening })
        // RMS ~140: below the level detector's speech floor, like a soft voice through a quiet mic.
        var vad = VoiceActivityDetector()
        let detected = vad.process(sinePCM(amplitude: 200, samples: 16_000))
        try #require(!detected)
        for index in 0..<10 {
            capture.simulateAudioChunk(sinePCM(amplitude: 200, samples: 1600, startSample: index * 1600))
        }
        try #require(await waitUntil { session.sentAudioChunks.reduce(0) { $0 + $1.count } == 32_000 })
        await coordinator.endPushToTalk()
        #expect(session.audioInputEndCount == 1)
        #expect(coordinator.state == .thinking)
        await coordinator.shutdown()
    }

    @Test("An accidental tap with nothing said still closes quietly")
    func accidentalTapIsDropped() async throws {
        let session = MockGeminiLiveSession()
        let capture = MockAudioCapture()
        let coordinator = GeminiLiveVoiceCoordinator(session: session, audioCapture: capture,
            audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
        await coordinator.beginPushToTalk()
        try #require(await waitUntil { coordinator.state == .listening })
        for index in 0..<2 { // 0.2 s of near-silence
            capture.simulateAudioChunk(sinePCM(amplitude: 200, samples: 1600, startSample: index * 1600))
        }
        try #require(await waitUntil { session.sentAudioChunks.count == 2 })
        await coordinator.endPushToTalk()
        #expect(session.audioInputEndCount == 0)
        #expect(coordinator.state == .idle)
    }

    @Test("Five seconds spoken while a slow connection opens are all sent, in order")
    func slowConnectKeepsFirstWords() async throws {
        let session = SlowConnectSession()
        let capture = MockAudioCapture()
        let coordinator = GeminiLiveVoiceCoordinator(session: session, audioCapture: capture,
            audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
        let press = Task { await coordinator.beginPushToTalk() }
        try #require(await waitUntil { capture.isCapturing && session.connectGate.isWaiting })
        var spoken = Data()
        for index in 0..<50 {
            let chunk = sinePCM(amplitude: 8000, samples: 1600, startSample: index * 1600)
            spoken.append(chunk)
            capture.simulateAudioChunk(chunk)
        }
        await coordinator.endPushToTalk() // drains the microphone while still connecting
        #expect(coordinator.state == .connecting)
        session.connectGate.open()
        await press.value
        try #require(await waitUntil { session.inner.audioInputEndCount == 1 })
        #expect(session.inner.sentAudioChunks.reduce(Data(), +) == spoken)
        await coordinator.shutdown()
    }

    @Test("Push-to-talk sessions capture without echo cancellation; hands-free sessions keep it")
    func captureModeFollowsSession() async throws {
        let capture = MockAudioCapture()
        let coordinator = GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: capture,
            audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
        await coordinator.beginPushToTalk()
        try #require(await waitUntil { coordinator.state == .listening })
        await coordinator.shutdown()
        await coordinator.startSession()
        try #require(await waitUntil { coordinator.state == .listening })
        #expect(capture.startedPushToTalkModes == [true, false])
        await coordinator.stopSession()
    }

    @Test("The Live instruction tells the model what accent and languages to expect")
    func listeningHint() {
        let india = LiveVoiceStyle.instruction(base: "BASE", length: .normal, pace: .normal, languageIdentifier: "en-IN")
        #expect(india.hasPrefix("BASE\n\nListening: "))
        #expect(india.contains("English (India)") && india.contains("Hindi and English"))
        #expect(india.contains("reply in the language they mostly used") && india.contains("instead of guessing"))
        let us = LiveVoiceStyle.instruction(base: "BASE", length: .brief, pace: .normal, languageIdentifier: "en-US")
        #expect(us.contains("Speaking style: ") && us.contains("English (United States)"))
        #expect(!us.contains("Hindi") && us.contains("mix them within a sentence"))
    }
}
