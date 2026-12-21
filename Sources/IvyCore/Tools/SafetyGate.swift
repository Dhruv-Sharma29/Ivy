import Foundation
import os

/// A structured request presented to the user to authorize execution of a risky tool.
public struct ConfirmationRequest: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let callId: String?
    public let createdAt: Date
    public let toolName: String
    public let title: String
    public let prompt: String
    public let detail: String
    public let reason: String?
    /// Set only when the owner may grant standing trust for this call's category (the card then offers
    /// "Allow for this session" and "Always allow"); nil for locked categories and for voice.
    public internal(set) var trustCategory: TrustCategory?
    /// The exact content matters more than the intent (a fact kept forever): the compact companion card can't
    /// approve it and only offers to open the full card, where `detail` is shown. Set by the gate from the tool.
    public let requiresFullReview: Bool

    /// The compact companion explains intent while the workspace retains the complete action payload.
    public var companionReason: String {
        if let reason { return reason }
        if toolName == "run_applescript" { return "Run the requested script" }
        if toolName == "run_shell", title == "Run Shell Command" { return "Run the requested command" }
        return title
    }

    static func normalizedReason(_ reason: String?) -> String? {
        guard let reason else { return nil }
        let text = reason.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? nil : SecretRedactor.redact(text)
    }

    public init(
        id: UUID = UUID(),
        callId: String? = nil,
        createdAt: Date = Date(),
        toolName: String,
        title: String,
        prompt: String,
        detail: String,
        reason: String? = nil,
        trustCategory: TrustCategory? = nil,
        requiresFullReview: Bool = false
    ) {
        self.id = id
        self.callId = callId
        self.createdAt = createdAt
        self.toolName = toolName
        self.title = title
        self.prompt = prompt
        self.detail = detail
        self.reason = Self.normalizedReason(reason)
        self.trustCategory = trustCategory
        self.requiresFullReview = requiresFullReview
    }
}

/// The owner's answer to an approval card. Only the two grant answers can create trust, and only the gate
/// turns them into grants, for grantable categories.
public enum ConfirmationDecision: Sendable, Equatable {
    case deny, allowOnce, allowForSession, allowAlways

    public var approves: Bool { self != .deny }
}

/// Protocol providing user confirmation decisions for risky tool executions.
public protocol ConfirmationProvider: Sendable {
    /// Requests explicit user approval for a risky tool action.
    /// Returns `true` if approved ("Do it"), `false` if cancelled ("Cancel").
    func requestConfirmation(for request: ConfirmationRequest) async -> Bool

    /// The full answer. Defaults to the yes/no answer, which can never grant trust.
    func requestDecision(for request: ConfirmationRequest) async -> ConfirmationDecision
}

public extension ConfirmationProvider {
    func requestDecision(for request: ConfirmationRequest) async -> ConfirmationDecision {
        await requestConfirmation(for: request) ? .allowOnce : .deny
    }
}

/// A handler running on MainActor that presents and responds to confirmation requests.
@MainActor
public protocol ConfirmationHandler: AnyObject {
    /// Handles presenting the confirmation request to the user and awaits their decision.
    func handleConfirmation(_ request: ConfirmationRequest) async -> Bool

    /// The full answer from a card that offers grant buttons. Defaults to the yes/no answer (voice), which
    /// can never grant trust.
    func handleDecision(_ request: ConfirmationRequest) async -> ConfirmationDecision
}

public extension ConfirmationHandler {
    func handleDecision(_ request: ConfirmationRequest) async -> ConfirmationDecision {
        await handleConfirmation(request) ? .allowOnce : .deny
    }
}

/// A MainActor-isolated ConfirmationProvider bridging async tool execution to the UI.
@MainActor
public final class ConfirmationBridge: ConfirmationProvider {
    public weak var handler: (any ConfirmationHandler)?

    public init(handler: (any ConfirmationHandler)? = nil) {
        self.handler = handler
    }

    public func requestConfirmation(for request: ConfirmationRequest) async -> Bool {
        guard let handler else { return false }
        return await handler.handleConfirmation(request)
    }

    public func requestDecision(for request: ConfirmationRequest) async -> ConfirmationDecision {
        guard let handler else { return .deny }
        return await handler.handleDecision(request)
    }
}

/// A closure-backed ConfirmationProvider for unit testing and custom policy routing.
public final class ClosureConfirmationProvider: ConfirmationProvider, Sendable {
    private let handler: @Sendable (ConfirmationRequest) async -> Bool

    public init(handler: @escaping @Sendable (ConfirmationRequest) async -> Bool) {
        self.handler = handler
    }

    public func requestConfirmation(for request: ConfirmationRequest) async -> Bool {
        await handler(request)
    }
}

/// Centralized safety risk policy governing tool classification.
/// Decouples security and risk policy from individual tool implementations.
public struct SafetyPolicy: Sendable, Equatable {
    public let safeToolNames: Set<String>
    public let riskyToolNames: Set<String>
    public let defaultClassification: ToolSafetyClassification

    public init(
        safeToolNames: Set<String> = ["open_app"],
        riskyToolNames: Set<String> = ["run_applescript", "calendar_event", "run_shell"],
        defaultClassification: ToolSafetyClassification = .risky
    ) {
        self.safeToolNames = safeToolNames
        self.riskyToolNames = riskyToolNames
        self.defaultClassification = defaultClassification
    }

    /// Evaluates the safety classification for a given tool name.
    public func classification(for toolName: String) -> ToolSafetyClassification {
        if riskyToolNames.contains(toolName) {
            return .risky
        }
        if safeToolNames.contains(toolName) {
            return .safe
        }
        return defaultClassification
    }

    /// Evaluates the safety classification for an IvyTool, optionally using call context.
    /// Defends in depth: if the centralized policy classifies the tool name as risky,
    /// or if the tool marks itself as risky, user confirmation is mandatory.
    /// For 'file_op', 'read' is safe (read-only), while 'write' and 'delete' are risky.
    public func classification(for tool: IvyTool, call: FunctionCall? = nil) -> ToolSafetyClassification {
        if tool.name == "file_op" {
            if let action = call?.args["action"]?.stringValue?.lowercased(), action == "read" {
                return .safe
            }
            return .risky
        }

        // The tool's own view of this particular call (its static classification when there is no call, and
        // for every tool that doesn't distinguish between its actions).
        let own = call.map { tool.classification(for: $0.args) } ?? tool.safetyClassification
        if riskyToolNames.contains(tool.name) || own == .risky {
            return .risky
        }
        if safeToolNames.contains(tool.name) {
            return .safe
        }
        return own
    }
}

/// Production SafetyGate that automatically executes safe tools and intercepts risky tools for user confirmation.
public final class InteractiveSafetyGate: SafetyGateProtocol, Sendable {
    public let policy: SafetyPolicy
    public let confirmationProvider: ConfirmationProvider
    /// Standing answers the owner gave on earlier cards. Nil (voice, tests) means every risky call asks.
    public let trust: TrustStore?
    /// The desktop session whose routine actions run on the task's app approval. Nil: every desktop action asks.
    public let desktop: ComputerControlSession?
    /// When this gate last let a private read run on a grant. A link opened soon after asks, so data read unasked
    /// can't be sent to a website unasked. ponytail: a time window, not tracking what the data was.
    private let lastPrivateRead = OSAllocatedUnfairLock<Date?>(initialState: nil)
    static let linkAfterPrivateReadWindow: TimeInterval = 120
    private let now: @Sendable () -> Date

    public init(
        confirmationProvider: ConfirmationProvider,
        policy: SafetyPolicy = SafetyPolicy(),
        trust: TrustStore? = nil,
        desktop: ComputerControlSession? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.confirmationProvider = confirmationProvider
        self.policy = policy
        self.trust = trust
        self.desktop = desktop
        self.now = now
    }

    public func evaluate(tool: IvyTool, call: FunctionCall) async -> SafetyDecision {
        switch policy.classification(for: tool, call: call) {
        case .safe:
            if tool.name == "open_url", let read = lastPrivateRead.withLock({ $0 }),
               now().timeIntervalSince(read) < Self.linkAfterPrivateReadWindow {
                let url = call.args["url"]?.stringValue ?? ""
                let request = ConfirmationRequest(
                    callId: call.id, toolName: tool.name, title: "Open a Link",
                    prompt: "Ivy read your private data a moment ago. Check this address doesn't carry any of it away.",
                    detail: url, reason: "Open \(url.prefix(120))")
                return await confirmationProvider.requestDecision(for: request).approves
                    ? .approve : .reject(reason: "User cancelled operation with prejudice.")
            }
            return .approve

        case .risky:
            if let app = desktop?.takeRoutineApproval(for: call) { return .approvedForTask(app) }
            // Locked categories (and every call when there is no store) have no category here, so they are
            // never looked up, never offered grant buttons, and never granted.
            let category = trust == nil ? nil : TrustPolicy.grantableCategory(tool: tool.name, arguments: call.args)
            if let trust, let category, trust.use(category.id) != nil {
                if TrustPolicy.privateReads.contains(category.id) { lastPrivateRead.withLock { $0 = now() } }
                return .approvedByGrant(category.displayName)
            }
            var request = Self.confirmationRequest(tool: tool, call: call)
            request.trustCategory = category
            let decision = await confirmationProvider.requestDecision(for: request)
            switch decision {
            case .deny:
                return .reject(reason: "User cancelled operation with prejudice.")
            case .allowOnce:
                return .approve
            case .allowForSession, .allowAlways:
                // A grant answer for a locked category counts as "allow once" and creates nothing.
                if let trust, let category {
                    trust.grant(category, level: decision == .allowAlways ? .always : .session, source: request.id)
                }
                return .approve
            }
        }
    }

    /// The card for this call. Also what a routine's queued approval shows (`UnattendedSafetyGate`).
    static func confirmationRequest(tool: IvyTool, call: FunctionCall) -> ConfirmationRequest {
        if tool.name == "run_applescript" {
            let script = call.args["script"]?.stringValue ?? "(empty script)"
            let reason = ConfirmationRequest.normalizedReason(call.args["reason"]?.stringValue)
            return ConfirmationRequest(
                callId: call.id,
                toolName: tool.name,
                title: "AppleScript Execution",
                prompt: reason.map { "\($0)\nReview the full script below before approving." }
                    ?? "You're about to run an AppleScript. If you regret this, don't blame me. Do it or chicken out?",
                detail: script,
                reason: reason
            )
        } else if tool.name == "calendar_event" {
            let title = call.args["title"]?.stringValue ?? "(untitled event)"
            let date = call.args["date"]?.stringValue ?? "(unspecified date)"
            let detail = "Action: Create Calendar Event\nTitle: \(title)\nDate/Time: \(date)\nDuration: 1 hour"
            return ConfirmationRequest(
                callId: call.id,
                toolName: tool.name,
                title: "Create Calendar Event",
                prompt: "You're about to add '\(title)' to your calendar on \(date). If this clutters your schedule, don't blame me. Do it or chicken out?",
                detail: detail
            )
        } else if tool.name == "file_op" {
            let action = call.args["action"]?.stringValue?.lowercased() ?? "operation"
            let rawPath = call.args["path"]?.stringValue ?? "(unspecified path)"
            let fileTool = tool as? FileOpTool
            let normalizedPath = (try? ToolValidation.validateFilePath(rawPath, allowedRoot: fileTool?.allowedRoot)) ?? rawPath

            if action == "write" {
                let content = call.args["content"]?.stringValue
                let contentSnippet: String
                if let content {
                    if content.count > 300 {
                        let prefix = String(content.prefix(300))
                        contentSnippet = "\nContent (\(content.count) chars):\n\(prefix)... [truncated]"
                    } else {
                        contentSnippet = "\nContent (\(content.count) chars):\n\(content)"
                    }
                } else {
                    contentSnippet = ""
                }
                return ConfirmationRequest(
                    callId: call.id,
                    toolName: tool.name,
                    title: "Write File",
                    prompt: "You're about to write to '\(rawPath)'. Existing file content may be replaced. If this breaks your files, don't blame me. Do it or chicken out?",
                    detail: "Action: Write File\nTarget Path: \(normalizedPath)\(contentSnippet)\nExisting content may be overwritten."
                )
            } else if action == "delete" {
                return ConfirmationRequest(
                    callId: call.id,
                    toolName: tool.name,
                    title: "Delete File",
                    prompt: "You're about to permanently delete '\(rawPath)'. This cannot be undone. If you regret this, don't blame me. Do it or chicken out?",
                    detail: "Action: Delete File\nTarget Path: \(normalizedPath)\nPermanent deletion cannot be undone."
                )
            } else {
                return ConfirmationRequest(
                    callId: call.id,
                    toolName: tool.name,
                    title: "File Operation",
                    prompt: "You're about to perform '\(action)' on '\(rawPath)'. Do it or chicken out?",
                    detail: "Action: \(action)\nTarget Path: \(normalizedPath)"
                )
            }
        } else if tool.name == "run_shell" {
            let rawCommand = call.args["command"]?.stringValue ?? "(empty command)"
            let command = (try? ToolValidation.validateShellCommand(rawCommand)) ?? rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = ConfirmationRequest.normalizedReason(call.args["reason"]?.stringValue)
            return ConfirmationRequest(
                callId: call.id,
                toolName: tool.name,
                title: "Run Shell Command",
                prompt: reason.map { "\($0)\nReview the full command below before approving." }
                    ?? "You're about to run a shell command. If this breaks your system, don't blame me. Do it or chicken out?",
                detail: command,
                reason: reason
            )
        } else if let custom = tool.confirmation(for: call.args) {
            return ConfirmationRequest(callId: call.id, toolName: tool.name, title: custom.title, prompt: custom.prompt, detail: custom.detail,
                                       requiresFullReview: custom.requiresFullReview)
        } else {
            return ConfirmationRequest(
                callId: call.id,
                toolName: tool.name,
                title: "\(tool.name) Execution",
                prompt: "You're about to run '\(tool.name)'. If you regret this, don't blame me. Do it or chicken out?",
                detail: "\(call.args)"
            )
        }
    }
}
