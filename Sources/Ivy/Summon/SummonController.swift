import AppKit
import Combine
import SwiftUI
import IvyCore

/// A borderless panel that takes keyboard focus without activating Ivy, like Spotlight.
private final class SummonPanel: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// Esc, when the text field doesn't take it first.
    override func cancelOperation(_ sender: Any?) { onCancel() }
}

/// Summon (docs/design/UI-V2.md, "2. Summon"): tap the voice shortcut, or choose Summon in the menu, to type to Ivy.
/// A floating, non-activating panel (HIG `panels.md`): no minimize button, centred in the upper third of the screen
/// with the pointer, and hidden on Esc, when it loses focus and when Ivy becomes inactive. Sending goes through the
/// brain as the composer does; approvals stay in Activity and the companion.
@MainActor
final class SummonController: NSObject, NSWindowDelegate {
    static let width: CGFloat = 560
    let environment: IvyAppEnvironment
    /// The draft, `/agent`, `/desktop` and the chat safety checks, shared with nothing else.
    let session: CommandBarSession
    private let activity: ActivityModel
    private let screenFrame: @MainActor () -> CGRect?
    private(set) var panel: NSPanel?
    private var deactivation: AnyCancellable?

    init(environment: IvyAppEnvironment, activity: ActivityModel,
         screenFrame: @escaping @MainActor () -> CGRect? = SummonController.activeScreenFrame) {
        self.environment = environment
        self.activity = activity
        self.screenFrame = screenFrame
        session = CommandBarSession(brain: environment.brain, tray: environment.attachments, tasks: environment.tasks,
                                    live: environment.liveCoordinator)
        super.init()
        environment.liveCoordinator.onPushToTalkTap = { [weak self] in self?.show() }
        environment.onScreenHelp = { [weak self] in self?.takeSuggestedPrompt() }
        deactivation = NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in self?.hide() }
    }

    var isVisible: Bool { panel?.isVisible == true }

    func show() {
        let panel = self.panel ?? makePanel()
        // A fresh view puts the cursor back in the field; the draft lives in the session.
        panel.contentView = NSHostingView(rootView: SummonView(summon: self) { [weak self] in self?.fitContent($0) })
        if let visible = screenFrame() {
            panel.setFrameOrigin(Self.origin(for: panel.frame.size, in: visible))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        panel?.orderOut(nil)
    }

    /// Clicking elsewhere hides it.
    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    // MARK: - Actions

    /// Return. `/agent` starts a task and opens it in Activity, where its plan is approved.
    func send() async {
        let plansTask = session.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("/agent ")
        guard await session.send(), plansTask else { return }
        openActivity { [environment] in $0.showTask(environment.tasks.run?.id) }
    }

    /// While Ivy works, an approval waits or a task runs, there is nothing to attach to. During voice the window
    /// goes to the voice session instead.
    var canAttachScreen: Bool {
        guard !environment.brain.isThinking, !environment.attachments.isWorking else { return false }
        return session.blocked == nil || (environment.liveCoordinator.state.isLive && !hasPendingApproval)
    }

    /// The screen-help path: the front window (never Ivy's, never an excluded app, secrets masked), with the usual
    /// Screen Recording permission flow in the attachment bar.
    func attachScreen() async {
        guard canAttachScreen else { return }
        await environment.handleScreenHelp()
    }

    /// Screen help suggests its question; it goes into an empty field and is never sent for the user.
    func takeSuggestedPrompt() {
        guard let prompt = environment.attachments.suggestedPrompt else { return }
        environment.attachments.suggestedPrompt = nil
        if session.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { session.text = prompt }
    }

    func toggleVoice() async {
        let live = environment.liveCoordinator
        if live.state.isLive {
            await live.stopSession()
        } else {
            await live.startSession()
        }
    }

    var hasPendingApproval: Bool {
        environment.brain.pendingConfirmation != nil || environment.liveCoordinator.pendingConfirmation != nil
            || environment.tasks.run?.phase == .awaitingApproval
    }

    /// The reply line opens its conversation.
    func openReply() {
        openActivity { $0.showCurrentConversation() }
    }

    /// "Approval waiting in Ivy" opens Activity, where the approval is a sheet.
    func openApproval() {
        openActivity { $0.selection = .approval }
    }

    private func openActivity(_ select: (ActivityModel) -> Void) {
        hide()
        select(activity)
        activity.onShow()
    }

    // MARK: - Panel

    private func makePanel() -> NSPanel {
        let panel = SummonPanel(contentRect: CGRect(x: 0, y: 0, width: Self.width, height: 60),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Summon Ivy"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hidesOnDeactivate = false // Ivy is usually inactive while this is key; deactivation is observed instead.
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.onCancel = { [weak self] in self?.hide() }
        panel.delegate = self
        self.panel = panel
        return panel
    }

    private func fitContent(_ height: CGFloat) {
        guard let panel else { return }
        let limit = (panel.screen?.visibleFrame.height ?? 600) - 24
        let frame = Self.fittedFrame(panel.frame, contentHeight: height, maximumHeight: limit)
        if abs(frame.height - panel.frame.height) > 1 { panel.setFrame(frame, display: true) }
    }

    /// Keep the top edge still when attachments or a line below the field make the panel taller.
    static func fittedFrame(_ frame: CGRect, contentHeight: CGFloat, maximumHeight: CGFloat) -> CGRect {
        guard contentHeight.isFinite, contentHeight > 0, maximumHeight.isFinite, maximumHeight >= 44 else { return frame }
        let height = min(maximumHeight, max(44, contentHeight.rounded(.up)))
        return CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
    }

    /// Centred across the screen, with its middle in the middle of the screen's upper third.
    static func origin(for size: CGSize, in visible: CGRect) -> CGPoint {
        CGPoint(x: (visible.midX - size.width / 2).rounded(), y: (visible.maxY - visible.height / 6 - size.height / 2).rounded())
    }

    /// The screen with the pointer: where the owner is looking.
    static func activeScreenFrame() -> CGRect? {
        let pointer = NSEvent.mouseLocation
        return (NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main)?.visibleFrame
    }
}
