import Foundation

/// Dispatches Gemini FunctionCalls to registered IvyTools and handles execution results and errors.
public final class ToolDispatcher: Sendable {
    public let registry: ToolRegistry
    public let safetyGate: SafetyGateProtocol
    public let permissions: PermissionManaging
    public let activity = ToolActivity()
    /// Where calls that ran without a card are written down. Nil: not logged.
    public let actionLog: ActionLog?

    public init(
        registry: ToolRegistry,
        safetyGate: SafetyGateProtocol = PassThroughSafetyGate(),
        permissions: PermissionManaging = SystemPermissionManager(),
        actionLog: ActionLog? = nil
    ) {
        self.registry = registry
        self.safetyGate = safetyGate
        self.permissions = permissions
        self.actionLog = actionLog
    }

    /// Dispatches a single FunctionCall and produces a FunctionResponse.
    public func dispatch(_ call: FunctionCall, requestMessageID: UUID? = nil) async -> FunctionResponse {
        let id = await activity.begin(call, requestMessageID: requestMessageID)
        var unasked: (action: String, why: String)?
        let response = await execute(call, activityID: id) { unasked = $0 }
        await activity.complete(id, response: response)
        if let unasked, response.response["success"]?.boolValue == true {
            actionLog?.append(action: unasked.action, why: unasked.why)
        }
        return response
    }

    /// `ranUnasked` hears what a call that passes the gate without a card would do, and why it didn't ask.
    private func execute(_ call: FunctionCall, activityID: UUID,
                         ranUnasked: ((action: String, why: String)) -> Void) async -> FunctionResponse {
        guard let tool = registry.tool(named: call.name) else {
            return FunctionResponse(
                name: call.name,
                response: [
                    "error": AnyCodable("Tool '\(call.name)' is not recognized."),
                    "success": AnyCodable(false),
                    "toolNotFound": AnyCodable(true)
                ],
                id: call.id
            )
        }

        // 1. Argument validation before SafetyGate
        do {
            try tool.validate(arguments: call.args)
        } catch {
            return FunctionResponse(
                name: call.name,
                response: [
                    "error": AnyCodable(error.localizedDescription),
                    "success": AnyCodable(false),
                    "validationError": AnyCodable(true)
                ],
                id: call.id
            )
        }

        // 2. SafetyGate evaluation & confirmation
        let decision = await safetyGate.evaluate(tool: tool, call: call)
        switch decision {
        case .reject(let reason):
            let isCancelled = reason.localizedCaseInsensitiveContains("cancel")
            var resp: [String: AnyCodable] = [
                "error": AnyCodable(reason),
                "success": AnyCodable(false),
                "rejected": AnyCodable(true)
            ]
            if isCancelled {
                resp["cancelled"] = AnyCodable(true)
            }
            return FunctionResponse(
                name: call.name,
                response: resp,
                id: call.id
            )
        case .approve:
            if ActionLog.loggedSafeTools.contains(tool.name) {
                ranUnasked((ActionLog.describe(tool: tool, call: call), "Opening an app never asks"))
            }
        case .approvedByGrant(let category):
            await activity.markAllowedByGrant(activityID, category: category)
            ranUnasked((ActionLog.describe(tool: tool, call: call), "Your standing grant: \(category)"))
        case .approvedForTask(let app):
            await activity.markAllowedForTask(activityID, app: app)
            ranUnasked((ActionLog.describe(tool: tool, call: call), "A routine action in \(app), which you approved for this task"))
        }

        // 3. macOS permissions: only now, so the user is never prompted for access to something they
        // haven't agreed to let Ivy do.
        for permission in tool.requiredPermissions(for: call.args) {
            let state = await permissions.requestPermission(for: permission)
            guard state == .authorized else {
                var response: [String: AnyCodable] = [
                    "error": AnyCodable("\(permission.displayName) access is \(state == .unsupported ? "not available" : "not allowed") for Ivy. "
                        + "The user can turn it on in System Settings › Privacy & Security › \(permission.displayName), then ask again."),
                    "success": AnyCodable(false),
                    "permissionDenied": AnyCodable(true),
                    "permission": AnyCodable(permission.rawValue)
                ]
                if let url = permission.settingsURL {
                    response["settingsURL"] = AnyCodable(url.absoluteString)
                }
                return FunctionResponse(name: call.name, response: response, id: call.id)
            }
        }

        do {
            var result = try await tool.execute(arguments: call.args)
            // The v1.0 core tools keep their own limits; everything newer is capped here.
            if tool.group != .core { result = result.capped() }
            if let summary = result.summary, !result.isError {
                return FunctionResponse(
                    name: call.name,
                    response: [
                        "result": AnyCodable(result.output),
                        "success": AnyCodable(true),
                        "summary": AnyCodable(summary)
                    ],
                    id: call.id
                )
            }
            if result.isError {
                return FunctionResponse(
                    name: call.name,
                    response: [
                        "error": AnyCodable(result.output),
                        "success": AnyCodable(false)
                    ],
                    id: call.id
                )
            } else {
                return FunctionResponse(
                    name: call.name,
                    response: [
                        "result": AnyCodable(result.output),
                        "success": AnyCodable(true)
                    ],
                    id: call.id
                )
            }
        } catch {
            return FunctionResponse(
                name: call.name,
                response: [
                    "error": AnyCodable(error.localizedDescription),
                    "success": AnyCodable(false)
                ],
                id: call.id
            )
        }
    }

    /// Dispatches multiple FunctionCalls sequentially and collects their FunctionResponses.
    public func dispatchAll(_ calls: [FunctionCall]) async -> [FunctionResponse] {
        var responses: [FunctionResponse] = []
        for call in calls {
            responses.append(await dispatch(call))
        }
        return responses
    }
}
