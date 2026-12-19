import Foundation
import CoreGraphics
import ApplicationServices
import os

/// Protocol abstracting accessibility tree traversal for testability and thread safety.
public protocol AccessibilityTreeTraversing: Sendable {
    func inspectWindow(
        pid: Int32,
        windowID: UInt32?,
        maxNodes: Int,
        maxDepth: Int
    ) async throws -> [UIElementSnapshot]

    /// The app's keyboard focus (`AXFocusedUIElement` of the application), wherever it is in the window.
    func focusedControl(pid: Int32) async -> FocusedControl?
}

/// Errors occurring during desktop accessibility observation.
public enum DesktopObservationError: Error, LocalizedError, Equatable, Sendable {
    case accessibilityPermissionDenied
    case applicationNotFound(Int32)
    case applicationNotRunning(String)
    case windowNotFound
    case timeout
    case traversalFailed(String)
    case secureFieldEncountered

    public var errorDescription: String? {
        switch self {
        case .accessibilityPermissionDenied:
            return "Accessibility permission is required to observe controls on screen."
        case .applicationNotFound(let pid):
            return "Application process \(pid) was not found."
        case .applicationNotRunning(let name):
            return "\(name) isn't open. Open \(name) first, then choose Retry."
        case .windowNotFound:
            return "No matching visible window was found for the target application."
        case .timeout:
            return "Accessibility tree inspection timed out."
        case .traversalFailed(let msg):
            return "Accessibility traversal failed: \(msg)"
        case .secureFieldEncountered:
            return "Protected or secure input field encountered; observation halted for privacy."
        }
    }
}

/// Protocol for capturing bounded desktop observations.
public protocol DesktopObservationProviding: Sendable {
    func observe(
        session: ComputerControlSession,
        scope: ComputerControlScope
    ) async throws -> DesktopObservation
}

/// Mock implementation of DesktopObservationProviding for hermetic unit testing.
public final class MockDesktopObservationProvider: DesktopObservationProviding, @unchecked Sendable {
    private struct State {
        var queuedObservations: [Result<DesktopObservation, Error>]
        var defaultElements: [UIElementSnapshot]
        var defaultVisualMetadata: ScreenshotMetadata?
        var defaultWindowFrame: CGRect?
        var defaultFocused: FocusedControl?
        var observedCalls: [(sessionID: UUID, scope: ComputerControlScope)]
    }
    private let lock: OSAllocatedUnfairLock<State>

    public init(
        queuedObservations: [Result<DesktopObservation, Error>] = [],
        defaultElements: [UIElementSnapshot] = [],
        defaultVisualMetadata: ScreenshotMetadata? = nil,
        defaultWindowFrame: CGRect? = MockDesktopObservationProvider.testWindowFrame
    ) {
        self.lock = OSAllocatedUnfairLock(initialState: State(
            queuedObservations: queuedObservations,
            defaultElements: defaultElements,
            defaultVisualMetadata: defaultVisualMetadata,
            defaultWindowFrame: defaultWindowFrame,
            defaultFocused: nil,
            observedCalls: []
        ))
    }

    /// The scoped window mock observations report unless told otherwise: large enough to hold any test coordinate.
    public static let testWindowFrame = CGRect(x: 0, y: 0, width: 2_000, height: 2_000)

    public func setDefaultWindowFrame(_ frame: CGRect?) {
        lock.withLock { $0.defaultWindowFrame = frame }
    }

    public func setDefaultFocused(_ focused: FocusedControl?) {
        lock.withLock { $0.defaultFocused = focused }
    }

    public var observedCalls: [(sessionID: UUID, scope: ComputerControlScope)] {
        lock.withLock { $0.observedCalls }
    }

    public func setDefaultElements(_ elements: [UIElementSnapshot]) {
        lock.withLock { $0.defaultElements = elements }
    }

    public func setDefaultVisualMetadata(_ metadata: ScreenshotMetadata?) {
        lock.withLock { $0.defaultVisualMetadata = metadata }
    }

    public func enqueue(_ observation: DesktopObservation) {
        lock.withLock { $0.queuedObservations.append(.success(observation)) }
    }

    public func enqueueFailure(_ error: Error) {
        lock.withLock { $0.queuedObservations.append(.failure(error)) }
    }

    public func observe(session: ComputerControlSession, scope: ComputerControlScope) async throws -> DesktopObservation {
        let queued = lock.withLock { state -> Result<DesktopObservation, Error>? in
            state.observedCalls.append((sessionID: session.id, scope: scope))
            guard !state.queuedObservations.isEmpty else { return nil }
            return state.queuedObservations.removeFirst()
        }
        if let queued {
            return try queued.get()
        }
        let tokenResult = session.issueToken()
        let token: ObservationToken
        switch tokenResult {
        case .success(let t): token = t
        case .failure(let err): throw err
        }
        let (fallbackElements, fallbackMeta, window, focused) = lock.withLock {
            ($0.defaultElements, $0.defaultVisualMetadata, $0.defaultWindowFrame, $0.defaultFocused)
        }
        return DesktopObservation(
            sessionID: session.id,
            token: token,
            scope: scope,
            elements: fallbackElements,
            kind: fallbackMeta != nil ? .screenshotVisual : .accessibilityTree,
            visualMetadata: fallbackMeta,
            windowFrame: window,
            focused: focused
        )
    }
}

/// Coordinator capturing bounded, immutable accessibility snapshots for an authorized control scope.
public final class DesktopObservationProvider: DesktopObservationProviding, @unchecked Sendable {
    private let traverser: AccessibilityTreeTraversing
    private let apps: any RunningApplicationsProviding
    private let maxNodes: Int
    private let maxDepth: Int
    private let timeout: TimeInterval

    public init(
        traverser: AccessibilityTreeTraversing,
        apps: any RunningApplicationsProviding,
        maxNodes: Int = 100,
        maxDepth: Int = 8,
        timeout: TimeInterval = 2.0
    ) {
        self.traverser = traverser
        self.apps = apps
        self.maxNodes = maxNodes
        self.maxDepth = maxDepth
        self.timeout = timeout
    }

    /// Captures a fresh observation of the scoped application window. The scope's bundle identifier is authoritative:
    /// the process is looked up from it on every observation, and the observation's scope names the app actually read.
    public func observe(
        session: ComputerControlSession,
        scope: ComputerControlScope
    ) async throws -> DesktopObservation {
        guard case .active = session.state else {
            throw ComputerControlSessionError.sessionNotActive
        }
        guard scope.isAuthorized else {
            throw ComputerControlSessionError.unauthorizedScope
        }
        guard scope.isPermittedApp else {
            throw ComputerControlSessionError.prohibitedApplication(scope.bundleIdentifier)
        }
        guard let app = await apps.runningApplication(scope.bundleIdentifier) else {
            throw DesktopObservationError.applicationNotRunning(await apps.displayName(scope.bundleIdentifier))
        }
        // Defence in depth: the scope was pinned to a bundle id before approval; check the process actually found.
        let observed = ComputerControlScope(bundleIdentifier: app.bundleIdentifier, processIdentifier: app.processIdentifier,
                                            windowTitle: scope.windowTitle, windowID: scope.windowID,
                                            displayID: scope.displayID, isAuthorized: scope.isAuthorized)
        guard observed.isPermittedApp, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            throw ComputerControlSessionError.prohibitedApplication(app.bundleIdentifier)
        }
        let pid = app.processIdentifier

        // Run traversal with timeout
        let elements: [UIElementSnapshot]
        let focused: FocusedControl?
        do {
            (elements, focused) = try await withThrowingTaskGroup(of: ([UIElementSnapshot], FocusedControl?).self) { group in
                group.addTask {
                    let elements = try await self.traverser.inspectWindow(
                        pid: pid,
                        windowID: scope.windowID,
                        maxNodes: self.maxNodes,
                        maxDepth: self.maxDepth
                    )
                    return (elements, await self.traverser.focusedControl(pid: pid))
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(self.timeout * 1_000_000_000))
                    throw DesktopObservationError.timeout
                }
                guard let first = try await group.next() else {
                    throw DesktopObservationError.traversalFailed("No result returned")
                }
                group.cancelAll()
                return first
            }
        } catch {
            if let obsErr = error as? DesktopObservationError {
                throw obsErr
            }
            throw DesktopObservationError.traversalFailed(error.localizedDescription)
        }

        let tokenResult = session.issueToken()
        guard case .success(let token) = tokenResult else {
            throw ComputerControlSessionError.sessionNotActive
        }

        return DesktopObservation(
            sessionID: session.id,
            token: token,
            scope: observed,
            elements: elements,
            screenshotID: nil,
            timestamp: Date(),
            // Traversal starts at the window, so its first element carries the window's frame.
            windowFrame: elements.first { $0.role == "AXWindow" }?.frame,
            focused: focused
        )
    }
}

/// Native macOS Accessibility tree traverser using ApplicationServices APIs.
public final class SystemAccessibilityTreeTraverser: AccessibilityTreeTraversing {
    public init() {}

    public func inspectWindow(
        pid: Int32,
        windowID: UInt32?,
        maxNodes: Int,
        maxDepth: Int
    ) async throws -> [UIElementSnapshot] {
        guard AXIsProcessTrusted() else {
            throw DesktopObservationError.accessibilityPermissionDenied
        }

        let appRef = AXUIElementCreateApplication(pid)
        var windowsValue: AnyObject?
        let axError = AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute as CFString, &windowsValue)
        guard axError == .success, let windows = windowsValue as? [AXUIElement], !windows.isEmpty else {
            throw DesktopObservationError.windowNotFound
        }

        // Use the first window or matching window
        let targetWindow = windows[0]
        var collected: [UIElementSnapshot] = []
        var nextID = 1

        try traverse(
            element: targetWindow,
            depth: 0,
            maxDepth: maxDepth,
            maxNodes: maxNodes,
            counter: &nextID,
            results: &collected
        )

        return collected
    }

    public func focusedControl(pid: Int32) async -> FocusedControl? {
        var focusedValue: AnyObject?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute as CFString,
                                            &focusedValue) == .success,
              let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeDowncast(focusedValue, to: AXUIElement.self)
        func attribute(_ name: String) -> AnyObject? {
            var value: AnyObject?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        guard let point = Self.axValue(attribute(kAXPositionAttribute), .cgPoint, CGPoint.zero),
              let size = Self.axValue(attribute(kAXSizeAttribute), .cgSize, CGSize.zero) else { return nil }
        // A secure field's role and frame are compared; its value is never read.
        let role = (attribute(kAXRoleAttribute) as? String) ?? "AXUnknown"
        let secure = Self.isSecureField(role: role, subrole: attribute(kAXSubroleAttribute) as? String)
        return FocusedControl(role: secure ? Self.secureFieldRole : role,
                              title: ((attribute(kAXTitleAttribute) ?? attribute(kAXDescriptionAttribute)) as? String).map(SecretRedactor.redact),
                              frame: CGRect(origin: point, size: size),
                              identifier: attribute(kAXIdentifierAttribute) as? String)
    }

    /// What a password field is reported as here. AppKit gives it role `AXTextField` and subrole `AXSecureTextField`,
    /// so the subrole is what identifies it; the role is checked too for apps that report it there.
    public static let secureFieldRole = kAXSecureTextFieldSubrole as String

    public static func isSecureField(role: String?, subrole: String?) -> Bool {
        role == secureFieldRole || subrole == secureFieldRole
    }

    /// Reads a CoreGraphics value out of an attribute, or nil when the app returned something that isn't an AXValue
    /// of that type (an app can answer anything; it must not crash Ivy).
    static func axValue<T: BitwiseCopyable>(_ ref: AnyObject?, _ type: AXValueType, _ empty: T) -> T? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var out = empty
        // The type id was checked above, so the downcast is to the right type.
        return AXValueGetValue(unsafeDowncast(ref, to: AXValue.self), type, &out) ? out : nil
    }

    private func traverse(
        element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        maxNodes: Int,
        counter: inout Int,
        results: inout [UIElementSnapshot]
    ) throws {
        guard depth <= maxDepth, results.count < maxNodes else { return }

        // Role check
        var roleValue: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue)
        let role = (roleValue as? String) ?? "AXUnknown"

        // Sensitive field exclusion
        var subroleValue: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleValue)
        if Self.isSecureField(role: role, subrole: subroleValue as? String) {
            // Secure passwords and tokens must not be read or exposed
            return
        }

        // Title / Description
        var titleValue: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleValue) != .success {
            AXUIElementCopyAttributeValue(element, kAXDescriptionAttribute as CFString, &titleValue)
        }
        let title = (titleValue as? String).map { SecretRedactor.redact($0) }

        // Value
        var valValue: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valValue)
        let value: String?
        if let s = valValue as? String {
            value = SecretRedactor.redact(s)
        } else if let n = valValue as? NSNumber {
            value = n.stringValue
        } else {
            value = nil
        }

        // Bounds / Frame
        var frame = CGRect.zero
        var posValue: AnyObject?
        var sizeValue: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posValue) == .success,
           AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
           let point = Self.axValue(posValue, .cgPoint, CGPoint.zero),
           let size = Self.axValue(sizeValue, .cgSize, CGSize.zero) {
            frame = CGRect(origin: point, size: size)
        }

        // Enabled
        var enabledValue: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledValue)
        let isEnabled = (enabledValue as? Bool) ?? true

        // Focused
        var focusedValue: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXFocusedAttribute as CFString, &focusedValue)
        let isFocused = (focusedValue as? Bool) ?? false

        // Supported Action names
        var actionNames: CFArray?
        var actions: [String] = []
        if AXUIElementCopyActionNames(element, &actionNames) == .success, let names = actionNames as? [String] {
            actions = names
        }

        let elementID = "el_\(counter)"
        counter += 1

        let snapshot = UIElementSnapshot(
            id: elementID,
            role: role,
            title: title,
            value: value,
            frame: frame,
            isEnabled: isEnabled,
            isFocused: isFocused,
            actions: actions
        )
        results.append(snapshot)

        // Traverse children
        var childrenValue: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenValue) == .success,
           let children = childrenValue as? [AXUIElement] {
            for child in children {
                if results.count >= maxNodes { break }
                try traverse(
                    element: child,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    maxNodes: maxNodes,
                    counter: &counter,
                    results: &results
                )
            }
        }
    }
}

/// In-memory mock accessibility tree traverser for deterministic offline testing.
public final class MockAccessibilityTreeTraverser: AccessibilityTreeTraversing, @unchecked Sendable {
    public var shouldThrow: DesktopObservationError?
    public var delay: TimeInterval = 0
    public var mockElements: [UIElementSnapshot]
    public var mockFocused: FocusedControl?

    public init(mockElements: [UIElementSnapshot] = []) {
        self.mockElements = mockElements
    }

    public func inspectWindow(
        pid: Int32,
        windowID: UInt32?,
        maxNodes: Int,
        maxDepth: Int
    ) async throws -> [UIElementSnapshot] {
        if delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        if let err = shouldThrow {
            throw err
        }
        return Array(mockElements.prefix(maxNodes))
    }

    public func focusedControl(pid: Int32) async -> FocusedControl? { mockFocused }
}
