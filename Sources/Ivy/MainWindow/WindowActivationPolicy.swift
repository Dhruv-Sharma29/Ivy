import AppKit
import Combine

/// Ivy lives in the menu bar (`.accessory`), which also hides its own menus. While Activity or Trust is open it is a
/// regular app, with a Dock icon and its File, Edit, View, Conversation, Task and Workspace menus; closing the last of
/// them puts it back in the menu bar.
@MainActor
final class WindowActivationPolicy {
    enum Window: Hashable { case activity, trust }

    static let shared = WindowActivationPolicy { policy in
        NSApp.setActivationPolicy(policy)
        // The menu bar shows the new menus only once Ivy is active again.
        if policy == .regular { NSApp.activate() }
    }

    private(set) var openWindows: Set<Window> = []
    private var observed: [Window: (window: ObjectIdentifier, observers: [AnyCancellable])] = [:]
    private let apply: (NSApplication.ActivationPolicy) -> Void

    init(apply: @escaping (NSApplication.ActivationPolicy) -> Void) {
        self.apply = apply
    }

    var policy: NSApplication.ActivationPolicy { openWindows.isEmpty ? .accessory : .regular }

    func opened(_ window: Window) { update { openWindows.insert(window) } }
    func closed(_ window: Window) { update { openWindows.remove(window) } }

    /// Follows the window itself: SwiftUI's onAppear/onDisappear don't fire when a `Window` scene closes or reopens
    /// (from the Window menu, say), so closing is AppKit's will-close and reopening is the window coming on screen.
    /// Not becoming key: an app macOS declines to activate shows the window without making it key.
    func track(_ nsWindow: NSWindow, as window: Window) {
        guard observed[window]?.window != ObjectIdentifier(nsWindow) else { return }
        let center = NotificationCenter.default
        observed[window] = (ObjectIdentifier(nsWindow), [
            center.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: nsWindow)
                .sink { [weak self, weak nsWindow] _ in if nsWindow?.isVisible == true { self?.opened(window) } },
            center.publisher(for: NSWindow.willCloseNotification, object: nsWindow).sink { [weak self] _ in self?.closed(window) },
        ])
    }

    /// Applies only a real change, so repeated opens and closes don't flicker the Dock.
    private func update(_ change: () -> Void) {
        let before = policy
        change()
        if policy != before { apply(policy) }
    }
}
