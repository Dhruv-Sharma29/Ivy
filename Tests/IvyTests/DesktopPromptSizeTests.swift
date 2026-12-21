import Testing
import Foundation
import CoreGraphics
@testable import IvyCore

/// What one desktop step sends about the screen stays small: long labels are cut, the element list and the history
/// have limits, and a short line says what changed since the last step.
@Suite("Desktop step prompt size")
struct DesktopPromptSizeTests {
    private let scope = ComputerControlScope(bundleIdentifier: "com.apple.calculator", isAuthorized: true)

    private func element(_ id: String, title: String? = nil, value: String? = nil, focused: Bool = false) -> UIElementSnapshot {
        UIElementSnapshot(id: id, role: "AXButton", title: title, value: value, frame: CGRect(x: 0, y: 0, width: 10, height: 10),
                          isFocused: focused)
    }

    private func observation(_ elements: [UIElementSnapshot], session: UUID = UUID()) -> DesktopObservation {
        DesktopObservation(sessionID: session, token: ObservationToken(sessionID: session, revision: 1), scope: scope, elements: elements)
    }

    @Test("a long title is cut to 80 characters")
    func titleCut() {
        let line = UntrustedPageSecurity.formatElementForPrompt(element("b", title: String(repeating: "x", count: 300)))
        #expect(line.contains(String(repeating: "x", count: 79) + "…") && !line.contains(String(repeating: "x", count: 80)))
    }

    @Test("the element list stays within its budget and says how many were left out")
    func elementBudget() {
        let many = (0..<80).map { element("e\($0)", title: String(repeating: "t", count: 80), value: String(repeating: "v", count: 50)) }
        let prompt = GeminiComputerDecisionProvider.buildPrompt(goal: "Add", scope: scope, observation: observation(many), history: [], tools: [])
        let elementText = prompt.split(separator: "\n").filter { $0.hasPrefix("- [e") }.map(\.count).reduce(0, +)
        #expect(elementText <= GeminiComputerDecisionProvider.elementTextBudget)
        #expect(prompt.contains("more elements not shown"))
    }

    @Test("only the most recent history steps are sent, each shortened")
    func historyLimit() {
        let history = (1...15).map { ComputerActionHistoryItem(stepNumber: $0, toolName: "ui_click", summary: "Press \($0)",
                                                               result: String(repeating: "r", count: 500), succeeded: true) }
        let prompt = GeminiComputerDecisionProvider.buildPrompt(goal: "Add", scope: scope, observation: observation([]), history: history, tools: [])
        #expect(prompt.contains("(5 earlier steps not shown)"))
        #expect(!prompt.contains("Step 5:") && prompt.contains("Step 6:") && prompt.contains("Step 15:"))
        #expect(!prompt.contains(String(repeating: "r", count: 200)))
    }

    @Test("changes since the last step name added, removed and changed elements")
    func changes() {
        let session = UUID()
        let before = observation([element("a", value: "1"), element("b"), element("c")], session: session)
        let after = observation([element("a", value: "2"), element("c", focused: true), element("d")], session: session)
        #expect(GeminiComputerDecisionProvider.changes(from: before, to: after)
                == "Changes since the last step: added [d], removed [b], changed [a, c]")
        #expect(GeminiComputerDecisionProvider.changes(from: after, to: after) == "Changes since the last step: none")
        let prompt = GeminiComputerDecisionProvider.buildPrompt(goal: "Add", scope: scope, observation: after, history: [], tools: [],
                                                               previous: before)
        #expect(prompt.contains("Changes since the last step: added [d]"))
    }

    @Test("the provider compares with the previous step of the same session only")
    func providerKeepsPreviousPerSession() async throws {
        let model = Phase21Provider([ModelTurnResponse(text: #"{"decision":"finish","summary":"ok"}"#),
                                     ModelTurnResponse(text: #"{"decision":"finish","summary":"ok"}"#),
                                     ModelTurnResponse(text: #"{"decision":"finish","summary":"ok"}"#)])
        let provider = GeminiComputerDecisionProvider(provider: model)
        let session = UUID()
        _ = try await provider.decideNextAction(goal: "Add", scope: scope, observation: observation([element("a")], session: session),
                                                history: [], availableTools: [])
        _ = try await provider.decideNextAction(goal: "Add", scope: scope, observation: observation([element("a"), element("b")], session: session),
                                                history: [], availableTools: [])
        _ = try await provider.decideNextAction(goal: "Add", scope: scope, observation: observation([element("z")]),
                                                history: [], availableTools: [])
        let prompts = await model.requests.compactMap { $0.history.first?.text }
        #expect(prompts.count == 3)
        #expect(!prompts[0].contains("Changes since the last step"))
        #expect(prompts[1].contains("Changes since the last step: added [b]"))
        #expect(!prompts[2].contains("Changes since the last step"), "a new session starts without a comparison")
    }
}
