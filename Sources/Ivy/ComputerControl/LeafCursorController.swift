import SwiftUI
import AppKit
import IvyCore

/// Shows where Ivy is about to act during desktop control: its own leaf, separate from the system pointer (which it
/// never moves or changes). The overlay is click-through, can't take focus, and is excluded from screen captures.
@MainActor
public final class LeafCursorController {
    static let pauseFade: Duration = .milliseconds(350)

    private(set) var state: LeafCursorState?
    private(set) var panel: TargetHighlightOverlayPanel?
    private var host: NSHostingView<LeafCursorView>?
    private var screen: CGRect?
    private var fadeOut: Task<Void, Never>?
    private let screens: () -> [CGRect]
    private let reduceMotion: () -> Bool
    private let now: () -> Date

    public init(
        screens: @escaping () -> [CGRect] = { NSScreen.screens.map(\.frame) },
        reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
        now: @escaping () -> Date = { Date() }
    ) {
        self.screens = screens
        self.reduceMotion = reduceMotion
        self.now = now
    }

    /// Following Ivy's actions. A paused leaf is fading out and counts as hidden.
    var isShowing: Bool { state.map { !$0.isPaused } ?? false }

    /// Whether the leaf's timeline is running: never while hidden, paused, or with Reduce Motion on.
    var isAnimating: Bool { LeafCursorView.isTimelineRunning(host?.rootView.state, reduceMotion: reduceMotion()) }

    /// The overlay's window, which a click's hit-test looks past.
    var windowNumber: Int? { panel?.windowNumber }

    /// Moves the tip to a global point (top-left of the main display, y down): a glide on the same display, a fade-in
    /// on another or after a pause, a jump with Reduce Motion. A point on no display hides the leaf.
    func move(to point: CGPoint) {
        guard let placement = LeafCursorPlacement(point: point, screens: screens()) else {
            hide()
            return
        }
        fadeOut?.cancel()
        let date = now()
        var origin: CGPoint?
        if let state, !state.isPaused, screen == placement.screen, !reduceMotion() {
            origin = state.pose(at: date, reduceMotion: false).tip // from wherever a glide in progress has got to
        }
        state = LeafCursorState(hotspot: placement.hotspot, origin: origin, movedAt: date)
        let panel = panel ?? makePanel()
        if screen != placement.screen {
            panel.setFrame(placement.screen, display: false)
            screen = placement.screen
        }
        render()
        panel.alphaValue = 1
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// A pulse at the tip after a click, a settle after typing. Nothing while hidden or paused.
    func mark(_ kind: ComputerControlActionKind) {
        guard var state, !state.isPaused, let mark = LeafCursorMark(kind) else { return }
        state.mark = mark
        state.markedAt = now()
        self.state = state
        render()
    }

    /// The leaf stops still, dims and fades away; it comes back at the next action's target.
    func pause() {
        guard var state, !state.isPaused else { return }
        state.isPaused = true
        self.state = state
        render()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            panel?.animator().alphaValue = 0
        }
        fadeOut = Task { [weak self] in
            try? await Task.sleep(for: Self.pauseFade)
            guard !Task.isCancelled, let self, self.state?.isPaused == true else { return }
            self.hide()
        }
    }

    /// Off screen, with no timeline: a hidden leaf costs nothing.
    func hide() {
        fadeOut?.cancel()
        fadeOut = nil
        state = nil
        render()
        panel?.orderOut(nil)
    }

    private func render() {
        host?.rootView = LeafCursorView(state: state)
    }

    private func makePanel() -> TargetHighlightOverlayPanel {
        let panel = TargetHighlightOverlayPanel(contentRect: screens().first ?? .zero)
        // Kept out of every capture: the model must never see Ivy's leaf as part of the app it is controlling.
        panel.sharingType = .none
        CaptureExclusion.exclude(CGWindowID(panel.windowNumber))
        let host = NSHostingView(rootView: LeafCursorView(state: nil))
        panel.contentView = host
        self.panel = panel
        self.host = host
        return panel
    }
}
