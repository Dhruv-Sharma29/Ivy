import AppKit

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
    private let apply: (NSApplication.ActivationPolicy) -> Void

    init(apply: @escaping (NSApplication.ActivationPolicy) -> Void) {
        self.apply = apply
    }

    var policy: NSApplication.ActivationPolicy { openWindows.isEmpty ? .accessory : .regular }

    func opened(_ window: Window) { update { openWindows.insert(window) } }
    func closed(_ window: Window) { update { openWindows.remove(window) } }

    /// Applies only a real change, so repeated opens and closes don't flicker the Dock.
    private func update(_ change: () -> Void) {
        let before = policy
        change()
        if policy != before { apply(policy) }
    }
}
