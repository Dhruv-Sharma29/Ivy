import AppKit
import SwiftUI
import QuartzCore
import Testing
import os
@testable import Ivy
@testable import IvyCore

@MainActor
@Suite("Activity window", .serialized)
struct ActivityTests {
    private static let review = URL(fileURLWithPath: "/private/tmp/ivy-ui-review")
    private let now = Date(timeIntervalSince1970: 1_790_920_800)

    // MARK: - Fixtures

    @MainActor private struct Fixture {
        let environment: IvyAppEnvironment
        let defaults: UserDefaults
        let suite: String
        let directory: URL
        let pinned: Conversation
        let recent: Conversation
        let report: TaskRun

        func model(exporter: @escaping ActivityModel.Exporter = { _, _, _, _ in }) -> ActivityModel {
            ActivityModel(environment: environment, defaults: defaults, exporter: exporter)
        }

        func tearDown() async {
            await environment.shutdown()
            defaults.removePersistentDomain(forName: suite)
            if FileManager.default.fileExists(atPath: directory.path) {
                do { try FileManager.default.removeItem(at: directory) } catch { Issue.record("Could not remove fixture: \(error)") }
            }
        }
    }

    private func fixture(empty: Bool = false) throws -> Fixture {
        _ = NSApplication.shared
        let directory = URL(fileURLWithPath: "/private/tmp/ivy-activity-" + UUID().uuidString)
        let store = FileConversationStore(directory: directory)
        var pinned = Conversation(id: UUID(), createdAt: now, chatMessages: [
            ChatMessage(role: .user, text: "Why is this Swift task racing?", timestamp: now),
            ChatMessage(role: .model, text: "Keep the state on the main actor and cancel work when its owner disappears.",
                        timestamp: now.addingTimeInterval(5))])
        pinned.isPinned = true
        let recent = Conversation(id: UUID(), createdAt: now.addingTimeInterval(-86_400), chatMessages: [
            ChatMessage(role: .user, text: "Find the receipts from my trip", timestamp: now.addingTimeInterval(-86_400))])
        var archived = Conversation(id: UUID(), createdAt: now.addingTimeInterval(-172_800), chatMessages: [
            ChatMessage(role: .user, text: "An archived plan", timestamp: now.addingTimeInterval(-172_800))])
        archived.archivedAt = now
        let taskStore = InMemoryTaskStore()
        var steps = (1...3).map { TaskStep(id: String($0), title: "Sort folder \($0)", tool: "file_op") }
        steps[0].status = .succeeded
        steps[1].status = .failed("A file was unavailable.")
        var report = TaskRun(plan: TaskPlan(goal: "Tidy the receipts folder", steps: steps), phase: .finished(.failed),
                             createdAt: now.addingTimeInterval(-3_600))
        report.finishedAt = now.addingTimeInterval(-3_000)
        report.report = "Moved two receipts. **One file was unavailable.**"
        if !empty {
            try store.save(pinned)
            try store.save(recent)
            try store.save(archived)
            try taskStore.save(report)
        }
        let suite = "ivy-activity-" + UUID().uuidString
        let defaults = try #require(scratchDefaults(suiteName: suite))
        let environment = IvyAppEnvironment(
            settingsStore: ActivitySettingsStore(), credentials: FixedCredentialProvider([.geminiAPIKey: "fixture-not-a-real-key"]),
            conversationStore: store, geminiClient: ActivityApprovalClient(), taskPlanner: ActivityPlanner(), taskStore: taskStore,
            now: { now }) { _, _ in
                GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(),
                                           audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
            }
        environment.library.refresh()
        return Fixture(environment: environment, defaults: defaults, suite: suite, directory: directory,
                       pinned: pinned, recent: recent, report: report)
    }

    private func host<V: View>(_ view: V, size: NSSize, scheme: ColorScheme = .light) -> NSWindow {
        // Glass draws in its own layer, which an offscreen capture skips; the opaque surfaces are what Reduce
        // Transparency shows.
        let host = NSHostingView(rootView: view.environment(\.ivyOpaqueSurfaces, true)
            .frame(width: size.width, height: size.height).preferredColorScheme(scheme))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10000, y: 0))
        window.orderFront(nil)
        host.frame = NSRect(origin: .zero, size: size)
        return window
    }

    private func settle(_ window: NSWindow) async throws {
        for _ in 0..<2 {
            try await Task.sleep(for: .milliseconds(100))
            window.contentView?.layoutSubtreeIfNeeded()
            window.display()
        }
    }

    /// The split view's glass sidebar isn't captured offscreen (its rows exist, see `search`), so each state also
    /// writes the same `SidebarView` on its own.
    private func render(_ model: ActivityModel, _ name: String, scheme: ColorScheme,
                        size: NSSize = NSSize(width: 1000, height: 640)) async throws {
        let suffix = scheme == .light ? "light" : "dark"
        let window = host(ActivityView(model: model), size: size, scheme: scheme)
        try await settle(window)
        let content = try #require(window.contentView)
        if size.width <= 720 {
            let composer = try #require(Self.editor(in: content), "the composer is on screen at the minimum size")
            let scroll = try #require(composer.enclosingScrollView)
            #expect(content.bounds.contains(scroll.convert(scroll.bounds, to: content)), "the composer fits inside 720×480")
        }
        try write(content, "\(name)-\(suffix)")
        window.close()
        let timeline = host(SidebarView(model: model, now: { now }).background(IvyTheme.sidebar),
                            size: NSSize(width: 280, height: size.height), scheme: scheme)
        try await settle(timeline)
        try write(try #require(timeline.contentView), "\(name)-timeline-\(suffix)")
        timeline.close()
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(predicate())
    }

    private func write(_ view: NSView, _ name: String) throws {
        view.window?.displayIfNeeded()
        CATransaction.flush()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(png.count > 5_000, "\(name) must contain real interface content")
        try FileManager.default.createDirectory(at: Self.review, withIntermediateDirectories: true)
        try png.write(to: Self.review.appendingPathComponent(name + ".png"))
    }

    private static func editor(in view: NSView) -> ComposerTextView? {
        if let editor = view as? ComposerTextView, !editor.visibleRect.isEmpty { return editor }
        return view.subviews.lazy.compactMap(editor).first
    }

    /// Sends a key equivalent the way the menu bar or window would.
    private func press(_ key: String, in window: NSWindow) throws -> Bool {
        let codes: [String: UInt16] = ["n": 45, "f": 3, "o": 31, ".": 47]
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
            isARepeat: false, keyCode: codes[key] ?? 0))
        return window.performKeyEquivalent(with: event)
    }

    private func startApproval(_ environment: IvyAppEnvironment) async throws -> (ConfirmationRequest, Task<Void, Never>) {
        let brain = environment.brain
        let turn = Task { await brain.send("Propose a fixture shell action") }
        try await waitFor { brain.pendingConfirmation != nil }
        return (try #require(brain.pendingConfirmation), turn)
    }

    // MARK: - Renders

    @Test("Activity renders empty, conversation, task, approval, search and minimum-size states in light and dark")
    func renders() async throws {
        let empty = try fixture(empty: true)
        let full = try fixture()
        let model = full.model()
        let emptyModel = empty.model()
        let size = NSSize(width: 1000, height: 640)
        for scheme in [ColorScheme.light, .dark] {
            #expect(emptyModel.detail == .home)
            try await render(emptyModel, "activity-empty", scheme: scheme)
            model.selection = .conversation(full.pinned.id)
            #expect(full.environment.brain.conversationID == full.pinned.id && model.detail == .chat)
            try await render(model, "activity-conversation", scheme: scheme)
            model.selection = .task(full.report.id)
            #expect(model.detail == .tasks && model.selectedTaskID == full.report.id)
            try await render(model, "activity-task", scheme: scheme)
            model.selection = .conversation(full.pinned.id)
            model.query = "receipts"
            try await render(model, "activity-search", scheme: scheme)
            model.query = ""
            try await render(model, "activity-minimum", scheme: scheme, size: NSSize(width: 720, height: 480))
        }

        let (request, turn) = try await startApproval(full.environment)
        for scheme in [ColorScheme.light, .dark] {
            let name = scheme == .light ? "light" : "dark"
            let window = host(ActivityView(model: model), size: size, scheme: scheme)
            try await waitFor { window.sheets.count == 1 }
            let sheet = try #require(window.sheets.first)
            #expect(window.frame.contains(sheet.frame), "the whole approval fits in the window")
            try write(try #require(window.contentView), "activity-approval-\(name)")
            try write(try #require(sheet.contentView), "activity-approval-sheet-\(name)")
            window.close()
            let timeline = host(SidebarView(model: model, now: { now }).background(IvyTheme.sidebar),
                                size: NSSize(width: 280, height: 640), scheme: scheme)
            try await settle(timeline)
            try write(try #require(timeline.contentView), "activity-approval-timeline-\(name)")
            timeline.close()
        }
        #expect(full.environment.brain.pendingConfirmation?.id == request.id, "rendering never answers an approval")
        full.environment.brain.respondToPendingConfirmation(id: request.id, decision: .deny)
        await turn.value
        await empty.tearDown()
        await full.tearDown()
    }

    // MARK: - Approvals

    @Test("Activity comes forward for an approval unless it is voice, or a hidden window meets another frontmost app, and the companion is on screen")
    func bringsForward() async throws {
        for isLive in [false, true] {
            for background in [false, true] {
                // The owner chose (2026-12-21): a voice approval stays on the companion's card even while Ivy is active.
                #expect(MainWindowController.bringsForward(isLive: isLive, isWorkingInBackground: background, appIsActive: true,
                                                           companionVisible: true) == !isLive)
                #expect(MainWindowController.bringsForward(isLive: isLive, isWorkingInBackground: background,
                                                           appIsActive: false, companionVisible: true) == (!isLive && !background))
                // "Show Ivy on screen" off: no companion to carry the card, so Activity always comes forward.
                #expect(MainWindowController.bringsForward(isLive: isLive, isWorkingInBackground: background,
                                                           appIsActive: false, companionVisible: false))
            }
        }
        let f = try fixture()
        var opens = 0
        let controller = MainWindowController(proactive: f.environment.proactive) {}
        controller.openWindow = { opens += 1 }
        controller.approvalArrived(isLive: true, appIsActive: false, companionVisible: true)
        #expect(opens == 0, "a voice request while another app is in front stays on the companion")
        controller.workInBackground()
        controller.approvalArrived(isLive: false, appIsActive: false, companionVisible: true)
        #expect(opens == 0 && controller.isWorkingInBackground, "a hidden Activity is not stolen into focus")
        controller.approvalArrived(isLive: true, appIsActive: false, companionVisible: false)
        #expect(opens == 1 && !controller.isWorkingInBackground, "with the companion off, a voice request reaches Activity")
        controller.workInBackground()
        controller.approvalArrived(isLive: true, appIsActive: true, companionVisible: true)
        #expect(opens == 1 && controller.isWorkingInBackground, "a voice request stays on the companion's card even while Ivy is active")
        controller.show() // the owner opens Activity
        #expect(opens == 2 && !controller.isWorkingInBackground)

        // The real chat approval path: one window open per new request, none for the same request again.
        let active = ActiveFlag()
        controller.observeApprovals(environment: f.environment, isAppActive: { active.value })
        let (pending, turn) = try await startApproval(f.environment)
        try await waitFor { opens == 3 }
        active.value = true
        f.environment.brain.objectWillChange.send()
        try await Task.sleep(for: .milliseconds(20))
        #expect(opens == 3)
        f.environment.brain.respondToPendingConfirmation(id: pending.id, decision: .deny)
        await turn.value
        #expect(opens == 3, "an answered approval opens nothing")

        // A background approval with "Show Ivy on screen" off: the settings are read when it arrives.
        active.value = false
        controller.workInBackground()
        f.environment.settings.settings.companionEnabled = false
        await f.environment.tasks.start(goal: "Plan a fixture")
        try await waitFor { opens == 4 }
        #expect(f.environment.tasks.run?.phase == .awaitingApproval && !controller.isWorkingInBackground)
        await f.tearDown()
    }

    @Test("a voice approval the companion can show stays off Activity's sheet until the owner opens Activity")
    func voiceApprovalSheet() throws {
        let f = try fixture()
        let controller = MainWindowController(proactive: f.environment.proactive) {}
        controller.openWindow = {}
        controller.announce = { _ in }
        controller.assistiveTechnology = { (false, false) }
        let companionOn = ActiveFlag()
        companionOn.value = true
        controller.companionOn = { companionOn.value }
        let short = ConfirmationRequest(toolName: "run_applescript", title: "AppleScript Execution", prompt: "Open YouTube",
                                        detail: "tell application \"Safari\" to activate")
        let long = ConfirmationRequest(toolName: "run_shell", title: "Run Shell Command", prompt: "Run",
                                       detail: String(repeating: "echo fixture; ", count: 40))

        controller.approvalArrived(isLive: true, appIsActive: true, companionVisible: true)
        #expect(!controller.showsSheet(forLive: short), "on the companion's card only")
        #expect(controller.showsSheet(forLive: long), "too long for the compact card: the full sheet shows it")
        controller.show() // Review…, the approval row, or opening Activity
        #expect(controller.showsSheet(forLive: short))
        controller.approvalArrived(isLive: true, appIsActive: false, companionVisible: true)
        #expect(!controller.showsSheet(forLive: short), "the next voice approval starts on the card again")
        companionOn.value = false
        #expect(controller.showsSheet(forLive: short), "no companion, so Activity shows it")
        companionOn.value = true
        controller.assistiveTechnology = { (false, true) }
        #expect(controller.showsSheet(forLive: short), "keyboard navigation needs a window")
        _ = f
    }

    @Test("a /desktop plan sent from Summon brings Activity forward by the same rule; it is never approved for the owner")
    func summonPlanBringsForward() async throws {
        let f = try fixture()
        var opens = 0
        let controller = MainWindowController(proactive: f.environment.proactive) {}
        controller.openWindow = { opens += 1 }
        controller.workInBackground()
        controller.observeApprovals(environment: f.environment, isAppActive: { false })
        let session = CommandBarSession(brain: f.environment.brain, tray: f.environment.attachments, tasks: f.environment.tasks,
                                        live: f.environment.liveCoordinator)
        // Companion on and Activity hidden while another app is in front: the companion carries it (amber), no steal.
        session.text = "/desktop com.apple.finder select a fixture folder"
        #expect(await session.send())
        try await waitFor { f.environment.tasks.run?.phase == .awaitingApproval }
        try await Task.sleep(for: .milliseconds(20))
        #expect(opens == 0 && controller.isWorkingInBackground)
        f.environment.tasks.cancel()
        // Companion off: the next plan brings Activity forward. Each plan counts once, however often the run changes.
        f.environment.settings.settings.companionEnabled = false
        session.text = "/desktop com.apple.finder select another fixture folder"
        #expect(await session.send())
        try await waitFor { opens == 1 }
        f.environment.tasks.cancel()
        try await Task.sleep(for: .milliseconds(20))
        #expect(opens == 1 && f.environment.tasks.run?.phase != .awaitingApproval, "nothing approved it")
        await f.tearDown()
    }

    @Test("the approval sheet stays up across timeline selection changes, and switching conversations waits for it")
    func sheetSurvivesSelection() async throws {
        let f = try fixture()
        let model = f.model()
        model.selection = .conversation(f.pinned.id)
        let window = host(ActivityView(model: model), size: NSSize(width: 1000, height: 640))
        defer { window.close() }
        try await settle(window)
        let (request, turn) = try await startApproval(f.environment)
        try await waitFor { window.sheets.count == 1 }
        let sheet = try #require(window.sheets.first)
        #expect(model.approvalRow?.needsAttention == true && model.approvalOwner == .conversation(f.pinned.id))

        for selection: ActivitySelection? in [.task(f.report.id), .approval, nil, .newTask, .conversation(f.recent.id)] {
            model.selection = selection
            try await Task.sleep(for: .milliseconds(60))
            #expect(window.sheets.count == 1 && window.sheets.first === sheet, "\(String(describing: selection))")
            #expect(f.environment.brain.pendingConfirmation?.id == request.id)
        }
        #expect(model.selection == .newTask, "opening another conversation would deny the approval, so it is refused")
        #expect(f.environment.brain.conversationID == f.pinned.id)
        model.selection = .approval
        #expect(model.resolvedSelection == .conversation(f.pinned.id) && model.detail == .chat)
        model.newConversation()
        #expect(f.environment.brain.conversationID == f.pinned.id && !model.canStartConversation)

        f.environment.brain.respondToPendingConfirmation(id: request.id, decision: .deny)
        await turn.value
        try await waitFor { window.sheets.isEmpty }
        #expect(model.resolvedSelection == .conversation(f.pinned.id), "the detail stays on what the approval belonged to")
        await f.tearDown()
    }

    @Test("a plan waiting for approval is the Approval waiting row and opens its task")
    func planApprovalRow() async throws {
        let f = try fixture()
        let model = f.model()
        #expect(model.approvalRow == nil && model.approvalOwner == nil)
        await f.environment.tasks.start(goal: "Review a folder")
        let run = try #require(f.environment.tasks.run)
        #expect(run.phase == .awaitingApproval)
        #expect(model.approvalOwner == .task(run.id) && model.approvalRow?.subtitle.contains("Review a folder") == true)
        model.selection = .approval
        #expect(model.detail == .tasks && model.selectedTaskID == run.id && model.canStopTask)
        model.stopTask()
        #expect(f.environment.tasks.run?.isActive == false && model.approvalRow == nil)
        #expect(model.selectedTaskID == run.id, "answering keeps the task on screen")
        await f.tearDown()
    }

    // MARK: - Timeline

    @Test("search finds conversations through the library index and tasks through their goal and report")
    func search() async throws {
        let f = try fixture()
        let model = f.model()
        let sidebar = SidebarView(model: model, now: { now })
        #expect(sidebar.groups.first?.title == "Now")
        model.query = "receipts"
        let rows = sidebar.groups.flatMap(\.rows)
        #expect(rows.contains { $0.selection == .conversation(f.recent.id) })
        #expect(rows.contains { $0.selection == .task(f.report.id) })
        #expect(!rows.contains { $0.selection == .conversation(f.pinned.id) })
        model.query = "racing"
        #expect(sidebar.groups.flatMap(\.rows).map(\.selection) == [.conversation(f.pinned.id)], "message text is searched")
        model.query = ""
        model.showsArchived = true
        #expect(sidebar.groups.flatMap(\.rows).map(\.title) == ["An archived plan"])
        await f.tearDown()
    }

    @Test("context-menu actions go through the library: pin, archive, rename, export and confirmed delete")
    func contextActions() async throws {
        let f = try fixture()
        var exports: [(UUID, String, ConversationExporter.Format)] = []
        let model = f.model { library, id, title, format in
            #expect(library.export(id, format: format) != nil)
            exports.append((id, title, format))
        }
        let library = f.environment.library
        func entry(_ id: UUID) throws -> ConversationSummary { try #require(library.entries.first { $0.id == id }) }

        model.togglePinned(try entry(f.recent.id))
        #expect(try entry(f.recent.id).isPinned)
        model.beginRename(try entry(f.recent.id))
        #expect(model.renameText == "Find the receipts from my trip")
        model.renameText = "Trip receipts"
        model.commitRename()
        #expect(try entry(f.recent.id).title == "Trip receipts" && model.renaming == nil)
        model.export(try entry(f.recent.id), format: .markdown)
        model.export(try entry(f.recent.id), format: .json)
        #expect(exports.map(\.0) == [f.recent.id, f.recent.id] && exports.map(\.2) == [.markdown, .json])
        #expect(exports.first?.1 == "Trip receipts")
        model.toggleArchived(try entry(f.recent.id))
        #expect(try entry(f.recent.id).isArchived)
        model.toggleArchived(try entry(f.recent.id))
        #expect(try !entry(f.recent.id).isArchived)

        model.requestDelete(try entry(f.recent.id))
        #expect(model.deleting?.id == f.recent.id && library.entries.contains { $0.id == f.recent.id }, "delete asks first")
        model.deleting = nil
        model.confirmDelete()
        #expect(library.entries.contains { $0.id == f.recent.id }, "cancelling the confirmation deletes nothing")
        model.requestDelete(try entry(f.recent.id))
        model.confirmDelete()
        #expect(!library.entries.contains { $0.id == f.recent.id } && model.deleting == nil)

        // The open conversation can't be archived or deleted while its approval waits: that would deny it.
        model.selection = .conversation(f.pinned.id)
        let (request, turn) = try await startApproval(f.environment)
        let open = try entry(f.pinned.id)
        #expect(!model.canReplace(open))
        model.toggleArchived(open)
        model.requestDelete(open)
        #expect(try !entry(f.pinned.id).isArchived && model.deleting == nil)
        #expect(f.environment.brain.pendingConfirmation?.id == request.id)
        f.environment.brain.respondToPendingConfirmation(id: request.id, decision: .deny)
        await turn.value
        model.toggleArchived(try entry(f.pinned.id))
        #expect(try entry(f.pinned.id).isArchived)
        #expect(model.selection == .conversation(f.environment.brain.conversationID), "archiving the open one moves on")
        await f.tearDown()
    }

    // MARK: - Commands and restore

    @Test("⌘N, ⌘F, ⌘O and ⌘. work through the menu commands; New Task drafts a task")
    func commands() async throws {
        let f = try fixture()
        let model = f.model()
        var shows = 0
        model.onShow = { shows += 1 }
        let window = host(VStack {
            ActivityCommandButtons(.file, model: model, openActivity: { shows += 1 })
            ActivityCommandButtons(.find, model: model, openActivity: {})
            ActivityCommandButtons(.task, model: model, openActivity: {})
        }, size: NSSize(width: 400, height: 200))
        defer { window.close() }
        window.makeKey()
        try await settle(window)
        let before = f.environment.brain.conversationID

        #expect(try press("n", in: window))
        #expect(f.environment.brain.conversationID != before && model.selection == .conversation(f.environment.brain.conversationID))
        #expect(shows == 1)
        #expect(try press("f", in: window))
        #expect(model.isSearchFocused && shows == 2)
        #expect(try press("o", in: window))
        #expect(shows == 3)

        #expect(!model.canStopTask)
        await f.environment.tasks.start(goal: "Review a folder")
        try await settle(window)
        #expect(model.canStopTask)
        #expect(try press(".", in: window))
        #expect(f.environment.tasks.run?.phase == .finished(.cancelled))

        model.newTask()
        #expect(model.promptRequest?.text == "/agent " && shows == 4)
        await f.tearDown()
    }

    @Test("the last conversation or task selected is restored; a missing one is not")
    func restoresSelection() async throws {
        let f = try fixture()
        let first = f.model()
        #expect(first.selection == nil && first.detail == .home)
        first.selection = .conversation(f.recent.id)
        #expect(f.environment.brain.conversationID == f.recent.id)
        f.environment.library.newConversation()
        let second = f.model()
        #expect(second.selection == .conversation(f.recent.id) && f.environment.brain.conversationID == f.recent.id)

        second.selection = .task(f.report.id)
        second.selection = .approval
        #expect(f.model().selection == .task(f.report.id), "the approval row is not saved over the last item")

        f.defaults.set(ActivitySelection.conversation(UUID()).savedValue, forKey: ActivityModel.selectionKey)
        #expect(f.model().selection == nil && f.environment.library.lastError == nil)
        f.defaults.set(ActivitySelection.task(UUID()).savedValue, forKey: ActivityModel.selectionKey)
        #expect(f.model().selection == nil)
        second.selection = nil
        #expect(f.defaults.string(forKey: ActivityModel.selectionKey) == nil)
        await f.tearDown()
    }
}

@MainActor private final class ActiveFlag {
    var value = false
}

private final class ActivitySettingsStore: SettingsStore, @unchecked Sendable {
    private let value = OSAllocatedUnfairLock(initialState: ActivitySettingsStore.defaults)
    private static var defaults: IvySettings {
        var settings = IvySettings.defaults
        settings.onboardingCompleted = true
        return settings
    }
    func load() -> IvySettings { value.withLock { $0 } }
    func save(_ settings: IvySettings) throws { value.withLock { $0 = settings } }
}

/// Every turn proposes one shell command; the tests always deny it, so nothing runs.
private final class ActivityApprovalClient: GeminiClientProtocol, Sendable {
    private let calls = OSAllocatedUnfairLock(initialState: 0)
    func generateContent(history: [ChatMessage], systemPrompt: String, apiKey: String) async throws -> String { "Fixture." }
    func generateContent(history: [ChatMessage], systemPrompt: String,
                         tools: [ToolDeclarationWrapper]?, apiKey: String) async throws -> ModelTurnResponse {
        let first = calls.withLock { count in
            defer { count += 1 }
            return count == 0
        }
        return first
            ? ModelTurnResponse(functionCalls: [FunctionCall(name: "run_shell", args: ["command": .string("echo fixture")])])
            : ModelTurnResponse(text: "The action was cancelled.")
    }
}

/// Proposes a plan only; the tests never approve it.
private struct ActivityPlanner: TaskPlanning {
    func plan(goal: String, context: String, tools: [FunctionDeclaration]) async throws -> String {
        #"{"steps":[{"id":"1","title":"Review folder metadata","tool":"run_shell","arguments":{"command":"echo fixture"}}]}"#
    }
}
