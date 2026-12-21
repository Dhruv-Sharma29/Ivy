import SwiftUI
import IvyCore

@main
struct IvyApp: App {
    @NSApplicationDelegateAdaptor(IvyAppDelegate.self) private var appDelegate
    @ObservedObject private var brain: IvyBrain
    @ObservedObject private var liveVoiceCoordinator: GeminiLiveVoiceCoordinator
    @ObservedObject private var settings: SettingsModel
    @ObservedObject private var wakeWord: WakeWordController
    private let environment: IvyAppEnvironment
    private let mainWindowController: MainWindowController
    private let activity: ActivityModel

    init() {
        self.init(environment: IvyAppEnvironment.production(
            annotationPresenter: AnnotationOverlay(),
            voiceModelDirectory: Bundle.module.url(forResource: "VoiceID", withExtension: nil)))
        // Line-buffer diagnostics in development and release bundles.
        setvbuf(stdout, nil, _IOLBF, 0)
        CrashDiagnosticsCollector.shared.start()
    }

    /// The same app shell can be verified with isolated credentials and storage.
    init(environment: IvyAppEnvironment) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let controlPanel = ComputerControlPanelController(session: environment.computerControl.session)
        controlPanel.onStop = { [weak tasks = environment.tasks] in tasks?.cancel() }
        controlPanel.onResume = { [weak tasks = environment.tasks] in tasks?.resolvePause(.retry) }
        controlPanel.onPause = { [weak tasks = environment.tasks] reason in tasks?.pauseDesktop(reason) }
        environment.attachComputerControlFeedback(controlPanel)
        if let icon = IvyLogoImage.appIcon { NSApplication.shared.applicationIconImage = icon }
        self._brain = ObservedObject(wrappedValue: environment.brain)
        self._liveVoiceCoordinator = ObservedObject(wrappedValue: environment.liveCoordinator)
        self._settings = ObservedObject(wrappedValue: environment.settings)
        self._wakeWord = ObservedObject(wrappedValue: environment.wakeWord)
        // Audible cue that Ivy woke up and is now listening for the request (like Siri's chime).
        environment.wakeWord.onWake = { NSSound(named: "Tink")?.play() }
        IvyAppDelegate.shutdown = { await environment.shutdown() }
        let mainWindowController = MainWindowController(proactive: environment.proactive, startsInBackground: true,
                                                        activationPolicy: .shared) {
            IvyAppDelegate.companion?.showForBackground()
        }
        self.mainWindowController = mainWindowController
        MainWindowController.shared = mainWindowController
        self.activity = mainWindowController.activity(for: environment)
        mainWindowController.observeApprovals(environment: environment)
        IvyAppDelegate.openURL = { url in
            guard AppRouter.parse(url) != nil else { return }
            let busy = environment.brain.isThinking || environment.brain.pendingConfirmation != nil
                || environment.liveCoordinator.state.isLive || environment.liveCoordinator.pendingConfirmation != nil
                || environment.tasks.run?.isActive == true || environment.attachments.isWorking
            environment.router.open(url, library: environment.library, isBusy: busy)
            MainWindowController.shared?.show()
        }
        // Phase 17b: the on-screen companion.
        IvyAppDelegate.companion = CompanionController(environment: environment)
        // Phase 17c: the introduction on a fresh install only (existing installs are marked done at launch).
        OnboardingWindowController.shared = OnboardingWindowController(model: environment.onboarding)
        self.environment = environment
        // Tapping the voice shortcut opens Summon; Summon's Attach screen is screen help.
        IvyAppDelegate.summon = SummonController(environment: environment, activity: activity)
        environment.observeSystemEvents()
        let needsOnboarding = environment.needsOnboarding
        DispatchQueue.main.async {
            if needsOnboarding { OnboardingWindowController.shared?.show() }
        }
    }

    var body: some Scene {
        Window("Activity", id: "main") {
            IvyWindowRoot(environment: environment, windowController: mainWindowController)
        }
        .defaultSize(width: 1080, height: 760)
        .defaultPosition(.center)
        .windowResizability(.contentMinSize)
        .ivyCompanionLaunch()
        .commands {
            SidebarCommands()
            CommandGroup(after: .sidebar) {
                ActivityCommandButtons(.view, model: activity, openActivity: openActivity)
            }
            IvyConversationCommands(activity: activity, openActivity: openActivity)
            CommandGroup(replacing: .newItem) {
                ActivityCommandButtons(.file, model: activity, openActivity: openActivity)
                // Unlike Close, this keeps the window's unsent draft.
                Button("Work in Background") { MainWindowController.shared?.workInBackground() }
            }
            CommandGroup(after: .textEditing) {
                ActivityCommandButtons(.find, model: activity, openActivity: openActivity)
            }
            CommandMenu("Task") {
                ActivityCommandButtons(.task, model: activity, openActivity: openActivity)
                ActivityCommandButtons(.review, model: activity, openActivity: openActivity)
            }
            CommandMenu("Workspace") {
                WorkspaceMenuItems(workspaces: environment.workspaces, tasks: environment.tasks)
            }
        }

        MenuBarExtra {
            // The hint only: the global shortcut itself is the Carbon hotkey (tap to summon, hold to talk).
            Button("Summon") { IvyAppDelegate.summon?.show() }
                .keyboardShortcut(.space, modifiers: settings.settings.pushToTalkShortcut.menuModifiers)
            Button("Open Activity", action: openActivity)
                .keyboardShortcut("o")
            Button("Work in Background") { MainWindowController.shared?.workInBackground() }
            Button("New Conversation", action: activity.newConversation)
            ActivityCommandButtons(.review, model: activity, openActivity: openActivity)
            Divider()
            ActivityCommandButtons(.voice, model: activity, openActivity: openActivity)
            Button("Trust…", action: TrustWindow.show)
            SettingsLink { Text("Settings…") }
                .keyboardShortcut(",")
            Divider()
            Button("Quit Ivy") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            // Keep the app recognizable while requests, approvals and errors change its state.
            IvyMenuBarLabel(windowController: mainWindowController)
        }
        .menuBarExtraStyle(.menu)

        Window("Trust", id: TrustWindow.id) {
            TrustWindowView(environment: environment, activationPolicy: .shared)
        }
        .defaultSize(width: 820, height: 600)
        .windowResizability(.contentMinSize)
        .ivyCompanionLaunch()

        Settings {
            IvySettingsView(environment: environment, settings: settings, wakeWord: wakeWord)
        }
        .ivyCompanionLaunch()
    }
}

extension IvyApp {
    private func openActivity() { MainWindowController.shared?.show() }
}

extension PushToTalkShortcut {
    /// The menu's hint for the global voice shortcut.
    var menuModifiers: EventModifiers {
        switch self {
        case .controlOptionSpace: [.control, .option]
        case .controlOptionCommandSpace: [.control, .option, .command]
        }
    }
}

/// Install workspace routing before the workspace exists; companion/menu actions must work on first launch.
struct IvyMenuBarLabel: View {
    let windowController: MainWindowController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: "leaf")
            .accessibilityLabel("Ivy")
            .onAppear {
                windowController.openWindow = { openWindow(id: "main") }
                TrustWindow.openWindow = { openWindow(id: TrustWindow.id) }
            }
    }
}

extension Scene {
    func ivyCompanionLaunch() -> some Scene {
        if #available(macOS 15, *) {
            return SceneBuilder.buildOptional(SceneBuilder.buildLimitedAvailability(
                self.defaultLaunchBehavior(.suppressed).restorationBehavior(.disabled)))
        } else {
            return SceneBuilder.buildOptional(SceneBuilder.buildLimitedAvailability(self))
        }
    }
}

struct IvyConversationCommands: Commands {
    let activity: ActivityModel
    let openActivity: () -> Void
    @FocusedBinding(\.ivyChatInstructions) private var editingInstructions
    var body: some Commands {
        CommandMenu("Conversation") {
            ActivityCommandButtons(.conversation, model: activity, openActivity: openActivity)
            ActivityCommandButtons(.voice, model: activity, openActivity: openActivity)
            Divider()
            Button("Chat Instructions…") { editingInstructions = true }
                .disabled(editingInstructions == nil)
        }
    }
}

/// Delays quit until Live, playback, the hotkey and any pending approval are torn down and history is saved.
final class IvyAppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var shutdown: (@MainActor () async -> Void)?
    /// Kept alive for the app's lifetime.
    @MainActor static var companion: CompanionController?
    @MainActor static var summon: SummonController?
    @MainActor static var openURL: (@MainActor (URL) -> Void)?

    func application(_ application: NSApplication, open urls: [URL]) {
        // Handle one recognized destination; a URL batch must not create several empty conversations.
        if let url = urls.first(where: { AppRouter.parse($0) != nil }) { Self.openURL?(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        MainWindowController.shared?.workInBackground()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindowController.shared?.workInBackground()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let shutdown = Self.shutdown else { return .terminateNow }
        Self.shutdown = nil
        Task { @MainActor in
            await shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
