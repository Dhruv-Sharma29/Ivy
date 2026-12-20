import Foundation

/// The gate for routines, which run while the owner may be away. Safe calls run; every risky call is refused
/// without any UI and queued for the owner instead. It has no trust store, so it never uses or creates a grant:
/// a risky call is queued even when the owner granted its category in chat.
public final class UnattendedSafetyGate: SafetyGateProtocol, Sendable {
    public let policy: SafetyPolicy
    private let store: RoutineStore
    private let routineID: UUID
    private let now: @Sendable () -> Date

    public init(store: RoutineStore, routineID: UUID, policy: SafetyPolicy = SafetyPolicy(),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.routineID = routineID
        self.policy = policy
        self.now = now
    }

    public func evaluate(tool: IvyTool, call: FunctionCall) async -> SafetyDecision {
        if policy.classification(for: tool, call: call) == .safe { return .approve }
        let approval = QueuedApproval(toolName: tool.name, arguments: call.args, routineID: routineID, queuedAt: now())
        let outcome = store.queue(approval)
        print("[ROUTINE] risky_call outcome=\(outcome) routine=\(routineID) tool=\(tool.name)")
        return .reject(reason: outcome == .full ? Self.fullReason : Self.queuedReason)
    }

    static let queuedReason = "Queued for the owner's approval; routines never run risky actions on their own."
    static let fullReason = "Not queued: \(RoutineStore.maxApprovals) approvals are already waiting. Review or dismiss some first."
}

/// Reports macOS permissions without ever asking for them: a routine must not put a system prompt in front of an
/// owner who may be away. A permission that isn't already on fails the step.
public struct StatusOnlyPermissions: PermissionManaging {
    private let base: PermissionManaging

    public init(_ base: PermissionManaging) {
        self.base = base
    }

    public func status(for type: PermissionType) -> PermissionState {
        base.status(for: type)
    }

    public func requestPermission(for type: PermissionType) async -> PermissionState {
        base.status(for: type)
    }
}
