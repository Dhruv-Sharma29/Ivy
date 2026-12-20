import AppKit
import SwiftUI
import Testing
@testable import Ivy
@testable import IvyCore

@MainActor
@Suite("D3 - Memory settings", .serialized)
struct MemoryUITests {
    /// Placeholders of the AppKit text fields SwiftUI created. Offscreen, the accessibility tree is empty and
    /// SwiftUI `Text` has no view of its own, so a field is what a test can find.
    private func fieldPlaceholders(_ view: NSView?) -> [String] {
        guard let view else { return [] }
        return [(view as? NSTextField)?.placeholderString].compactMap { $0 } + view.subviews.flatMap(fieldPlaceholders)
    }

    private func host<V: View>(_ view: V, size: NSSize) async throws -> NSWindow {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10000, y: 0))
        window.orderFront(nil)
        host.frame = NSRect(origin: .zero, size: size)
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        return window
    }

    @Test("facts render grouped with provenance, dates and edit marks; showing the section changes nothing")
    func section() async throws {
        let kept = UUID(), deleted = UUID()
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let facts = [
            MemoryFact(kind: .project, text: "Ivy is a macOS assistant", origin: .chat(conversationID: kept), createdAt: day),
            MemoryFact(kind: .person, text: "Priya runs design reviews", origin: .chat(conversationID: deleted), createdAt: day,
                       editedAt: day.addingTimeInterval(86_400)),
            MemoryFact(kind: .goal, text: "ship D3", origin: .voice(conversationID: deleted), createdAt: day),
            MemoryFact(kind: .preference, text: "prefers metric units", origin: .migratedPreference, createdAt: day),
            MemoryFact(kind: .preference, text: "likes short answers", origin: .settings, createdAt: day),
        ]
        let store = InMemoryMemoryStore(facts)
        let memory = MemoryModel(store: store)
        var profile = PersonalizationProfile()
        profile.learnedPreferences = [LearnedPreference(text: "prefers tea")]
        let personalization = PersonalizationModel(store: InMemoryPersonalizationStore(profile))
        var loads = 0
        let section = MemorySection(memory: memory, personalization: personalization) {
            loads += 1
            return [kept: "Trip plans"]
        }
        for scheme in [ColorScheme.light, .dark] {
            let window = try await host(section.padding().environment(\.colorScheme, scheme), size: NSSize(width: 640, height: 900))
            window.close()
        }
        #expect(loads >= 1, "titles are read when the section appears")
        #expect(memory.facts == facts && store.contents.facts == facts && personalization.profile.learnedPreferences.count == 1)

        let date = day.formatted(date: .abbreviated, time: .omitted)
        #expect(MemorySection.details(facts[0], title: "Trip plans") == "Approved on a card in “Trip plans” · \(date)")
        let edited = day.addingTimeInterval(86_400).formatted(date: .abbreviated, time: .omitted)
        #expect(MemorySection.details(facts[1], title: nil) == "Approved on a card in a conversation that is no longer saved · \(date) · edited \(edited)")
        #expect(MemorySection.details(facts[2], title: nil).hasPrefix("Approved on a card during a voice session in a conversation that is no longer saved"))
        #expect(MemorySection.details(facts[3], title: nil).hasPrefix("Saved before memory existed"))
        #expect(MemorySection.details(facts[4], title: nil).hasPrefix("Added by you in Settings"))
    }

    @Test("titles come from saved conversations; empty memory and an unreadable file still render")
    func titlesAndEmpty() async throws {
        let id = UUID()
        let summary = ConversationSummary(id: id, title: "Trip plans", updatedAt: Date(), messageCount: 2)
        #expect(MemorySection.titles([summary, summary]) == [id: "Trip plans"])

        let directory = URL(fileURLWithPath: "/private/tmp/ivy-memory-ui-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: directory.appendingPathComponent("memory.json"))
        let broken = MemoryModel(store: FileMemoryStore(directory: directory))
        #expect(broken.notice != nil && broken.facts.isEmpty)
        let personalization = PersonalizationModel(store: InMemoryPersonalizationStore())
        for model in [broken, MemoryModel(store: InMemoryMemoryStore())] {
            let window = try await host(MemorySection(memory: model, personalization: personalization) { [:] }.padding(),
                                        size: NSSize(width: 640, height: 400))
            window.close()
        }
    }

    @Test("a remember card can't be approved from the compact companion card; it offers Review, which opens the full card")
    func compactCardCantApprove() async throws {
        let relay = MemoryRelay()
        let request = InteractiveSafetyGate.confirmationRequest(
            tool: RememberTool(memory: relay),
            call: FunctionCall(name: "remember", args: ["kind": "goal", "fact": "ship D3"]))
        #expect(request.requiresFullReview)
        #expect(!ConfirmationCardView.canApprove(request, compact: true))
        #expect(ConfirmationCardView.canApprove(request, compact: false), "the full card shows the fact inline")
        let ordinary = ConfirmationRequest(toolName: "notes", title: "Create Note", prompt: "?", detail: "x")
        #expect(ConfirmationCardView.canApprove(ordinary, compact: true))

        var answers: [ConfirmationDecision] = []
        var reviews = 0
        for (compact, size) in [(true, CompanionView.approvalCardSize), (false, NSSize(width: 420, height: 200))] {
            let card = ConfirmationCardView(request: request, compact: compact, onReview: { reviews += 1 }) { answers.append($0) }
            let window = try await host(card, size: size)
            window.close()
        }
        #expect(answers.isEmpty && reviews == 0, "rendering answers nothing")
    }

    @Test("the Trust window shows the Memory section, and a fact typed there is saved as added by the owner")
    func trustPlacement() async throws {
        _ = NSApplication.shared
        let environment = IvyAppEnvironment(settingsStore: MemoryUISettingsStore(), credentials: FixedCredentialProvider([.geminiAPIKey: "k"]),
                                            conversationStore: TemporaryConversationStore()) { _, _ in
            GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(),
                                       audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
        }
        try environment.memory.add(.goal, "ship D3", origin: .settings)
        let defaults = try #require(UserDefaults(suiteName: "ivy-memory-ui-" + UUID().uuidString))
        let trust = TrustWindowView(environment: environment, defaults: defaults)
        trust.selection = .memory
        let window = try await host(trust, size: NSSize(width: 900, height: 700))
        let fields = fieldPlaceholders(window.contentView)
        #expect(fields.contains("e.g. Ivy is a macOS assistant written in Swift"), "the Memory section's add field is in Trust › What Ivy remembers")
        // Type a fact and press Return, as the owner would.
        let field = try #require(textFields(window.contentView).first { $0.placeholderString == "e.g. Ivy is a macOS assistant written in Swift" })
        field.stringValue = "prefers metric units"
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        field.sendAction(field.action, to: field.target)
        window.close()
        let added = try #require(environment.memory.facts.first { $0.text == "prefers metric units" })
        #expect(added.origin == .settings && added.kind == .project && environment.memory.facts.count == 2)
        await environment.shutdown()
    }

    private func textFields(_ view: NSView?) -> [NSTextField] {
        guard let view else { return [] }
        return [(view as? NSTextField)].compactMap { $0 }.filter(\.isEditable) + view.subviews.flatMap(textFields)
    }
}

private final class MemoryUISettingsStore: SettingsStore, @unchecked Sendable {
    private var value: IvySettings = {
        var settings = IvySettings.defaults
        settings.screenHelpHotkeyEnabled = false
        settings.commandBarHotkeyEnabled = false
        settings.onboardingCompleted = true
        return settings
    }()
    func load() -> IvySettings { value }
    func save(_ settings: IvySettings) throws { value = settings }
}
