import Foundation
import CoreGraphics

// MARK: - Factory & Group

/// Namespace for registering computer control primitive tools.
public enum ComputerControlTools {
    /// Returns the full set of primitive computer control tools.
    public static func all(
        session: ComputerControlSession,
        driver: ComputerInputDriving = SystemComputerInputDriver(),
        observationProvider: any DesktopObservationProviding,
        apps: any RunningApplicationsProviding
    ) -> [IvyTool] {
        let preflight = InputPreflight(session: session, observationProvider: observationProvider, apps: apps)
        return [
            UIClickTool(driver: driver, preflight: preflight),
            UITypeTool(driver: driver, preflight: preflight),
            UIKeyTool(driver: driver, preflight: preflight),
            UIScrollTool(driver: driver, preflight: preflight),
            UIMoveTool(driver: driver, preflight: preflight),
            UIDragTool(driver: driver, preflight: preflight),
            UIObserveTool(session: session, observationProvider: observationProvider)
        ]
    }
}

/// Why an input primitive sent nothing (or stopped part-way) after its approval.
struct InputRefusal: LocalizedError {
    let errorDescription: String?
}

/// What one approved action may act on: a fresh observation and the scoped app's process.
struct ClearedTarget: Sendable {
    let fresh: DesktopObservation
    let pid: Int32
    let appName: String
}

/// What every input primitive does after its approval card and before any input. The user may take a minute over
/// the card, so the observation it was based on is stale by then: bring the scoped app forward (approving in Ivy
/// took focus), observe again, refuse if the app, window, target or focused control changed, and confirm the app is
/// still in front. The action is validated with the fresh observation's token; a refreshed observation never
/// authorizes a different action than the one approved.
public struct InputPreflight: Sendable {
    /// The argument the coordinator tags each dispatched action with, keying it to its approval basis.
    public static let approvalIDKey = "approval_id"

    let session: ComputerControlSession
    let observationProvider: any DesktopObservationProviding
    let apps: any RunningApplicationsProviding

    public init(session: ComputerControlSession, observationProvider: any DesktopObservationProviding,
                apps: any RunningApplicationsProviding) {
        self.session = session
        self.observationProvider = observationProvider
        self.apps = apps
    }

    /// Clears an approved call for input. `keyboard` actions without an element also need the same focused control.
    func run(_ arguments: [String: AnyCodable], elementID: String?, keyboard: Bool) async throws -> ClearedTarget {
        guard let scope = session.currentScope else { throw refusal(nil, "Computer control session is not active.", code: "inactive") }
        // Taken whether or not this attempt goes ahead: one approval, one action.
        guard let basis = session.takeApprovalBasis(for: arguments[Self.approvalIDKey]?.stringValue) else {
            throw refusal(.staleTarget, "This action wasn't checked against the screen before approval. Nothing was sent.", code: "no-approval")
        }
        let name = await apps.displayName(scope.bundleIdentifier)
        guard let app = await apps.runningApplication(scope.bundleIdentifier) else {
            throw refusal(.focusLost, "\(name) isn't open. Open \(name) first, then choose Retry. Nothing was sent.", code: "not-running")
        }
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            throw refusal(.scopeReviewRequired, "Ivy can't control its own windows. Nothing was sent.", code: "self")
        }
        if await apps.frontmostProcessIdentifier() != app.processIdentifier {
            _ = await apps.activate(app.processIdentifier)
        }
        let fresh: DesktopObservation
        do {
            fresh = try await observationProvider.observe(session: session, scope: scope)
        } catch {
            throw refusal(.staleTarget, "Couldn't re-check \(name) after approval: \(error.localizedDescription) Nothing was sent.", code: "reobserve-failed")
        }
        if let why = ComputerActionVerifier.verifyWindowUnchanged(original: basis, fresh: fresh) {
            throw refusal(.staleTarget, "\(why) Nothing was sent.", code: "window-changed")
        }
        if let elementID,
           case .failure(let why) = ComputerActionVerifier.verifyTargetFreshness(elementID: elementID, original: basis, fresh: fresh) {
            throw refusal(.staleTarget, "The approved target changed: \(why.localizedDescription) Nothing was sent.", code: "target-changed")
        }
        if keyboard { try await ensureNoSecureInput(name) }
        if keyboard, fresh.focused?.role == SystemAccessibilityTreeTraverser.secureFieldRole {
            throw refusal(nil, "The focused field in \(name) is a password field. Ivy never types into one. Nothing was sent.", code: "secure-field")
        }
        if keyboard, elementID == nil, let why = ComputerActionVerifier.verifyFocusUnchanged(original: basis, fresh: fresh) {
            throw refusal(.staleTarget, "\(why) Nothing was sent.", code: "focus-changed")
        }
        let target = ClearedTarget(fresh: fresh, pid: app.processIdentifier, appName: name)
        try await ensureFront(target)
        return target
    }

    /// Pointer input lands only inside the scoped window, on the scoped app's own UI rather than a window over it.
    func confine(_ points: [CGPoint], to target: ClearedTarget) async throws {
        // Ivy's target highlight goes off screen first, so neither the hit-test nor the click can land on it.
        await session.prepareForPointerInput()
        let clickThrough = session.clickThroughWindowNumbers
        guard let window = ComputerActionVerifier.windowFrame(of: target.fresh) else {
            throw refusal(.staleTarget, "\(target.appName)'s window couldn't be located, so no pointer input was sent.", code: "no-window")
        }
        for point in points {
            let at = "(\(Int(point.x)), \(Int(point.y)))"
            guard window.insetBy(dx: -1, dy: -1).contains(point) else {
                throw refusal(nil, "\(at) is outside \(target.appName)'s window. Nothing was sent.", code: "outside-window")
            }
            guard await apps.processIdentifier(at: point, ignoringWindows: clickThrough) == target.pid else {
                throw refusal(.staleTarget, "Something else is on top of \(target.appName) at \(at). Nothing was sent.", code: "covered")
            }
        }
    }

    /// Events can only go to the app in front; checked right before input, and between parts of a long one.
    func ensureFront(_ target: ClearedTarget) async throws {
        if case .paused(_, _, let reason) = session.state {
            throw refusal(nil, "Paused: \(reason.rawValue).", code: "paused")
        }
        guard await apps.frontmostProcessIdentifier() == target.pid else {
            throw refusal(.focusLost, "\(target.appName) isn't in front, so input could land in another app.", code: "not-front")
        }
    }

    /// Keystrokes are never sent while any app has Secure Input on: a password prompt may have taken focus.
    func ensureNoSecureInput(_ appName: String) async throws {
        if await apps.isSecureInputEnabled() {
            throw refusal(nil, "A password field or secure keyboard entry is active on this Mac, so Ivy won't type into \(appName). "
                + "Close it, then choose Retry. Nothing more was typed.", code: "secure-input")
        }
    }

    /// Posts input with the takeover monitor told it is Ivy's own, before and after. Only during this does the
    /// user's own mouse or keyboard count as a takeover.
    func synthetic(_ input: () async throws -> Void) async throws {
        session.noteSyntheticInput()
        session.setDeliveringInput(true)
        defer {
            session.setDeliveringInput(false)
            session.noteSyntheticInput()
        }
        try await input()
    }

    /// "element 'el_5' (AXButton labelled '4' by the app)": the card shows the control the tool later checks for.
    /// Role and title are the app's own text, so they are flattened to one line and shortened.
    func describeElement(_ id: String, arguments: [String: AnyCodable]) -> String {
        guard let element = session.approvalBasis(for: arguments[Self.approvalIDKey]?.stringValue)?
            .elements.first(where: { $0.id == id }) else { return "element '\(id)'" }
        func clip(_ text: String) -> String {
            let line = UntrustedPageSecurity.singleLine(text)
            return line.count > 60 ? "\(line.prefix(60))…" : line
        }
        let label = element.title.map { " labelled '\(clip($0))' by the app" } ?? ""
        return "element '\(id)' (\(clip(element.role))\(label))"
    }

    /// `code` goes to the log with the app's bundle id; the message (which can name the app's controls) doesn't.
    private func refusal(_ reason: ComputerControlPauseReason?, _ message: String, code: String) -> InputRefusal {
        print("[DESKTOP] refused code=\(code) app=\(session.currentScope?.bundleIdentifier ?? "none")")
        if let reason { session.pause(reason: reason) }
        return InputRefusal(errorDescription: message)
    }
}

// MARK: - ui_click

/// Synthesizes a mouse click at target coordinates or an accessibility element.
public final class UIClickTool: IvyTool, Sendable {
    public let name = "ui_click"
    public let description = "Clicks at coordinates or a target element in the active application window."
    public let group = ToolGroup.system
    public let safetyClassification = ToolSafetyClassification.risky

    public var declaration: FunctionDeclaration {
        FunctionDeclaration(
            name: name,
            description: description,
            parameters: ToolParameters(
                properties: [
                    "x": ToolProperty(type: "NUMBER", description: "X coordinate in screen points."),
                    "y": ToolProperty(type: "NUMBER", description: "Y coordinate in screen points."),
                    "element_id": ToolProperty(type: "STRING", description: "Target accessibility element ID from observation."),
                    "button": ToolProperty(type: "STRING", description: "Mouse button: 'left', 'right', or 'middle'. Default is 'left'."),
                    "click_count": ToolProperty(type: "INTEGER", description: "1 for single click, 2 for double click. Default is 1."),
                    "token": ToolProperty(type: "STRING", description: "Observation token ID returned by ui_observe.")
                ],
                required: []
            )
        )
    }

    private let driver: ComputerInputDriving
    private let preflight: InputPreflight
    private var session: ComputerControlSession { preflight.session }

    public init(driver: ComputerInputDriving = SystemComputerInputDriver(), preflight: InputPreflight) {
        self.driver = driver
        self.preflight = preflight
    }

    public func requiredPermissions(for arguments: [String: AnyCodable]) -> [PermissionType] {
        [.accessibility]
    }

    public func confirmation(for arguments: [String: AnyCodable]) -> ToolConfirmation? {
        let (targetDesc, button, count) = parseConfirmationInfo(arguments)
        let app = session.state.currentScope?.bundleIdentifier ?? "active application"
        return ToolConfirmation(
            title: "Mouse Click",
            prompt: "Ivy is about to click \(targetDesc) in \(app). Do it or chicken out?",
            detail: "Action: Click\nButton: \(button)\nClick Count: \(count)\nTarget: \(targetDesc)\nApplication: \(app)"
        )
    }

    private func parseConfirmationInfo(_ arguments: [String: AnyCodable]) -> (target: String, button: String, count: Int) {
        let button = arguments["button"]?.stringValue?.lowercased() ?? "left"
        let count = arguments["click_count"]?.intValue ?? 1
        if let id = arguments["element_id"]?.stringValue {
            return (preflight.describeElement(id, arguments: arguments), button, count)
        }
        if let x = arguments["x"]?.doubleValue, let y = arguments["y"]?.doubleValue {
            return ("at (\(Int(x)), \(Int(y)))", button, count)
        }
        return ("at target location", button, count)
    }

    public func validate(arguments: [String: AnyCodable]) throws {
        let hasCoords = arguments["x"]?.doubleValue != nil && arguments["y"]?.doubleValue != nil
        let hasElement = arguments["element_id"]?.stringValue != nil
        guard hasCoords || hasElement else {
            throw ToolError.invalidArgument("Either (x, y) coordinates or an element_id must be provided.")
        }
        if let count = arguments["click_count"]?.intValue {
            guard count == 1 || count == 2 else {
                throw ToolError.invalidArgument("click_count must be 1 (single) or 2 (double).")
            }
        }
    }

    public func execute(arguments: [String: AnyCodable]) async throws -> ToolResult {
        guard session.state.isActive else {
            return .failure("Computer control session is not active.")
        }
        guard driver.isAuthorized else {
            return .failure("Accessibility permission is required for computer control input, but is not currently granted.")
        }

        let buttonStr = arguments["button"]?.stringValue?.lowercased() ?? "left"
        let button = MouseButton(rawValue: buttonStr) ?? .left
        let clickCount = arguments["click_count"]?.intValue ?? 1

        let target: TargetLocation
        if let elementID = arguments["element_id"]?.stringValue {
            target = .elementID(elementID)
        } else if let x = arguments["x"]?.doubleValue, let y = arguments["y"]?.doubleValue {
            target = .point(x: x, y: y, displayID: nil)
        } else {
            return .failure("Target coordinates or element_id required.")
        }

        let resolvedPoint: CGPoint
        let cleared: ClearedTarget
        do {
            let elementID: String? = if case .elementID(let id) = target { id } else { nil }
            cleared = try await preflight.run(arguments, elementID: elementID, keyboard: false)
            resolvedPoint = try ComputerActionValidator.resolveTarget(target, session: session, observation: cleared.fresh)
            try await preflight.confine([resolvedPoint], to: cleared)
        } catch {
            return .failure(error.localizedDescription)
        }

        let action = ComputerControlAction(kind: .click, target: target, button: button, clickCount: clickCount, token: cleared.fresh.token)
        let recordResult = session.recordAction(action)
        if case .failure(let err) = recordResult {
            return .failure("Cannot execute click: \(err.localizedDescription)")
        }

        do {
            try await preflight.synthetic { try await driver.click(at: resolvedPoint, button: button, clickCount: clickCount) }
            return .success("Clicked at (\(Int(resolvedPoint.x)), \(Int(resolvedPoint.y))) with \(button.rawValue) button.")
        } catch {
            return .failure("Click failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - ui_type

/// Synthesizes keyboard text entry into the active target.
public final class UITypeTool: IvyTool, Sendable {
    public let name = "ui_type"
    public let description = "Types text into the active application window."
    public let group = ToolGroup.system
    public let safetyClassification = ToolSafetyClassification.risky

    public var declaration: FunctionDeclaration {
        FunctionDeclaration(
            name: name,
            description: description,
            parameters: ToolParameters(
                properties: [
                    "text": ToolProperty(type: "STRING", description: "Text string to type into the focused field."),
                    "element_id": ToolProperty(type: "STRING", description: "Optional element ID to focus before typing."),
                    "replace": ToolProperty(type: "BOOLEAN", description: "If true, explicitly selects and replaces existing text in the target field.")
                ],
                required: ["text"]
            )
        )
    }

    private let driver: ComputerInputDriving
    private let preflight: InputPreflight
    private var session: ComputerControlSession { preflight.session }

    public init(driver: ComputerInputDriving = SystemComputerInputDriver(), preflight: InputPreflight) {
        self.driver = driver
        self.preflight = preflight
    }

    public func requiredPermissions(for arguments: [String: AnyCodable]) -> [PermissionType] {
        [.accessibility]
    }

    public func confirmation(for arguments: [String: AnyCodable]) -> ToolConfirmation? {
        let text = arguments["text"]?.stringValue ?? ""
        let preview = text.count > 40 ? "\(text.prefix(40))..." : text
        let app = session.state.currentScope?.bundleIdentifier ?? "active application"
        let isReplace = arguments["replace"]?.boolValue == true
        let replaceNotice = isReplace ? " (Replacing existing text)" : ""
        let field = arguments["element_id"]?.stringValue.map { " \(preflight.describeElement($0, arguments: arguments)) in" } ?? ""
        return ToolConfirmation(
            title: isReplace ? "Replace Text" : "Type Text",
            prompt: "Ivy is about to type \(text.count) characters into\(field) \(app)\(replaceNotice). Do it or chicken out?",
            detail: "Action: \(isReplace ? "Replace Text" : "Type Text")\nLength: \(text.count) characters\nPreview: \"\(preview)\"\nReplace Existing: \(isReplace)\nApplication: \(app)"
        )
    }

    public func validate(arguments: [String: AnyCodable]) throws {
        guard let text = arguments["text"]?.stringValue else {
            throw ToolError.missingArgument("text")
        }
        try ComputerActionValidator.validateText(text)
    }

    public func execute(arguments: [String: AnyCodable]) async throws -> ToolResult {
        guard session.state.isActive else {
            return .failure("Computer control session is not active.")
        }
        guard driver.isAuthorized else {
            return .failure("Accessibility permission is required for computer control input, but is not currently granted.")
        }
        guard let text = arguments["text"]?.stringValue else {
            return .failure("Missing required 'text' argument.")
        }
        do {
            try validate(arguments: arguments)
        } catch {
            return .failure("Cannot execute typing: \(error.localizedDescription)")
        }

        let elementID = arguments["element_id"]?.stringValue
        let replace = arguments["replace"]?.boolValue == true

        // Everything is checked before the first event: the focus click and Cmd-A are input too.
        let cleared: ClearedTarget
        let focusPoint: CGPoint?
        do {
            cleared = try await preflight.run(arguments, elementID: elementID, keyboard: true)
            focusPoint = try elementID.map { try ComputerActionValidator.resolveTarget(.elementID($0), session: session, observation: cleared.fresh) }
            if let focusPoint { try await preflight.confine([focusPoint], to: cleared) }
        } catch {
            return .failure(error.localizedDescription)
        }

        let action = ComputerControlAction(kind: .type, text: text, token: cleared.fresh.token)
        let recordResult = session.recordAction(action)
        if case .failure(let err) = recordResult {
            return .failure("Cannot execute typing: \(err.localizedDescription)")
        }

        // Keystrokes go to the app's process; between steps, stop if it stopped being the front app.
        var typed = 0
        do {
            try await preflight.synthetic {
                if let focusPoint {
                    try await driver.click(at: focusPoint, button: .left, clickCount: 1)
                }
                try await preflight.ensureFront(cleared)
                if replace {
                    try await driver.pressKey(key: "a", modifiers: ["cmd"], to: cleared.pid)
                }
                for chunk in Self.chunks(text) {
                    try await preflight.ensureFront(cleared)
                    try await preflight.ensureNoSecureInput(cleared.appName)
                    try await driver.type(text: chunk, to: cleared.pid)
                    typed += chunk.count
                }
            }
            let actionDesc = replace ? "Replaced existing text with" : "Typed"
            return .success("\(actionDesc) \(text.count) characters into the active application.")
        } catch let stopped as InputRefusal {
            let message = stopped.localizedDescription
            return .failure(typed == 0 ? "\(message) Nothing was typed." : "Typed \(typed) of \(text.count) characters, then stopped: \(message)")
        } catch {
            return .failure("Typing failed: \(error.localizedDescription)")
        }
    }

    /// Text in 20-character pieces (whole characters), so focus is re-checked between them.
    static func chunks(_ text: String) -> [String] {
        let characters = Array(text)
        return stride(from: 0, to: characters.count, by: 20).map { String(characters[$0..<min($0 + 20, characters.count)]) }
    }
}

// MARK: - ui_key

/// Synthesizes single key or modifier key combination presses.
public final class UIKeyTool: IvyTool, Sendable {
    public let name = "ui_key"
    public let description = "Presses a key or key combination with modifiers in the active application window."
    public let group = ToolGroup.system
    public let safetyClassification = ToolSafetyClassification.risky

    public var declaration: FunctionDeclaration {
        FunctionDeclaration(
            name: name,
            description: description,
            parameters: ToolParameters(
                properties: [
                    "key": ToolProperty(type: "STRING", description: "Key name (e.g. 'return', 'tab', 'escape', 'space', 'up', 'down', 'a')."),
                    "modifiers": ToolProperty(type: "ARRAY", description: "Modifier keys: 'command', 'shift', 'option', 'control'.",
                                              items: ToolProperty.Items(type: "STRING"))
                ],
                required: ["key"]
            )
        )
    }

    private let driver: ComputerInputDriving
    private let preflight: InputPreflight
    private var session: ComputerControlSession { preflight.session }

    public init(driver: ComputerInputDriving = SystemComputerInputDriver(), preflight: InputPreflight) {
        self.driver = driver
        self.preflight = preflight
    }

    public func requiredPermissions(for arguments: [String: AnyCodable]) -> [PermissionType] {
        [.accessibility]
    }

    public func confirmation(for arguments: [String: AnyCodable]) -> ToolConfirmation? {
        let key = arguments["key"]?.stringValue ?? "(none)"
        let modifiers = parseModifiers(arguments)
        let combo = modifiers.isEmpty ? key : "\(modifiers.joined(separator: " + ")) + \(key)"
        let app = session.state.currentScope?.bundleIdentifier ?? "active application"
        return ToolConfirmation(
            title: "Press Key",
            prompt: "Ivy is about to press key combination '\(combo)' in \(app). Do it or chicken out?",
            detail: "Action: Key Press\nCombination: \(combo)\nApplication: \(app)"
        )
    }

    private func parseModifiers(_ arguments: [String: AnyCodable]) -> [String] {
        guard let arr = arguments["modifiers"]?.arrayValue else { return [] }
        return arr.compactMap { $0.stringValue?.lowercased() }
    }

    public func validate(arguments: [String: AnyCodable]) throws {
        guard let key = arguments["key"]?.stringValue, !key.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ToolError.missingArgument("key")
        }
        let modifiers = parseModifiers(arguments)
        guard modifiers.count <= ComputerActionValidator.maxModifiers else {
            throw ToolError.invalidArgument("Too many modifiers: maximum allowed is \(ComputerActionValidator.maxModifiers).")
        }
    }

    public func execute(arguments: [String: AnyCodable]) async throws -> ToolResult {
        guard session.state.isActive else {
            return .failure("Computer control session is not active.")
        }
        guard driver.isAuthorized else {
            return .failure("Accessibility permission is required for computer control input, but is not currently granted.")
        }
        guard let key = arguments["key"]?.stringValue else {
            return .failure("Missing required 'key' argument.")
        }
        let modifiers = parseModifiers(arguments)

        let cleared: ClearedTarget
        do {
            cleared = try await preflight.run(arguments, elementID: nil, keyboard: true)
        } catch {
            return .failure(error.localizedDescription)
        }
        let action = ComputerControlAction(kind: .key, text: key, token: cleared.fresh.token)
        let recordResult = session.recordAction(action)
        if case .failure(let err) = recordResult {
            return .failure("Cannot execute key press: \(err.localizedDescription)")
        }

        do {
            try await preflight.synthetic { try await driver.pressKey(key: key, modifiers: modifiers, to: cleared.pid) }
            let combo = modifiers.isEmpty ? key : "\(modifiers.joined(separator: " + ")) + \(key)"
            return .success("Pressed key combination '\(combo)'.")
        } catch {
            return .failure("Key press failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - ui_scroll

/// Synthesizes mouse scroll wheel motion.
public final class UIScrollTool: IvyTool, Sendable {
    public let name = "ui_scroll"
    public let description = "Scrolls the active window vertically or horizontally."
    public let group = ToolGroup.system
    public let safetyClassification = ToolSafetyClassification.risky

    public var declaration: FunctionDeclaration {
        FunctionDeclaration(
            name: name,
            description: description,
            parameters: ToolParameters(
                properties: [
                    "delta_y": ToolProperty(type: "NUMBER", description: "Vertical scroll amount in points (positive scrolls up, negative scrolls down)."),
                    "delta_x": ToolProperty(type: "NUMBER", description: "Horizontal scroll amount in points."),
                    "x": ToolProperty(type: "NUMBER", description: "Optional X coordinate where scroll should occur."),
                    "y": ToolProperty(type: "NUMBER", description: "Optional Y coordinate where scroll should occur.")
                ],
                required: ["delta_y"]
            )
        )
    }

    private let driver: ComputerInputDriving
    private let preflight: InputPreflight
    private var session: ComputerControlSession { preflight.session }

    public init(driver: ComputerInputDriving = SystemComputerInputDriver(), preflight: InputPreflight) {
        self.driver = driver
        self.preflight = preflight
    }

    public func requiredPermissions(for arguments: [String: AnyCodable]) -> [PermissionType] {
        [.accessibility]
    }

    public func confirmation(for arguments: [String: AnyCodable]) -> ToolConfirmation? {
        let deltaY = arguments["delta_y"]?.doubleValue ?? 0
        let deltaX = arguments["delta_x"]?.doubleValue ?? 0
        let app = session.state.currentScope?.bundleIdentifier ?? "active application"
        return ToolConfirmation(
            title: "Scroll Window",
            prompt: "Ivy is about to scroll the active window in \(app). Do it or chicken out?",
            detail: "Action: Scroll\nDelta Y: \(Int(deltaY))\nDelta X: \(Int(deltaX))\nApplication: \(app)"
        )
    }

    public func validate(arguments: [String: AnyCodable]) throws {
        guard let deltaY = arguments["delta_y"]?.doubleValue else {
            throw ToolError.missingArgument("delta_y")
        }
        let deltaX = arguments["delta_x"]?.doubleValue ?? 0
        try ComputerActionValidator.validateScrollDelta(x: deltaX, y: deltaY)
        if let x = arguments["x"]?.doubleValue, let y = arguments["y"]?.doubleValue {
            try ComputerActionValidator.validatePoint(CGPoint(x: x, y: y))
        }
    }

    public func execute(arguments: [String: AnyCodable]) async throws -> ToolResult {
        guard session.state.isActive else {
            return .failure("Computer control session is not active.")
        }
        guard driver.isAuthorized else {
            return .failure("Accessibility permission is required for computer control input, but is not currently granted.")
        }
        guard let deltaY = arguments["delta_y"]?.doubleValue else {
            return .failure("Missing required 'delta_y' argument.")
        }
        let deltaX = arguments["delta_x"]?.doubleValue ?? 0

        let point: CGPoint?
        if let x = arguments["x"]?.doubleValue, let y = arguments["y"]?.doubleValue {
            point = CGPoint(x: x, y: y)
        } else {
            point = nil
        }

        // Scroll events go wherever the pointer is, so it is always put inside the window: at the given point, or the middle.
        let cleared: ClearedTarget
        let at: CGPoint
        do {
            cleared = try await preflight.run(arguments, elementID: nil, keyboard: false)
            let window = ComputerActionVerifier.windowFrame(of: cleared.fresh)
            at = point ?? window.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
            try await preflight.confine([at], to: cleared)
        } catch {
            return .failure(error.localizedDescription)
        }
        let action = ComputerControlAction(kind: .scroll, deltaX: deltaX, deltaY: deltaY, token: cleared.fresh.token)
        let recordResult = session.recordAction(action)
        if case .failure(let err) = recordResult {
            return .failure("Cannot execute scroll: \(err.localizedDescription)")
        }

        do {
            try await preflight.synthetic { try await driver.scroll(at: at, deltaX: deltaX, deltaY: deltaY) }
            return .success("Scrolled by delta (x: \(Int(deltaX)), y: \(Int(deltaY))).")
        } catch {
            return .failure("Scroll failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - ui_move

/// Synthesizes mouse pointer movement to screen coordinates.
public final class UIMoveTool: IvyTool, Sendable {
    public let name = "ui_move"
    public let description = "Moves the mouse cursor to specific coordinates in the active application window."
    public let group = ToolGroup.system
    public let safetyClassification = ToolSafetyClassification.risky

    public var declaration: FunctionDeclaration {
        FunctionDeclaration(
            name: name,
            description: description,
            parameters: ToolParameters(
                properties: [
                    "x": ToolProperty(type: "NUMBER", description: "Target X coordinate in screen points."),
                    "y": ToolProperty(type: "NUMBER", description: "Target Y coordinate in screen points.")
                ],
                required: ["x", "y"]
            )
        )
    }

    private let driver: ComputerInputDriving
    private let preflight: InputPreflight
    private var session: ComputerControlSession { preflight.session }

    public init(driver: ComputerInputDriving = SystemComputerInputDriver(), preflight: InputPreflight) {
        self.driver = driver
        self.preflight = preflight
    }

    public func requiredPermissions(for arguments: [String: AnyCodable]) -> [PermissionType] {
        [.accessibility]
    }

    public func confirmation(for arguments: [String: AnyCodable]) -> ToolConfirmation? {
        let x = arguments["x"]?.doubleValue ?? 0
        let y = arguments["y"]?.doubleValue ?? 0
        return ToolConfirmation(
            title: "Move Cursor",
            prompt: "Ivy is about to move the mouse cursor to (\(Int(x)), \(Int(y))). Do it or chicken out?",
            detail: "Action: Move Cursor\nTarget: (\(Int(x)), \(Int(y)))"
        )
    }

    public func validate(arguments: [String: AnyCodable]) throws {
        guard let x = arguments["x"]?.doubleValue else { throw ToolError.missingArgument("x") }
        guard let y = arguments["y"]?.doubleValue else { throw ToolError.missingArgument("y") }
        try ComputerActionValidator.validatePoint(CGPoint(x: x, y: y))
    }

    public func execute(arguments: [String: AnyCodable]) async throws -> ToolResult {
        guard session.state.isActive else {
            return .failure("Computer control session is not active.")
        }
        guard driver.isAuthorized else {
            return .failure("Accessibility permission is required for computer control input, but is not currently granted.")
        }
        guard let x = arguments["x"]?.doubleValue, let y = arguments["y"]?.doubleValue else {
            return .failure("Missing required coordinates (x, y).")
        }

        let point = CGPoint(x: x, y: y)
        let cleared: ClearedTarget
        do {
            cleared = try await preflight.run(arguments, elementID: nil, keyboard: false)
            try await preflight.confine([point], to: cleared)
        } catch {
            return .failure(error.localizedDescription)
        }
        let action = ComputerControlAction(kind: .move, target: .point(x: x, y: y, displayID: nil), token: cleared.fresh.token)
        let recordResult = session.recordAction(action)
        if case .failure(let err) = recordResult {
            return .failure("Cannot execute move: \(err.localizedDescription)")
        }

        do {
            try await preflight.synthetic { try await driver.move(to: point) }
            return .success("Moved cursor to (\(Int(x)), \(Int(y))).")
        } catch {
            return .failure("Move cursor failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - ui_drag

/// Synthesizes a mouse drag from start coordinates to end coordinates.
public final class UIDragTool: IvyTool, Sendable {
    public let name = "ui_drag"
    public let description = "Drags the mouse from start coordinates to end coordinates."
    public let group = ToolGroup.system
    public let safetyClassification = ToolSafetyClassification.risky

    public var declaration: FunctionDeclaration {
        FunctionDeclaration(
            name: name,
            description: description,
            parameters: ToolParameters(
                properties: [
                    "start_x": ToolProperty(type: "NUMBER", description: "Start X coordinate."),
                    "start_y": ToolProperty(type: "NUMBER", description: "Start Y coordinate."),
                    "end_x": ToolProperty(type: "NUMBER", description: "End X coordinate."),
                    "end_y": ToolProperty(type: "NUMBER", description: "End Y coordinate."),
                    "button": ToolProperty(type: "STRING", description: "Mouse button ('left' or 'right', default 'left').")
                ],
                required: ["start_x", "start_y", "end_x", "end_y"]
            )
        )
    }

    private let driver: ComputerInputDriving
    private let preflight: InputPreflight
    private var session: ComputerControlSession { preflight.session }

    public init(driver: ComputerInputDriving = SystemComputerInputDriver(), preflight: InputPreflight) {
        self.driver = driver
        self.preflight = preflight
    }

    public func requiredPermissions(for arguments: [String: AnyCodable]) -> [PermissionType] {
        [.accessibility]
    }

    public func confirmation(for arguments: [String: AnyCodable]) -> ToolConfirmation? {
        let sx = arguments["start_x"]?.doubleValue ?? 0
        let sy = arguments["start_y"]?.doubleValue ?? 0
        let ex = arguments["end_x"]?.doubleValue ?? 0
        let ey = arguments["end_y"]?.doubleValue ?? 0
        return ToolConfirmation(
            title: "Drag and Drop",
            prompt: "Ivy is about to drag from (\(Int(sx)), \(Int(sy))) to (\(Int(ex)), \(Int(ey))). Do it or chicken out?",
            detail: "Action: Drag\nStart: (\(Int(sx)), \(Int(sy)))\nEnd: (\(Int(ex)), \(Int(ey)))"
        )
    }

    public func validate(arguments: [String: AnyCodable]) throws {
        guard let sx = arguments["start_x"]?.doubleValue else { throw ToolError.missingArgument("start_x") }
        guard let sy = arguments["start_y"]?.doubleValue else { throw ToolError.missingArgument("start_y") }
        guard let ex = arguments["end_x"]?.doubleValue else { throw ToolError.missingArgument("end_x") }
        guard let ey = arguments["end_y"]?.doubleValue else { throw ToolError.missingArgument("end_y") }
        try ComputerActionValidator.validatePoint(CGPoint(x: sx, y: sy))
        try ComputerActionValidator.validatePoint(CGPoint(x: ex, y: ey))
    }

    public func execute(arguments: [String: AnyCodable]) async throws -> ToolResult {
        guard session.state.isActive else {
            return .failure("Computer control session is not active.")
        }
        guard driver.isAuthorized else {
            return .failure("Accessibility permission is required for computer control input, but is not currently granted.")
        }
        guard let sx = arguments["start_x"]?.doubleValue,
              let sy = arguments["start_y"]?.doubleValue,
              let ex = arguments["end_x"]?.doubleValue,
              let ey = arguments["end_y"]?.doubleValue else {
            return .failure("Missing required coordinates for drag.")
        }

        let buttonStr = arguments["button"]?.stringValue?.lowercased() ?? "left"
        let button = MouseButton(rawValue: buttonStr) ?? .left
        let start = CGPoint(x: sx, y: sy)
        let end = CGPoint(x: ex, y: ey)

        let cleared: ClearedTarget
        do {
            cleared = try await preflight.run(arguments, elementID: nil, keyboard: false)
            try await preflight.confine([start, end], to: cleared)
        } catch {
            return .failure(error.localizedDescription)
        }
        let action = ComputerControlAction(kind: .drag, target: .point(x: ex, y: ey, displayID: nil), button: button, token: cleared.fresh.token)
        let recordResult = session.recordAction(action)
        if case .failure(let err) = recordResult {
            return .failure("Cannot execute drag: \(err.localizedDescription)")
        }

        do {
            try await preflight.synthetic { try await driver.drag(from: start, to: end, button: button) }
            return .success("Dragged from (\(Int(sx)), \(Int(sy))) to (\(Int(ex)), \(Int(ey))).")
        } catch {
            return .failure("Drag failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - ui_observe

/// Observes accessible UI elements within the active scoped application.
public final class UIObserveTool: IvyTool, Sendable {
    public let name = "ui_observe"
    public let description = "Observes accessible UI elements within the active application window."
    public let group = ToolGroup.system
    public let safetyClassification = ToolSafetyClassification.safe

    public var declaration: FunctionDeclaration {
        FunctionDeclaration(
            name: name,
            description: description,
            parameters: ToolParameters(
                properties: [
                    "bundle_id": ToolProperty(type: "STRING", description: "Optional bundle ID of target application.")
                ],
                required: []
            )
        )
    }

    private let session: ComputerControlSession
    private let observationProvider: any DesktopObservationProviding

    public init(session: ComputerControlSession, observationProvider: any DesktopObservationProviding) {
        self.session = session
        self.observationProvider = observationProvider
    }

    public func requiredPermissions(for arguments: [String: AnyCodable]) -> [PermissionType] {
        [.accessibility]
    }

    public func execute(arguments: [String: AnyCodable]) async throws -> ToolResult {
        guard let scope = session.state.currentScope else {
            return .failure("No active computer control session scope.")
        }
        do {
            let observation = try await observationProvider.observe(session: session, scope: scope)
            let count = observation.elements.count
            let tokenString = observation.token.id.uuidString
            let summary = "Observed \(count) UI elements in '\(scope.bundleIdentifier)'. Observation Token: \(tokenString)"
            return .success(summary)
        } catch {
            return .failure("Observation failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - control_app

/// Tool enabling the assistant (via chat or voice) to plan an adaptive desktop control task.
/// It dispatches through SafetyGate and sets the task into `awaitingApproval`; it cannot execute autonomously.
/// Proposes a desktop task: Ivy clicks, types and scrolls in one app with its own cursor. Proposing runs nothing,
/// so it needs no card of its own: the task waits on its plan card, and the owner's "Allow control of <app>" click
/// is still the one place a desktop scope is authorized (`TaskEngine.approvePlan`).
/// Lets chat and voice propose a desktop task once the task engine exists.
public final class DesktopTaskRelay: Sendable {
    @MainActor public weak var engine: TaskEngine?

    public init() {}

    public func start(goal: String, scope: ComputerControlScope) async -> TaskStartResult {
        guard let engine = await engine else { return .rejected(reason: "Desktop control isn't available right now.") }
        return await engine.startAdaptiveDesktop(goal: goal, scope: scope)
    }
}

public final class ControlAppTool: IvyTool, Sendable {
    public let name = "control_app"
    public let description = "Proposes a task in which Ivy uses its own cursor to click, type and scroll inside one application's window, step by step (for example: type a search into a web page in Safari, fill a form, press buttons in Calculator). Use it whenever the request means operating an app's window rather than something the app can do from a script. The owner must allow control of the app before anything happens."
    public let group = ToolGroup.core
    public let safetyClassification = ToolSafetyClassification.safe

    public var declaration: FunctionDeclaration {
        FunctionDeclaration(
            name: name,
            description: description,
            parameters: ToolParameters(
                properties: [
                    "bundle_id": ToolProperty(type: "STRING", description: "Target application bundle identifier, e.g. 'com.apple.TextEdit'."),
                    "goal": ToolProperty(type: "STRING", description: "Goal or instructions for the desktop control task.")
                ],
                required: ["bundle_id", "goal"]
            )
        )
    }

    private let onStartTask: @Sendable (String, ComputerControlScope) async -> TaskStartResult
    private let isDesktopActive: @Sendable () -> Bool

    public init(
        onStartTask: @escaping @Sendable (String, ComputerControlScope) async -> TaskStartResult,
        isDesktopActive: @escaping @Sendable () -> Bool = { false }
    ) {
        self.onStartTask = onStartTask
        self.isDesktopActive = isDesktopActive
    }

    public func requiredPermissions(for arguments: [String: AnyCodable]) -> [PermissionType] {
        [.accessibility]
    }

    public func confirmation(for arguments: [String: AnyCodable]) -> ToolConfirmation? {
        let bundleID = arguments["bundle_id"]?.stringValue ?? "target app"
        let goal = arguments["goal"]?.stringValue ?? "desktop task"
        return ToolConfirmation(
            title: "Control Application",
            prompt: "Plan a desktop control session to operate \(bundleID) for: \"\(goal)\"?",
            detail: "Application: \(bundleID)\nGoal: \(goal)\nNotice: Actions will be executed step-by-step with safety checks."
        )
    }

    public func validate(arguments: [String: AnyCodable]) throws {
        guard let bundleID = arguments["bundle_id"]?.stringValue, !bundleID.isEmpty else {
            throw ToolError.missingArgument("bundle_id")
        }
        guard let goal = arguments["goal"]?.stringValue, !goal.isEmpty else {
            throw ToolError.missingArgument("goal")
        }
        let scope = ComputerControlScope(bundleIdentifier: bundleID)
        guard scope.isPermittedApp else {
            throw ToolError.invalidArgument("Application '\(bundleID)' is a restricted system surface.")
        }
    }

    public func execute(arguments: [String: AnyCodable]) async throws -> ToolResult {
        guard !isDesktopActive() else {
            return .failure("A desktop control session is already active. Only one desktop session can control the cursor and keyboard at a time.")
        }
        guard let bundleID = arguments["bundle_id"]?.stringValue,
              let goal = arguments["goal"]?.stringValue else {
            return .failure("Missing bundle_id or goal argument.")
        }
        let scope = ComputerControlScope(bundleIdentifier: bundleID)
        guard scope.isPermittedApp else {
            return .failure("Control of '\(bundleID)' is prohibited for security.")
        }

        let startResult = await onStartTask(goal, scope)
        switch startResult {
        case .started:
            return .success("Desktop control task planned for \(bundleID): \"\(goal)\". Please review and approve the task in Ivy's window.")
        case .rejected(let reason):
            return .failure("Could not start desktop task: \(reason)")
        }
    }
}
