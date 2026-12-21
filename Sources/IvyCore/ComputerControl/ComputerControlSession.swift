import Foundation
import os

/// Errors encountered during computer control session management and action validation.
public enum ComputerControlSessionError: Error, LocalizedError, Equatable, Sendable {
    case sessionNotActive
    case unauthorizedScope
    case prohibitedApplication(String)
    case staleOrExpiredToken
    case tokenMismatch
    case invalidTargetLocation
    case sessionPaused(ComputerControlPauseReason)
    case actionLimitExceeded

    public var errorDescription: String? {
        switch self {
        case .sessionNotActive:
            return "No computer control session is currently active."
        case .unauthorizedScope:
            return "The target application has not been authorized for computer control."
        case .prohibitedApplication(let id):
            return "Control of sensitive application '\(id)' is prohibited."
        case .staleOrExpiredToken:
            return "The observation token has expired. Fresh observation required."
        case .tokenMismatch:
            return "Action token does not match the active session revision."
        case .invalidTargetLocation:
            return "The requested click or move target is invalid or out of bounds."
        case .sessionPaused(let reason):
            return "Session is currently paused: \(reason.rawValue)"
        case .actionLimitExceeded:
            return "The maximum allowed actions for this control session was reached."
        }
    }
}

/// Thread-safe manager governing the lifecycle and action authorization of a computer control session.
public final class ComputerControlSession: @unchecked Sendable {
    public let id: UUID
    private let lock = OSAllocatedUnfairLock(initialState: SessionState())
    private let clock: @Sendable () -> Date

    private struct SessionState {
        var state: ComputerControlSessionState = .idle
        var revision: Int = 0
        var currentToken: ObservationToken? = nil
        var actionCount: Int = 0
        let maxActions: Int = 40
        var approvalBasis: (callID: String, observation: DesktopObservation)? = nil
        var routine: (callID: String, app: String)? = nil
        var syntheticInputHandler: (@Sendable () -> Void)? = nil
        var beforePointerInput: (@Sendable () async -> Void)? = nil
        var clickThroughWindowNumbers: Set<Int> = []
        var deliveringInput = false
        var inputEndedAt: Date = .distantPast
    }

    public init(id: UUID = UUID(), clock: @escaping @Sendable () -> Date = { Date() }) {
        self.id = id
        self.clock = clock
    }

    /// Current lifecycle state of the session.
    public var state: ComputerControlSessionState {
        lock.withLock { $0.state }
    }

    /// Currently authorized scope, if any.
    public var currentScope: ComputerControlScope? {
        lock.withLock { $0.state.currentScope }
    }

    /// Current observation token, if active.
    public var currentToken: ObservationToken? {
        lock.withLock { $0.currentToken }
    }

    /// Records the observation one dispatched call's approval card is based on. After approval that call's tool takes
    /// it (once) and refuses input if a fresh observation no longer matches it.
    public func setApprovalBasis(_ observation: DesktopObservation, for callID: String) {
        lock.withLock { $0.approvalBasis = (callID, observation) }
    }

    /// The basis for `callID`, left in place: what the approval card describes.
    public func approvalBasis(for callID: String?) -> DesktopObservation? {
        lock.withLock { s in s.approvalBasis.flatMap { $0.callID == callID ? $0.observation : nil } }
    }

    /// The basis for `callID`, removed so it can't approve a second action. A different call's basis is removed too.
    public func takeApprovalBasis(for callID: String?) -> DesktopObservation? {
        lock.withLock { s in
            defer { s.approvalBasis = nil }
            return s.approvalBasis.flatMap { $0.callID == callID ? $0.observation : nil }
        }
    }

    /// The coordinator marks one call as routine in the task's approved app (`DesktopTaskAllowance`).
    public func markRoutine(_ callID: String, app: String) {
        lock.withLock { $0.routine = (callID, app) }
    }

    /// The app's name when `call` is the call marked routine and the session is active; the mark is used up either
    /// way, so it can't cover a second call. The gate asks this before showing a desktop card.
    public func takeRoutineApproval(for call: FunctionCall) -> String? {
        lock.withLock { s in
            defer { s.routine = nil }
            guard case .active = s.state, let mark = s.routine, mark.callID == call.id,
                  mark.callID == call.args[InputPreflight.approvalIDKey]?.stringValue else { return nil }
            return mark.app
        }
    }

    /// The app sets this so its physical-takeover monitor can tell Ivy's own synthetic input from the user's.
    public func setSyntheticInputHandler(_ handler: (@Sendable () -> Void)?) {
        lock.withLock { $0.syntheticInputHandler = handler }
    }

    /// The app sets this to take its target highlight off screen, so it can't be what a click hits.
    public func setBeforePointerInputHandler(_ handler: (@Sendable () async -> Void)?) {
        lock.withLock { $0.beforePointerInput = handler }
    }

    /// Called by the input tools before they hit-test and post pointer input.
    public func prepareForPointerInput() async {
        await lock.withLock { $0.beforePointerInput }?()
    }

    /// Windows of Ivy's that clicks pass through (the target highlight): the hit-test looks past them, and past
    /// nothing else of Ivy's.
    public var clickThroughWindowNumbers: Set<Int> {
        lock.withLock { $0.clickThroughWindowNumbers }
    }

    public func setClickThroughWindowNumbers(_ numbers: Set<Int>) {
        lock.withLock { $0.clickThroughWindowNumbers = numbers }
    }

    /// How long after an approved action's input ends a physical event still counts as taking it over: covers the
    /// delay before the global monitor sees an event the user made during the input.
    public static let takeoverGrace: TimeInterval = 0.25

    /// Set by the input tools for exactly the time an approved action's input is being posted.
    public func setDeliveringInput(_ delivering: Bool) {
        let now = clock()
        lock.withLock { s in
            if s.deliveringInput && !delivering { s.inputEndedAt = now }
            s.deliveringInput = delivering
        }
    }

    /// Whether the user's mouse or keyboard would be taking over Ivy's input right now. Clicks and keys while an
    /// approval card waits, or while Ivy observes or decides, are the user's own business: what they change is
    /// caught by the post-approval comparison, not by pausing.
    public var isDeliveringInput: Bool {
        let now = clock()
        return lock.withLock { $0.deliveringInput || now.timeIntervalSince($0.inputEndedAt) <= Self.takeoverGrace }
    }

    /// Called by the input tools immediately before and after they post synthetic events.
    public func noteSyntheticInput() {
        lock.withLock { $0.syntheticInputHandler }?()
    }

    /// Requests and activates a session with explicit user consent.
    public func start(goal: String, scope: ComputerControlScope) -> Result<ObservationToken, ComputerControlSessionError> {
        guard scope.isPermittedApp else {
            return .failure(.prohibitedApplication(scope.bundleIdentifier))
        }
        guard scope.isAuthorized else {
            return .failure(.unauthorizedScope)
        }

        return lock.withLock { state -> Result<ObservationToken, ComputerControlSessionError> in
            state.revision += 1
            state.actionCount = 0
            state.approvalBasis = nil
            let token = ObservationToken(sessionID: self.id, revision: state.revision, now: self.clock())
            state.currentToken = token
            state.state = .active(goal: goal, scope: scope, token: token)
            return .success(token)
        }
    }

    /// Issues a fresh observation token for the active session (e.g. after a new observation).
    public func issueToken() -> Result<ObservationToken, ComputerControlSessionError> {
        lock.withLock { state -> Result<ObservationToken, ComputerControlSessionError> in
            guard case .active(let goal, let scope, _) = state.state else {
                return .failure(.sessionNotActive)
            }
            state.revision += 1
            let token = ObservationToken(sessionID: self.id, revision: state.revision, now: self.clock())
            state.currentToken = token
            state.state = .active(goal: goal, scope: scope, token: token)
            return .success(token)
        }
    }

    /// Validates an incoming action before it reaches the SafetyGate or executor.
    public func validateAction(_ action: ComputerControlAction) -> Result<Void, ComputerControlSessionError> {
        let now = clock()
        return lock.withLock { state -> Result<Void, ComputerControlSessionError> in
            switch state.state {
            case .paused(_, _, let reason):
                return .failure(.sessionPaused(reason))
            case .active(_, let scope, _):
                guard scope.isAuthorized else {
                    return .failure(.unauthorizedScope)
                }
                guard scope.isPermittedApp else {
                    return .failure(.prohibitedApplication(scope.bundleIdentifier))
                }
                if let target = action.target, !target.isValid {
                    return .failure(.invalidTargetLocation)
                }
                // Actions requiring observation must supply a valid matching token
                if action.kind != .observe {
                    guard let token = action.token else {
                        return .failure(.staleOrExpiredToken)
                    }
                    guard token.isValid(for: self.id, at: now) else {
                        return .failure(.staleOrExpiredToken)
                    }
                    guard let current = state.currentToken, current.id == token.id, current.revision == token.revision else {
                        return .failure(.tokenMismatch)
                    }
                }
                state.actionCount += 1
                if state.actionCount > state.maxActions {
                    return .failure(.actionLimitExceeded)
                }
                return .success(())
            default:
                return .failure(.sessionNotActive)
            }
        }
    }

    /// Records and validates an executed or proposed action against session budgets and tokens.
    public func recordAction(_ action: ComputerControlAction) -> Result<Void, ComputerControlSessionError> {
        validateAction(action)
    }

    /// Pauses the session (e.g. user takeover or window focus loss).
    public func pause(reason: ComputerControlPauseReason) {
        let paused = lock.withLock { state -> ComputerControlScope? in
            guard case .active(let goal, let scope, _) = state.state else { return nil }
            state.currentToken = nil
            state.state = .paused(goal: goal, scope: scope, reason: reason)
            return scope
        }
        // Evidence for real runs: a reason code and the app, never screen or typed text.
        if let paused { print("[DESKTOP] paused reason=\(reason) app=\(paused.bundleIdentifier)") }
    }

    /// Resumes a paused session, issuing a fresh observation token.
    public func resume() -> Result<ObservationToken, ComputerControlSessionError> {
        lock.withLock { state -> Result<ObservationToken, ComputerControlSessionError> in
            guard case .paused(let goal, let scope, _) = state.state else {
                return .failure(.sessionNotActive)
            }
            guard scope.isAuthorized else {
                return .failure(.unauthorizedScope)
            }
            state.revision += 1
            let token = ObservationToken(sessionID: self.id, revision: state.revision, now: self.clock())
            state.currentToken = token
            state.state = .active(goal: goal, scope: scope, token: token)
            return .success(token)
        }
    }

    /// Transitions or expands authorized scope to a new target application after user review.
    public func transitionScope(to newScope: ComputerControlScope) -> Result<ObservationToken, ComputerControlSessionError> {
        guard newScope.isPermittedApp else {
            return .failure(.prohibitedApplication(newScope.bundleIdentifier))
        }
        guard newScope.isAuthorized else {
            return .failure(.unauthorizedScope)
        }
        return lock.withLock { state -> Result<ObservationToken, ComputerControlSessionError> in
            let goal: String
            switch state.state {
            case .active(let g, _, _), .paused(let g, _, _):
                goal = g
            default:
                return .failure(.sessionNotActive)
            }
            state.revision += 1
            let token = ObservationToken(sessionID: self.id, revision: state.revision, now: self.clock())
            state.currentToken = token
            state.state = .active(goal: goal, scope: newScope, token: token)
            return .success(token)
        }
    }

    /// Stops or cancels the session.
    public func stop(reason: String = "User stopped session") {
        lock.withLock { state in
            let goal: String
            switch state.state {
            case .active(let g, _, _), .paused(let g, _, _), .requested(let g, _):
                goal = g
            case .idle, .completed, .cancelled, .failed:
                goal = ""
            }
            state.currentToken = nil
            state.approvalBasis = nil
            state.state = .cancelled(goal: goal, reason: reason)
        }
    }

    /// Marks the session successfully completed.
    public func complete(summary: String) {
        lock.withLock { state in
            let goal: String
            switch state.state {
            case .active(let g, _, _), .paused(let g, _, _):
                goal = g
            default:
                goal = ""
            }
            state.currentToken = nil
            state.state = .completed(goal: goal, summary: summary)
        }
    }
}
