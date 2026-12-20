import Foundation
import AVFoundation
import os

/// Protocol for capturing microphone audio and streaming 16kHz 16-bit mono PCM chunks.
public protocol AudioCaptureProtocol: Sendable {
    /// Requests microphone access permissions from macOS.
    func requestPermission() async -> Bool

    /// Starts microphone capture, yielding chunks of 16kHz 16-bit mono PCM audio.
    func startCapture() async throws -> AsyncThrowingStream<Data, Error>

    /// Stops microphone capture and releases audio hardware resources.
    func stopCapture() async

    /// Push-to-talk sessions capture without echo cancellation: Ivy never speaks while the key is held, and
    /// voice processing only costs quiet speech and a reconfiguration gap at the start. Applies from the next
    /// `startCapture()`.
    func configurePushToTalkInput(_ enabled: Bool)
}

extension AudioCaptureProtocol {
    /// Captures without a voice-processing mode have nothing to switch.
    public func configurePushToTalkInput(_ enabled: Bool) {}
}

/// A mock implementation of `AudioCaptureProtocol` for testing without audio hardware.
public final class MockAudioCapture: AudioCaptureProtocol, @unchecked Sendable {
    private struct State {
        var isPermissionGranted: Bool = true
        var isCapturing: Bool = false
        var continuation: AsyncThrowingStream<Data, Error>.Continuation? = nil
        var capturedChunksCount: Int = 0
        var startCaptureCallCount: Int = 0
        var stopCaptureCallCount: Int = 0
        var pushToTalkInput = false
        /// The push-to-talk mode each `startCapture()` saw, in order.
        var startedPushToTalkModes: [Bool] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(isPermissionGranted: Bool = true) {
        state.withLock {
            $0.isPermissionGranted = isPermissionGranted
        }
    }

    public var isCapturing: Bool {
        state.withLock { $0.isCapturing }
    }

    public var isPermissionGranted: Bool {
        state.withLock { $0.isPermissionGranted }
    }

    public var capturedChunksCount: Int {
        state.withLock { $0.capturedChunksCount }
    }

    public var startCaptureCallCount: Int {
        state.withLock { $0.startCaptureCallCount }
    }

    public var stopCaptureCallCount: Int {
        state.withLock { $0.stopCaptureCallCount }
    }

    public var startedPushToTalkModes: [Bool] {
        state.withLock { $0.startedPushToTalkModes }
    }

    public func configurePushToTalkInput(_ enabled: Bool) {
        state.withLock { $0.pushToTalkInput = enabled }
    }

    public func setPermissionGranted(_ granted: Bool) {
        state.withLock { $0.isPermissionGranted = granted }
    }

    public func requestPermission() async -> Bool {
        state.withLock { $0.isPermissionGranted }
    }

    public func startCapture() async throws -> AsyncThrowingStream<Data, Error> {
        let granted = state.withLock { $0.isPermissionGranted }
        guard granted else {
            throw LiveError.microphonePermissionDenied
        }

        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()

        state.withLock { s in
            s.startCaptureCallCount += 1
            s.startedPushToTalkModes.append(s.pushToTalkInput)
            s.isCapturing = true
            s.continuation = continuation
        }

        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { s in
                s.isCapturing = false
                s.continuation = nil
            }
        }

        return stream
    }

    public func simulateAudioChunk(_ data: Data) {
        let continuation = state.withLock { s -> AsyncThrowingStream<Data, Error>.Continuation? in
            guard s.isCapturing else { return nil }
            s.capturedChunksCount += 1
            return s.continuation
        }
        continuation?.yield(data)
    }

    public func simulateError(_ error: Error) {
        let continuation = state.withLock { s -> AsyncThrowingStream<Data, Error>.Continuation? in
            s.isCapturing = false
            let cont = s.continuation
            s.continuation = nil
            return cont
        }
        continuation?.finish(throwing: error)
    }

    public func stopCapture() async {
        let continuation = state.withLock { s -> AsyncThrowingStream<Data, Error>.Continuation? in
            s.stopCaptureCallCount += 1
            s.isCapturing = false
            let cont = s.continuation
            s.continuation = nil
            return cont
        }
        continuation?.finish()
    }
}

/// Native macOS audio capture implementation using `AVAudioEngine` converting to 16kHz 16-bit mono PCM.
public final class SystemAudioCapture: AudioCaptureProtocol, @unchecked Sendable {
    private struct State {
        var isCapturing: Bool = false
        /// Identifies the live capture so a stale stream's termination can't tear down a newer one.
        var captureId: UUID? = nil
        var continuation: AsyncThrowingStream<Data, Error>.Continuation? = nil
        var pushToTalkInput = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let audioEngine: AVAudioEngine
    private let voiceProcessing: Bool
    /// Muted sink that pulls the voice-processed input through the graph; without it the input tap never fires.
    private let voiceSink = AVAudioMixerNode()
    /// Set once in init, removed in deinit; never mutated concurrently.
    private var configObserver: NSObjectProtocol?
    private let routeQueue = DispatchQueue(label: "com.ivy.assistant.audio-route")

    /// With `voiceProcessing`, Apple's echo cancellation removes audio this engine plays from the mic signal,
    /// so Ivy's own voice doesn't drown out the user (needed for "Hey Ivy" over speakers). Share the engine
    /// with the player for it to work.
    public init(audioEngine: AVAudioEngine = AVAudioEngine(), voiceProcessing: Bool = false) {
        self.audioEngine = audioEngine
        self.voiceProcessing = voiceProcessing
        // Enabling voice processing (or a device change) reconfigures the engine and stops it right after
        // start; without a restart the mic tap goes silent for the rest of the session.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: audioEngine, queue: nil
        ) { [weak self] _ in
            // Off the notification thread, one change at a time.
            self?.routeQueue.async { [weak self] in
                self?.handleConfigurationChange()
            }
        }
    }

    deinit {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
    }

    public func requestPermission() async -> Bool {
        #if os(macOS)
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
        #else
        return true
        #endif
    }

    public func startCapture() async throws -> AsyncThrowingStream<Data, Error> {
        let granted = await requestPermission()
        guard granted else {
            throw LiveError.microphonePermissionDenied
        }

        // Installing a second tap on bus 0 raises an AVFoundation exception; restart cleanly instead.
        await stopCapture()

        let inputNode = audioEngine.inputNode
        let wantsVoiceProcessing = Self.usesVoiceProcessing(echoCancellation: voiceProcessing, pushToTalk: isPushToTalkInput)
        if inputNode.isVoiceProcessingEnabled != wantsVoiceProcessing {
            // Voice processing can only be reconfigured while the engine is stopped (the player may have started it).
            if audioEngine.isRunning { audioEngine.stop() }
            do {
                try inputNode.setVoiceProcessingEnabled(wantsVoiceProcessing)
                if wantsVoiceProcessing {
                    // Don't duck the user's other apps while Ivy listens.
                    inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
                }
            } catch {
                print("[AUDIO] voice processing could not be set to \(wantsVoiceProcessing): \(error.localizedDescription)")
            }
        }
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let captureId = UUID()

        state.withLock { s in
            s.isCapturing = true
            s.captureId = captureId
            s.continuation = continuation
        }

        do {
            try installInputTap()
            try audioEngine.start()
            print("[AUDIO] capture started")
        } catch {
            inputNode.removeTap(onBus: 0)
            state.withLock { s in
                s.isCapturing = false
                s.captureId = nil
                s.continuation = nil
            }
            print("[AUDIO] capture error: \(error.localizedDescription)")
            if let live = error as? LiveError { throw live }
            throw LiveError.connectionFailed("Failed to start audio engine: \(error.localizedDescription)")
        }

        continuation.onTermination = { [weak self] _ in
            Task { [weak self] in
                await self?.stopCapture(only: captureId)
            }
        }

        return stream
    }

    /// Installs the microphone tap for the *current* input device: reads its format, builds the 16 kHz mono
    /// converter, and (with voice processing) wires the muted sink that keeps the input flowing.
    /// Called at start and again whenever the audio route changes, since a new device has a new format.
    private func installInputTap() throws {
        let inputNode = audioEngine.inputNode
        let hardwareFormat = inputNode.outputFormat(forBus: 0)

        let voiceProcessed = inputNode.isVoiceProcessingEnabled
        let converter = try Self.makeConverter(from: hardwareFormat, voiceProcessed: voiceProcessed)
        let targetFormat = converter.outputFormat
        print("[AUDIO] input format sampleRate=\(Int(hardwareFormat.sampleRate)) channels=\(hardwareFormat.channelCount) voiceProcessing=\(voiceProcessed)")
        if voiceProcessed {
            if voiceSink.engine == nil {
                audioEngine.attach(voiceSink)
            }
            audioEngine.disconnectNodeOutput(inputNode)
            audioEngine.connect(inputNode, to: voiceSink, format: hardwareFormat)
            audioEngine.connect(voiceSink, to: audioEngine.mainMixerNode, format: nil)
            voiceSink.outputVolume = 0
        } else if voiceSink.engine != nil {
            // Left over from an echo-cancelled session: the old link carries the voice-processed format.
            audioEngine.disconnectNodeOutput(inputNode)
        }

        var bufferCount = 0
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: hardwareFormat) { [weak self] buffer, _ in
            guard let self else { return }

            do {
                let chunk = try Self.convert(buffer, with: converter, to: targetFormat)
                let byteCount = chunk.count
                guard byteCount > 0 else { return }
                bufferCount += 1
                if bufferCount == 1 || bufferCount % 50 == 0 {
                    print("[AUDIO] input buffer received bytes=\(byteCount)")
                }
                let cont = self.state.withLock { $0.continuation }
                cont?.yield(chunk)
            } catch {
                print("[AUDIO] capture error: \(error.localizedDescription)")
            }
        }
    }

    /// Echo cancellation is for hands-free sessions, where Ivy's voice can reach the mic. Push-to-talk never
    /// overlaps her voice (input closes on release; a new press ends the reply), so it gets the plain mic.
    static func usesVoiceProcessing(echoCancellation: Bool, pushToTalk: Bool) -> Bool {
        echoCancellation && !pushToTalk
    }

    /// 16 kHz 16-bit mono converter for the input device's format.
    static func makeConverter(from hardwareFormat: AVAudioFormat, voiceProcessed: Bool) throws -> AVAudioConverter {
        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            throw LiveError.connectionFailed("No audio input hardware detected.")
        }
        guard let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false) else {
            throw LiveError.connectionFailed("Failed to create 16kHz PCM audio format.")
        }
        guard let converter = AVAudioConverter(from: hardwareFormat, to: targetFormat) else {
            throw LiveError.connectionFailed("Failed to create audio format converter from \(hardwareFormat) to \(targetFormat).")
        }
        if hardwareFormat.channelCount > 1 {
            if voiceProcessed {
                // Voice-processed input is multichannel (e.g. 5 ch); only channel 0 carries the echo-cancelled voice.
                converter.channelMap = [0]
            } else {
                // A plain multichannel device may carry the mic on any channel; channel 0 alone can be silent.
                converter.downmix = true
            }
        }
        return converter
    }

    /// Converts one tap buffer. The converter keeps a few frames of filter history between calls, so the output
    /// buffer needs headroom: sized to the exact ratio (rounded down) it dropped samples whenever the ratio was
    /// fractional (e.g. 1024 frames at 48 kHz, 512 at 44.1 kHz), a click roughly every buffer.
    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to targetFormat: AVAudioFormat) throws -> Data {
        let frameCapacity = AVAudioFrameCount((Double(buffer.frameLength) * targetFormat.sampleRate / buffer.format.sampleRate).rounded(.up)) + 16
        guard buffer.frameLength > 0,
              let convertedBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: frameCapacity) else {
            return Data()
        }
        var error: NSError? = nil
        var inputConsumed = false
        let status = converter.convert(to: convertedBuffer, error: &error) { _, outStatus in
            if inputConsumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            inputConsumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        if status == .error { throw error ?? LiveError.audioEncodingFailed }
        guard let channelData = convertedBuffer.int16ChannelData else { return Data() }
        return Data(bytes: channelData[0], count: Int(convertedBuffer.frameLength) * 2) // 16-bit mono = 2 bytes per frame
    }

    /// The audio route changed (device plugged/unplugged, default input switched, or voice processing just
    /// reconfigured the engine). Rebuild the tap for the new device and restart; if there is no microphone any
    /// more, end the capture stream with an error so the session is torn down cleanly.
    private func handleConfigurationChange() {
        guard state.withLock({ $0.isCapturing }) else { return }
        audioEngine.inputNode.removeTap(onBus: 0)
        do {
            try installInputTap()
            if !audioEngine.isRunning {
                try audioEngine.start()
            }
            print("[AUDIO] audio route changed; capture reconfigured")
        } catch {
            print("[AUDIO] capture error: audio route change could not be recovered: \(error.localizedDescription)")
            let continuation = state.withLock { s -> AsyncThrowingStream<Data, Error>.Continuation? in
                s.isCapturing = false
                s.captureId = nil
                defer { s.continuation = nil }
                return s.continuation
            }
            audioEngine.stop()
            continuation?.finish(throwing: LiveError.connectionFailed("The microphone was disconnected."))
        }
    }

    public func configurePushToTalkInput(_ enabled: Bool) {
        state.withLock { $0.pushToTalkInput = enabled }
    }

    var isPushToTalkInput: Bool { state.withLock { $0.pushToTalkInput } }

    public func stopCapture() async {
        await stopCapture(only: nil)
    }

    /// Stops capture; with an id, only if that capture is still the live one.
    private func stopCapture(only captureId: UUID?) async {
        let (shouldStopEngine, wasCapturing, continuation) = state.withLock { s -> (Bool, Bool, AsyncThrowingStream<Data, Error>.Continuation?) in
            if let captureId, s.captureId != captureId { return (false, false, nil) }
            let was = s.isCapturing
            s.isCapturing = false
            s.captureId = nil
            let cont = s.continuation
            s.continuation = nil
            return (true, was, cont)
        }

        guard shouldStopEngine else { return } // A stale stream must not stop a newer capture or playback.
        if wasCapturing {
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        // The shared player may have restarted the engine after the microphone stream finished.
        audioEngine.stop()
        continuation?.finish()
    }
}
