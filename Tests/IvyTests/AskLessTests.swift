import Foundation
import os
import Testing
@testable import IvyCore

/// Opened addresses, recorded instead of a browser.
private final class OpenedURLs: Sendable {
    let urls = OSAllocatedUnfairLock<[URL]>(initialState: [])
    func open(_ url: URL) -> Bool { urls.withLock { $0.append(url) }; return true }
}

@Suite("Ask less: web links and everyday actions")
struct AskLessTests {
    @Test("a web page opens without a card and is listed in Trust › Done")
    func opensWebPage() async throws {
        let opened = OpenedURLs()
        let log = ActionLog()
        let dispatcher = ToolDispatcher(registry: ToolRegistry(tools: [OpenURLTool { opened.open($0) }]),
                                        safetyGate: InteractiveSafetyGate(confirmationProvider: ClosureConfirmationProvider { _ in
                                            Issue.record("opening a web page asked"); return false
                                        }),
                                        permissions: MockPermissionManager(), actionLog: log)
        let url = "https://www.youtube.com/results?search_query=lofi+music"
        let response = await dispatcher.dispatch(FunctionCall(name: "open_url", args: ["url": AnyCodable(url)]))
        #expect(response.response["success"]?.boolValue == true)
        #expect(opened.urls.withLock { $0 } == [URL(string: url)!])
        let entry = try #require(log.entries.first)
        #expect(entry.action == "Open \(url)" && entry.why == "Opening a web page never asks")
    }

    @Test("only web pages open: no files, scripts, other apps' links or passwords in the address",
          arguments: ["file:///etc/passwd", "javascript:alert(1)", "spotify:track:1", "x-apple.systempreferences:foo",
                      "https://", "https://user:secret@example.com", "https://exa mple.com", "example.com",
                      "https://example.com/" + String(repeating: "a", count: OpenURLTool.maxLength)])
    func refusesNonWeb(_ address: String) {
        #expect(throws: ToolError.self) { try OpenURLTool { _ in true }.validate(arguments: ["url": AnyCodable(address)]) }
    }

    @Test("arguments are checked: the address is required, a string, and alone")
    func arguments() {
        let tool = OpenURLTool { _ in true }
        #expect(throws: ToolError.self) { try tool.validate(arguments: [:]) }
        #expect(throws: ToolError.self) { try tool.validate(arguments: ["url": AnyCodable(3)]) }
        #expect(throws: ToolError.self) {
            try tool.validate(arguments: ["url": AnyCodable("https://example.com"), "browser": AnyCodable("Safari")])
        }
        #expect(throws: Never.self) { try tool.validate(arguments: ["url": AnyCodable("http://example.com/a?b=c")]) }
    }

    @Test("a browser that refuses is reported, not called a success")
    func browserRefuses() async throws {
        let result = try await OpenURLTool { _ in false }.execute(arguments: ["url": AnyCodable("https://example.com")])
        #expect(result.isError)
    }

    @Test("the app's tools include it as a safe core tool, and the persona points the model at it")
    @MainActor func registered() throws {
        let tool = try #require(ToolRegistry.standardRegistry().tool(named: "open_url"))
        #expect(tool.safetyClassification == .safe && tool.group == .core)
        #expect(IvyPersona.systemPrompt.contains("use open_url") && IvyPersona.compactSystemPrompt.contains("use open_url"))
    }

    @Test("everyday actions are granted once on a saved store; a memory-only store gets none")
    func everydayOnce() throws {
        #expect(TrustStore().grants.isEmpty)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ivy-everyday-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TrustStore(directory: directory)
        store.grantEverydayOnce()
        #expect(Set(store.grants.map(\.category)) == Set(TrustStore.everyday))
        #expect(store.grants.allSatisfy { $0.level == .always })
        #expect(TrustStore.everyday.allSatisfy(TrustPolicy.isGrantable), "only categories the owner could grant on a card")

        let reminders = try #require(store.grants.first { $0.category == "reminders:create" })
        store.revoke(reminders.id)
        store.grantEverydayOnce()
        let reopened = TrustStore(directory: directory)
        reopened.grantEverydayOnce()
        #expect(!reopened.grants.contains { $0.category == "reminders:create" }, "a revoked everyday action stays revoked")
        #expect(reopened.grants.count == TrustStore.everyday.count - 1)
    }

    @Test("with the everyday grants, a reminder is created without a card and listed in Trust › Done")
    func everydayRunsUnasked() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ivy-everyday-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let trust = TrustStore(directory: directory)
        trust.grantEverydayOnce()
        let gate = InteractiveSafetyGate(confirmationProvider: ClosureConfirmationProvider { _ in
            Issue.record("an everyday action asked"); return false
        }, trust: trust)
        let decision = await gate.evaluate(tool: RemindersTool(), call: FunctionCall(name: "reminders", args: [
            "action": AnyCodable("create"), "title": AnyCodable("Call the dentist"), "due": AnyCodable("tomorrow at 10")]))
        #expect(decision == .approvedByGrant("create reminders"))
        let shell = await InteractiveSafetyGate(confirmationProvider: ClosureConfirmationProvider { _ in false }, trust: trust)
            .evaluate(tool: RunShellTool(executor: SystemShellExecutor()), call: FunctionCall(name: "run_shell", args: ["command": AnyCodable("ls")]))
        #expect(shell != .approvedByGrant("run shell commands"), "shell commands still ask")
        if case .reject = shell {} else { Issue.record("a shell command ran without its card") }
    }
}
