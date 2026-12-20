import Foundation
import Combine
import AppKit
import os

/// Things the Mac does that voice features must react to.
public enum SystemEvent: Sendable {
    case willSleep, didWake, screenLocked, screenUnlocked
    /// The clock was set or the time zone changed.
    case clockChanged
}

/// Builds Ivy's object graph in a fixed, side-effect-free order and owns clean shutdown.
/// Launch never starts the microphone, Gemini Live, speech, or any tool.
@MainActor
public final class IvyAppEnvironment {
    public let settings: SettingsModel
    public let credentials: CredentialProvider
    public let conversationStore: ConversationStore
    public let brain: IvyBrain
    /// Graduated trust (D1): the owner's standing answers to chat approval cards. Settings lists and revokes them.
    public let trust: TrustStore
    public let library: ConversationLibrary
    /// Main-window state and the Dock decision (Phase 17a).
    public let router: AppRouter
    /// Tone, profile and shortcuts (Phase 13). Prompt data only.
    public let personalization: PersonalizationModel
    /// Facts about the owner's projects, people, goals and preferences (D3), each with where it came from.
    /// Stored only from an approved `remember` card or Settings; read into every chat request and voice session.
    public let memory: MemoryModel
    /// Screenshots, images and PDFs attached to the message being written (Phase 14). Memory only.
    public let attachments: AttachmentTray
    /// Multi-step tasks (Phase 15): plan → approval → one step at a time through the brain's SafetyGate.
    public let tasks: TaskEngine
    /// Desktop control (Phase 19/21.5): one session shared by the `ui_*` tools and the coordinator. Nothing
    /// observes or sends input until the user approves a desktop task's app scope on its plan card.
    public let computerControl: ComputerControlCoordinator
    /// The visible control panel; the coordinator holds it weakly, so the environment keeps it alive.
    private var computerControlFeedback: (any ComputerControlFeedbackManaging)?
    /// Project folders and the active one (Phase 16).
    public let workspaces: WorkspaceModel
    /// The first-run introduction (Phase 17c).
    public let onboarding: OnboardingModel
    /// The last screenshot Ivy was shown, for `point_at` (Phase 17b).
    public let screenGeometry: ScreenGeometryRelay
    private let commandBarHotkey: GlobalHotkeyManaging?
    /// Called on the command-bar hotkey (the app shows the panel).
    public var onCommandBar: (() -> Void)?
    private var workspaceSubscription: AnyCancellable?
    private let screenHelpHotkey: GlobalHotkeyManaging?
    /// Called after the screen-help hotkey attached a capture (the app opens the main window).
    public var onScreenHelp: (() -> Void)?
    private var personalizationSubscription: AnyCancellable?
    /// Reminders, follow-ups, heads-ups and the briefing. Does nothing until the user turns on Proactive Ivy.
    public let proactive: ProactiveEngine
    /// Asks macOS for notification permission; run when the user turns Proactive Ivy on, never at launch.
    public var requestNotificationAccess: (() -> Void)?
    private let loginItem: LoginItemManaging?
    public let voiceManager: VoicePlaybackManager
    public let liveCoordinator: GeminiLiveVoiceCoordinator
    /// Idle "Hey Ivy" wake-up; only listens when the user has turned it on in settings.
    public let wakeWord: WakeWordController
    /// Why push-to-talk isn't available, if registration failed (shown in the UI; no secrets).
    public let pushToTalkShortcutStatus = PushToTalkShortcutStatus()
    public var hotkeyError: String? { pushToTalkShortcutStatus.error }

    private var settingsSubscription: AnyCancellable?
    private var systemObservers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Read by the speech synthesizer off the main actor for every read-aloud request.
    private let ttsVoice: OSAllocatedUnfairLock<ElevenLabsVoiceSettings>

    public init(
        settingsStore: SettingsStore,
        credentials: CredentialProvider,
        conversationStore: ConversationStore,
        geminiClient: GeminiClientProtocol = URLSessionGeminiClient(),
        modelProvider: (any ModelProvider)? = nil,
        voiceManager: VoicePlaybackManager? = nil,
        wakeWordListener: WakeWordListening = SystemWakeWordListener(),
        proactiveStore: ProactiveStore = InMemoryProactiveStore(),
        proactiveDeliverer: ProactiveDelivering = UnavailableProactiveDeliverer(),
        proactiveSignals: ProactiveSignals = NoProactiveSignals(),
        proactiveRelay: ProactiveRelay = ProactiveRelay(),
        routineStore: RoutineStore = RoutineStore(),
        personalizationStore: PersonalizationStore = InMemoryPersonalizationStore(),
        memoryStore: MemoryStore = InMemoryMemoryStore(),
        memoryRelay: MemoryRelay = MemoryRelay(),
        screenCapturer: ScreenContextCapturing = SystemScreenContext(),
        visionPipeline: VisionPipeline = VisionPipeline(),
        screenHelpHotkey: GlobalHotkeyManaging? = nil,
        taskPlanner: TaskPlanning? = nil,
        taskStore: TaskStore = InMemoryTaskStore(),
        workspaceStore: WorkspaceStore = InMemoryWorkspaceStore(),
        workspaceScope: WorkspaceScope = WorkspaceScope(),
        gitRunner: CommandRunning = SystemCommandRunner(),
        remindersExecutor: RemindersExecuting = SystemRemindersExecutor(),
        screenGeometry: ScreenGeometryRelay = ScreenGeometryRelay(),
        annotationPresenter: AnnotationPresenting = NoAnnotationPresenter(),
        computerInputDriver: any ComputerInputDriving = SystemComputerInputDriver(),
        desktopObservation: (any DesktopObservationProviding)? = nil,
        runningApplications: any RunningApplicationsProviding = SystemRunningApplications(),
        commandBarHotkey: GlobalHotkeyManaging? = nil,
        loginItem: LoginItemManaging? = nil,
        trust: TrustStore = TrustStore(),
        now: @escaping () -> Date = { Date() },
        makeLiveCoordinator: (CredentialProvider, IvySettings) -> GeminiLiveVoiceCoordinator
    ) {
        // 1. Settings  2. Credentials
        let settings = SettingsModel(store: settingsStore)
        self.settings = settings
        self.credentials = credentials
        self.conversationStore = conversationStore

        // 3. Conversation state
        let workspaces = WorkspaceModel(store: workspaceStore, scope: workspaceScope, git: gitRunner)
        self.workspaces = workspaces
        self.screenGeometry = screenGeometry
        self.commandBarHotkey = commandBarHotkey
        let provider = modelProvider ?? GeminiModelProvider(client: geminiClient, credentials: credentials)
        let desktopSession = ComputerControlSession()
        let observation = desktopObservation ?? DesktopObservationProvider(traverser: SystemAccessibilityTreeTraverser(),
                                                                           apps: runningApplications)
        // Desktop primitives join chat's registry so they reach the same SafetyGate and approval cards, but the
        // registry never declares them to a model; only the coordinator dispatches them.
        let registry = Self.toolRegistry(relay: proactiveRelay, memory: memoryRelay, workspace: workspaceScope, git: gitRunner,
                                         reminders: remindersExecutor, geometry: screenGeometry, presenter: annotationPresenter,
                                         mailReader: provider)
            .registering(contentsOf: ComputerControlTools.all(session: desktopSession, driver: computerInputDriver,
                                                              observationProvider: observation, apps: runningApplications))
        let brain = IvyBrain(client: geminiClient, modelProvider: provider, toolRegistry: registry,
                             credentials: credentials, conversationStore: conversationStore, trust: trust)
        self.trust = trust
        let personalization = PersonalizationModel(store: personalizationStore)
        self.personalization = personalization
        brain.personalization = personalization.profile
        let memory = MemoryModel(store: memoryStore, personalization: personalization, now: now)
        memory.migrate()
        memoryRelay.model = memory
        memoryRelay.conversationID = { [weak brain] in brain?.conversationID }
        self.memory = memory
        brain.memory = memory
        brain.persistsHistory = settings.settings.persistConversationHistory
        brain.autoTitles = settings.settings.autoTitleConversations
        brain.savesVoiceTranscripts = settings.settings.saveVoiceTranscripts
        if settings.settings.restoreLastConversation {
            brain.restoreLatestConversation()
        }
        brain.collectStorageNotices()
        self.brain = brain
        self.library = ConversationLibrary(store: conversationStore, brain: brain)
        let router = AppRouter()
        self.router = router
        // An existing install (a key, or saved conversations) never gets the first-run introduction.
        if !settings.settings.onboardingCompleted,
           !OnboardingModel.shouldShow(settings: settings.settings, credentials: credentials, hasConversations: !conversationStore.list().isEmpty) {
            settings.settings.onboardingCompleted = true
        }
        self.onboarding = OnboardingModel(settings: settings, personalization: personalization, credentials: credentials)
        self.attachments = AttachmentTray(capturer: screenCapturer, pipeline: visionPipeline,
                                          policy: { [weak settings] in settings?.settings.visionPolicy ?? VisionPolicy() },
                                          geometry: screenGeometry)
        self.screenHelpHotkey = screenHelpHotkey
        // Same dispatcher (and so the same SafetyGate and approval cards) as chat.
        let tasks = TaskEngine(
            planner: taskPlanner ?? ModelTaskPlanner(provider: provider),
            dispatcher: brain.toolDispatcher,
            denyPendingConfirmation: { [weak brain] in brain?.denyPendingConfirmation() },
            store: taskStore,
            now: now)
        self.tasks = tasks
        let computerControl = ComputerControlCoordinator(
            session: desktopSession,
            decisionProvider: GeminiComputerDecisionProvider(provider: provider),
            dispatcher: brain.toolDispatcher,
            observationProvider: observation,
            driver: computerInputDriver,
            apps: runningApplications)
        tasks.setCoordinator(computerControl)
        self.computerControl = computerControl

        // Proactive Ivy: built idle. It can notify and suggest. Its routines run fixed read-only steps through their
        // own dispatcher (unattended gate, permissions read but never requested); chat's dispatcher is used only when
        // the owner clicks Review on a queued approval, so the usual card appears.
        let readSettings: () -> IvySettings = { [weak settings] in settings?.settings ?? .defaults }
        // The routine registry holds only `reminders`: no other tool exists for a routine, whatever its steps say.
        let routines = RoutineRunner(store: routineStore, signals: proactiveSignals, settings: readSettings,
                                     tools: ToolRegistry(tools: registry.tool(named: "reminders").map { [$0] } ?? []))
        routines.pendingTasks = { [weak tasks] in RoutineRunner.waiting(tasks?.run) }
        routines.reviewDispatcher = RoutineRunner.reviewDispatcher(from: brain.toolDispatcher)
        routines.isBusy = { [weak brain, weak tasks] in
            guard let brain else { return true }
            return brain.pendingConfirmation != nil || brain.isThinking || tasks?.run?.isActive == true
        }
        routines.cardAnsweredByOwner = { [weak brain] in brain?.lastCardAnsweredByOwner ?? false }
        routines.onReviewed = { [weak brain] call, response in brain?.recordToolNote(call: call, response: response) }
        let proactive = ProactiveEngine(store: proactiveStore, deliverer: proactiveDeliverer, signals: proactiveSignals,
                                        settings: readSettings, now: now, routines: routines)
        proactiveRelay.engine = proactive
        proactiveRelay.setAcceptingTriggers(settings.settings.proactiveEnabled)
        self.proactive = proactive
        self.loginItem = loginItem
        proactive.composeBriefing = { [weak brain] data in await brain?.composeBriefing(from: data) }
        proactive.onBriefing = { [weak brain] text in brain?.appendProactiveMessage(text) }
        proactive.onStopKind = { [weak settings, weak routines] kind in
            switch kind {
            case .calendarHeadsUp: settings?.settings.proactiveCalendar = false
            case .briefing: routines?.setEnabled(Routine.morningBriefingID, false)
            case .reminder, .followUp, .watch: break // these are backed by a trigger, which is removed instead
            case .taskUpdate: break // one notification per task the user started; nothing recurring to stop
            }
        }

        // 4/5. Voice + Live infrastructure, created idle.
        let ttsVoice = OSAllocatedUnfairLock(initialState: settings.settings.ttsVoiceSettings)
        self.ttsVoice = ttsVoice
        let voice = voiceManager ?? VoicePlaybackManager(credentials: credentials, voiceSettings: { ttsVoice.withLock { $0 } })
        self.voiceManager = voice
        tasks.onFinished = { [weak brain, weak proactive] run in
            if run.origin != .taskWorkspace, let report = run.report { brain?.appendProactiveMessage(report) }
            let summary: String
            switch run.phase {
            case .finished(.succeeded): summary = "done"
            case .finished(.cancelled): summary = "stopped"
            default: summary = "stopped with problems"
            }
            Task { @MainActor in await proactive?.notifyTaskFinished(goal: run.goal, summary: summary) }
        }
        proactive.onRead = { [weak voice] text in voice?.togglePlayback(for: ChatMessage(role: .model, text: text)) }
        self.liveCoordinator = makeLiveCoordinator(credentials, settings.settings)
        liveCoordinator.toolDispatcher.activity.destination = brain.toolDispatcher.activity
        // Voice sessions become part of the written conversation (text only).
        liveCoordinator.onTranscript = { [weak brain, weak coordinator = liveCoordinator] text, fromUser, interrupted in
            brain?.appendVoiceTranscript(text, fromUser: fromUser, interrupted: interrupted,
                                         requestMessageID: fromUser ? coordinator?.transcriptTurnID : nil)
        }
        liveCoordinator.onToolResult = { [weak brain] call, response in
            brain?.recordToolNote(call: call, response: response)
        }
        liveCoordinator.onStopRequested = { [weak tasks] in
            if tasks?.run?.isActive == true {
                tasks?.cancel()
            }
        }
        liveCoordinator.loneIvyInterrupts = settings.settings.loneIvyBargeIn
        // Rebuilt at every voice session start, so profile, memory and voice-style changes reach the next session.
        liveCoordinator.systemInstructionProvider = { [weak settings, weak personalization, weak memory] in
            let voice = settings?.settings ?? .defaults
            let prompt = SystemPromptBuilder.build(profile: personalization?.profile ?? PersonalizationProfile(),
                                                   region: .current, memory: memory?.facts ?? [])
            // The same language the profile's "Language" fact reports (SystemRegionalPreferences.current).
            return LiveVoiceStyle.instruction(base: ScreenPointingGuidance.appending(to: prompt),
                                              length: voice.voiceResponseLength, pace: voice.voiceSpeakingPace,
                                              languageIdentifier: Locale.preferredLanguages.first ?? Locale.autoupdatingCurrent.identifier)
        }
        // An open voice session keeps the instruction it started with, so an edit or delete ends it: the next
        // session starts without the old text. Adding a fact (even by voice) leaves the session open.
        memory.onRetract = { [weak coordinator = liveCoordinator] in
            guard let coordinator, coordinator.state.isLive else { return }
            print("[MEMORY] voice_session_ended reason=memory_retracted")
            Task { @MainActor in await coordinator.stopSession() }
        }
        // `remember` records the conversation open when it runs. A voice card still waiting when the owner switches
        // chats would record the wrong one, so it is denied (nothing is kept); they can ask again.
        brain.onConversationSwitch = { [weak coordinator = liveCoordinator] in
            guard let coordinator, let pending = coordinator.pendingConfirmation, pending.toolName == "remember" else { return }
            print("[MEMORY] voice_card_denied reason=conversation_switched")
            coordinator.respondToPendingConfirmation(id: pending.id, approved: false)
        }
        // Opt-in only: with the setting off (the default) launch never opens the microphone.
        let wakeWord = WakeWordController(listener: wakeWordListener, coordinator: liveCoordinator)
        wakeWord.setEnabled(settings.settings.wakeWordEnabled)
        self.wakeWord = wakeWord

        if settings.settings.screenHelpHotkeyEnabled, let screenHelpHotkey {
            do {
                try screenHelpHotkey.register(shortcut: .defaultScreenHelp) { [weak self] in
                    Task { @MainActor [weak self] in await self?.handleScreenHelp() }
                } onKeyUp: {}
            } catch {
                print("[HOTKEY] screen help unavailable: \(error.localizedDescription)")
            }
        }

        if settings.settings.commandBarHotkeyEnabled, let commandBarHotkey {
            do {
                try commandBarHotkey.register(shortcut: .defaultCommandBar) { [weak self] in
                    Task { @MainActor [weak self] in self?.onCommandBar?() }
                } onKeyUp: {}
            } catch {
                print("[HOTKEY] command bar unavailable: \\(error.localizedDescription)")
            }
        }

        updatePushToTalkShortcut(enabled: settings.settings.pushToTalkEnabled, shortcut: settings.settings.pushToTalkShortcut)

        personalizationSubscription = personalization.$profile.sink { [weak brain] profile in
            brain?.personalization = profile
        }
        workspaceSubscription = workspaces.$context.sink { [weak brain] context in
            brain?.workspaceContext = context
        }
        if workspaces.active != nil {
            Task { @MainActor [weak workspaces] in await workspaces?.refreshContext() }
        }

        var previous = settings.settings
        settingsSubscription = settings.$settings.sink { [weak self, weak brain, weak wakeWord, weak liveCoordinator, weak proactive] new in
            defer { previous = new }
            if new.pushToTalkEnabled != previous.pushToTalkEnabled || new.pushToTalkShortcut != previous.pushToTalkShortcut {
                self?.updatePushToTalkShortcut(enabled: new.pushToTalkEnabled, shortcut: new.pushToTalkShortcut)
            }
            proactiveRelay.setAcceptingTriggers(new.proactiveEnabled)
            if new.proactiveEnabled, !previous.proactiveEnabled {
                self?.requestNotificationAccess?()
                // Anything already due is noticed now, not at the next timer check.
                Task { @MainActor [weak proactive] in await proactive?.tick() }
            }
            if new.launchAtLogin != previous.launchAtLogin {
                do {
                    try self?.loginItem?.setEnabled(new.launchAtLogin)
                } catch {
                    print("[LOGIN] couldn't change the login item: \(error.localizedDescription)")
                }
            }
            ttsVoice.withLock { $0 = new.ttsVoiceSettings }
            liveCoordinator?.loneIvyInterrupts = new.loneIvyBargeIn
            if !new.pauseWakeWordWhenLocked {
                wakeWord?.setSuspended(false, reason: "lock")
            }
            brain?.persistsHistory = new.persistConversationHistory
            brain?.autoTitles = new.autoTitleConversations
            brain?.savesVoiceTranscripts = new.saveVoiceTranscripts
            wakeWord?.setEnabled(new.wakeWordEnabled)
        }
    }

    /// The app target supplies the on-screen control panel (Pause, Stop, current action).
    public func attachComputerControlFeedback(_ feedback: any ComputerControlFeedbackManaging) {
        computerControlFeedback = feedback
        computerControl.feedbackController = feedback
    }

    private func updatePushToTalkShortcut(enabled: Bool, shortcut: PushToTalkShortcut) {
        liveCoordinator.unregisterHotkey()
        if !enabled {
            pushToTalkShortcutStatus.error = nil
            return
        }
        do {
            try liveCoordinator.registerHotkey(shortcut: shortcut.hotkey)
            pushToTalkShortcutStatus.error = nil
        } catch {
            pushToTalkShortcutStatus.error = error.localizedDescription
            print("[HOTKEY] push-to-talk unavailable: \(error.localizedDescription)")
        }
    }

    /// The production graph: Keychain credentials (environment fallback), UserDefaults settings, on-disk history.
    /// The full tool catalogue plus `schedule_followup`, which reaches the proactive engine through `relay`.
    /// Also `remember`, which reaches the memory model through `memory` (`byVoice` marks the voice registry's copy),
    /// and the developer tools, which work in the active workspace (`file_op` writes are confined to it while one is active).
    /// `mail_inbox` joins when there is a `mailReader`: the model that answers from the messages, with no tools.
    static func toolRegistry(relay: ProactiveRelay, memory: MemoryRelay = MemoryRelay(), byVoice: Bool = false,
                             workspace: WorkspaceScope = WorkspaceScope(), git: CommandRunning = SystemCommandRunner(),
                             reminders: RemindersExecuting = SystemRemindersExecutor(),
                             geometry: ScreenGeometryRelay = ScreenGeometryRelay(),
                             presenter: AnnotationPresenting = NoAnnotationPresenter(),
                             mailReader: (any ModelProvider)? = nil) -> ToolRegistry {
        ToolRegistry.standardRegistry().registering(contentsOf: [
            RemindersTool(executor: reminders),
            PointAtTool(geometry: geometry, presenter: presenter),
            ScheduleFollowUpTool(scheduler: relay),
            RememberTool(memory: memory, byVoice: byVoice),
            FileOpTool(workspace: workspace),
            GitReadTool(scope: workspace, runner: git),
            GitWriteTool(scope: workspace, runner: git),
            GitRemoteTool(scope: workspace, runner: git),
            CodeSearchTool(scope: workspace, runner: git),
            ProjectRunTool(scope: workspace),
            LogAnalyzeTool(scope: workspace),
            GitHubTool(scope: workspace, runner: git),
        ] + (mailReader.map { [MailInboxTool(reader: $0)] } ?? []))
    }

    /// The app target supplies the on-screen overlay that draws `point_at` highlights.
    public static func production(annotationPresenter: AnnotationPresenting = NoAnnotationPresenter(),
                                  credentials: CredentialProvider = KeychainCredentialProvider(),
                                  prepareBackup: () throws -> Void = { try ReleaseDataBackup().prepare() }) -> IvyAppEnvironment {
        do { try prepareBackup() }
        catch {
            // No existing store is opened: loading itself can migrate or quarantine data.
            var settings = IvySettings.defaults
            settings.persistConversationHistory = false
            settings.restoreLastConversation = false
            settings.pushToTalkEnabled = false
            settings.onboardingCompleted = true
            let environment = IvyAppEnvironment(settingsStore: TemporarySettingsStore(settings),
                credentials: credentials, conversationStore: TemporaryConversationStore()) { credentials, settings in
                GeminiLiveVoiceCoordinator(credentials: credentials, echoCancellation: settings.echoCancellation)
            }
            environment.brain.reportStorageNotice("The upgrade backup failed. Existing data is untouched; this session uses temporary history and settings. Quit Ivy, resolve the backup error and reopen to retry. " + error.localizedDescription)
            return environment
        }
        let relay = ProactiveRelay()
        let memory = MemoryRelay()
        let workspaceScope = WorkspaceScope()
        let geometry = ScreenGeometryRelay()
        let annotations = annotationPresenter
        let deliverer = SystemProactiveDeliverer()
        let environment = IvyAppEnvironment(
            settingsStore: UserDefaultsSettingsStore(),
            credentials: credentials,
            conversationStore: FileConversationStore(),
            proactiveStore: FileProactiveStore(),
            proactiveDeliverer: deliverer,
            proactiveSignals: SystemProactiveSignals(),
            proactiveRelay: relay,
            routineStore: RoutineStore(directory: RoutineStore.defaultDirectory),
            personalizationStore: FilePersonalizationStore(),
            memoryStore: FileMemoryStore(),
            memoryRelay: memory,
            screenHelpHotkey: SystemGlobalHotkeyManager(),
            taskStore: FileTaskStore(),
            workspaceStore: FileWorkspaceStore(),
            workspaceScope: workspaceScope,
            screenGeometry: geometry,
            annotationPresenter: annotations,
            commandBarHotkey: SystemGlobalHotkeyManager(),
            loginItem: SystemLoginItem(),
            trust: TrustStore(directory: TrustStore.defaultDirectory)
        ) { credentials, settings in
            GeminiLiveVoiceCoordinator(
                credentials: credentials,
                echoCancellation: settings.echoCancellation,
                // The system instruction (same composed prompt as chat) is set at each session start: see init.
                hotkeyManager: SystemGlobalHotkeyManager(exclusive: true),
                // Always on: spoken commands ("Hey Ivy, goodbye") are read from the transcript. Whether
                // transcripts are *saved* is the brain's decision (`saveVoiceTranscripts`).
                transcribesAudio: true,
                silenceDurationMs: settings.voicePatience.silenceDurationMs,
                toolRegistry: toolRegistry(relay: relay, memory: memory, byVoice: true, workspace: workspaceScope,
                                           geometry: geometry, presenter: annotations,
                                           mailReader: GeminiModelProvider(client: URLSessionGeminiClient(), credentials: credentials))
            )
        }
        deliverer.onAction = { [weak environment] action, trigger, kind, body in
            environment?.proactive.handle(action, triggerID: trigger, kind: kind, body: body)
        }
        deliverer.activate()
        environment.requestNotificationAccess = { Task { await deliverer.requestAuthorization() } }
        return environment
    }

    /// Sleep ends a Live session cleanly (a pending approval is denied, never executed) and releases the
    /// microphone; waking resumes "Hey Ivy" if it is enabled but never restarts a Live session by itself.
    /// A locked screen pauses "Hey Ivy" unless the user turned that off.
    public func handle(_ event: SystemEvent) async {
        switch event {
        case .willSleep:
            voiceManager.stop()
            wakeWord.setSuspended(true, reason: "sleep")
            await liveCoordinator.stopSession()
        case .didWake:
            wakeWord.setSuspended(false, reason: "sleep")
            // Anything that came due while asleep is noticed now rather than at the next timer check.
            await proactive.tick()
        case .clockChanged:
            await proactive.tick()
        case .screenLocked:
            if settings.settings.pauseWakeWordWhenLocked {
                wakeWord.setSuspended(true, reason: "lock")
            }
        case .screenUnlocked:
            wakeWord.setSuspended(false, reason: "lock")
        }
    }

    /// Subscribes to the Mac's sleep, wake and screen-lock notifications (production only; tests call `handle`).
    public func observeSystemEvents() {
        guard systemObservers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let sources: [(NotificationCenter, Notification.Name, SystemEvent)] = [
            (workspace, NSWorkspace.willSleepNotification, .willSleep),
            (workspace, NSWorkspace.didWakeNotification, .didWake),
            (distributed, Notification.Name("com.apple.screenIsLocked"), .screenLocked),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), .screenUnlocked),
            (.default, .NSSystemClockDidChange, .clockChanged),
            (.default, .NSSystemTimeZoneDidChange, .clockChanged),
        ]
        proactive.start()
        for (center, name, event) in sources {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.handle(event) }
            }
            systemObservers.append((center, token))
        }
    }

    /// Whether the app should show the introduction at launch.
    public var needsOnboarding: Bool { !settings.settings.onboardingCompleted }

    /// "What am I looking at?": captures the front window (never Ivy's, never an excluded app). During a voice
    /// session the frame goes to Live; otherwise it is attached to the composer with the question pre-filled,
    /// and nothing is sent until the user presses Return.
    public func handleScreenHelp() async {
        guard let attachment = await attachments.capture(.frontWindow) else { return }
        if liveCoordinator.state.isLive, let frame = attachment.jpeg.first,
           await liveCoordinator.sendImage(frame, context: attachment.modelContext) {
            attachments.markShown(attachment)
            attachments.remove(attachment.id)
            return
        }
        if attachments.suggestedPrompt == nil { attachments.suggestedPrompt = "What am I looking at?" }
        onScreenHelp?()
    }

    /// Quit path: denies any pending approval, saves the conversation, stops playback, and tears down
    /// Live (mic tap, socket, audio queue, hotkey) so nothing stale survives into the next launch.
    public func shutdown() async {
        tasks.cancel()
        brain.prepareForTermination()
        screenHelpHotkey?.unregister()
        commandBarHotkey?.unregister()
        attachments.clear()
        proactive.stop()
        await wakeWord.shutdown()
        voiceManager.stop()
        await liveCoordinator.shutdown()
    }
}
