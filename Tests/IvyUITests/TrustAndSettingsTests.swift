import AppKit
import SwiftUI
import Testing
import os
@testable import Ivy
@testable import IvyCore

/// UI v2 slice 3: the Trust window and the one-page Settings. Offscreen, SwiftUI buttons have no AppKit view to click,
/// so button tests call the method the button calls; text fields are real AppKit fields and are typed into.
@MainActor
@Suite("UI v2 - Trust window and one-page Settings", .serialized)
struct TrustAndSettingsTests {
    private static let review = URL(fileURLWithPath: "/private/tmp/ivy-ui-review")
    /// SwiftUI draws a `SecureField`'s placeholder itself, so the key field is found by its type.
    private static let secureField = "secure field"

    @Test("each Trust section and the Settings page render in light and dark")
    func snapshots() async throws {
        try FileManager.default.createDirectory(at: Self.review, withIntermediateDirectories: true)
        let fixture = try Fixture()
        let defaults = try #require(scratchDefaults(suiteName: "ivy-trust-ui-" + UUID().uuidString))
        fixture.environment.proactive.routines.setEnabled(Routine.morningBriefingID, true)
        for scheme in [ColorScheme.light, .dark] {
            for section in TrustSection.allCases {
                let view = TrustWindowView(environment: fixture.environment, defaults: defaults)
                view.selection = section
                try await snapshot(view, scheme: scheme, size: NSSize(width: 820, height: section == .allowed ? 900 : 640),
                                   url: Self.review.appendingPathComponent("trust-\(section)-\(scheme).png"))
            }
            let settings = IvySettingsView(environment: fixture.environment, settings: fixture.settings,
                                           wakeWord: fixture.environment.wakeWord, briefingExpanded: true)
            try await snapshot(settings, scheme: scheme, size: NSSize(width: 620, height: 2000),
                               url: Self.review.appendingPathComponent("settings-\(scheme).png"))
        }
        // The smallest Trust window still lays out.
        try await snapshot(TrustWindowView(environment: fixture.environment, defaults: defaults), scheme: .light,
                           size: NSSize(width: 640, height: 440), url: Self.review.appendingPathComponent("trust-minimum.png"))
        #expect(fixture.environment.trust.grants.count == 1 && fixture.environment.memory.facts.count == 1, "rendering changes nothing")
        await fixture.environment.shutdown()
    }

    @Test("the last Trust section is restored the next time the window opens")
    func restoresSection() async throws {
        let fixture = try Fixture()
        let defaults = try #require(scratchDefaults(suiteName: "ivy-trust-ui-" + UUID().uuidString))
        #expect(TrustWindowView(environment: fixture.environment, defaults: defaults).selection == .allowed)
        TrustWindowView(environment: fixture.environment, defaults: defaults).selection = .permissions
        #expect(defaults.string(forKey: TrustSection.storageKey) == TrustSection.permissions.rawValue)
        #expect(TrustWindowView(environment: fixture.environment, defaults: defaults).selection == .permissions)
        #expect(Set(TrustSection.allCases.map(\.symbol)).count == TrustSection.allCases.count)
        await fixture.environment.shutdown()
    }

    @Test("the menu item and the Settings link open the Trust window through the menu bar's openWindow")
    func opensTrust() async throws {
        let fixture = try Fixture()
        TrustWindow.openWindow = nil
        let controller = MainWindowController(proactive: fixture.environment.proactive, startsInBackground: true) {}
        let window = try await host(IvyMenuBarLabel(windowController: controller), size: NSSize(width: 40, height: 40))
        window.close()
        #expect(TrustWindow.openWindow != nil, "the menu bar label installs the opener on launch")
        var opened = 0
        TrustWindow.openWindow = { opened += 1 }
        TrustWindow.show()
        #expect(opened == 1)
        TrustWindow.openWindow = nil
        await fixture.environment.shutdown()
    }

    @Test("Always asks lists real tools, every one locked by TrustPolicy, each with a reason")
    func alwaysAsks() async throws {
        let fixture = try Fixture()
        let tools = Set(fixture.environment.brain.toolDispatcher.registry.allTools.map(\.name))
        #expect(Set(AlwaysAsk.all.map(\.id)).count == AlwaysAsk.all.count)
        for item in AlwaysAsk.all {
            #expect(!item.reason.isEmpty && !item.examples.isEmpty)
            for example in item.examples {
                let parts = example.split(separator: ":").map(String.init)
                #expect(tools.contains(parts[0]), "\(example) names a tool Ivy has")
                let arguments = parts.count > 1 ? ["action": AnyCodable(parts[1])] : [:]
                #expect(TrustPolicy.categoryID(tool: parts[0], arguments: arguments) == example)
                #expect(!TrustPolicy.isGrantable(example), "\(example) must stay locked")
            }
        }
        await fixture.environment.shutdown()
    }

    @Test("Revoke in the Trust window still revokes, and the open list hears about it")
    func revoke() async throws {
        let fixture = try Fixture()
        let defaults = try #require(scratchDefaults(suiteName: "ivy-trust-ui-" + UUID().uuidString))
        let trust = fixture.environment.trust
        let other = try #require(TrustPolicy.grantableCategory(tool: "calendar_event", arguments: [:]))
        trust.grant(other, level: .session, source: UUID())
        let window = try await host(TrustWindowView(environment: fixture.environment, defaults: defaults), size: NSSize(width: 820, height: 600))
        let section = TrustSettingsSection(trust: trust)
        let notes = try #require(trust.grants.first { $0.category == "notes:create" })
        section.revoke(notes)
        #expect(trust.grants.map(\.category) == ["calendar_event"])
        try await Task.sleep(for: .milliseconds(50))
        window.close()
        await fixture.environment.shutdown()
    }

    @Test("each permission's button opens its own pane through the existing deep links")
    func permissionDeepLinks() {
        var opened: [URL] = []
        for type in PermissionType.allCases {
            PermissionRow(type: type, state: .authorized) { opened.append($0) }.openSettings()
        }
        #expect(opened == PermissionType.allCases.compactMap(\.settingsURL))
        #expect(opened.count == PermissionType.allCases.count)
        // Only rows that aren't granted offer the button; the section ends with Privacy & Security.
        let offers = [PermissionState.authorized, .denied, .restricted, .notDetermined, .unsupported]
            .map { PermissionRow(type: .microphone, state: $0).offersSettings }
        #expect(offers == [false, true, true, true, false])
        var general: [URL] = []
        PermissionsSection(types: PermissionType.allCases) { general.append($0) }.openPrivacy()
        #expect(general == [PermissionsSection.privacyURL].compactMap { $0 } && general.count == 1)
    }

    @Test("every kept setting on the Settings page and in Your data is bound to the model")
    func bindings() async throws {
        let fixture = try Fixture()
        let store = SliceSettingsStore()
        let model = SettingsModel(store: store)
        let page = IvySettingsView(environment: fixture.environment, settings: model, wakeWord: fixture.environment.wakeWord)
        page.voiceShortcut.wrappedValue = .controlOptionCommandSpace
        page.heyIvy.wrappedValue = true
        page.spokenAnswerLength.wrappedValue = .detailed
        page.showOnScreen.wrappedValue = false
        page.quietHours.wrappedValue = true
        page.quietStart.wrappedValue = 21 * 60
        page.quietEnd.wrappedValue = 6 * 60 + 30
        page.openAtLogin.wrappedValue = true
        page.personalChoices.personalityChoices.select(3)
        page.personalChoices.answerLengthChoices.select(.detailed)
        let saved = store.load()
        #expect(saved.pushToTalkShortcut == .controlOptionCommandSpace && saved.wakeWordEnabled && saved.voiceResponseLength == .detailed)
        #expect(!saved.companionEnabled && saved.quietHoursEnabled && saved.quietStartMinutes == 1260 && saved.quietEndMinutes == 390)
        #expect(saved.launchAtLogin)
        #expect(fixture.environment.personalization.profile.sass == 3 && fixture.environment.personalization.profile.responseLength == .detailed)

        // Text fields are typed into, as the owner would.
        let window = try await host(page, size: NSSize(width: 620, height: 2000))
        try submit("Work, Family", into: "Calendar names, separated by commas", in: window)
        #expect(store.load().headsUpCalendars == ["Work", "Family"])
        // "Stop these" on a heads-up clears the calendars while the page is open: the field follows, and stays empty.
        window.makeFirstResponder(nil) // the owner is in Notification Center, not typing in the field
        try await Task.sleep(for: .milliseconds(100))
        model.settings.headsUpCalendars = []
        try await Task.sleep(for: .milliseconds(100))
        func textFields(_ view: NSView) -> [NSTextField] { [(view as? NSTextField)].compactMap { $0 } + view.subviews.flatMap(textFields) }
        let settingsView = try #require(window.contentView)
        let calendars = try #require(textFields(settingsView).first { $0.placeholderString == "Calendar names, separated by commas" })
        #expect(calendars.stringValue.isEmpty && store.load().headsUpCalendars.isEmpty)
        try submit("fixture-key", into: Self.secureField, in: window)
        // Quiet hours is on, the routine collapsed: the first time field is "From".
        func pickers(_ view: NSView) -> [NSDatePicker] { [(view as? NSDatePicker)].compactMap { $0 } + view.subviews.flatMap(pickers) }
        let pageView = try #require(window.contentView)
        let from = try #require(pickers(pageView).first)
        from.dateValue = Calendar.current.startOfDay(for: Date()).addingTimeInterval(7 * 3600 + 15 * 60)
        from.sendAction(from.action, to: from.target)
        #expect(store.load().quietStartMinutes == 7 * 60 + 15)
        #expect(fixture.credentials.stored == ["fixture-key"])
        window.close()

        let data = YourDataSection(environment: fixture.environment, settings: model, library: fixture.environment.library)
        data.saveHistory.wrappedValue = false
        #expect(!store.load().persistConversationHistory)
        let dataWindow = try await host(Form { data }.formStyle(.grouped), size: NSSize(width: 640, height: 700))
        try submit("1Password,  Keychain Access", into: "App names, separated by commas", in: dataWindow)
        dataWindow.close()
        #expect(store.load().visionExcludedApps == ["1Password", "Keychain Access"])
        await fixture.environment.shutdown()
    }

    @Test("Delete all is unavailable while an approval waits, and never deletes (or denies it) if one arrived meanwhile")
    func deleteAllWaitsForApproval() async throws {
        let fixture = try Fixture()
        let library = fixture.environment.library
        #expect(library.entries.count == 1)
        let data = YourDataSection(environment: fixture.environment, settings: fixture.settings, library: library)
        #expect(data.canDeleteAll)
        let request = ConfirmationRequest(toolName: "run_shell", title: "Fixture approval", prompt: "Fixture only", detail: "No executable command")
        let pending = Task { await fixture.environment.brain.handleConfirmation(request) }
        while fixture.environment.brain.pendingConfirmation == nil { try await Task.sleep(for: .milliseconds(1)) }
        #expect(!data.canDeleteAll)
        let window = try await host(Form { data }.formStyle(.grouped), size: NSSize(width: 640, height: 700))
        window.close()
        // The dialog was confirmed before the card arrived: the re-check inside still refuses.
        data.deleteAll()
        #expect(library.entries.count == 1 && fixture.store.list().count == 1)
        #expect(fixture.environment.brain.pendingConfirmation?.id == request.id, "the approval still waits for a click")
        fixture.environment.brain.respondToPendingConfirmation(id: request.id, decision: .deny)
        #expect(await pending.value == false)
        #expect(data.canDeleteAll)
        data.deleteAll()
        #expect(library.entries.isEmpty)
        await fixture.environment.shutdown()
    }

    @Test("Delete all conversations removes every saved conversation, archived ones too")
    func deleteAll() async throws {
        let fixture = try Fixture()
        var archived = Conversation(id: UUID(), createdAt: Date(), chatMessages: [ChatMessage(role: .user, text: "Archived")])
        archived.archivedAt = Date()
        try fixture.store.save(archived)
        fixture.environment.library.refresh()
        #expect(fixture.environment.library.entries.count == 2)
        let data = YourDataSection(environment: fixture.environment, settings: fixture.settings, library: fixture.environment.library)
        data.deleteAll()
        #expect(fixture.environment.library.entries.isEmpty && fixture.store.list().isEmpty)
        #expect(fixture.environment.library.lastError == nil)
        #expect(data.diagnosticsReport().contains(IvyVersion.displayVersion) && !data.diagnosticsReport().contains("fixture-key"))
        await fixture.environment.shutdown()

        // A conversation that can't be deleted is reported in the section, not dropped silently.
        let locked = LockedConversationStore()
        // Two: the newest reopens as the current chat; the other goes through the store's delete.
        for text in ["Keep", "Also keep"] {
            try locked.save(Conversation(id: UUID(), createdAt: Date(), chatMessages: [ChatMessage(role: .user, text: text)]))
        }
        let failing = IvyAppEnvironment(settingsStore: SliceSettingsStore(), credentials: FixedCredentialProvider([:]),
                                        conversationStore: locked, geminiClient: SliceOfflineClient()) { _, _ in
            GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(), audioPlayer: MockLiveAudioPlayer())
        }
        let section = YourDataSection(environment: failing, settings: failing.settings, library: failing.library)
        section.deleteAll()
        #expect(failing.library.lastError?.contains("couldn't be deleted") == true && failing.library.entries.count == 2)
        let window = try await host(Form { section }.formStyle(.grouped), size: NSSize(width: 640, height: 700))
        window.close()
        await failing.shutdown()
    }

    @Test("Your data lists the reminders Ivy holds and what it did on its own")
    func activity() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var state = ProactiveState()
        let schedules: [(ProactiveTrigger.Schedule, ProactiveTrigger.Condition?)] = [
            (.at(now), nil), (.daily(hour: 8, minute: 5, weekdays: []), nil), (.whenCondition, .appLaunched("Xcode")),
            (.whenCondition, .appQuit("Xcode")), (.whenCondition, .batteryBelow(20)), (.whenCondition, .fileAppeared(folder: "/tmp/in")),
            (.whenCondition, nil)]
        state.triggers = schedules.map { ProactiveTrigger(kind: .reminder, schedule: $0.0, condition: $0.1, message: "Stretch",
                                                         createdBy: .user, createdAt: now) }
        let outcomes: [ProactiveActivity.Outcome] = [.delivered, .deferred, .duplicate, .disabled]
        state.log = outcomes.map { ProactiveActivity(date: now, kind: .reminder, message: "Stretch", reason: "You asked", outcome: $0, triggerID: nil) }
        let engine = ProactiveEngine(store: InMemoryProactiveStore(state), deliverer: UnavailableProactiveDeliverer(),
                                     signals: NoProactiveSignals(), settings: { .defaults }, now: { now })
        let window = try await host(Form { ProactiveActivitySection(proactive: engine) }.formStyle(.grouped), size: NSSize(width: 640, height: 900))
        window.close()
        #expect(engine.triggers.count == 7 && engine.activity.count == 4, "showing the lists changes nothing")
        let described = state.triggers.map(ProactiveActivitySection.describe)
        #expect(described[1] == "Every day at 08:05" && described[2] == "When Xcode opens" && described[3] == "When Xcode quits")
        #expect(described[4] == "When the battery drops below 20%" && described[5] == "When something new appears in /tmp/in")
        #expect(described[6] == "Waiting" && described[0] == now.formatted(date: .abbreviated, time: .shortened))
        #expect(outcomes.map(ProactiveActivitySection.outcome) == ["shown", "held for the digest", "skipped (already shown)", "skipped (turned off)"])
        engine.remove(state.triggers[0].id)
        #expect(engine.triggers.count == 6, "the row's remove button removes through the engine")
    }

    // MARK: - Helpers

    /// Types into the AppKit field SwiftUI made for a `TextField` and presses Return.
    private func submit(_ text: String, into placeholder: String, in window: NSWindow) throws {
        func fields(_ view: NSView) -> [NSTextField] {
            [(view as? NSTextField)].compactMap { $0 }.filter(\.isEditable) + view.subviews.flatMap(fields)
        }
        let content = try #require(window.contentView)
        let field = try #require(fields(content).first { $0.placeholderString == placeholder || (placeholder == Self.secureField && $0 is NSSecureTextField) }, "a field with placeholder \(placeholder)")
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        field.sendAction(field.action, to: field.target)
    }

    private func host<V: View>(_ view: V, size: NSSize, appearance: NSAppearance? = nil) async throws -> NSWindow {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Set before the views load, so AppKit-backed lists and sidebars draw in this appearance.
        window.appearance = appearance
        host.appearance = appearance
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10000, y: 0))
        window.orderFront(nil)
        host.frame = NSRect(origin: .zero, size: size)
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        return window
    }

    private func snapshot<V: View>(_ view: V, scheme: ColorScheme, size: NSSize, url: URL) async throws {
        let window = try await host(view.preferredColorScheme(scheme), size: size,
                                    appearance: NSAppearance(named: scheme == .light ? .aqua : .darkAqua))
        defer { window.close() }
        let content = try #require(window.contentView)
        window.displayIfNeeded()
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(png.count > 5_000, "a rendered screen must contain real interface content")
        try png.write(to: url)
    }
}

/// One environment with a grant, a fact and a saved conversation. Hotkeys stay off; nothing leaves the test.
@MainActor
private struct Fixture {
    let environment: IvyAppEnvironment
    let store = TemporaryConversationStore()
    let credentials = RecordingCredentials()
    var settings: SettingsModel { environment.settings }

    init() throws {
        _ = NSApplication.shared
        try store.save(Conversation(id: UUID(), createdAt: Date(), chatMessages: [ChatMessage(role: .user, text: "Plan my week")]))
        let trust = TrustStore()
        environment = IvyAppEnvironment(settingsStore: SliceSettingsStore(), credentials: credentials,
                                        conversationStore: store, geminiClient: SliceOfflineClient(), trust: trust) { _, _ in
            GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(),
                                       audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
        }
        trust.grant(try #require(TrustPolicy.grantableCategory(tool: "notes", arguments: ["action": AnyCodable("create")])),
                    level: .always, source: UUID())
        try environment.memory.add(.project, "Ivy is a macOS assistant", origin: .settings)
    }
}

private struct SliceOfflineClient: GeminiClientProtocol {
    func generateContent(history: [ChatMessage], systemPrompt: String, apiKey: String) async throws -> String { "Offline fixture." }
}

/// Refuses every delete, like a history folder the user locked.
private final class LockedConversationStore: ConversationStore, Sendable {
    private let base = TemporaryConversationStore()
    func save(_ conversation: Conversation) throws { try base.save(conversation) }
    func load(_ id: UUID) -> Conversation? { base.load(id) }
    func update(_ conversation: Conversation) throws { try base.update(conversation) }
    func delete(_ id: UUID) throws { throw CocoaError(.fileWriteNoPermission) }
    func list() -> [ConversationSummary] { base.list() }
}

/// Saves keys in memory instead of the Keychain.
private final class RecordingCredentials: CredentialProvider, Sendable {
    private let values = OSAllocatedUnfairLock(initialState: [String]())
    var stored: [String] { values.withLock { $0 } }
    func credential(for key: CredentialKey) -> String? { key == .geminiAPIKey ? values.withLock { $0.last } ?? "fixture" : nil }
    func source(for key: CredentialKey) -> CredentialSource { key == .geminiAPIKey ? .keychain : .missing }
    func store(_ value: String, for key: CredentialKey) throws { values.withLock { $0.append(value) } }
    func remove(_ key: CredentialKey) throws { values.withLock { $0.removeAll() } }
}

private final class SliceSettingsStore: SettingsStore, Sendable {
    private let value = OSAllocatedUnfairLock(initialState: {
        var settings = IvySettings.defaults
        settings.onboardingCompleted = true
        return settings
    }())
    func load() -> IvySettings { value.withLock { $0 } }
    func save(_ settings: IvySettings) throws { value.withLock { $0 = settings } }
}
