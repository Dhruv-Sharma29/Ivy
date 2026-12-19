import Foundation
import CoreGraphics

/// Result of verifying the real-world outcome of an executed computer control action.
public enum ActionVerificationResult: Error, LocalizedError, Equatable, Sendable {
    /// Expected change was observed in the UI.
    case verified(explanation: String)
    /// UI state is demonstrably unchanged (safe to ask user to retry).
    case unchanged(explanation: String)
    /// Outcome is uncertain; state may have partially or asynchronously changed.
    case uncertain(explanation: String)
    /// Target element or window moved, closed, or became invalid.
    case targetInvalidated(reason: String)

    public var isVerified: Bool {
        if case .verified = self { return true }
        return false
    }

    public var errorDescription: String? {
        switch self {
        case .verified(let msg): return msg
        case .unchanged(let msg): return msg
        case .uncertain(let msg): return msg
        case .targetInvalidated(let msg): return msg
        }
    }
}

/// Helper classifying whether an action is irreversible or state-altering, prohibiting blind automatic retries.
public enum IrreversibleActionClassifier {
    private static let sensitiveKeyCodes: Set<String> = [
        "return", "enter", "space", "delete", "backspace", "escape"
    ]

    private static let sensitiveKeywords: Set<String> = [
        "submit", "send", "buy", "pay", "purchase", "delete", "remove",
        "confirm", "apply", "save", "order", "install", "publish", "post"
    ]

    /// Determines if an action carries irreversible side-effects that must never be auto-retried after uncertain timeouts.
    public static func isIrreversible(action: ComputerControlAction, targetElement: UIElementSnapshot?) -> Bool {
        switch action.kind {
        case .key:
            if let key = action.text?.lowercased(), sensitiveKeyCodes.contains(key) {
                return true
            }
            return false
        case .type:
            // Typing into a field alters document/field state
            return true
        case .click:
            if let title = targetElement?.title?.lowercased() {
                for kw in sensitiveKeywords {
                    if title.contains(kw) { return true }
                }
            }
            return false
        case .drag, .scroll, .move, .observe:
            return false
        }
    }
}

/// Verifies whether executed computer control actions produced their intended effects by comparing pre- and post-observations.
public enum ComputerActionVerifier {
    /// Maximum allowed displacement in points before a target is considered to have moved materially.
    public static let maxDisplacement: CGFloat = 10.0

    /// Why two observations aren't of the same running app, if they aren't. Each observation's scope names the app
    /// the provider actually read (resolved from the approved bundle id), so a quit-and-relaunch shows as a new pid.
    static func appChange(from original: DesktopObservation, to fresh: DesktopObservation) -> String? {
        if original.scope.bundleIdentifier != fresh.scope.bundleIdentifier {
            return "changed from '\(original.scope.bundleIdentifier)' to '\(fresh.scope.bundleIdentifier)'"
        }
        if let before = original.scope.processIdentifier, let after = fresh.scope.processIdentifier, before != after {
            return "'\(fresh.scope.bundleIdentifier)' quit and reopened (process \(before) is now \(after))"
        }
        return nil
    }

    /// The window's frame from the screenshot transform or the accessibility window; nil when unknown or empty,
    /// which positional input treats as "can't confirm where this lands".
    static func windowFrame(of observation: DesktopObservation) -> CGRect? {
        let frame = observation.visualMetadata?.transform.windowFrame ?? observation.windowFrame
            ?? observation.elements.first { $0.role == "AXWindow" }?.frame
        return frame.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Why keyboard input approved against `original` could reach a different control, if it could. Compares the app's
    /// reported focus (not the tree walk, whose first element is the window). Focus known at approval and unknown
    /// now fails closed.
    public static func verifyFocusUnchanged(original: DesktopObservation, fresh: DesktopObservation) -> String? {
        switch (original.focused, fresh.focused) {
        case (nil, nil):
            return nil
        case let (before?, after?) where before.role == after.role && before.title == after.title
            && before.identifier == after.identifier && !movedMaterially(before.frame, after.frame):
            return nil
        default:
            return "The focused control changed since this was approved."
        }
    }

    static func movedMaterially(_ a: CGRect, _ b: CGRect) -> Bool {
        [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height].contains { abs($0) > maxDisplacement }
    }

    /// Why an action approved against `original` isn't acting on the same app process and window, if it isn't.
    /// An unknown window fails closed.
    public static func verifyWindowUnchanged(original: DesktopObservation, fresh: DesktopObservation) -> String? {
        if let change = appChange(from: original, to: fresh) { return "The app \(change)." }
        guard let before = windowFrame(of: original) else { return "The window couldn't be confirmed when this was approved." }
        guard let after = windowFrame(of: fresh) else { return "The window's position couldn't be confirmed." }
        let (rootBefore, rootAfter) = (original.elements.first, fresh.elements.first)
        if rootBefore?.role != rootAfter?.role || rootBefore?.title != rootAfter?.title {
            return "A different window is now showing in the app."
        }
        return movedMaterially(before, after) ? "The window moved or resized since it was observed." : nil
    }

    /// Verifies that a target element in the scoped window is still fresh: the same app process, and an element with
    /// that id whose role, title and frame match the one approved (positional ids can point at a different element).
    public static func verifyTargetFreshness(
        elementID: String,
        original: DesktopObservation,
        fresh: DesktopObservation
    ) -> Result<UIElementSnapshot, ActionVerificationResult> {
        if let change = appChange(from: original, to: fresh) {
            return .failure(.targetInvalidated(reason: "Active application \(change)."))
        }

        guard let originalElement = original.elements.first(where: { $0.id == elementID }) else {
            return .failure(.targetInvalidated(reason: "Target element '\(elementID)' was missing in original observation."))
        }

        guard let freshElement = fresh.elements.first(where: { $0.id == elementID }) else {
            return .failure(.targetInvalidated(reason: "Target element '\(elementID)' no longer exists in current window."))
        }

        guard freshElement.isEnabled else {
            return .failure(.targetInvalidated(reason: "Target element '\(elementID)' has become disabled."))
        }

        guard originalElement.role == freshElement.role, originalElement.title == freshElement.title else {
            return .failure(.targetInvalidated(reason: "Target element '\(elementID)' is now a different control."))
        }

        let dx = abs(originalElement.frame.origin.x - freshElement.frame.origin.x)
        let dy = abs(originalElement.frame.origin.y - freshElement.frame.origin.y)
        if movedMaterially(originalElement.frame, freshElement.frame) {
            let change = dx > maxDisplacement || dy > maxDisplacement
                ? "moved materially by (\(Int(dx)), \(Int(dy))) points" : "was resized materially"
            return .failure(.targetInvalidated(reason: "Target element '\(elementID)' \(change)."))
        }

        return .success(freshElement)
    }

    /// Verifies the observed change between pre- and post-action observations.
    public static func verifyActionOutcome(
        action: ComputerControlAction,
        targetElement: UIElementSnapshot?,
        preObservation: DesktopObservation,
        postObservation: DesktopObservation
    ) -> ActionVerificationResult {
        // 1. Verify app and window stability
        if let change = appChange(from: preObservation, to: postObservation) {
            return .targetInvalidated(reason: "Focused app \(change).")
        }

        switch action.kind {
        case .observe:
            return .verified(explanation: "Observation refreshed with \(postObservation.elements.count) elements.")

        case .type:
            guard let expectedText = action.text else {
                return .uncertain(explanation: "No text specified for verification.")
            }
            // Check if any element in postObservation now has or contains the typed text
            if let target = targetElement {
                if let postTarget = postObservation.elements.first(where: { $0.id == target.id }) {
                    if let val = postTarget.value, val.contains(expectedText) {
                        return .verified(explanation: "Target field '\(target.id)' contains expected text.")
                    }
                    if postTarget.value == target.value {
                        return .unchanged(explanation: "Target field '\(target.id)' value did not change after typing.")
                    }
                }
            }
            // Check if any focused field in postObservation contains expected text
            if let focused = postObservation.elements.first(where: { $0.isFocused }),
               let val = focused.value, val.contains(expectedText) {
                return .verified(explanation: "Focused element '\(focused.id)' contains expected text.")
            }
            // If the element count or values changed, but exact text couldn't be confirmed (e.g. custom canvas), flag as uncertain
            return .uncertain(explanation: "Text insertion reported success, but resulting field content could not be confirmed via accessibility.")

        case .click:
            // Check if elements changed or dialog appeared
            let preCount = preObservation.elements.count
            let postCount = postObservation.elements.count
            if preCount != postCount {
                return .verified(explanation: "UI element hierarchy updated (\(preCount) -> \(postCount) elements).")
            }
            // Check if target element changed its enabled, value or focused state
            if let target = targetElement, let postTarget = postObservation.elements.first(where: { $0.id == target.id }) {
                if postTarget.value != target.value || postTarget.isEnabled != target.isEnabled || postTarget.isFocused != target.isFocused {
                    return .verified(explanation: "Target control state transitioned.")
                }
            }
            // If UI elements are identical, action might have had an external effect or no effect
            return .uncertain(explanation: "Click event post succeeded, but accessibility hierarchy reflects no visible state transition.")

        case .key:
            return .verified(explanation: "Key event posted successfully.")

        case .scroll:
            return .verified(explanation: "Scroll deltas posted successfully.")

        case .move:
            return .verified(explanation: "Pointer move posted successfully.")

        case .drag:
            return .verified(explanation: "Drag path executed and mouse released.")
        }
    }
}
