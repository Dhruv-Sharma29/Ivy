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
    /// What Ivy did without a card (Trust › Done without asking).
    public let actionLog: ActionLog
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
    private var workspaceSubscription: AnyCancellable?
    /// Called after screen help attached a capture (Summon puts the question in its field).
    public var onScreenHelp: (() -> Void)?
    private var personalizationSubscription: AnyCancellable?
    /// Reminders, follow-ups, heads-ups and the briefing. Does nothing until the user turns on Proactive Ivy.
    public let proactive: ProactiveEngine
    private let loginItem: LoginItemManaging?
    public let liveCoordinator: GeminiLiveVoiceCoordinator
    /// Idle "Hey Ivy" wake-up; only listens when the user has turned it on in settings.
    public let wakeWord: WakeWordController
    /// "Hey Ivy" answers only the owner's voice, once set up (Settings › Voice).
    public let voiceID: VoiceID
    /// Why push-to-talk isn't available, if registration failed (shown in the UI; no secrets).
    public let pushToTalkShortcutStatus = PushToTalkShortcutStatus()
    public var hotkeyError: String? { pushToTalkShortcutStatus.error }

    private var settingsSubscription: AnyCancellable?
    private var systemObservers: [(NotificationCenter, NSObjectProtocol)] = []

    public init(
        settingsStore: SettingsStore,
        credentials: CredentialProvider,
        conversationStore: ConversationStore,
        geminiClient: GeminiClientProtocol = URLSessionGeminiClient(),
        modelProvider: (any ModelProvider)? = nil,
        wakeWordListener: WakeWordListening = SystemWakeWordListener(),
        proactiveStore: ProactiveStore = InMemoryProactiveStore(),
        proactiveDeliverer: ProactiveDelivering = UnavailableProactiveDeliverer(),
        proactiveSignals: ProactiveSignals = NoProactiveSignals(),
        proactiveRelay: ProactiveRelay = ProactiveRelay(),
        desktopTaskRelay: DesktopTaskRelay = DesktopTaskRelay(),
        skillRelay: SkillRelay = SkillRelay(),
        routineStore: RoutineStore = RoutineStore(),
        personalizationStore: PersonalizationStore = InMemoryPersonalizationStore(),
        memoryStore: MemoryStore = InMemoryMemoryStore(),
        memoryRelay: MemoryRelay = MemoryRelay(),
        screenCapturer: ScreenContextCapturing = SystemScreenContext(),
        visionPipeline: VisionPipeline = VisionPipeline(),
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
        loginItem: LoginItemManaging? = nil,
        trust: TrustStore = TrustStore(),
        actionLog: ActionLog? = nil,
        voiceID: VoiceID = VoiceID(embedder: nil),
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
        let selectable = modelProvider == nil
            ? SelectableModelProvider(gemini: GeminiModelProvider(client: geminiClient, credentials: credentials),
                                      onDevice: OnDeviceModelProvider(), choice: settings.settings.modelChoice)
            : nil
        let provider: any ModelProvider = modelProvider ?? selectable!
        let desktopSession = ComputerControlSession()
        let observation = desktopObservation ?? DesktopObservationProvider(traverser: SystemAccessibilityTreeTraverser(),
                                                                           apps: runningApplications)
        // Desktop primitives join chat's registry so they reach the same SafetyGate and approval cards, but the
        // registry never declares them to a model; only the coordinator dispatches them.
        let registry = Self.toolRegistry(relay: proactiveRelay, memory: memoryRelay, workspace: workspaceScope, git: gitRunner,
                                         reminders: remindersExecutor, geometry: screenGeometry, presenter: annotationPresenter,
                                         mailReader: provider, desktopTasks: desktopTaskRelay)
            .registering(contentsOf: ComputerControlTools.all(session: desktopSession, driver: computerInputDriver,
                                                              observationProvider: observation, apps: runningApplications))
        let actionLog = actionLog ?? ActionLog(directory: trust.directory)
        let brain = IvyBrain(client: geminiClient, modelProvider: provider, toolRegistry: registry,
                             credentials: credentials, conversationStore: conversationStore, trust: trust,
                             desktop: desktopSession, actionLog: actionLog)
        self.trust = trust
        trust.grantEverydayOnce()
        self.actionLog = actionLog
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
        brain.autoTitles = true
        // Voice transcripts are saved exactly when history is.
        brain.savesVoiceTranscripts = settings.settings.persistConversationHistory
        brain.restoreLatestConversation()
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
        // Same dispatcher (and so the same SafetyGate and approval cards) as chat.
        let tasks = TaskEngine(
            planner: taskPlanner ?? ModelTaskPlanner(provider: provider),
            dispatcher: brain.toolDispatcher,
            denyPendingConfirmation: { [weak brain] in brain?.denyPendingConfirmation() },
            store: taskStore,
            now: now)
        self.tasks = tasks
        desktopTaskRelay.engine = tasks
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
        self.proactive = proactive
        self.loginItem = loginItem
        proactive.composeBriefing = { [weak brain] data in await brain?.composeBriefing(from: data) }
        proactive.onBriefing = { [weak brain] text in brain?.appendProactiveMessage(text) }
        proactive.onStopKind = { [weak routines, weak settings] kind in
            switch kind {
            // Heads-ups are on while calendars are named, so this clears them (the briefing's calendar step too).
            case .calendarHeadsUp: settings?.settings.headsUpCalendars = []
            case .briefing: routines?.setEnabled(Routine.morningBriefingID, false)
            case .reminder, .followUp, .watch: break // these are backed by a trigger, which is removed instead
            case .taskUpdate: break // no longer sent; an old notification has nothing to stop
            }
        }

        // The first launch after a v1.1 (`main`) build: what the owner had switched off stays off.
        if let legacy = settings.settings.legacyProactive {
            if !legacy.masterOn { routines.setEnabled(Routine.morningBriefingID, false) }
            if !legacy.masterOn || !legacy.remindersOn { proactive.disableStoredTriggers() }
            print("[SETTINGS] v1.1 proactive switches applied master=\(legacy.masterOn) reminders=\(legacy.remindersOn)")
            settings.settings.legacyProactive = nil // saves the settings without the old keys
        }

        // 4/5. Voice + Live infrastructure, created idle.
        // A finished task is shown in the app (its report, the task history); it posts no notification.
        tasks.onFinished = { [weak brain] run in
            if run.origin != .taskWorkspace, let report = run.report { brain?.appendProactiveMessage(report) }
        }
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
        // Rebuilt at every voice session start, so profile, memory and voice-style changes reach the next session.
        liveCoordinator.systemInstructionProvider = { [weak settings, weak personalization, weak memory] in
            let voice = settings?.settings ?? .defaults
            let prompt = SystemPromptBuilder.build(profile: personalization?.profile ?? PersonalizationProfile(),
                                                   region: .current, memory: memory?.facts ?? [])
            // The same language the profile's "Language" fact reports (SystemRegionalPreferences.current).
            return LiveVoiceStyle.instruction(base: ScreenPointingGuidance.appending(to: prompt),
                                              length: voice.voiceResponseLength, pace: .normal,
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
        self.voiceID = voiceID
        let wakeWord = WakeWordController(listener: wakeWordListener, coordinator: liveCoordinator, voiceID: voiceID)
        wakeWord.setEnabled(settings.settings.wakeWordEnabled)
        self.wakeWord = wakeWord

        updatePushToTalkShortcut(settings.settings.pushToTalkShortcut)

        personalizationSubscription = personalization.$profile.sink { [weak brain] profile in
            brain?.personalization = profile
            skillRelay.update(profile.shortcuts)
        }
        workspaceSubscription = workspaces.$context.sink { [weak brain] context in
            brain?.workspaceContext = context
        }
        if workspaces.active != nil {
            Task { @MainActor [weak workspaces] in await workspaces?.refreshContext() }
        }

        // On this Mac, the first message would otherwise wait while the model loads.
        brain.prepareModel()
        var previous = settings.settings
        settingsSubscription = settings.$settings.sink { [weak self, weak brain, weak wakeWord] new in
            defer { previous = new }
            if new.pushToTalkShortcut != previous.pushToTalkShortcut {
                self?.updatePushToTalkShortcut(new.pushToTalkShortcut)
            }
            if new.launchAtLogin != previous.launchAtLogin {
                do {
                    try self?.loginItem?.setEnabled(new.launchAtLogin)
                } catch {
                    print("[LOGIN] couldn't change the login item: \(error.localizedDescription)")
                }
            }
            if selectable?.choice != new.modelChoice {
                selectable?.choice = new.modelChoice
                brain?.prepareModel()
            }
            brain?.persistsHistory = new.persistConversationHistory
            brain?.savesVoiceTranscripts = new.persistConversationHistory
            wakeWord?.setEnabled(new.wakeWordEnabled)
        }
    }

    /// The app target supplies the on-screen control panel (Pause, Stop, current action).
    public func attachComputerControlFeedback(_ feedback: any ComputerControlFeedbackManaging) {
        computerControlFeedback = feedback
        computerControl.feedbackController = feedback
    }

    private func updatePushToTalkShortcut(_ shortcut: PushToTalkShortcut) {
        liveCoordinator.unregisterHotkey()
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
                             mailReader: (any ModelProvider)? = nil,
                             desktopTasks: DesktopTaskRelay? = nil,
                             skills: SkillRelay? = nil) -> ToolRegistry {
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
        ] + (mailReader.map { [MailInboxTool(reader: $0)] } ?? [])
          + (desktopTasks.map { relay in [ControlAppTool(onStartTask: { goal, scope in await relay.start(goal: goal, scope: scope) })] } ?? [])
          // Voice only: chat uses a typed /name, whose tool list the brain enforces.
          + (byVoice ? (skills.map { [UseSkillTool(skills: $0)] } ?? []) : []))
    }

    /// One-way cleanup of a removed feature's secret (the ElevenLabs key, UI v2): its Keychain copy is deleted at
    /// launch. A missing item is fine; an environment variable is left alone and never read.
    static func removeRetiredCredentials(from credentials: CredentialProvider) {
        for key in CredentialKey.retired {
            do {
                try credentials.remove(key)
            } catch {
                print("[CREDENTIALS] couldn't remove the retired \(key.displayName): \(error.localizedDescription)")
            }
        }
    }

    /// The app target supplies the on-screen overlay that draws `point_at` highlights.
    public static func production(annotationPresenter: AnnotationPresenting = NoAnnotationPresenter(),
                                  credentials: CredentialProvider = KeychainCredentialProvider(),
                                  voiceModelDirectory: URL? = nil,
                                  prepareBackup: () throws -> Void = { try ReleaseDataBackup().prepare() }) -> IvyAppEnvironment {
        // Demo mode (DemoMode): its own folder and settings, no API key, nothing of the owner's read or backed up.
        let demo = DemoMode.folder
        let credentials: CredentialProvider = demo == nil ? credentials : FixedCredentialProvider([:])
        if let demo {
            do { try DemoMode.seedIfEmpty(demo) } catch { print("[DEMO] couldn't seed \(demo.path): \(error.localizedDescription)") }
            if DemoMode.defaults.object(forKey: UserDefaultsSettingsStore.storageKey) == nil {
                do { try UserDefaultsSettingsStore(defaults: DemoMode.defaults).save(IvySettings(onboardingCompleted: true)) }
                catch { print("[DEMO] couldn't save demo settings: \(error.localizedDescription)") }
            }
        } else {
            do { try prepareBackup() }
            catch {
                // No existing store is opened: loading itself can migrate or quarantine data.
                // No push-to-talk: the convenience coordinator has no hotkey manager.
                let settings = IvySettings(persistConversationHistory: false, onboardingCompleted: true)
                let environment = IvyAppEnvironment(settingsStore: TemporarySettingsStore(settings),
                    credentials: credentials, conversationStore: TemporaryConversationStore()) { credentials, _ in
                    GeminiLiveVoiceCoordinator(credentials: credentials)
                }
                environment.brain.reportStorageNotice("The upgrade backup failed. Existing data is untouched; this session uses temporary history and settings. Quit Ivy, resolve the backup error and reopen to retry. " + error.localizedDescription)
                return environment
            }
        }
        let relay = ProactiveRelay()
        let desktopTasks = DesktopTaskRelay()
        let skills = SkillRelay()
        let memory = MemoryRelay()
        let workspaceScope = WorkspaceScope()
        let geometry = ScreenGeometryRelay()
        let annotations = annotationPresenter
        let deliverer = SystemProactiveDeliverer()
        // One store for chat and voice: a grant (an everyday action, or the owner's Always allow) applies to both.
        let trust = TrustStore(directory: TrustStore.defaultDirectory)
        let actionLog = ActionLog(directory: trust.directory) // voice's unasked runs list in Trust › Done too
        let environment = IvyAppEnvironment(
            settingsStore: UserDefaultsSettingsStore(defaults: DemoMode.defaults),
            credentials: credentials,
            conversationStore: FileConversationStore(),
            proactiveStore: FileProactiveStore(),
            proactiveDeliverer: deliverer,
            proactiveSignals: SystemProactiveSignals(),
            proactiveRelay: relay,
            desktopTaskRelay: desktopTasks,
            skillRelay: skills,
            routineStore: RoutineStore(directory: RoutineStore.defaultDirectory),
            personalizationStore: FilePersonalizationStore(),
            memoryStore: FileMemoryStore(),
            memoryRelay: memory,
            taskStore: FileTaskStore(),
            workspaceStore: FileWorkspaceStore(),
            workspaceScope: workspaceScope,
            screenGeometry: geometry,
            annotationPresenter: annotations,
            loginItem: demo == nil ? SystemLoginItem() : nil,
            trust: trust,
            actionLog: actionLog,
            voiceID: VoiceID(directory: VoiceID.defaultDirectory, embedder: LazySpeakerEmbedder(directory: voiceModelDirectory))
        ) { credentials, _ in
            GeminiLiveVoiceCoordinator(
                credentials: credentials,
                // The system instruction (same composed prompt as chat) is set at each session start: see init.
                hotkeyManager: SystemGlobalHotkeyManager(exclusive: true),
                // Always on: spoken commands ("Hey Ivy, goodbye") are read from the transcript. Whether
                // transcripts are *saved* is the brain's decision (it follows "Save conversations").
                transcribesAudio: true,
                silenceDurationMs: VoicePatience.normal.silenceDurationMs,
                toolRegistry: toolRegistry(relay: relay, memory: memory, byVoice: true, workspace: workspaceScope,
                                           geometry: geometry, presenter: annotations,
                                           mailReader: GeminiModelProvider(client: URLSessionGeminiClient(), credentials: credentials),
                                           desktopTasks: desktopTasks, skills: skills),
                trust: trust,
                actionLog: actionLog
            )
        }
        deliverer.onAction = { [weak environment] action, trigger, kind, body in
            environment?.proactive.handle(action, triggerID: trigger, kind: kind, body: body)
        }
        deliverer.activate()
        removeRetiredCredentials(from: credentials)
        return environment
    }

    /// Sleep ends a Live session cleanly (a pending approval is denied, never executed) and releases the
    /// microphone; waking resumes "Hey Ivy" if it is enabled but never restarts a Live session by itself.
    /// A locked screen pauses "Hey Ivy".
    public func handle(_ event: SystemEvent) async {
        switch event {
        case .willSleep:
            wakeWord.setSuspended(true, reason: "sleep")
            await liveCoordinator.stopSession()
        case .didWake:
            wakeWord.setSuspended(false, reason: "sleep")
            // Anything that came due while asleep is noticed now rather than at the next timer check.
            await proactive.tick()
        case .clockChanged:
            await proactive.tick()
        case .screenLocked:
            wakeWord.setSuspended(true, reason: "lock")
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

    /// A chat or voice approval card, or a plan, is waiting for the owner.
    public var hasPendingApproval: Bool {
        brain.pendingConfirmation != nil || liveCoordinator.pendingConfirmation != nil || tasks.run?.phase == .awaitingApproval
    }

    /// Whether the app should show the introduction at launch.
    public var needsOnboarding: Bool { !settings.settings.onboardingCompleted }

    /// "What am I looking at?" (Summon's Attach screen): captures the front window (never Ivy's, never an excluded app). During a voice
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

    /// Quit path: denies any pending approval, saves the conversation, and tears down
    /// Live (mic tap, socket, audio queue, hotkey) so nothing stale survives into the next launch.
    public func shutdown() async {
        tasks.cancel()
        brain.prepareForTermination()
        attachments.clear()
        proactive.stop()
        await wakeWord.shutdown()
        await liveCoordinator.shutdown()
    }
}
