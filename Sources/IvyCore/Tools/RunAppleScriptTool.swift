import Foundation

/// Ivy tool for executing AppleScript snippets via AppleScriptExecutorProtocol.
public final class RunAppleScriptTool: IvyTool, Sendable {
    public let name: String = "run_applescript"
    public let description: String = "Runs an AppleScript to automate an app or read system state, never to open a web page, a site or a video (open_url does that)."

    public var safetyClassification: ToolSafetyClassification {
        .risky
    }

    public let declaration: FunctionDeclaration = FunctionDeclaration(
        name: "run_applescript",
        description: "Runs an AppleScript to automate an app or read system state, never to open a web page, a site or a video (open_url does that).",
        parameters: ToolParameters(
            type: "OBJECT",
            properties: [
                "script": ToolProperty(
                    type: "STRING",
                    description: "The valid AppleScript code string to execute."
                ),
                "reason": ToolProperty(
                    type: "STRING",
                    description: "Always include a short, specific plain-language sentence explaining what this script will do and why, for the approval bubble. Name the target app or item and material changes. Example: Set the Music app's volume to 50%. Do not use a generic script-execution label."
                )
            ],
            required: ["script", "reason"]
        )
    )

    private let executor: AppleScriptExecutorProtocol

    public init(executor: AppleScriptExecutorProtocol = SystemAppleScriptExecutor()) {
        self.executor = executor
    }

    public func validate(arguments: [String: AnyCodable]) throws {
        guard let scriptValue = arguments["script"] else {
            throw ToolError.missingArgument("script")
        }

        guard let rawScript = scriptValue.stringValue else {
            throw ToolError.invalidArgument("Argument 'script' must be a string.")
        }

        _ = try ToolValidation.validateAppleScript(rawScript)
    }

    public func execute(arguments: [String: AnyCodable]) async throws -> ToolResult {
        guard let scriptValue = arguments["script"] else {
            throw ToolError.missingArgument("script")
        }

        guard let rawScript = scriptValue.stringValue else {
            throw ToolError.invalidArgument("Argument 'script' must be a string.")
        }

        let validatedScript = try ToolValidation.validateAppleScript(rawScript)

        do {
            let output = try await executor.execute(script: validatedScript)
            return ToolResult.success(output)
        } catch let toolErr as ToolError {
            return ToolResult.failure(toolErr.localizedDescription)
        } catch {
            return ToolResult.failure("AppleScript execution error: \(error.localizedDescription)")
        }
    }
}
