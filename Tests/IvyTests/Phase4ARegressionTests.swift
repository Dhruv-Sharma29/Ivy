import Testing
import Foundation
@testable import IvyCore

// Phase 4A's chat and tool invariants. The read-aloud (ElevenLabs) suites 1-9 were removed with the feature in UI v2.

// ==================================================
// 10. REGRESSION TESTS (Invariants 60 - 70)
// ==================================================

private final class Phase4ARegressionGeminiClient: GeminiClientProtocol, @unchecked Sendable {
    var step = 0
    var handler: (@Sendable (Int, [ChatMessage]) -> ModelTurnResponse)?

    init(handler: (@Sendable (Int, [ChatMessage]) -> ModelTurnResponse)? = nil) {
        self.handler = handler
    }

    func generateContent(
        history: [ChatMessage],
        systemPrompt: String,
        apiKey: String
    ) async throws -> String {
        return "Sarcastic Ivy reply"
    }

    func generateContent(
        history: [ChatMessage],
        systemPrompt: String,
        tools: [ToolDeclarationWrapper]?,
        apiKey: String
    ) async throws -> ModelTurnResponse {
        step += 1
        if let handler {
            return handler(step, history)
        }
        return ModelTurnResponse(text: "Default response", functionCalls: [])
    }
}

@Suite("Phase 4A - 10. Regression Tests")
struct Phase4ARegressionTests {
    @Test("60. Text chat works normally")
    @MainActor
    func test60_textChatWorksNormally() async {
        let mockGemini = MockGeminiClient()
        mockGemini.stubbedResponse = "Ivy sarcastic text reply"
        let brain = IvyBrain(client: mockGemini, apiKey: "valid_gemini_key")

        await brain.send("Hello Ivy")

        #expect(brain.messages.count == 2)
        #expect(brain.messages[0].text == "Hello Ivy")
        #expect(brain.messages[1].text == "Ivy sarcastic text reply")
        #expect(!brain.messages[1].isError)
    }

    @Test("61. Gemini function calling works normally")
    func test61_geminiFunctionCallingWorksNormally() async {
        let ws = MockWorkspace()
        ws.knownApps["safari.app"] = URL(fileURLWithPath: "/Applications/Safari.app")
        let registry = ToolRegistry(tools: [OpenAppTool(workspace: ws)])
        let dispatcher = ToolDispatcher(registry: registry)

        let call = FunctionCall(name: "open_app", args: ["name": "Safari"], id: "call_61")
        let response = await dispatcher.dispatch(call)

        #expect(response.isSuccess)
        #expect(response.response["result"]?.stringValue?.contains("Safari") == true)
    }

    @Test("62. SafetyGate confirmation flow works normally")
    func test62_safetyGateConfirmationFlowWorksNormally() {
        let policy = SafetyPolicy()
        let shellTool = RunShellTool(executor: MockShellExecutor())
        let applescriptTool = RunAppleScriptTool(executor: MockAppleScriptExecutor())
        let openAppTool = OpenAppTool(workspace: MockWorkspace())

        #expect(policy.classification(for: shellTool) == .risky)
        #expect(policy.classification(for: applescriptTool) == .risky)
        #expect(policy.classification(for: openAppTool) == .safe)
    }

    @Test("63. User confirmation UI works normally")
    @MainActor
    func test63_userConfirmationUIWorksNormally() async {
        let mockShell = MockShellExecutor()
        mockShell.resultToReturn = ShellCommandResult(
            command: "ls",
            stdout: "file.txt\n",
            stderr: "",
            exitCode: 0,
            duration: 0.01
        )
        let bridge = ConfirmationBridge()
        let safetyGate = InteractiveSafetyGate(confirmationProvider: bridge)
        let registry = ToolRegistry(tools: [RunShellTool(executor: mockShell)])
        let dispatcher = ToolDispatcher(registry: registry, safetyGate: safetyGate)

        let scripted = Phase4ARegressionGeminiClient { s, _ in
            if s == 1 {
                return ModelTurnResponse(
                    text: nil,
                    functionCalls: [FunctionCall(name: "run_shell", args: ["command": "ls"], id: "call_ui_63")]
                )
            } else {
                return ModelTurnResponse(text: "Shell executed successfully", functionCalls: [])
            }
        }

        let brain = IvyBrain(client: scripted, toolDispatcher: dispatcher, apiKey: "key")
        bridge.handler = brain

        let sendTask = Task {
            await brain.send("Run ls")
        }

        // Poll instead of a fixed 20ms sleep, which a loaded main actor can overrun.
        for _ in 0..<1000 where brain.pendingConfirmation == nil { try? await Task.sleep(nanoseconds: 5_000_000) }

        #expect(brain.pendingConfirmation != nil)
        #expect(brain.pendingConfirmation?.toolName == "run_shell")
        #expect(brain.statusIcon == "exclamationmark.shield")

        if let pending = brain.pendingConfirmation {
            brain.respondToPendingConfirmation(id: pending.id, approved: true)
        }

        _ = await sendTask.result

        #expect(brain.pendingConfirmation == nil)
        #expect(mockShell.recordedCommands.map(\.command) == ["ls"])
        #expect(brain.messages.last?.text == "Shell executed successfully")
    }

    @Test("64. open_app tool executes normally")
    func test64_openAppToolExecutesNormally() async throws {
        let ws = MockWorkspace()
        ws.knownApps["safari.app"] = URL(fileURLWithPath: "/Applications/Safari.app")
        let tool = OpenAppTool(workspace: ws)

        let result = try await tool.execute(arguments: ["name": AnyCodable("Safari")])
        #expect(!result.isError)
        #expect(!ws.openedURLs.isEmpty)
    }

    @Test("65. run_applescript tool executes normally")
    func test65_runAppleScriptToolExecutesNormally() async throws {
        let mockAS = MockAppleScriptExecutor()
        mockAS.outputToReturn = "42"
        let tool = RunAppleScriptTool(executor: mockAS)

        let result = try await tool.execute(arguments: ["script": AnyCodable("return 42")])
        #expect(!result.isError)
        #expect(result.output == "42")
        #expect(mockAS.executedScripts == ["return 42"])
    }

    @Test("66. calendar_event tool executes normally")
    func test66_calendarEventToolExecutesNormally() async throws {
        let mockExecutor = MockCalendarExecutor()
        let tool = CalendarEventTool(executor: mockExecutor)

        let result = try await tool.execute(arguments: [
            "title": AnyCodable("Doctor Appointment"),
            "date": AnyCodable("2026-10-01T10:00:00Z")
        ])
        #expect(!result.isError)
        #expect(mockExecutor.recordedCalls.count == 1)
        #expect(mockExecutor.recordedCalls[0].title == "Doctor Appointment")
    }

    @Test("67. file_op tool executes normally")
    func test67_fileOpToolExecutesNormally() async throws {
        let mockExecutor = MockFileExecutor()
        let allowedRoot = URL(fileURLWithPath: "/Users/test/workspace")
        let tool = FileOpTool(executor: mockExecutor, allowedRoot: allowedRoot)

        let filePath = allowedRoot.appendingPathComponent("test.txt").path
        let writeResult = try await tool.execute(arguments: [
            "action": AnyCodable("write"),
            "path": AnyCodable("test.txt"),
            "content": AnyCodable("Hello FileOp")
        ])
        #expect(!writeResult.isError)
        #expect(mockExecutor.files[filePath] == "Hello FileOp")

        let readResult = try await tool.execute(arguments: [
            "action": AnyCodable("read"),
            "path": AnyCodable("test.txt")
        ])
        #expect(!readResult.isError)
        #expect(readResult.output == "Hello FileOp")
    }

    @Test("68. run_shell tool executes normally")
    func test68_runShellToolExecutesNormally() async throws {
        let mockShell = MockShellExecutor()
        mockShell.resultToReturn = ShellCommandResult(
            command: "echo hello world",
            stdout: "hello world\n",
            stderr: "",
            exitCode: 0,
            duration: 0.01
        )
        let tool = RunShellTool(executor: mockShell)

        let result = try await tool.execute(arguments: ["command": AnyCodable("echo hello world")])
        #expect(!result.isError)
        #expect(result.output == "hello world")
        #expect(mockShell.recordedCommands.map(\.command) == ["echo hello world"])
    }

    @Test("69. thought_signature is preserved")
    func test69_thoughtSignatureIsPreserved() throws {
        let part = Part(
            text: nil,
            functionCall: FunctionCall(name: "open_app", args: ["name": AnyCodable("Safari")], id: "call_69"),
            functionResponse: nil,
            thoughtSignature: "sig_phase4a_12345"
        )
        let data = try JSONEncoder().encode(part)
        let decoded = try JSONDecoder().decode(Part.self, from: data)
        #expect(decoded.thoughtSignature == "sig_phase4a_12345")
        #expect(decoded.functionCall?.name == "open_app")
        #expect(decoded.functionCall?.id == "call_69")
    }

    @Test("70. Gemini API retry resilience is intact")
    func test70_geminiAPIRetryResilienceIsIntact() {
        #expect(RetryPolicy.isTransientStatusCode(408))
        #expect(RetryPolicy.isTransientStatusCode(429))
        #expect(RetryPolicy.isTransientStatusCode(500))
        #expect(RetryPolicy.isTransientStatusCode(502))
        #expect(RetryPolicy.isTransientStatusCode(503))
        #expect(RetryPolicy.isTransientStatusCode(504))
        #expect(!RetryPolicy.isTransientStatusCode(400))
        #expect(!RetryPolicy.isTransientStatusCode(401))
        #expect(!RetryPolicy.isTransientStatusCode(403))
        #expect(!RetryPolicy.isTransientStatusCode(404))
    }
}
