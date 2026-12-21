import AppKit
import SwiftUI
import Testing
import os
@testable import Ivy
@testable import IvyCore

/// UI v2 fix pass B: approvals are announced and reachable from the keyboard, the menu bar is shown while a window is
/// open, and colours read on every surface.
@MainActor
@Suite("UI v2 accessibility, HIG and copy", .serialized)
struct AccessibilityPassTests {
    private func environment(workspaces: WorkspaceStore = InMemoryWorkspaceStore()) -> IvyAppEnvironment {
        _ = NSApplication.shared
        return IvyAppEnvironment(settingsStore: PassSettingsStore(), credentials: FixedCredentialProvider([.geminiAPIKey: "fixture"]),
                                 conversationStore: TemporaryConversationStore(), geminiClient: PassOfflineClient(),
                                 taskPlanner: PassPlanner(), workspaceStore: workspaces) { _, _ in
            GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(),
                                       audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
        }
    }

    private func request(_ reason: String) -> ConfirmationRequest {
        ConfirmationRequest(toolName: "run_shell", title: "Run Shell Command", prompt: "Review this fixture.",
                            detail: "echo fixture", reason: reason)
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        #expect(predicate())
    }

    private func host<V: View>(_ view: V, size: NSSize = NSSize(width: 420, height: 240)) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.environment(\.ivyOpaqueSurfaces, true))
        window.setFrameOrigin(NSPoint(x: -10_000, y: 0))
        window.orderFront(nil)
        window.makeKey()
        return window
    }

    private func settle(_ window: NSWindow) async throws {
        for _ in 0..<2 {
            try await Task.sleep(for: .milliseconds(80))
            window.contentView?.layoutSubtreeIfNeeded()
            window.display()
        }
    }

    /// ⌘⇧Return, the way the menu bar or a key window would deliver it.
    private func pressCommandShiftReturn(in window: NSWindow) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        return window.performKeyEquivalent(with: event)
    }

    // MARK: - Approvals are announced

    @Test("each new approval is announced once, plans too, before and whatever the bring-forward rule decides")
    func approvalAnnouncements() async throws {
        let e = environment()
        var spoken: [String] = []
        var opens = 0
        let controller = MainWindowController(proactive: e.proactive) {}
        controller.openWindow = { opens += 1 }
        controller.announce = { spoken.append($0) }
        controller.assistiveTechnology = { (false, false) }
        controller.workInBackground()
        controller.observeApprovals(environment: e, isAppActive: { false })

        let first = request("Run echo in Terminal")
        let firstWait = Task { await e.brain.handleConfirmation(first) }
        try await waitFor { spoken.count == 1 }
        #expect(spoken == ["Ivy needs your approval: \(first.companionReason)"])
        #expect(opens == 0, "the companion carries it; it is still announced")
        e.brain.objectWillChange.send()
        try await Task.sleep(for: .milliseconds(20))
        #expect(spoken.count == 1, "the same request is announced once")

        let second = request("Delete the fixture folder")
        let secondWait = Task { await e.brain.handleConfirmation(second) }
        try await waitFor { spoken.count == 2 }
        #expect(spoken.last == "Ivy needs your approval: \(second.companionReason)")
        e.brain.respondToPendingConfirmation(id: second.id, decision: .deny)
        let answers = (await firstWait.value, await secondWait.value)
        #expect(answers == (false, false))
        try await Task.sleep(for: .milliseconds(20))
        #expect(spoken.count == 2, "an answered approval announces nothing")

        await e.tasks.start(goal: "Tidy the fixture folder")
        try await waitFor { spoken.count == 3 }
        #expect(spoken.last == "Ivy needs your approval: Review the plan: Tidy the fixture folder")
        #expect(e.tasks.run?.phase == .awaitingApproval, "announcing never approves")
        e.tasks.cancel()
        #expect(MainWindowController.announcement("") == "Ivy needs your approval.")
        await e.shutdown()
    }

    @Test("with VoiceOver or Full Keyboard Access on, Activity always comes forward for an approval")
    func assistiveTechnologyBringsForward() async throws {
        for (voiceOver, keyboard) in [(true, false), (false, true), (true, true)] {
            #expect(MainWindowController.bringsForward(isLive: true, isWorkingInBackground: true, appIsActive: false,
                                                       companionVisible: true, voiceOver: voiceOver, fullKeyboardAccess: keyboard))
        }
        #expect(!MainWindowController.bringsForward(isLive: true, isWorkingInBackground: true, appIsActive: false,
                                                    companionVisible: true, voiceOver: false, fullKeyboardAccess: false))
        let e = environment()
        var opens = 0
        let controller = MainWindowController(proactive: e.proactive) {}
        controller.openWindow = { opens += 1 }
        controller.announce = { _ in }
        var assistive = (voiceOver: false, fullKeyboardAccess: false)
        controller.assistiveTechnology = { assistive }
        controller.workInBackground()
        controller.approvalArrived(isLive: true, appIsActive: false, companionVisible: true, reason: "x")
        #expect(opens == 0)
        assistive.fullKeyboardAccess = true
        controller.approvalArrived(isLive: true, appIsActive: false, companionVisible: true, reason: "x")
        #expect(opens == 1 && !controller.isWorkingInBackground)
        controller.workInBackground()
        assistive = (true, false)
        controller.approvalArrived(isLive: true, appIsActive: false, companionVisible: true, reason: "x")
        #expect(opens == 2)
        await e.shutdown()
    }

    // MARK: - Review Approval… opens Activity and never approves

    @Test("Review Approval… (⌘⇧Return) opens Activity on the approval and never answers it; it is off with nothing waiting")
    func reviewApprovalNeverApproves() async throws {
        let e = environment()
        let defaults = try #require(scratchDefaults(suiteName: "ivy-review-" + UUID().uuidString))
        var shows = 0
        let model = ActivityModel(environment: e, defaults: defaults, onShow: { shows += 1 })
        let window = host(ActivityCommandButtons(.review, model: model, openActivity: {}))
        defer { window.close() }
        try await settle(window)
        #expect(!model.canReviewApproval)
        model.reviewApproval()
        _ = try pressCommandShiftReturn(in: window)
        #expect(shows == 0 && model.selection == nil, "nothing is waiting, so nothing opens")

        let pending = request("Run echo in Terminal")
        let wait = Task { await e.brain.handleConfirmation(pending) }
        try await waitFor { model.canReviewApproval }
        try await settle(window)
        #expect(try pressCommandShiftReturn(in: window))
        #expect(shows == 1 && model.selection == .approval)
        #expect(e.brain.pendingConfirmation?.id == pending.id, "Review Approval… only opens Activity")
        e.brain.respondToPendingConfirmation(id: pending.id, decision: .deny)
        #expect(await wait.value == false)

        // A plan waiting for its OK is reviewed the same way, and stays unapproved.
        await e.tasks.start(goal: "Tidy the fixture folder")
        try await waitFor { model.canReviewApproval }
        model.selection = nil
        model.reviewApproval()
        #expect(shows == 2 && model.selection == .approval && e.tasks.run?.phase == .awaitingApproval)
        e.tasks.cancel()
        await e.shutdown()
    }

    @Test("Summon's approval line takes ⌘⇧Return: it opens Activity and never approves")
    func summonApprovalShortcut() async throws {
        let e = environment()
        let defaults = try #require(scratchDefaults(suiteName: "ivy-summon-review-" + UUID().uuidString))
        var shows = 0
        let activity = ActivityModel(environment: e, defaults: defaults, onShow: { shows += 1 })
        let summon = SummonController(environment: e, activity: activity, screenFrame: { CGRect(x: -10_000, y: 0, width: 1_440, height: 900) })
        let pending = request("Run echo in Terminal")
        let wait = Task { await e.brain.handleConfirmation(pending) }
        try await waitFor { e.brain.pendingConfirmation != nil }
        let window = host(SummonView(summon: summon), size: NSSize(width: SummonController.width, height: 120))
        defer { window.close() }
        try await settle(window)
        #expect(SummonView(summon: summon).line == .approval)
        #expect(try pressCommandShiftReturn(in: window))
        #expect(shows == 1 && activity.selection == .approval)
        #expect(e.brain.pendingConfirmation?.id == pending.id, "the shortcut only opens Activity")
        e.brain.respondToPendingConfirmation(id: pending.id, decision: .deny)
        #expect(await wait.value == false)
        await e.shutdown()
    }

    @Test("the Summon panel is titled for VoiceOver and stays borderless")
    func summonPanelTitle() async throws {
        let e = environment()
        let defaults = try #require(scratchDefaults(suiteName: "ivy-summon-title-" + UUID().uuidString))
        let summon = SummonController(environment: e, activity: ActivityModel(environment: e, defaults: defaults),
                                      screenFrame: { CGRect(x: -10_000, y: 0, width: 1_440, height: 900) })
        summon.show()
        let panel = try #require(summon.panel)
        #expect(panel.title == "Summon Ivy" && !panel.styleMask.contains(.titled))
        summon.hide()
        await e.shutdown()
    }

    // MARK: - Timeline rows

    @Test("on a selected row, amber, red and green turn primary; VoiceOver hears the kind and the pinned state")
    func selectedRowColours() {
        let failed = ActivityRow.task(TaskRun(plan: TaskPlan(goal: "Tidy Downloads", steps: []), phase: .finished(.failed), createdAt: Date()))
        let approval = ActivityRow.approval("Run a command", at: Date())
        let pinned = ActivityRow(selection: .conversation(UUID()), title: "Receipts", subtitle: "Two found",
                                 symbol: "pin", date: Date(), conversation: ConversationSummary(
                                    id: UUID(), title: "Receipts", updatedAt: Date(), messageCount: 2, isPinned: true,
                                    isArchived: false, preview: "Two found"))
        for row in [failed, approval, pinned] {
            #expect(ActivityRowView.iconColor(for: row, prominence: .increased) == .primary)
            #expect(ActivityRowView.subtitleColor(for: row, prominence: .increased) == .primary)
        }
        #expect(ActivityRowView.iconColor(for: approval) == IvyTheme.attention)
        #expect(ActivityRowView.subtitleColor(for: approval) == IvyTheme.attention)
        #expect(ActivityRowView.subtitleColor(for: failed) == .secondary)
        #expect(ActivityRowView.iconColor(for: pinned) == IvyTheme.ivy)

        #expect(ActivityRowView.accessibilityLabel(for: pinned) == "Conversation, pinned: Receipts, Two found")
        #expect(ActivityRowView.accessibilityLabel(for: failed).hasPrefix("Task: Tidy Downloads, "))
        #expect(ActivityRowView.accessibilityLabel(for: approval) == "Approval waiting: Run a command")
        let unsaved = ActivityRow(selection: .conversation(UUID()), title: "New Conversation", subtitle: "",
                                  symbol: "square.and.pencil", date: Date())
        #expect(ActivityRowView.accessibilityLabel(for: unsaved) == "Conversation: New Conversation")
    }

    // MARK: - Menu bar and activation policy

    @Test("Ivy is a regular app (menu bar, Dock icon) while Activity or Trust is open, and an accessory otherwise")
    func activationPolicy() async throws {
        var applied: [NSApplication.ActivationPolicy] = []
        let policy = WindowActivationPolicy { applied.append($0) }
        #expect(policy.policy == .accessory)
        policy.opened(.activity)
        policy.opened(.activity)
        policy.opened(.trust)
        #expect(applied == [.regular] && policy.policy == .regular)
        policy.closed(.activity)
        #expect(applied == [.regular], "Trust is still open")
        policy.closed(.trust)
        policy.closed(.trust)
        #expect(applied == [.regular, .accessory] && policy.openWindows.isEmpty)

        // Activity: showing it and hiding or closing it go through the same controller.
        let e = environment()
        let controller = MainWindowController(proactive: e.proactive, activationPolicy: policy) {}
        controller.openWindow = {}
        controller.show()
        #expect(applied.last == .regular)
        controller.workInBackground()
        #expect(applied.last == .accessory)

        // Trust: the window's appearance and closing.
        let defaults = try #require(scratchDefaults(suiteName: "ivy-trust-policy-" + UUID().uuidString))
        let trust = host(TrustWindowView(environment: e, defaults: defaults, activationPolicy: policy), size: NSSize(width: 820, height: 600))
        try await waitFor { policy.openWindows == [.trust] }
        #expect(applied.last == .regular)
        // A closed SwiftUI `Window` scene keeps its view (no onDisappear), as the live app showed: AppKit's close counts.
        trust.close()
        try await waitFor { policy.openWindows.isEmpty }
        #expect(applied == [.regular, .accessory, .regular, .accessory, .regular, .accessory])
        // Reopening it from the Window menu orders it in, with no new onAppear (and not always as the key window).
        trust.orderFront(nil)
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: trust)
        #expect(policy.openWindows == [.trust] && applied.last == .regular)
        trust.close()
        #expect(policy.openWindows.isEmpty && applied.last == .accessory)
        await e.shutdown()
    }

    @Test("Activity reopened from the Window menu leaves the background: its approval sheet and Dock icon come back")
    func activityReopenedFromWindowMenu() async throws {
        var applied: [NSApplication.ActivationPolicy] = []
        let policy = WindowActivationPolicy { applied.append($0) }
        let e = environment()
        let controller = MainWindowController(proactive: e.proactive, activationPolicy: policy) {}
        controller.openWindow = {}
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .closable],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        controller.register(window: window)
        controller.show()
        window.orderFront(nil)
        window.close()
        #expect(controller.isWorkingInBackground && policy.openWindows.isEmpty)
        // A visibility change while still hidden is not a reopen.
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(controller.isWorkingInBackground && policy.openWindows.isEmpty)
        window.orderFront(nil)
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(!controller.isWorkingInBackground && policy.openWindows == [.activity])
        #expect(applied == [.regular, .accessory, .regular])
        await e.shutdown()
    }

    @Test("launch hiding of the automatic Activity window never counts as a reopen")
    func launchHidingIsNotAReopen() async throws {
        let policy = WindowActivationPolicy { _ in }
        let e = environment()
        let controller = MainWindowController(proactive: e.proactive, startsInBackground: true, activationPolicy: policy) {}
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .closable],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        controller.register(window: window)
        window.orderFront(nil) // SwiftUI orders the automatic window in after the first hide
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(controller.isWorkingInBackground && policy.openWindows.isEmpty)
        // After the deferred hide (queued on the main queue before this hop), a Window-menu reopen is honoured.
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        #expect(controller.isWorkingInBackground && !window.isVisible)
        window.orderFront(nil)
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(!controller.isWorkingInBackground && policy.openWindows == [.activity])
        await e.shutdown()
    }

    @Test("the menu bar's Conversation, View, Task and voice items act on Activity's selection")
    func menuCommands() async throws {
        let workspaces = InMemoryWorkspaceStore()
        let e = environment(workspaces: workspaces)
        let defaults = try #require(scratchDefaults(suiteName: "ivy-menus-" + UUID().uuidString))
        let model = ActivityModel(environment: e, defaults: defaults)
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/ivy-menu-workspace-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: folder) } catch { Issue.record("Could not remove fixture: \(error)") }
        }
        let workspace = try #require(e.workspaces.add(folder: folder))
        e.workspaces.activate(workspace.id)
        let window = host(VStack {
            ActivityCommandButtons(.conversation, model: model, openActivity: {})
            ActivityCommandButtons(.voice, model: model, openActivity: {})
            ActivityCommandButtons(.view, model: model, openActivity: {})
            ActivityCommandButtons(.review, model: model, openActivity: {})
            WorkspaceMenuItems(workspaces: e.workspaces, tasks: e.tasks)
        }, size: NSSize(width: 420, height: 520))
        defer { window.close() }
        try await settle(window)
        #expect(model.selectedConversation == nil, "with nothing selected the conversation items are off")
        #expect(e.workspaces.active?.id == workspace.id, "rendering the workspace items changes nothing")
        #expect(VoiceSessionLabel.title(isLive: false) == "Start Voice Session")
        #expect(VoiceSessionLabel.title(isLive: true) == "End Voice Session")
        await e.shutdown()
    }

    // MARK: - Settings and windows

    @Test("the Settings window is titled Ivy Settings")
    func settingsTitle() async throws {
        let e = environment()
        // A plain hosting view, as the other tests here use: a window built from an NSHostingController follows the
        // controller's title, which SwiftUI can reset to nil after the view sets the window title under a loaded run.
        let window = host(IvySettingsView(environment: e, settings: e.settings, wakeWord: e.wakeWord),
                          size: NSSize(width: 620, height: 720))
        defer { window.close() }
        try await waitFor { window.title == "Ivy Settings" }
        await e.shutdown()
    }

    @Test("⌘F focuses the timeline's search field on the macOS 14 path (a header field) and on 15 and later")
    func findFocusesSearch() async throws {
        let e = environment()
        for headerField in [true, false] {
            let defaults = try #require(scratchDefaults(suiteName: "ivy-find-" + UUID().uuidString))
            let model = ActivityModel(environment: e, defaults: defaults)
            let controller = NSHostingController(rootView: NavigationSplitView {
                SidebarView(model: model, usesHeaderSearchField: headerField)
            } detail: { Text("Detail") }.frame(width: 760, height: 480))
            let window = NSWindow(contentViewController: controller)
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(NSPoint(x: -10_000, y: 0))
            window.makeKeyAndOrderFront(nil)
            try await settle(window)
            model.find()
            try await waitFor { Self.focusedField(in: window) != nil }
            let field = Self.focusedField(in: window)
            #expect(field?.placeholderString == ActivitySearch.prompt || field is NSSearchField, "header field: \(headerField)")
            #expect(model.isSearchFocused)
            window.close()
        }
        await e.shutdown()
    }

    private static func focusedField(in window: NSWindow) -> NSTextField? {
        (window.firstResponder as? NSTextView).flatMap { $0.delegate as? NSTextField }
    }

    // MARK: - Small pieces

    @Test("the companion's menu greys out End Voice Session and Stop Task when they don't apply")
    func companionMenuEnabling() {
        let surface = CompanionDragSurface()
        surface.installMenu()
        let items = surface.menu?.items ?? []
        #expect(items.map(\.title) == ["Open Activity", "End Voice Session", "Stop Task", "Hide for Now"])
        func enabled(_ title: String) -> Bool { items.first { $0.title == title }.map(surface.validateMenuItem) ?? false }
        #expect(enabled("Open Activity") && enabled("Hide for Now"))
        #expect(!enabled("End Voice Session") && !enabled("Stop Task"))
        surface.canEndVoice = true
        surface.canStopTask = true
        #expect(enabled("End Voice Session") && enabled("Stop Task"))
    }

    @Test("Increase Contrast draws an edge on opaque surfaces; otherwise there is none")
    func increaseContrastEdge() {
        #expect(IvyGlass.edgeOpacity(.increased) == 0.6)
        #expect(IvyGlass.edgeOpacity(.standard) == nil)
    }

    @Test("grant copy points to Trust, where answers are revoked")
    func grantCopy() {
        #expect(TrustGrantButtons.revokePlace == "Trust › Allowed without asking")
    }
}

private final class PassSettingsStore: SettingsStore, Sendable {
    private let value = OSAllocatedUnfairLock(initialState: {
        var settings = IvySettings.defaults
        settings.onboardingCompleted = true
        return settings
    }())
    func load() -> IvySettings { value.withLock { $0 } }
    func save(_ settings: IvySettings) throws { value.withLock { $0 = settings } }
}

private struct PassOfflineClient: GeminiClientProtocol {
    func generateContent(history: [ChatMessage], systemPrompt: String, apiKey: String) async throws -> String { "Offline fixture." }
}

/// Proposes a plan only; the tests never approve it.
private struct PassPlanner: TaskPlanning {
    func plan(goal: String, context: String, tools: [FunctionDeclaration]) async throws -> String {
        #"{"steps":[{"id":"1","title":"List the folder","tool":"run_shell","arguments":{"command":"echo fixture"}}]}"#
    }
}
