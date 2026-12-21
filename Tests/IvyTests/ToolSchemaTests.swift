import Testing
import Foundation
@testable import IvyCore

/// Gemini rejects a whole request when one declaration is malformed, so every tool Ivy can send is checked here.
/// Found live: `ui_key.modifiers` was an ARRAY without `items`, so every desktop decision request failed.
@Suite("Tool declarations Gemini accepts")
struct ToolSchemaTests {
    private static func arraysWithoutItems(in value: Any, path: String) -> [String] {
        var bad: [String] = []
        if let object = value as? [String: Any] {
            if (object["type"] as? String)?.uppercased() == "ARRAY", object["items"] == nil { bad.append(path) }
            for (key, child) in object { bad += arraysWithoutItems(in: child, path: path + "." + key) }
        } else if let list = value as? [Any] {
            for (index, child) in list.enumerated() { bad += arraysWithoutItems(in: child, path: path + "[\(index)]") }
        }
        return bad
    }

    @Test("every ARRAY parameter of every tool, desktop tools included, says what it holds", arguments: [false, true])
    @MainActor func arraysHaveItems(byVoice: Bool) throws {
        let session = ComputerControlSession()
        let tools = IvyAppEnvironment.toolRegistry(relay: ProactiveRelay(), byVoice: byVoice).allTools
            + ComputerControlTools.all(session: session, driver: MockComputerInputDriver(),
                                       observationProvider: MockDesktopObservationProvider(), apps: MockRunningApplications())
        #expect(tools.contains { $0.name == "ui_key" })
        var bad: [String] = []
        for tool in tools {
            let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(tool.declaration))
            bad += Self.arraysWithoutItems(in: json, path: tool.name)
        }
        #expect(bad.isEmpty, "ARRAY without items: \(bad)")
    }

    @Test("a property without items encodes exactly as before")
    func unchangedEncoding() throws {
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ToolProperty(type: "STRING", description: "x"))) as? [String: Any]
        #expect(plain?.keys.sorted() == ["description", "type"])
        let list = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            ToolProperty(type: "ARRAY", description: "x", items: .init(type: "STRING")))) as? [String: Any]
        #expect((list?["items"] as? [String: Any])?["type"] as? String == "STRING")
    }
}
