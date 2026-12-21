import SwiftUI
import AppKit
import IvyCore

// MARK: - Non-Activating Panels

/// Non-activating floating panel that hosts the computer control progress and controls.
public final class ComputerControlFloatingPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
}

/// Click-through overlay panel for visual target highlights. Never intercepts mouse events.
public final class TargetHighlightOverlayPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
}

// MARK: - SwiftUI Views

/// Visual highlight indicating the current accessibility target or click point.
public struct TargetHighlightView: View {
    public let frameRect: CGRect?
    public let point: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(frameRect: CGRect? = nil, point: CGPoint? = nil) {
        self.frameRect = frameRect
        self.point = point
    }

    public var body: some View {
        ZStack {
            if let frameRect {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(IvyTheme.ivy, lineWidth: 2)
                    .background(IvyTheme.ivy.opacity(0.12))
                    .frame(width: max(frameRect.width, 24), height: max(frameRect.height, 24))
                    .position(x: frameRect.midX, y: frameRect.midY)
            } else if let point {
                Circle()
                    .stroke(IvyTheme.ivy, lineWidth: 2)
                    .background(Circle().fill(IvyTheme.ivy.opacity(0.2)))
                    .frame(width: 28, height: 28)
                    .position(x: point.x, y: point.y)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Which display a global target (top-left of the primary display, y down) is on, and that display's top-left in the
/// same coordinates, to subtract before drawing. AppKit screen frames are bottom-left based; the first is the primary.
struct HighlightPlacement: Equatable {
    let screenIndex: Int
    let origin: CGPoint

    init?(target: CGPoint, screenFrames: [CGRect]) {
        guard let primary = screenFrames.first else { return nil }
        let topLeft = screenFrames.map { CGPoint(x: $0.minX, y: primary.maxY - $0.maxY) }
        let index = screenFrames.indices.first { i in
            CGRect(origin: topLeft[i], size: screenFrames[i].size).contains(target)
        } ?? 0
        screenIndex = index
        origin = topLeft[index]
    }
}

/// Compact non-activating control bar displaying current action, target app, step count, and Stop/Pause controls.
public struct ComputerControlPanelView: View {
    public let statusText: String
    public let targetAppName: String
    public let stepCount: Int
    public let maxSteps: Int
    public let isPaused: Bool
    public let pauseReason: ComputerControlPauseReason?
    public let onPause: () -> Void
    public let onResume: () -> Void
    public let onStop: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(
        statusText: String,
        targetAppName: String,
        stepCount: Int,
        maxSteps: Int = 20,
        isPaused: Bool,
        pauseReason: ComputerControlPauseReason? = nil,
        onPause: @escaping () -> Void,
        onResume: @escaping () -> Void,
        onStop: @escaping () -> Void
    ) {
        self.statusText = statusText
        self.targetAppName = targetAppName
        self.stepCount = stepCount
        self.maxSteps = maxSteps
        self.isPaused = isPaused
        self.pauseReason = pauseReason
        self.onPause = onPause
        self.onResume = onResume
        self.onStop = onStop
    }

    public var body: some View {
        HStack(spacing: 12) {
            // App badge & status
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(IvyTheme.ivy)
                    Text(targetAppName)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.primary)

                    Text("Step \(stepCount)/\(maxSteps)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                }

                Text(statusDescription)
                    .font(.system(size: 12))
                    .foregroundStyle(isPaused ? IvyTheme.attention : .primary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            // Pause / Resume Button
            Button(action: isPaused ? onResume : onPause) {
                Label(isPaused ? "Resume" : "Pause", systemImage: isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel(isPaused ? "Resume Computer Control" : "Pause Computer Control")

            // Stop Button (Always labeled and accessible)
            Button(action: onStop) {
                Label("Stop", systemImage: "stop.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.borderedProminent)
            .tint(IvyTheme.dangerRed)
            .controlSize(.small)
            .keyboardShortcut(.escape, modifiers: [])
            .accessibilityLabel("Stop Computer Control")
            .accessibilityHint("Cancels autonomous control immediately. From any app: press Escape twice, or Control Option Command Period.")
            .help("Stop (from any app: Esc twice, or ⌃⌥⌘.)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minWidth: 320, maxWidth: 420)
        .ivyGlass(cornerRadius: 14)
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Computer Control Panel")
    }

    private var statusDescription: String {
        if isPaused {
            if let reason = pauseReason {
                return "Paused: \(reason.rawValue)"
            }
            return "Paused"
        }
        return statusText
    }
}

// MARK: - Controller

/// Coordinates presentation and positioning of the floating control panel and target highlights.
@MainActor
public final class ComputerControlPanelController: ObservableObject {
    @Published public private(set) var feedbackState: ComputerControlFeedbackState
    private let session: ComputerControlSession
    private let takeoverMonitor: PhysicalTakeoverMonitoring
    private let stopHotkey: GlobalHotkeyManaging
    private var escapeMonitors: [Any] = []
    private var lastEscape: Date?
    /// Two of the user's Escape presses this close together stop control from any app.
    static let doubleEscapeWindow: TimeInterval = 0.6
    private var panelWindow: ComputerControlFloatingPanel?
    private var highlightWindow: TargetHighlightOverlayPanel?
    /// Ivy's own leaf pointer, at each action's target from before its approval card until the input is sent.
    let cursor: LeafCursorController
    /// Set by the app so the panel's Stop ends the whole task (denying any open approval card) and its Resume
    /// continues the paused task. Without them the buttons act on the session alone.
    public var onStop: (@MainActor () -> Void)?
    public var onResume: (@MainActor () -> Void)?
    /// Set by the app so Pause and a takeover pause the whole task (denying a waiting approval card), which Resume
    /// can then continue. Without it they pause the session alone.
    public var onPause: (@MainActor (ComputerControlPauseReason) -> Void)?

    public init(
        session: ComputerControlSession,
        takeoverMonitor: PhysicalTakeoverMonitoring = SystemPhysicalTakeoverMonitor(),
        stopHotkey: GlobalHotkeyManaging = SystemGlobalHotkeyManager(),
        cursor: LeafCursorController = LeafCursorController()
    ) {
        self.session = session
        self.takeoverMonitor = takeoverMonitor
        self.stopHotkey = stopHotkey
        self.cursor = cursor
        // Ivy's own clicks and keystrokes reach the global monitor too; without this they read as a takeover.
        session.setSyntheticInputHandler { takeoverMonitor.notifySyntheticEvent() }
        self.feedbackState = ComputerControlFeedbackState(
            statusText: "Initializing...",
            targetAppName: session.state.currentScope?.bundleIdentifier ?? "Application"
        )
        // The full-screen highlight is click-through, but it must not be what a click's hit-test finds. Clearing the
        // target (not just hiding) keeps a later status update from drawing it again before the input lands.
        session.setBeforePointerInputHandler { [weak self] in await self?.clearTarget() }
    }

    var isHighlightVisible: Bool { highlightWindow != nil }

    deinit {
        // Safe background cleanup
    }

    /// Shows the control panel and starts physical takeover monitoring.
    public func show(initialStatus: String = "Starting control session...") {
        let appName = session.state.currentScope?.bundleIdentifier ?? "Application"
        feedbackState = ComputerControlFeedbackState(
            statusText: initialStatus,
            targetAppName: appName,
            stepCount: 1,
            maxSteps: 20,
            isPaused: false
        )

        let window = panelWindow ?? makePanelWindow()
        window.contentView = NSHostingView(rootView: makePanelRootView())
        positionPanel(window)
        window.orderFrontRegardless()

        // Start physical takeover monitoring
        // Armed for the whole session, but only counted while Ivy is posting an approved action's input: clicks in
        // other apps while a card waits, or while Ivy observes and decides, are the user's and pause nothing.
        let session = session
        takeoverMonitor.startMonitoring { [weak self] reason in
            guard session.isDeliveringInput else { return }
            Task { @MainActor [weak self] in
                self?.handleTakeover(reason: reason)
            }
        }
        armStopKeys()
    }

    /// The ways to stop from any app, armed only while the panel is up: ⌃⌥⌘. and Escape twice.
    private func armStopKeys() {
        if !stopHotkey.isRegistered {
            do {
                try stopHotkey.register(shortcut: .desktopStop, onKeyDown: { [weak self] in
                    Task { @MainActor [weak self] in self?.requestStop() }
                }, onKeyUp: {})
            } catch {
                // Escape twice and the panel's Stop still work; the combination may belong to another app.
                print("[DESKTOP] stop shortcut unavailable: \(error)")
            }
        }
        guard escapeMonitors.isEmpty else { return }
        let onEscape: @MainActor (NSEvent) -> Void = { [weak self] event in
            guard event.keyCode == 53 else { return } // kVK_Escape
            let tag = event.cgEvent?.getIntegerValueField(.eventSourceUserData)
            self?.handleEscape(at: Date(), synthetic: tag == SystemComputerInputDriver.syntheticEventTag)
        }
        // Global: Escape in any other app (needs Accessibility, which desktop control already has). Local: in Ivy's own windows.
        escapeMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in MainActor.assumeIsolated { onEscape(event) } },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in onEscape(event); return event },
        ].compactMap { $0 }
    }

    private func disarmStopKeys() {
        stopHotkey.unregister()
        escapeMonitors.forEach(NSEvent.removeMonitor)
        escapeMonitors = []
        lastEscape = nil
    }

    /// The user's second Escape within the window stops the task; Ivy's own Escape presses never count.
    func handleEscape(at now: Date, synthetic: Bool) {
        guard !synthetic else { return }
        if let last = lastEscape, now.timeIntervalSince(last) <= Self.doubleEscapeWindow {
            lastEscape = nil
            requestStop()
        } else {
            lastEscape = now
        }
    }

    /// Updates status copy and target coordinates.
    public func update(status: String, targetFrame: CGRect? = nil, targetPoint: CGPoint? = nil, step: Int? = nil) {
        feedbackState.statusText = status
        if let targetFrame { feedbackState.targetFrame = targetFrame }
        if let targetPoint { feedbackState.targetPoint = targetPoint }
        if let step { feedbackState.stepCount = step }

        panelWindow?.contentView = NSHostingView(rootView: makePanelRootView())
        updateHighlightOverlay()
    }

    /// Pauses control and displays pause reason in the panel.
    public func pause(reason: ComputerControlPauseReason) {
        session.pause(reason: reason)
        feedbackState.isPaused = true
        feedbackState.pauseReason = reason
        panelWindow?.contentView = NSHostingView(rootView: makePanelRootView())
        cursor.pause()
        hideHighlight()
    }

    /// Resumes control.
    public func resume() {
        let resumeResult = session.resume()
        if case .success = resumeResult {
            feedbackState.isPaused = false
            feedbackState.pauseReason = nil
            feedbackState.statusText = "Resumed control"
            panelWindow?.contentView = NSHostingView(rootView: makePanelRootView())
        }
    }

    /// Stops control and closes overlays.
    public func stop(reason: String = "User stopped") {
        takeoverMonitor.stopMonitoring()
        session.stop(reason: reason)
        hide()
    }

    /// Hides all windows.
    public func hide() {
        takeoverMonitor.stopMonitoring()
        disarmStopKeys()
        cursor.hide()
        hideHighlight()
        panelWindow?.orderOut(nil)
        panelWindow = nil
    }

    /// The panel's Stop button: ends the whole task when the app routed it there.
    func requestStop() {
        if let onStop { onStop() } else { stop(reason: "Stopped from control panel") }
    }

    /// The panel's Resume button: continues the paused task when the app routed it there.
    func requestResume() {
        if let onResume { onResume() } else { resume() }
    }

    public func handleTakeover(reason: ComputerControlPauseReason) {
        requestPause(reason)
    }

    /// The panel's Pause and a takeover: pause the task when the app routed it there.
    func requestPause(_ reason: ComputerControlPauseReason) {
        if let onPause { onPause(reason) } else { pause(reason: reason) }
    }

    private func makePanelRootView() -> some View {
        ComputerControlPanelView(
            statusText: feedbackState.statusText,
            targetAppName: feedbackState.targetAppName,
            stepCount: feedbackState.stepCount,
            maxSteps: feedbackState.maxSteps,
            isPaused: feedbackState.isPaused,
            pauseReason: feedbackState.pauseReason,
            onPause: { [weak self] in self?.requestPause(.userRequested) },
            onResume: { [weak self] in self?.requestResume() },
            onStop: { [weak self] in self?.requestStop() }
        )
    }

    private func makePanelWindow() -> ComputerControlFloatingPanel {
        let panel = ComputerControlFloatingPanel(contentRect: CGRect(x: 100, y: 100, width: 360, height: 60))
        panelWindow = panel
        return panel
    }

    private func positionPanel(_ window: NSPanel) {
        guard let screen = NSScreen.main else { return }
        let visibleFrame = screen.visibleFrame
        let panelWidth: CGFloat = 380
        let panelHeight: CGFloat = 58
        // Position at top center of main display, comfortably below menu bar
        let x = visibleFrame.midX - (panelWidth / 2)
        let y = visibleFrame.maxY - panelHeight - 16
        window.setFrame(CGRect(x: x, y: y, width: panelWidth, height: panelHeight), display: true)
    }

    private func updateHighlightOverlay() {
        guard let target = feedbackState.targetFrame.map({ CGPoint(x: $0.midX, y: $0.midY) }) ?? feedbackState.targetPoint else {
            hideHighlight()
            return
        }
        // The target is in global coordinates (top-left of the primary display, y down); cover the display it's on.
        let frames = NSScreen.screens.map(\.frame)
        guard let placement = HighlightPlacement(target: target, screenFrames: frames) else { return }
        let screenFrame = frames[placement.screenIndex]
        let window = highlightWindow ?? TargetHighlightOverlayPanel(contentRect: screenFrame)
        highlightWindow = window
        window.setFrame(screenFrame, display: false)
        window.contentView = NSHostingView(
            rootView: TargetHighlightView(frameRect: feedbackState.targetFrame.map { $0.offsetBy(dx: -placement.origin.x, dy: -placement.origin.y) },
                                          point: feedbackState.targetPoint.map { CGPoint(x: $0.x - placement.origin.x, y: $0.y - placement.origin.y) })
        )
        if !window.isVisible {
            window.orderFrontRegardless()
        }
        syncClickThrough()
    }

    private func hideHighlight() {
        highlightWindow?.orderOut(nil)
        highlightWindow = nil
        syncClickThrough()
    }

    /// Ivy's overlays that clicks pass through, so the hit-test looks past them: the highlight and the leaf cursor.
    private func syncClickThrough() {
        session.setClickThroughWindowNumbers(Set([highlightWindow?.windowNumber, cursor.windowNumber].compactMap { $0 }))
    }
}

extension ComputerControlPanelController: ComputerControlFeedbackManaging {
    /// The first status of a session shows the panel, so Stop is visible before any action runs.
    public func updateStatus(_ status: String) {
        if panelWindow == nil {
            show(initialStatus: status)
        } else {
            update(status: status)
        }
    }

    public func updateTarget(element: UIElementSnapshot?, point: CGPoint?) {
        // Only an approved, running session shows the leaf; it stays on the target while the approval card waits.
        if let point, session.state.isActive {
            cursor.move(to: point)
        }
        update(status: feedbackState.statusText, targetFrame: element?.frame, targetPoint: point)
    }

    public func clearTarget() {
        feedbackState.targetFrame = nil
        feedbackState.targetPoint = nil
        hideHighlight()
    }

    public func didSendInput(_ kind: ComputerControlActionKind) {
        cursor.mark(kind)
    }

    public func stop() {
        stop(reason: "Stopped from control panel")
    }
}
