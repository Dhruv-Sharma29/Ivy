import Testing
import Foundation
import AVFoundation
import os
@testable import IvyCore

/// Returns whatever vector the test sets next; never touches a model or audio.
final class ScriptedEmbedder: SpeakerEmbedding, Sendable {
    private let state = OSAllocatedUnfairLock<(next: [Float], failure: VoiceIDError?)>(initialState: ([1, 0, 0], nil))
    var next: [Float] {
        get { state.withLock { $0.next } }
        set { state.withLock { $0.next = newValue } }
    }
    func fail(_ error: VoiceIDError?) { state.withLock { $0.failure = error } }
    func embed(_ samples: [Float]) throws -> [Float] {
        try state.withLock { s in
            if let failure = s.failure { throw failure }
            return VoiceAudio.unit(s.next)
        }
    }
}

/// Hands out prepared clips in order; never opens a microphone.
final class ScriptedRecorder: VoiceClipRecording, Sendable {
    private let state: OSAllocatedUnfairLock<(clips: [[Float]], taken: Int)>
    init(clips: [[Float]]) { state = OSAllocatedUnfairLock(initialState: (clips, 0)) }
    var taken: Int { state.withLock { $0.taken } }
    func record(seconds: Double) async throws -> [Float] {
        try state.withLock { s in
            guard s.taken < s.clips.count else { throw VoiceIDError.tooQuiet }
            defer { s.taken += 1 }
            return s.clips[s.taken]
        }
    }
}

@Suite("Voice ID")
@MainActor
struct VoiceIDTests {
    /// Half a second of a synthetic tone: "speech" as far as the silence trimming is concerned. Never a person's voice.
    nonisolated static let speech: [Float] = (0..<8_000).map { 0.3 * sin(Float($0) * 0.05) }
    nonisolated static let speechPCM: Data = {
        var data = Data()
        for sample in speech { withUnsafeBytes(of: Int16(sample * 32_767).littleEndian) { data.append(contentsOf: $0) } }
        return data
    }()

    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ivy-voiceid-" + UUID().uuidString)
    }

    @Test("enrolment averages the clips into one unit fingerprint, saved 0600, and turns Voice ID on")
    func enrol() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let embedder = ScriptedEmbedder()
        let voiceID = VoiceID(directory: dir, embedder: embedder)
        #expect(voiceID.isAvailable && !voiceID.isOn && voiceID.profile == nil)
        embedder.next = [3, 4, 0]
        try await voiceID.enrol([Self.speech, Self.speech])
        let profile = try #require(voiceID.profile)
        #expect(profile.enabled && voiceID.isOn)
        #expect(abs(profile.fingerprint[0] - 0.6) < 0.0001 && abs(profile.fingerprint[1] - 0.8) < 0.0001)
        let file = dir.appendingPathComponent("voice.json")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        let reloaded = VoiceID(directory: dir, embedder: embedder).profile
        #expect(reloaded?.fingerprint == profile.fingerprint && reloaded?.enabled == true, "survives relaunch (dates to the second)")
    }

    @Test("the check: at or above the threshold is the owner, below is someone else")
    func check() async throws {
        let embedder = ScriptedEmbedder()
        let voiceID = VoiceID(embedder: embedder)
        #expect(await voiceID.check(preRoll: Self.speechPCM) == .notChecked("Voice ID is off"))
        embedder.next = [1, 0]
        try await voiceID.enrol([Self.speech])

        embedder.next = [1, 0.1]
        guard case .owner(let score) = await voiceID.check(preRoll: Self.speechPCM) else { Issue.record("expected the owner"); return }
        #expect(score >= VoiceID.threshold)
        embedder.next = [0.3, 1]
        guard case .other(let low) = await voiceID.check(preRoll: Self.speechPCM) else { Issue.record("expected someone else"); return }
        #expect(low < VoiceID.threshold)
    }

    @Test("off, forgotten, no model or a failed check never filters a wake")
    func notChecked() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let embedder = ScriptedEmbedder()
        let voiceID = VoiceID(directory: dir, embedder: embedder)
        try await voiceID.enrol([Self.speech])

        embedder.fail(.tooQuiet)
        #expect(await voiceID.check(preRoll: Data()) == .notChecked(VoiceIDError.tooQuiet.localizedDescription))
        embedder.fail(nil)

        voiceID.setEnabled(false)
        #expect(!voiceID.isOn && VoiceID(directory: dir, embedder: embedder).profile?.enabled == false, "the switch is saved")
        #expect(await voiceID.check(preRoll: Self.speechPCM) == .notChecked("Voice ID is off"))

        voiceID.forget()
        #expect(voiceID.profile == nil && !FileManager.default.fileExists(atPath: dir.appendingPathComponent("voice.json").path))

        let noModel = VoiceID(embedder: nil)
        #expect(!noModel.isAvailable)
        await #expect(throws: VoiceIDError.self) { try await noModel.enrol([Self.speech]) }
    }

    @Test("an unreadable saved voice says so and filters nothing")
    func unreadable() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("voice.json"))
        let voiceID = VoiceID(directory: dir, embedder: ScriptedEmbedder())
        #expect(voiceID.profile == nil && voiceID.notice != nil)
        #expect(VoiceID.defaultDirectory.lastPathComponent == "VoiceID")
        #expect(VoiceID.defaultDirectory.deletingLastPathComponent() == FileConversationStore.defaultDirectory.deletingLastPathComponent())
    }

    @Test("audio helpers: 16-bit PCM decodes, silence is trimmed, short clips don't count as speech")
    func audio() {
        let decoded = VoiceAudio.samples(int16: Self.speechPCM)
        #expect(decoded.count == Self.speech.count && abs(decoded[100] - Self.speech[100]) < 0.001)
        #expect(VoiceAudio.trimmed([0, 0, 0.5, 0.2, 0, 0]) == [0.5, 0.2])
        #expect(VoiceAudio.hasEnoughSpeech(Self.speech))
        #expect(!VoiceAudio.hasEnoughSpeech(Array(Self.speech.prefix(1_000))))
        #expect(!VoiceAudio.hasEnoughSpeech([Float](repeating: 0, count: 16_000)))
    }

    @Test("setup: a quiet clip asks again, four clips enrol, and the microphone is paused only while recording")
    func enrolmentFlow() async throws {
        let embedder = ScriptedEmbedder()
        let voiceID = VoiceID(embedder: embedder)
        let recorder = ScriptedRecorder(clips: [[Float](repeating: 0, count: 32_000)] + Array(repeating: Self.speech, count: 4))
        var listening: [Bool] = []
        let enrolment = VoiceIDEnrolment(voiceID: voiceID, recorder: recorder) { listening.append($0) }
        await enrolment.record()
        #expect(enrolment.problem == VoiceIDError.tooQuiet.localizedDescription && enrolment.clips == 0)
        for _ in 0..<4 { await enrolment.record() }
        #expect(enrolment.finished && enrolment.clips == 4 && voiceID.isOn && enrolment.problem == nil)
        #expect(listening == Array(repeating: [true, false], count: 5).flatMap { $0 })
        await enrolment.record()
        #expect(recorder.taken == 5, "nothing records after setup finished")
    }

    @Test("setup: a failed fingerprint starts over and says why")
    func enrolmentFailure() async {
        let embedder = ScriptedEmbedder()
        embedder.fail(.badModelOutput)
        let enrolment = VoiceIDEnrolment(voiceID: VoiceID(embedder: embedder),
                                         recorder: ScriptedRecorder(clips: Array(repeating: Self.speech, count: 4)))
        for _ in 0..<4 { await enrolment.record() }
        #expect(!enrolment.finished && enrolment.clips == 0 && !enrolment.saving)
        #expect(enrolment.problem?.hasPrefix(VoiceIDError.badModelOutput.localizedDescription) == true)
    }
}

/// The bundled model, with macOS voices standing in for people. Not on the main actor: speech synthesis and the
/// model run off it, so this never stalls the rest of a parallel run.
@Suite("Voice ID: the bundled model")
struct VoiceIDModelTests {
    static let modelDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Ivy/Resources/VoiceID")
    static var hasModel: Bool {
        FileManager.default.fileExists(atPath: modelDirectory.appendingPathComponent("Embedding.mlmodelc").path)
    }

    /// Text spoken by a macOS voice, 16 kHz mono. Synthetic: never a person's recording. Nil if the voice is missing.
    static func say(_ voice: String, rate: Int, _ text: String, in dir: URL) async throws -> [Float]? {
        let url = dir.appendingPathComponent(UUID().uuidString + ".wav")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", voice, "-r", String(rate), "-o", url.path, "--file-format=WAVE", "--data-format=LEI16@16000", text]
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        guard status == 0 else { return nil }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
        try file.read(into: buffer)
        return buffer.floatChannelData.map { Array(UnsafeBufferPointer(start: $0[0], count: Int(buffer.frameLength))) }
    }

    @Test("the model loads lazily from its folder, and a missing or broken folder says so")
    func lazyLoading() throws {
        #expect(LazySpeakerEmbedder(directory: nil) == nil)
        #expect(LazySpeakerEmbedder(directory: FileManager.default.temporaryDirectory) == nil)
        #expect(throws: VoiceIDError.self) { try CoreMLSpeakerEmbedder(directory: FileManager.default.temporaryDirectory) }
        guard Self.hasModel else { return }
        let lazy = try #require(LazySpeakerEmbedder(directory: Self.modelDirectory))
        let vector = try lazy.embed(VoiceIDTests.speech)
        #expect(vector.count == 256 && abs(vector.reduce(0) { $0 + $1 * $1 } - 1) < 0.001)
        #expect(try lazy.embed(VoiceIDTests.speech) == vector, "the loaded model is reused")
        #expect(throws: VoiceIDError.tooQuiet) { try lazy.embed([Float](repeating: 0, count: 16_000)) }
    }

    @Test("the bundled model tells two voices apart on \"Hey Ivy\" after three enrolment phrases", .enabled(if: hasModel))
    func bundledModel() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ivy-voiceid-model-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let phrases = [(170, "Hey Ivy"), (200, "Hey, Ivy."), (230, "Hey Ivy!"), (185, "hey ivy")]
        func clips(_ voice: String) async throws -> [[Float]]? {
            var out: [[Float]] = []
            for (rate, text) in phrases {
                guard let clip = try await Self.say(voice, rate: rate, text, in: dir) else { return nil }
                out.append(clip)
            }
            return out
        }
        guard let owner = try await clips("Fred"), let other = try await clips("Albert") else {
            withKnownIssue("macOS voices Fred and Albert aren't installed here") { Issue.record("no test voices") }
            return
        }
        let embedder = try CoreMLSpeakerEmbedder(directory: Self.modelDirectory)
        let enrolled = VoiceAudio.unit(try owner.prefix(3).map { try embedder.embed($0) }.reduce(into: [Float](repeating: 0, count: 256)) { sum, v in
            for i in sum.indices { sum[i] += v[i] }
        })
        let mine = VoiceAudio.cosine(enrolled, try embedder.embed(owner[3]))
        let theirs = VoiceAudio.cosine(enrolled, try embedder.embed(other[3]))
        #expect(mine >= VoiceID.threshold, "the owner's own phrase scored \(mine)")
        #expect(theirs < VoiceID.threshold, "another voice scored \(theirs)")
    }
}
