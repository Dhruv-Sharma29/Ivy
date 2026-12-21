import AVFoundation
import CoreML
import Foundation
import os

/// Voice ID: "Hey Ivy" wakes Ivy only for the owner's voice. The owner says "Hey Ivy" a few times; each recording
/// becomes a 256-number voice fingerprint (WeSpeaker ResNet34 run with Core ML on this Mac), and their average is
/// kept in Application Support/Ivy/VoiceID/voice.json (0600). Each later wake phrase is fingerprinted the same way;
/// below `threshold` the wake is ignored. Audio never leaves the Mac and is never stored.
///
/// It filters false wakes (a TV, other people); it is not a lock. Push-to-talk and the keyboard work for anyone at
/// the Mac, and a recording of the owner could pass.
public protocol SpeakerEmbedding: Sendable {
    /// 16 kHz mono samples in -1...1 → a unit-length fingerprint.
    func embed(_ samples: [Float]) throws -> [Float]
}

public enum VoiceIDError: LocalizedError, Equatable {
    case tooQuiet
    case modelUnavailable(String)
    case badModelOutput

    public var errorDescription: String? {
        switch self {
        case .tooQuiet: "Ivy couldn't hear enough speech in that recording. Try again a little louder."
        case .modelUnavailable(let why): "The voice model couldn't be loaded: \(why)"
        case .badModelOutput: "The voice model returned an unexpected result."
        }
    }
}

/// Audio helpers shared by enrolment and the wake check.
public enum VoiceAudio {
    public static let sampleRate = 16_000

    /// 16-bit little-endian mono PCM → samples in -1...1.
    public static func samples(int16 data: Data) -> [Float] {
        data.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32_768 } }
    }

    /// The span between the first and last sample louder than `level`; empty when nothing is.
    static func trimmed(_ samples: [Float], level: Float = 0.01) -> [Float] {
        guard let first = samples.firstIndex(where: { abs($0) > level }),
              let last = samples.lastIndex(where: { abs($0) > level }) else { return [] }
        return Array(samples[first...last])
    }

    /// True when a recording holds enough speech to fingerprint.
    public static func hasEnoughSpeech(_ samples: [Float]) -> Bool {
        trimmed(samples).count >= CoreMLSpeakerEmbedder.minimumSpeech
    }

    static func unit(_ vector: [Float]) -> [Float] {
        let norm = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return norm > 0 ? vector.map { $0 / norm } : vector
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return -1 }
        return zip(unit(a), unit(b)).reduce(0) { $0 + $1.0 * $1.1 }
    }
}

/// The bundled model: `FBank.mlmodelc` (10 s of audio → 80×998 filterbank features) and `Embedding.mlmodelc`
/// (features → 256-number fingerprint). A short clip is trimmed and repeated to fill the 10 s window, which measured
/// far better than zero padding for a two-word phrase.
public final class CoreMLSpeakerEmbedder: SpeakerEmbedding, Sendable {
    static let window = 160_000
    static let pooledFrames = 589
    /// Less speech than this (a quarter second) can't be told apart.
    static let minimumSpeech = 4_000

    // MLModel isn't Sendable; every prediction runs under this lock.
    private let models: OSAllocatedUnfairLock<(fbank: MLModel, embedding: MLModel)>

    public init(directory: URL) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly // the feature model is CPU-only; both are fast enough there
        do {
            let fbank = try MLModel(contentsOf: directory.appendingPathComponent("FBank.mlmodelc"), configuration: configuration)
            let embedding = try MLModel(contentsOf: directory.appendingPathComponent("Embedding.mlmodelc"), configuration: configuration)
            models = OSAllocatedUnfairLock(uncheckedState: (fbank, embedding))
        } catch {
            throw VoiceIDError.modelUnavailable(error.localizedDescription)
        }
    }

    public func embed(_ samples: [Float]) throws -> [Float] {
        let speech = VoiceAudio.trimmed(samples)
        guard speech.count >= Self.minimumSpeech else { throw VoiceIDError.tooQuiet }
        let audio = try MLMultiArray(shape: [1, 1, NSNumber(value: Self.window)], dataType: .float32)
        let audioPointer = audio.dataPointer.bindMemory(to: Float.self, capacity: Self.window)
        for index in 0..<Self.window { audioPointer[index] = speech[index % speech.count] }
        let weights = try MLMultiArray(shape: [1, NSNumber(value: Self.pooledFrames)], dataType: .float32)
        let weightPointer = weights.dataPointer.bindMemory(to: Float.self, capacity: Self.pooledFrames)
        for index in 0..<Self.pooledFrames { weightPointer[index] = 1 }

        let output = try models.withLockUnchecked { models -> MLMultiArray? in
            let features = try models.fbank.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": audio]))
            guard let fbank = features.featureValue(for: "fbank_features")?.multiArrayValue else { return nil }
            let result = try models.embedding.prediction(from: MLDictionaryFeatureProvider(
                dictionary: ["fbank_features": fbank, "weights": weights]))
            return result.featureValue(for: "embedding")?.multiArrayValue
        }
        guard let output, output.count > 0 else { throw VoiceIDError.badModelOutput }
        return VoiceAudio.unit((0..<output.count).map { output[$0].floatValue })
    }
}

/// Loads the model on first use, so an owner who never sets up Voice ID pays nothing at launch or idle.
public final class LazySpeakerEmbedder: SpeakerEmbedding, Sendable {
    private let directory: URL
    private let loaded = OSAllocatedUnfairLock<CoreMLSpeakerEmbedder?>(initialState: nil)

    /// Nil when the model folder isn't there (a build without it).
    public init?(directory: URL?) {
        guard let directory, FileManager.default.fileExists(atPath: directory.appendingPathComponent("Embedding.mlmodelc").path)
        else { return nil }
        self.directory = directory
    }

    public func embed(_ samples: [Float]) throws -> [Float] {
        let model = try loaded.withLock { current -> CoreMLSpeakerEmbedder in
            if let current { return current }
            let model = try CoreMLSpeakerEmbedder(directory: directory)
            current = model
            return model
        }
        return try model.embed(samples)
    }
}

/// The saved fingerprint. Never audio.
public struct VoiceProfile: Codable, Equatable, Sendable {
    public let fingerprint: [Float]
    public let createdAt: Date
    public var enabled: Bool
}

@MainActor
public final class VoiceID: ObservableObject {
    /// Measured with seven macOS voices standing in for people (enrolled on four "Hey Ivy"s): the same voice scored
    /// 0.76 to 0.93 and a different voice at most 0.45. Real voices and rooms are noisier, so this is provisional
    /// until it is checked live (hardware checklist).
    public nonisolated static let threshold: Float = 0.60
    public nonisolated static let enrolmentClips = 4
    /// How much of the audio before the wake is checked: the phrase itself, with recognition's delay.
    public nonisolated static let checkedSeconds = 2.5

    public enum Decision: Equatable, Sendable {
        case owner(Float)
        case other(Float)
        /// Voice ID is off or not set up, or the check couldn't run; the wake goes ahead.
        case notChecked(String)
    }

    @Published public private(set) var profile: VoiceProfile?
    @Published public private(set) var notice: String?
    private let url: URL?
    private let embedder: (any SpeakerEmbedding)?
    private let now: @Sendable () -> Date

    /// `embedder` is nil when the model isn't available: Voice ID can't be set up and never filters.
    public init(directory: URL? = nil, embedder: (any SpeakerEmbedding)?, now: @escaping @Sendable () -> Date = { Date() }) {
        url = directory?.appendingPathComponent("voice.json")
        self.embedder = embedder
        self.now = now
        if let url, let data = FileManager.default.contents(atPath: url.path) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            profile = try? decoder.decode(VoiceProfile.self, from: data)
            if profile == nil { notice = "Your saved voice couldn't be read. Set up Voice ID again." }
        }
    }

    public static var defaultDirectory: URL {
        FileConversationStore.defaultDirectory.deletingLastPathComponent().appendingPathComponent("VoiceID", isDirectory: true)
    }

    public var isAvailable: Bool { embedder != nil }
    public var isOn: Bool { profile?.enabled == true && embedder != nil }

    /// Fingerprints each recording off the main thread, averages them and turns Voice ID on.
    public func enrol(_ clips: [[Float]]) async throws {
        guard let embedder else { throw VoiceIDError.modelUnavailable("it isn't part of this build") }
        var sum: [Float] = []
        for clip in clips {
            let vector = try await Task.detached(priority: .userInitiated) { try embedder.embed(clip) }.value
            sum = sum.isEmpty ? vector : zip(sum, vector).map(+)
        }
        guard !sum.isEmpty else { throw VoiceIDError.tooQuiet }
        try save(VoiceProfile(fingerprint: VoiceAudio.unit(sum), createdAt: now(), enabled: true))
    }

    public func setEnabled(_ on: Bool) {
        guard var current = profile, current.enabled != on else { return }
        current.enabled = on
        do { try save(current) } catch { notice = "Couldn't save the Voice ID setting: \(error.localizedDescription)" }
    }

    /// Deletes the fingerprint.
    public func forget() {
        if let url { try? FileManager.default.removeItem(at: url) }
        profile = nil
        notice = nil
    }

    /// Whether the end of `preRoll` (16 kHz 16-bit mono, the audio before the wake) is the owner's voice.
    public func check(preRoll: Data) async -> Decision {
        guard let profile, profile.enabled else { return .notChecked("Voice ID is off") }
        guard let embedder else { return .notChecked("the voice model isn't available") }
        let samples = VoiceAudio.samples(int16: preRoll)
        let tail = Array(samples.suffix(Int(Self.checkedSeconds * Double(VoiceAudio.sampleRate))))
        do {
            let vector = try await Task.detached(priority: .userInitiated) { try embedder.embed(tail) }.value
            let score = VoiceAudio.cosine(vector, profile.fingerprint)
            return score >= Self.threshold ? .owner(score) : .other(score)
        } catch {
            return .notChecked(error.localizedDescription)
        }
    }

    private func save(_ new: VoiceProfile) throws {
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(new).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        profile = new
        notice = nil
    }
}

/// The setup sheet's state: four recordings of "Hey Ivy", then enrolment. `onListening` pauses wake listening while
/// it records, so the two never share the microphone.
@MainActor
public final class VoiceIDEnrolment: ObservableObject {
    @Published public private(set) var clips = 0
    @Published public private(set) var recording = false
    @Published public private(set) var saving = false
    @Published public private(set) var problem: String?
    @Published public private(set) var finished = false
    private var recorded: [[Float]] = []
    private let voiceID: VoiceID
    private let recorder: any VoiceClipRecording
    private let onListening: (Bool) -> Void

    public init(voiceID: VoiceID, recorder: any VoiceClipRecording, onListening: @escaping (Bool) -> Void = { _ in }) {
        self.voiceID = voiceID
        self.recorder = recorder
        self.onListening = onListening
    }

    /// Records one clip; after the last one, enrols and sets `finished`. A failure starts over.
    public func record() async {
        guard !recording, !saving, !finished else { return }
        recording = true
        problem = nil
        onListening(true)
        defer {
            recording = false
            onListening(false)
        }
        do {
            let clip = try await recorder.record(seconds: 2)
            guard VoiceAudio.hasEnoughSpeech(clip) else {
                problem = VoiceIDError.tooQuiet.localizedDescription
                return
            }
            recorded.append(clip)
            clips = recorded.count
            guard recorded.count == VoiceID.enrolmentClips else { return }
            saving = true
            try await voiceID.enrol(recorded)
            finished = true
        } catch {
            saving = false
            recorded = []
            clips = 0
            problem = "\(error.localizedDescription) Start again when you're ready."
        }
    }
}

/// Records one enrolment clip from the default microphone (16 kHz mono). The wake listener must be paused first.
public protocol VoiceClipRecording: Sendable {
    func record(seconds: Double) async throws -> [Float]
}

public final class SystemVoiceClipRecorder: VoiceClipRecording, Sendable {
    public init() {}

    public func record(seconds: Double) async throws -> [Float] {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = SystemWakeWordListener.preRollFormat,
              let converter = AVAudioConverter(from: format, to: target) else {
            throw WakeWordListenerError.audioEngineFailed("no audio input device")
        }
        if format.channelCount > 1 { converter.channelMap = [0] }
        let wanted = Int(seconds * Double(VoiceAudio.sampleRate))
        let collected = OSAllocatedUnfairLock(initialState: (pcm: Data(), done: false))
        let samples: Data = try await withCheckedThrowingContinuation { continuation in
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
                guard let pcm = SystemWakeWordListener.convert(buffer, with: converter) else { return }
                let finished = collected.withLock { state -> Data? in
                    guard !state.done else { return nil }
                    state.pcm.append(pcm)
                    guard state.pcm.count >= wanted * 2 else { return nil }
                    state.done = true
                    return state.pcm
                }
                if let finished { continuation.resume(returning: finished) }
            }
            do {
                try engine.start()
            } catch {
                input.removeTap(onBus: 0)
                let first = collected.withLock { state -> Bool in
                    defer { state.done = true }
                    return !state.done
                }
                if first { continuation.resume(throwing: WakeWordListenerError.audioEngineFailed(error.localizedDescription)) }
            }
        }
        input.removeTap(onBus: 0)
        engine.stop()
        return VoiceAudio.samples(int16: samples)
    }
}
