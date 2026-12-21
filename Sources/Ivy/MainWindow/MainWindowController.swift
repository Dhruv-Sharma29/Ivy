import AppKit
import SwiftUI
import Combine
import IvyCore

/// Routes hotkeys, the companion and notifications to the same native SwiftUI window.
@MainActor
final class MainWindowController: ObservableObject {
    static var shared: MainWindowController?
    var openWindow: (() -> Void)?
    private var promptSubscription: AnyCancellable?
    private var approvalSubscription: AnyCancellable?
    private var activityModel: ActivityModel?
    private var windowCloseSubscription: AnyCancellable?
    private var windowVisibleSubscription: AnyCancellable?
    private weak var window: NSWindow?
    private let onBackground: () -> Void
    private let activationPolicy: WindowActivationPolicy?
    @Published private(set) var isWorkingInBackground = false
    /// Set when the owner opens Activity (Review…, the approval row, the menu); a new voice approval clears it, so
    /// that approval stays on the companion's card until they ask to see it here.
    @Published private(set) var ownerOpenedActivity = false
    /// Whether the companion is on screen to show approvals. Installed by `observeApprovals`.
    var companionOn: @MainActor () -> Bool = { false }
    /// Speaks each new approval with VoiceOver, whichever surface shows it. Replaced in tests.
    var announce: @MainActor (String) -> Void = MainWindowController.postAnnouncement
    /// VoiceOver and Full Keyboard Access, read when an approval arrives. Replaced in tests.
    var assistiveTechnology: @MainActor () -> (voiceOver: Bool, fullKeyboardAccess: Bool) = {
        (NSWorkspace.shared.isVoiceOverEnabled, NSApp.isFullKeyboardAccessEnabled)
    }

    init(proactive: ProactiveEngine, startsInBackground: Bool = false, activationPolicy: WindowActivationPolicy? = nil,
         onBackground: @escaping () -> Void) {
        self.onBackground = onBackground
        self.activationPolicy = activationPolicy
        self.isWorkingInBackground = startsInBackground
        promptSubscription = proactive.$pendingPrompt
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !self.isWorkingInBackground else { return }
                self.show()
            }
    }

    /// Track only the workspace; Settings, Summon and the companion are independent windows.
    func register(window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        // AppKit emits this on the main thread. Switch mode before SwiftUI dismisses window sheets.
        windowCloseSubscription = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak self] _ in self?.enterBackground() }
        // macOS 14 lacks suppressed scene launch; hide its automatically created workspace.
        if isWorkingInBackground {
            window.orderOut(nil)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                if self.isWorkingInBackground { window.orderOut(nil) }
                self.observeReopening(of: window)
            }
        } else {
            observeReopening(of: window)
        }
    }

    /// The Window menu reopens a closed Activity without `show()`; a window on screen is not in the background.
    /// Observed only once launch has hidden the automatic window, so that hiding can't count as a reopen.
    private func observeReopening(of window: NSWindow) {
        windowVisibleSubscription = NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
            .sink { [weak self, weak window] _ in if window?.isVisible == true { self?.didReopen() } }
    }

    /// Hide UI without destroying its drafts or cancelling app-owned voice/chat/task work.
    func workInBackground() {
        enterBackground()
        window?.orderOut(nil)
    }

    private func enterBackground() {
        isWorkingInBackground = true
        activationPolicy?.closed(.activity)
        onBackground()
    }

    private func didReopen() {
        guard isWorkingInBackground else { return }
        isWorkingInBackground = false
        activationPolicy?.opened(.activity)
    }

    /// A voice approval the companion's card can answer in full is answered there. Activity shows it only when the
    /// owner opened Activity since it arrived, when VoiceOver or Full Keyboard Access needs a window, when the
    /// companion is off, or when the compact card can't show it in full.
    func showsSheet(forLive request: ConfirmationRequest) -> Bool {
        let assistive = assistiveTechnology()
        return ownerOpenedActivity || !companionOn() || assistive.voiceOver || assistive.fullKeyboardAccess
            || !ConfirmationCardView.canApprove(request, compact: true)
    }

    func show() {
        ownerOpenedActivity = true
        isWorkingInBackground = false
        activationPolicy?.opened(.activity)
        openWindow?()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// One Activity model for the window and the menu bar.
    func activity(for environment: IvyAppEnvironment) -> ActivityModel {
        if let activityModel { return activityModel }
        let model = ActivityModel(environment: environment, onShow: { [weak self] in self?.show() })
        activityModel = model
        return model
    }

    /// Activity comes forward when a new approval arrives. If the user is in another app and the request came from
    /// voice, or Activity is hidden, the companion's compact card is the surface instead and focus stays put. With
    /// "Show Ivy on screen" off there is no companion, so Activity always comes forward. So it does with VoiceOver or
    /// Full Keyboard Access on: the floating card never takes focus, so they couldn't reach it.
    nonisolated static func bringsForward(isLive: Bool, isWorkingInBackground: Bool, appIsActive: Bool,
                                          companionVisible: Bool, voiceOver: Bool = false,
                                          fullKeyboardAccess: Bool = false) -> Bool {
        // A voice approval goes to the companion's card even while Ivy is the active app.
        (appIsActive && !isLive) || !companionVisible || voiceOver || fullKeyboardAccess || !(isLive || isWorkingInBackground)
    }

    /// Runs once per request or plan. The announcement goes first, so it is spoken even when focus stays put.
    func approvalArrived(isLive: Bool, appIsActive: Bool, companionVisible: Bool, reason: String = "") {
        announce(Self.announcement(reason))
        if isLive { ownerOpenedActivity = false }
        let assistive = assistiveTechnology()
        guard Self.bringsForward(isLive: isLive, isWorkingInBackground: isWorkingInBackground,
                                 appIsActive: appIsActive, companionVisible: companionVisible,
                                 voiceOver: assistive.voiceOver, fullKeyboardAccess: assistive.fullKeyboardAccess) else { return }
        show()
    }

    nonisolated static func announcement(_ reason: String) -> String {
        reason.isEmpty ? "Ivy needs your approval." : "Ivy needs your approval: \(reason)"
    }

    static func postAnnouncement(_ text: String) {
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// The same chat and voice requests the companion shows (`CompanionApproval.pending`), and every plan waiting
    /// for its OK (typed in Summon or Activity, never voice), each one once.
    func observeApprovals(environment: IvyAppEnvironment,
                          isAppActive: @escaping @MainActor () -> Bool = { NSApp.isActive }) {
        let requests = environment.brain.$pendingConfirmation.combineLatest(environment.liveCoordinator.$pendingConfirmation)
            .map { CompanionApproval.pending(chat: $0, live: $1) }
            .removeDuplicates()
            .compactMap { $0.map { (isLive: $0.isLive, reason: $0.request.companionReason) } }
        let plans = environment.tasks.$run
            .map { run in run?.phase == .awaitingApproval ? run.map { ($0.id, $0.goal) } : nil }
            .removeDuplicates { $0?.0 == $1?.0 }
            .compactMap { $0 }
            .map { (isLive: false, reason: ActivityModel.planReason($0.1)) }
        companionOn = { [settings = environment.settings] in settings.settings.companionEnabled }
        approvalSubscription = requests.merge(with: plans)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, settings = environment.settings] arrival in
                self?.approvalArrived(isLive: arrival.isLive, appIsActive: isAppActive(),
                                      companionVisible: settings.settings.companionEnabled, reason: arrival.reason)
            }
    }
}

/// Installs the scene's native open action for routes that originate outside SwiftUI.
struct IvyWindowRoot: View {
    let environment: IvyAppEnvironment
    @ObservedObject var windowController: MainWindowController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ActivityView(model: windowController.activity(for: environment), windowController: windowController)
        .background(WorkspaceWindowReader { windowController.register(window: $0) })
        .onAppear {
            windowController.openWindow = { openWindow(id: "main") }
            environment.router.mainWindowDidOpen()
        }
        .onDisappear { environment.router.mainWindowDidClose() }
    }
}

/// SwiftUI owns the workspace window/delegate; this noninteractive view only reports its identity.
struct WorkspaceWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> WorkspaceWindowSurface {
        let view = WorkspaceWindowSurface()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: WorkspaceWindowSurface, context: Context) {
        view.onWindow = onWindow
        if let window = view.window { onWindow(window) }
    }
}

@MainActor
final class WorkspaceWindowSurface: NSView {
    var onWindow: ((NSWindow) -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { onWindow?(window) }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
