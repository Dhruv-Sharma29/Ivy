import AppKit
import SwiftUI
import Testing
@testable import Ivy
@testable import IvyCore

/// Never a microphone: the setup sheet gets a recorder that fails, and nothing here records.
private struct NoRecorder: VoiceClipRecording {
    func record(seconds: Double) async throws -> [Float] { throw VoiceIDError.tooQuiet }
}

private final class FixedEmbedder: SpeakerEmbedding, Sendable {
    func embed(_ samples: [Float]) throws -> [Float] { [1, 0] }
}

@Suite("Voice ID settings")
@MainActor
struct VoiceIDViewTests {
    private func render<V: View>(_ view: V) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Form { view }.formStyle(.grouped))
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return window
    }

    private func wakeWord() -> WakeWordController {
        WakeWordController(listener: SystemWakeWordListener(), coordinator: GeminiLiveVoiceCoordinator(
            session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(), audioPlayer: MockLiveAudioPlayer(autoDrain: true),
            wakeWordDetector: MockWakeWordDetector()))
    }

    @Test("the row offers setup, then the switch and Forget; with no model it isn't shown")
    func row() async throws {
        let voiceID = VoiceID(embedder: FixedEmbedder())
        let wake = wakeWord()
        let setup = render(VoiceIDRow(voiceID: voiceID, wakeWord: wake))
        #expect(setup.contentView?.fittingSize.height ?? 0 > 0)
        setup.close()

        try await voiceID.enrol([[Float](repeating: 0.3, count: 8_000)])
        let enrolled = render(VoiceIDRow(voiceID: voiceID, wakeWord: wake))
        #expect(voiceID.isOn)
        enrolled.close()

        let none = render(VoiceIDRow(voiceID: VoiceID(embedder: nil), wakeWord: wake))
        none.close()

        // A saved voice that can't be read shows its notice under the setup row.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ivy-voiceid-ui-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("voice.json"))
        let broken = VoiceID(directory: dir, embedder: FixedEmbedder())
        #expect(broken.notice != nil)
        render(VoiceIDRow(voiceID: broken, wakeWord: wake)).close()

        let sheet = render(VoiceIDEnrolmentView(voiceID: voiceID, wakeWord: wake, recorder: NoRecorder()))
        #expect(sheet.contentView?.fittingSize.width ?? 0 >= 420)
        sheet.close()
    }
}

@Suite("Skills settings")
@MainActor
struct SkillsViewTests {
    @Test("skills list their description and tool limit, and an import is shown in full before it's added")
    func skillsAndReview() throws {
        let model = PersonalizationModel(store: InMemoryPersonalizationStore())
        try model.addShortcut(trigger: "/standup", prompt: "Summarise today.", summary: "Morning summary", tools: ["calendar_event"])
        try model.addShortcut(trigger: "/plain", prompt: "Say hello.")
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: ScrollView {
            DisclosureGroup("Skills", isExpanded: .constant(true)) { PersonalizationPanel(model: model, knownTools: ["calendar_event"]) }
        })
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.close()

        let imported = try SkillFile.read(Data(#"{"format":"ivy-skill","version":1,"trigger":"/focus","description":"Quiet hour","instructions":"Open my editor.","tools":["open_app","ui_click"]}"#.utf8),
                                          knownTools: ["open_app"])
        #expect(imported.notes.count == 1)
        var added = 0
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        sheet.contentView = NSHostingView(rootView: SkillReviewSheet(imported: imported) { added += 1 })
        sheet.contentView?.layoutSubtreeIfNeeded()
        sheet.displayIfNeeded()
        #expect(sheet.contentView?.fittingSize.width ?? 0 >= 480)
        #expect(SkillReview(imported: imported).id == "/focus")
        sheet.close()
    }
}
