import Testing
import Foundation
import os
@testable import IvyCore

/// The owner's choice (UI v2): ask only before dangerous actions. A desktop task's app is approved once on its scope
/// card and routine input there runs without a card; a plan of only safe steps starts without a plan card; and what
/// ran without asking is written to the action log.
@Suite("Ask only before dangerous actions")
@MainActor
struct AskOnlyWhenDangerousTests {
    nonisolated private static let window = UIElementSnapshot(id: "win", role: "AXWindow", title: "Calculator",
                                                  frame: CGRect(x: 0, y: 0, width: 400, height: 400))
    nonisolated private static let seven = UIElementSnapshot(id: "btn_7", role: "AXButton", title: "7",
                                                 frame: CGRect(x: 100, y: 100, width: 40, height: 40))
    nonisolated private static let delete = UIElementSnapshot(id: "btn_del", role: "AXButton", title: "Delete",
                                                  frame: CGRect(x: 200, y: 100, width: 40, height: 40))

    /// Counts the cards that would have been shown, approving each.
    private final class Cards: @unchecked Sendable {
        private let titles = OSAllocatedUnfairLock(initialState: [String]())
        var shown: [String] { titles.withLock { $0 } }
        lazy var provider = ClosureConfirmationProvider { [titles] request in
            titles.withLock { $0.append(request.title) }
            return true
        }
    }

    // MARK: - What counts as routine

    @Test("routine: plain clicks, scrolling, moves, one-line text and plain keys; everything else asks", arguments: [
        ("ui_click", [String: AnyCodable](), Self.seven, true),
        ("ui_click", [:], Self.delete, false),
        ("ui_click", ["x": AnyCodable(120.0), "y": AnyCodable(120.0)], nil, false),
        ("ui_scroll", ["delta_y": AnyCodable(-3.0)], nil, true),
        ("ui_move", [:], nil, true),
        ("ui_type", ["text": AnyCodable("12+30=")], nil, true),
        ("ui_type", ["text": AnyCodable("see you\n")], nil, false),
        ("ui_key", ["key": AnyCodable("a")], nil, true),
        ("ui_key", ["key": AnyCodable("a"), "modifiers": AnyCodable([AnyCodable("shift")])], nil, true),
        ("ui_key", ["key": AnyCodable("q"), "modifiers": AnyCodable([AnyCodable("command")])], nil, false),
        ("ui_key", ["key": AnyCodable("Return")], nil, false),
        ("ui_key", ["key": AnyCodable("delete")], nil, false),
        ("ui_drag", [:], nil, false),
        ("run_shell", [:], nil, false),
    ] as [(String, [String: AnyCodable], UIElementSnapshot?, Bool)])
    func routine(tool: String, arguments: [String: AnyCodable], target: UIElementSnapshot?, expected: Bool) {
        #expect(DesktopTaskAllowance.isRoutine(tool: tool, arguments: arguments, target: target) == expected)
    }

    @Test("a control's label decides: Send, Pay, Sign out and Clear All ask; 7 and Equals don't")
    func destructiveLabels() {
        func label(_ title: String) -> UIElementSnapshot {
            UIElementSnapshot(id: "b", role: "AXButton", title: title, frame: .zero)
        }
        for title in ["Send", "Pay now", "Sign Out", "All Clear", "Move to Trash"] {
            #expect(DesktopTaskAllowance.soundsDestructive(label(title)), "\(title)")
        }
        for title in ["7", "Equals", "Sender details"] {
            #expect(!DesktopTaskAllowance.soundsDestructive(label(title)), "\(title)")
        }
    }

    // MARK: - The mark and the gate

    @Test("the routine mark covers one call, by its own id, while the session is active")
    func routineMark() {
        let session = ComputerControlSession()
        let call = FunctionCall(name: "ui_click", args: [InputPreflight.approvalIDKey: AnyCodable("act-1")], id: "act-1")
        session.markRoutine("act-1", app: "Calculator")
        #expect(session.takeRoutineApproval(for: call) == nil, "not active yet")

        _ = session.start(goal: "Add", scope: ComputerControlScope(bundleIdentifier: "com.apple.calculator", isAuthorized: true))
        session.markRoutine("act-1", app: "Calculator")
        let other = FunctionCall(name: "ui_click", args: [InputPreflight.approvalIDKey: AnyCodable("act-2")], id: "act-2")
        #expect(session.takeRoutineApproval(for: other) == nil)
        #expect(session.takeRoutineApproval(for: call) == nil, "a miss uses the mark up too")

        session.markRoutine("act-1", app: "Calculator")
        let forged = FunctionCall(name: "ui_click", args: [InputPreflight.approvalIDKey: AnyCodable("act-1")], id: "model-id")
        #expect(session.takeRoutineApproval(for: forged) == nil, "the call id must be Ivy's own")
        session.markRoutine("act-1", app: "Calculator")
        #expect(session.takeRoutineApproval(for: call) == "Calculator")
        #expect(session.takeRoutineApproval(for: call) == nil, "once only")
    }

    @Test("the gate skips the card only for the marked call; with no session every desktop action asks")
    func gate() async throws {
        let session = ComputerControlSession()
        _ = session.start(goal: "Add", scope: ComputerControlScope(bundleIdentifier: "com.apple.calculator", isAuthorized: true))
        let tool = try #require(ComputerControlTools.all(session: session, driver: MockComputerInputDriver(),
                                                         observationProvider: MockDesktopObservationProvider(),
                                                         apps: MockRunningApplications()).first { $0.name == "ui_click" })
        let call = FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("btn_7"),
                                                         InputPreflight.approvalIDKey: AnyCodable("act-1")], id: "act-1")
        let cards = Cards()
        let gate = InteractiveSafetyGate(confirmationProvider: cards.provider, desktop: session)
        session.markRoutine("act-1", app: "Calculator")
        #expect(await gate.evaluate(tool: tool, call: call) == .approvedForTask("Calculator"))
        #expect(cards.shown.isEmpty)
        #expect(await gate.evaluate(tool: tool, call: call) == .approve, "unmarked: the card is shown")
        #expect(cards.shown.count == 1)

        session.markRoutine("act-1", app: "Calculator")
        let plain = InteractiveSafetyGate(confirmationProvider: cards.provider)
        #expect(await plain.evaluate(tool: tool, call: call) == .approve)
        #expect(cards.shown.count == 2)
    }

    // MARK: - End to end

    @Test("in a desktop task, pressing 7 runs without a card and is logged; Delete still asks")
    func desktopTask() async {
        let session = ComputerControlSession()
        let observations = MockDesktopObservationProvider(defaultElements: [Self.window, Self.seven, Self.delete],
                                                          defaultWindowFrame: Self.window.frame)
        let apps = MockRunningApplications()
        let driver = MockComputerInputDriver()
        let cards = Cards()
        let log = ActionLog()
        let dispatcher = ToolDispatcher(
            registry: ToolRegistry(tools: ComputerControlTools.all(session: session, driver: driver,
                                                                   observationProvider: observations, apps: apps)),
            safetyGate: InteractiveSafetyGate(confirmationProvider: cards.provider, desktop: session),
            permissions: MockPermissionManager(), actionLog: log)
        let decisions = MockComputerDecisionProvider()
        decisions.enqueue(.action(FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("btn_7")]), explanation: "Press 7"))
        decisions.enqueue(.action(FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("btn_del")]), explanation: "Press Delete"))
        decisions.enqueue(.finish(summary: "Done"))
        let coordinator = ComputerControlCoordinator(session: session, decisionProvider: decisions, dispatcher: dispatcher,
                                                     observationProvider: observations, apps: apps)
        let scope = ComputerControlScope(bundleIdentifier: "com.apple.calculator", processIdentifier: MockRunningApplications.pid,
                                         isAuthorized: true)
        _ = coordinator.begin(goal: "Press 7", scope: scope)

        let result = await coordinator.runLoop(runID: UUID(), goal: "Press 7", scope: scope,
                                               budget: TaskBudget(maxSteps: 5, maxToolCalls: 20),
                                               onStepCreated: { _ in }, onStepUpdated: { _ in },
                                               onToolCallDispatched: {}, isTaskCancelled: { false })
        #expect(result == .succeeded(summary: "Done"))
        #expect(cards.shown.count == 1, "only Delete asked: \(cards.shown)")
        #expect(log.entries.count == 1)
        #expect(log.entries.first?.action.hasPrefix("Click element 'btn_7' (AXButton labelled '7'") == true, "\(log.entries)")
        #expect(log.entries.first?.why.contains("approved for this task") == true)
        #expect(!driver.recordedEvents.isEmpty)
    }

    // MARK: - Action log

    @Test("the log keeps the newest entries, one redacted line each, saved 0600 and cleared on request")
    func actionLog() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ivy-actions-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = ActionLog(directory: directory)
        for index in 0..<(ActionLog.maxEntries + 5) { log.append(action: "Step \(index)", why: "Test") }
        #expect(log.entries.count == ActionLog.maxEntries)
        #expect(log.entries.first?.action == "Step \(ActionLog.maxEntries + 4)", "newest first")

        log.append(action: "Type sk-ant-api03-\(String(repeating: "a", count: 40))\nnext line " + String(repeating: "x", count: 300), why: "Test")
        let newest = try #require(log.entries.first)
        #expect(!newest.action.contains("sk-ant") && !newest.action.contains("\n"))
        #expect(newest.action.count <= ActionLog.maxLength)

        let file = directory.appendingPathComponent("actions.json")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let reloaded = ActionLog(directory: directory).entries.first
        #expect(reloaded?.id == newest.id && reloaded?.action == newest.action, "survives relaunch (dates to the second)")
        log.clear()
        #expect(log.entries.isEmpty && ActionLog(directory: directory).entries.isEmpty)
    }

    @Test("the dispatcher logs an opened app and a grant's use, never a failed call or a carded one")
    func dispatcherLogs() async throws {
        let workspace = MockWorkspace()
        workspace.knownApps["calculator.app"] = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let trust = TrustStore()
        let category = try #require(TrustPolicy.grantableCategory(tool: "calendar_event", arguments: [:]))
        trust.grant(category, level: .session, source: UUID())
        let log = ActionLog()
        let cards = Cards()
        let calendar = CalendarEventTool(executor: MockCalendarExecutor())
        let dispatcher = ToolDispatcher(registry: ToolRegistry(tools: [OpenAppTool(workspace: workspace), calendar]),
                                        safetyGate: InteractiveSafetyGate(confirmationProvider: cards.provider, trust: trust),
                                        permissions: MockPermissionManager(), actionLog: log)
        _ = await dispatcher.dispatch(FunctionCall(name: "open_app", args: ["name": AnyCodable("Calculator")]))
        _ = await dispatcher.dispatch(FunctionCall(name: "open_app", args: ["name": AnyCodable("Nowhere")]))
        #expect(log.entries.map(\.action) == ["Open Calculator"])
        _ = await dispatcher.dispatch(FunctionCall(name: "calendar_event", args: ["title": AnyCodable("Standup"),
                                                                                   "date": AnyCodable("2026-12-22 10:00")]))
        #expect(cards.shown.isEmpty)
        #expect(log.entries.first?.why == "Your standing grant: \(category.displayName)")
    }

    // MARK: - Plans

    private struct OneStepPlanner: TaskPlanning {
        let step: String
        func plan(goal: String, context: String, tools: [FunctionDeclaration]) async throws -> String { step }
    }

    @Test("a plan of only safe steps starts at once; a plan with a risky step waits for its card")
    func plans() async throws {
        let workspace = MockWorkspace()
        workspace.knownApps["calculator.app"] = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let cards = Cards()
        let dispatcher = ToolDispatcher(registry: ToolRegistry(tools: [OpenAppTool(workspace: workspace), RunShellTool()]),
                                        safetyGate: InteractiveSafetyGate(confirmationProvider: cards.provider),
                                        permissions: MockPermissionManager())
        let safe = TaskEngine(planner: OneStepPlanner(step: #"{"steps":[{"id":"1","title":"Open Calculator","tool":"open_app","arguments":{"name":"Calculator"}}]}"#),
                              dispatcher: dispatcher, denyPendingConfirmation: {})
        _ = await safe.start(goal: "Open Calculator")
        for _ in 0..<500 where safe.run?.isActive == true { try await Task.sleep(for: .milliseconds(2)) }
        #expect(safe.run?.phase == .finished(.succeeded))
        #expect(workspace.openedURLs.count == 1 && cards.shown.isEmpty)

        let risky = TaskEngine(planner: OneStepPlanner(step: #"{"steps":[{"id":"1","title":"List files","tool":"run_shell","arguments":{"command":"ls"}}]}"#),
                               dispatcher: dispatcher, denyPendingConfirmation: {})
        _ = await risky.start(goal: "List files")
        #expect(risky.run?.phase == .awaitingApproval)
        #expect(!TaskEngine.isAllSafe([], registry: dispatcher.registry, policy: SafetyPolicy()), "an empty plan is not approved")
    }
}
