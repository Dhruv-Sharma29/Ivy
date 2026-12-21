import Testing
import Foundation
import CoreGraphics
import os
@testable import IvyCore

@Suite("Phase 19.5 - Computer Control Coordinator & Adaptive Mode Tests")
struct ComputerControlCoordinatorTests {

    @MainActor
    private final class Harness {
        let session: ComputerControlSession
        let mockDriver: MockComputerInputDriver
        let mockTraverser: MockAccessibilityTreeTraverser
        let observationProvider: MockDesktopObservationProvider
        let decisionProvider: MockComputerDecisionProvider
        let feedbackManager: MockComputerControlFeedbackManager
        let dispatcher: ToolDispatcher
        let coordinator: ComputerControlCoordinator
        let engine: TaskEngine
        let scope: ComputerControlScope

        var denyCount = 0

        init(
            elements: [UIElementSnapshot] = [],
            autoApproveConfirmation: Bool = true
        ) {
            self.session = ComputerControlSession()
            self.mockDriver = MockComputerInputDriver()
            self.mockTraverser = MockAccessibilityTreeTraverser(mockElements: elements)
            self.observationProvider = MockDesktopObservationProvider(defaultElements: elements)
            self.decisionProvider = MockComputerDecisionProvider()
            self.feedbackManager = MockComputerControlFeedbackManager()

            let tools = ComputerControlTools.all(
                session: session,
                driver: mockDriver,
                observationProvider: observationProvider,
                apps: MockRunningApplications()
            )
            let registry = ToolRegistry(tools: tools)
            let gate = MockSafetyGate(autoApprove: autoApproveConfirmation)
            self.dispatcher = ToolDispatcher(
                registry: registry,
                safetyGate: gate,
                permissions: MockPermissionManager()
            )

            self.coordinator = ComputerControlCoordinator(
                session: session,
                decisionProvider: decisionProvider,
                dispatcher: dispatcher,
                observationProvider: observationProvider,
                feedbackController: feedbackManager, apps: MockRunningApplications()
            )

            self.scope = ComputerControlScope(
                bundleIdentifier: "com.apple.calculator",
                processIdentifier: 1001,
                windowTitle: "Calculator",
                isAuthorized: true
            )

            let planner = ScriptedPlanner([])
            var onDeny: () -> Void = {}
            self.engine = TaskEngine(
                planner: planner,
                dispatcher: dispatcher,
                denyPendingConfirmation: { onDeny() },
                coordinator: coordinator
            )
            onDeny = { [weak self] in
                self?.denyCount += 1
            }
        }
    }

    private final class MockSafetyGate: SafetyGateProtocol, Sendable {
        let autoApprove: Bool

        init(autoApprove: Bool = true) {
            self.autoApprove = autoApprove
        }

        func evaluate(tool: any IvyTool, call: FunctionCall) async -> SafetyDecision {
            if autoApprove || tool.safetyClassification == .safe {
                return .approve
            } else {
                return .reject(reason: "User declined action card.")
            }
        }
    }

    private final class ScriptedPlanner: TaskPlanning, @unchecked Sendable {
        let replies: [String]
        private let callIndex = OSAllocatedUnfairLock(initialState: 0)

        init(_ replies: [String]) {
            self.replies = replies
        }

        func plan(goal: String, context: String, tools: [FunctionDeclaration]) async throws -> String {
            let index = callIndex.withLock { idx -> Int in
                let current = idx
                idx += 1
                return current
            }
            guard index < replies.count else { return "{\"steps\":[]}" }
            return replies[index]
        }
    }

    // MARK: - 1. One Action per Decision Tests

    @Test("Model returning multiple actions in one decision is rejected")
    func multipleActionsDisallowed() async throws {
        let element = UIElementSnapshot(id: "btn_1", role: "AXButton", title: "1", frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        let observation = DesktopObservation(
            sessionID: UUID(),
            token: ObservationToken(sessionID: UUID(), revision: 1),
            scope: ComputerControlScope(bundleIdentifier: "com.apple.calculator", isAuthorized: true),
            elements: [element]
        )

        let multipleCalls = [
            FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("btn_1")]),
            FunctionCall(name: "ui_click", args: ["element_id": "btn_1"])
        ]
        let response = ModelTurnResponse(functionCalls: multipleCalls)

        #expect(throws: ComputerDecisionError.multipleActionsDisallowed(count: 2)) {
            _ = try GeminiComputerDecisionProvider.parseResponse(response, observation: observation)
        }
    }

    @Test("Single valid action parses successfully")
    func singleValidActionParsed() async throws {
        let element = UIElementSnapshot(id: "btn_equals", role: "AXButton", title: "=", frame: CGRect(x: 50, y: 50, width: 30, height: 30))
        let observation = DesktopObservation(
            sessionID: UUID(),
            token: ObservationToken(sessionID: UUID(), revision: 1),
            scope: ComputerControlScope(bundleIdentifier: "com.apple.calculator", isAuthorized: true),
            elements: [element]
        )

        let singleCall = [FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("btn_equals")])]
        let response = ModelTurnResponse(functionCalls: singleCall)

        let decision = try GeminiComputerDecisionProvider.parseResponse(response, observation: observation)
        if case .action(let call, _) = decision {
            #expect(call.name == "ui_click")
            #expect(call.args["element_id"]?.stringValue == "btn_equals")
        } else {
            Issue.record("Expected .action decision")
        }
    }

    // MARK: - 2. Invalid / Unknown Output Cannot Execute Tests

    @Test("Unknown action tools are rejected and cannot execute")
    func unknownActionRejected() async throws {
        let observation = DesktopObservation(
            sessionID: UUID(),
            token: ObservationToken(sessionID: UUID(), revision: 1),
            scope: ComputerControlScope(bundleIdentifier: "com.apple.calculator", isAuthorized: true),
            elements: []
        )

        let call = FunctionCall(name: "raw_shell_exec", args: ["command": AnyCodable("whoami")])
        let response = ModelTurnResponse(functionCalls: [call])

        #expect(throws: ComputerDecisionError.unknownAction("raw_shell_exec")) {
            _ = try GeminiComputerDecisionProvider.parseResponse(response, observation: observation)
        }
    }

    @Test("Hallucinated element ID not present in observation is rejected")
    func hallucinatedElementIDRejected() async throws {
        let existing = UIElementSnapshot(id: "real_btn", role: "AXButton", frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        let observation = DesktopObservation(
            sessionID: UUID(),
            token: ObservationToken(sessionID: UUID(), revision: 1),
            scope: ComputerControlScope(bundleIdentifier: "com.apple.calculator", isAuthorized: true),
            elements: [existing]
        )

        let call = FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("fabricated_phantom_button")])
        let response = ModelTurnResponse(functionCalls: [call])

        #expect(throws: ComputerDecisionError.elementNotFoundInObservation(elementID: "fabricated_phantom_button")) {
            _ = try GeminiComputerDecisionProvider.parseResponse(response, observation: observation)
        }
    }

    @Test("Secure text fields are protected and prohibited from target actions")
    func secureTextFieldProtected() async throws {
        let secureField = UIElementSnapshot(id: "pwd_input", role: "AXSecureTextField", frame: CGRect(x: 10, y: 10, width: 200, height: 30))
        let observation = DesktopObservation(
            sessionID: UUID(),
            token: ObservationToken(sessionID: UUID(), revision: 1),
            scope: ComputerControlScope(bundleIdentifier: "com.apple.TextEdit", isAuthorized: true),
            elements: [secureField]
        )

        let call = FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("pwd_input")])
        let response = ModelTurnResponse(functionCalls: [call])

        #expect(throws: ComputerDecisionError.prohibitedControl("Target element 'pwd_input' is a secure text field.")) {
            _ = try GeminiComputerDecisionProvider.parseResponse(response, observation: observation)
        }
    }

    @Test("Out of bounds coordinates are rejected")
    func outOfBoundsCoordinatesRejected() async throws {
        let observation = DesktopObservation(
            sessionID: UUID(),
            token: ObservationToken(sessionID: UUID(), revision: 1),
            scope: ComputerControlScope(bundleIdentifier: "com.apple.calculator", isAuthorized: true),
            elements: []
        )

        let call = FunctionCall(name: "ui_click", args: ["x": AnyCodable(-50.0), "y": AnyCodable(100.0)])
        let response = ModelTurnResponse(functionCalls: [call])

        #expect(throws: ComputerDecisionError.coordinatesOutOfBounds(x: -50.0, y: 100.0)) {
            _ = try GeminiComputerDecisionProvider.parseResponse(response, observation: observation)
        }
    }

    // MARK: - 3. Observed State Follows Each Action Tests

    @Test("Fresh observation token follows each action and target updates in panel")
    @MainActor
    func freshObservationFollowsEachAction() async throws {
        let btn1 = UIElementSnapshot(id: "btn_1", role: "AXButton", title: "1", frame: CGRect(x: 100, y: 100, width: 40, height: 40))
        let harness = Harness(elements: [btn1])

        _ = harness.session.start(goal: "Add numbers", scope: harness.scope)

        // Queue action 1: click btn_1
        harness.decisionProvider.enqueue(.action(
            FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("btn_1")]),
            explanation: "Clicking button 1"
        ))
        // Queue action 2: finish
        harness.decisionProvider.enqueue(.finish(summary: "Calculation done"))

        var stepsCreated: [TaskStep] = []
        var stepsUpdated: [TaskStep] = []
        var toolCallsDispatched = 0

        let result = await harness.coordinator.runLoop(
            runID: UUID(),
            goal: "Add numbers",
            scope: harness.scope,
            budget: TaskBudget(maxSteps: 5, maxToolCalls: 10),
            onStepCreated: { stepsCreated.append($0) },
            onStepUpdated: { stepsUpdated.append($0) },
            onToolCallDispatched: { toolCallsDispatched += 1 },
            isTaskCancelled: { false }
        )

        #expect(result == .succeeded(summary: "Calculation done"))
        #expect(stepsCreated.count == 1)
        #expect(stepsCreated.first?.tool == "ui_click")
        #expect(toolCallsDispatched == 3) // ui_observe, ui_click, ui_observe
        #expect(harness.feedbackManager.targetUpdates.count >= 1)
        #expect(harness.feedbackManager.targetUpdates.first?.element?.id == "btn_1")
    }

    @Test("A screenshot-pixel target reaches the panel as a global point, and sent input is reported by kind")
    @MainActor
    func pixelTargetAndSentInputReachPanel() async throws {
        let harness = Harness()
        harness.observationProvider.setDefaultVisualMetadata(ScreenshotMetadata(
            screenshotID: UUID(), dimensions: CGSize(width: 2_000, height: 1_600),
            transform: ScreenshotCoordinateTransform(windowFrame: CGRect(x: 100, y: 100, width: 1_000, height: 800),
                                                     imageSize: CGSize(width: 2_000, height: 1_600), scaleFactor: 2)))
        _ = harness.session.start(goal: "Click the canvas", scope: harness.scope)
        harness.decisionProvider.enqueue(.action(
            FunctionCall(name: "ui_click", args: ["pixel_x": AnyCodable(600.0), "pixel_y": AnyCodable(400.0)]), explanation: "Click"))
        harness.decisionProvider.enqueue(.action(FunctionCall(name: "ui_scroll", args: ["delta_y": AnyCodable(-3.0)]), explanation: "Scroll"))
        harness.decisionProvider.enqueue(.finish(summary: "Done"))

        let result = await harness.coordinator.runLoop(
            runID: UUID(), goal: "Click the canvas", scope: harness.scope, budget: TaskBudget(maxSteps: 5, maxToolCalls: 10),
            onStepCreated: { _ in }, onStepUpdated: { _ in }, onToolCallDispatched: {}, isTaskCancelled: { false })

        #expect(result == .succeeded(summary: "Done"))
        #expect(harness.feedbackManager.targetUpdates.map(\.point) == [CGPoint(x: 400, y: 300)])
        #expect(harness.feedbackManager.sentInputs == [.click, .scroll])
    }

    @Test("Ivy's overlay windows are listed for exclusion from screen captures")
    func captureExclusionRegistry() {
        let id = CGWindowID(UInt32.random(in: 1_000_000...2_000_000))
        #expect(!CaptureExclusion.contains(id))
        CaptureExclusion.exclude(id)
        #expect(CaptureExclusion.contains(id))
    }

    // MARK: - 4. Budgets and All Primitive Calls Tracked Tests

    @Test("Step limit budget pause is enforced")
    @MainActor
    func stepLimitBudgetPauseEnforced() async throws {
        let btn = UIElementSnapshot(id: "btn_key", role: "AXButton", frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        let harness = Harness(elements: [btn])
        _ = harness.session.start(goal: "Looping", scope: harness.scope)

        // Enqueue actions exceeding maxSteps = 2
        for i in 1...5 {
            harness.decisionProvider.enqueue(.action(
                FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("btn_key")]),
                explanation: "Click \(i)"
            ))
        }

        var stepsCount = 0
        let result = await harness.coordinator.runLoop(
            runID: UUID(),
            goal: "Looping",
            scope: harness.scope,
            budget: TaskBudget(maxSteps: 2, maxToolCalls: 20),
            onStepCreated: { _ in stepsCount += 1 },
            onStepUpdated: { _ in },
            onToolCallDispatched: { },
            isTaskCancelled: { false }
        )

        guard case .paused(let pause) = result else {
            Issue.record("Expected budget pause, got \(result)")
            return
        }
        #expect(pause == .budget("Action step limit of 2 steps reached."))
        #expect(stepsCount == 2)
    }

    @Test("Tool calls budget pause includes observation calls")
    @MainActor
    func toolCallBudgetIncludesObservations() async throws {
        let btn = UIElementSnapshot(id: "btn_a", role: "AXButton", frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        let harness = Harness(elements: [btn])
        _ = harness.session.start(goal: "Tool Budget", scope: harness.scope)

        harness.decisionProvider.enqueue(.action(
            FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("btn_a")]),
            explanation: "Click A"
        ))
        harness.decisionProvider.enqueue(.action(
            FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("btn_a")]),
            explanation: "Click A again"
        ))

        var dispatchedCount = 0
        // maxToolCalls: 3 -> 1 obs + 1 click + 1 obs = 3, then attempts next click but stops at limit
        let result = await harness.coordinator.runLoop(
            runID: UUID(),
            goal: "Tool Budget",
            scope: harness.scope,
            budget: TaskBudget(maxSteps: 10, maxToolCalls: 3),
            onStepCreated: { _ in },
            onStepUpdated: { _ in },
            onToolCallDispatched: { dispatchedCount += 1 },
            isTaskCancelled: { false }
        )

        guard case .paused(let pause) = result else {
            Issue.record("Expected budget pause for tool calls, got \(result)")
            return
        }
        #expect(pause == .budget("Dispatched tool call limit of 3 calls reached."))
        #expect(dispatchedCount == 3)
    }

    // MARK: - 5. Interactive SafetyGate Rejection Tests

    @Test("Declining confirmation card pauses control safely")
    @MainActor
    func safetyGateDeclinePausesControl() async throws {
        let btn = UIElementSnapshot(id: "btn_danger", role: "AXButton", frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        // Harness with autoApproveConfirmation = false
        let harness = Harness(elements: [btn], autoApproveConfirmation: false)
        _ = harness.session.start(goal: "Risky Action", scope: harness.scope)

        harness.decisionProvider.enqueue(.action(
            FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("btn_danger")]),
            explanation: "Click danger button"
        ))

        var updatedSteps: [TaskStep] = []
        let result = await harness.coordinator.runLoop(
            runID: UUID(),
            goal: "Risky Action",
            scope: harness.scope,
            budget: TaskBudget(maxSteps: 10, maxToolCalls: 20),
            onStepCreated: { _ in },
            onStepUpdated: { updatedSteps.append($0) },
            onToolCallDispatched: { },
            isTaskCancelled: { false }
        )

        guard case .paused(let pause) = result else {
            Issue.record("Expected pause after safety rejection, got \(result)")
            return
        }
        #expect(pause == .stepFailed(stepID: "1", reason: "You declined this step."))
        #expect(harness.session.state.isActive == false)
        #expect(updatedSteps.last?.status == .failed("Action declined by user."))
    }

    // MARK: - 6. TaskEngine Adaptive Mode Integration Tests

    @Test("TaskEngine starts and runs adaptive desktop mode end-to-end")
    @MainActor
    func taskEngineAdaptiveModeEndToEnd() async throws {
        let btn = UIElementSnapshot(id: "btn_save", role: "AXButton", title: "Save", frame: CGRect(x: 200, y: 50, width: 60, height: 30))
        let harness = Harness(elements: [btn])

        _ = harness.session.start(goal: "Save File", scope: harness.scope)

        await harness.engine.startAdaptiveDesktop(goal: "Save File", scope: harness.scope)
        #expect(harness.engine.run?.phase == .awaitingApproval)
        #expect(harness.engine.run?.plan.mode == .adaptiveDesktop)
        #expect(harness.engine.run?.plan.steps.count == 1) // initial checkpoint step, not fabricated pixels

        harness.decisionProvider.enqueue(.action(
            FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("btn_save")]),
            explanation: "Click Save button"
        ))
        harness.decisionProvider.enqueue(.finish(summary: "File saved successfully"))

        harness.engine.approvePlan()

        // Wait for loop to finish
        var elapsed = 0
        while harness.engine.run?.phase != .finished(.succeeded) && elapsed < 50 {
            try await Task.sleep(nanoseconds: 50_000_000)
            elapsed += 1
        }

        #expect(harness.engine.run?.phase == .finished(.succeeded))
        #expect(harness.engine.run?.report == "File saved successfully")
        #expect((harness.engine.run?.plan.steps.count ?? 0) >= 2)
        #expect((harness.engine.run?.toolCalls ?? 0) >= 3)
    }

    // MARK: - 7. Cancellation and Stop Tests

    @Test("Coordinator cancellation stops session and marks steps cancelled")
    @MainActor
    func coordinatorCancellationStopsCleanly() async throws {
        let btn = UIElementSnapshot(id: "btn_c", role: "AXButton", frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        let harness = Harness(elements: [btn])
        _ = harness.session.start(goal: "Cancelling", scope: harness.scope)

        harness.coordinator.cancel()
        #expect(harness.coordinator.isCancelled == true)
        #expect(harness.session.state.isActive == false)

        let result = await harness.coordinator.runLoop(
            runID: UUID(),
            goal: "Cancelling",
            scope: harness.scope,
            budget: TaskBudget(),
            onStepCreated: { _ in },
            onStepUpdated: { _ in },
            onToolCallDispatched: { },
            isTaskCancelled: { false }
        )
        #expect(result == .cancelled)
    }

    // MARK: - 8. Backward-Compatible TaskPlan Decoding Tests

    @Test("Legacy TaskPlan JSON without mode decodes cleanly with sequential default")
    func legacyTaskPlanDecoding() throws {
        let legacyJSON = """
        {
            "id": "12345678-1234-1234-1234-123456789abc",
            "goal": "Legacy static task",
            "steps": [],
            "budget": {
                "maxSteps": 10,
                "maxToolCalls": 20,
                "maxDuration": 600,
                "maxReplans": 1
            }
        }
        """
        let data = Data(legacyJSON.utf8)
        let plan = try JSONDecoder().decode(TaskPlan.self, from: data)

        #expect(plan.goal == "Legacy static task")
        #expect(plan.mode == .sequential)
        #expect(plan.scope == nil)
        #expect(plan.budget.maxSteps == 10)
    }
}

/// The scoped app isn't open when a desktop task starts (the live failure: "Target elements changed" on every Retry).
private extension MockDesktopObservationProvider {
    /// One failed look: the dispatched ui_observe tool and the loop's own observation each read once.
    func fail(_ error: Error) {
        enqueueFailure(error)
        enqueueFailure(error)
    }
}

@Suite("Computer control opens the scoped app, and names why it paused")
@MainActor
struct ComputerControlAppLaunchTests {
    /// Runs only what the real gate classifies as safe, so anything that would ask is refused.
    private final class SafeOnlyGate: SafetyGateProtocol, Sendable {
        func evaluate(tool: any IvyTool, call: FunctionCall) async -> SafetyDecision {
            tool.safetyClassification == .safe ? .approve : .reject(reason: "Would have asked.")
        }
    }

    @MainActor
    private struct Rig {
        let session = ComputerControlSession()
        let observations = MockDesktopObservationProvider()
        let decisions = MockComputerDecisionProvider()
        let feedback = MockComputerControlFeedbackManager()
        let workspace = MockWorkspace()
        let coordinator: ComputerControlCoordinator
        let scope = ComputerControlScope(bundleIdentifier: "com.apple.calculator", processIdentifier: 1001, isAuthorized: true)
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")

        /// `launchWait` is wall-clock time. Only tests that need the wait to run out keep it short; a short wait in a
        /// test that expects the app to open fails when the full suite's load slows the loop past it.
        init(launchWait: TimeInterval = 0.2) {
            workspace.knownApps["calculator.app"] = calculator
            let tools: [any IvyTool] = ComputerControlTools.all(session: session, driver: MockComputerInputDriver(),
                                                             observationProvider: observations, apps: MockRunningApplications())
                + [OpenAppTool(workspace: workspace)]
            let dispatcher = ToolDispatcher(registry: ToolRegistry(tools: tools), safetyGate: SafeOnlyGate(),
                                            permissions: MockPermissionManager())
            coordinator = ComputerControlCoordinator(session: session, decisionProvider: decisions, dispatcher: dispatcher,
                                                     observationProvider: observations, feedbackController: feedback,
                                                     apps: MockRunningApplications())
            coordinator.appLaunchWait = launchWait
            coordinator.appLaunchPoll = .milliseconds(5)
            _ = session.start(goal: "Type 12+30=", scope: scope)
        }

        var pauseReason: ComputerControlPauseReason? {
            if case .paused(_, _, let reason) = session.state { return reason }
            return nil
        }

        func run(calls: inout Int) async -> ComputerControlRunResult {
            var count = 0
            let result = await coordinator.runLoop(runID: UUID(), goal: "Type 12+30=", scope: scope,
                                                   budget: TaskBudget(maxSteps: 5, maxToolCalls: 200),
                                                   onStepCreated: { _ in }, onStepUpdated: { _ in },
                                                   onToolCallDispatched: { count += 1 }, isTaskCancelled: { false })
            calls = count
            return result
        }
    }

    @Test("an app that isn't open is opened once, without asking, and the task carries on")
    func opensTheApp() async {
        let rig = Rig(launchWait: 60) // the second look succeeds, so the run never waits this long
        // Each look reads twice: the dispatched ui_observe tool, then the loop's own observation.
        rig.observations.fail(DesktopObservationError.applicationNotRunning("Calculator"))
        rig.observations.fail(DesktopObservationError.windowNotFound) // opened, no window yet
        rig.decisions.enqueue(.finish(summary: "Done"))
        var calls = 0
        let result = await rig.run(calls: &calls)
        #expect(result == .succeeded(summary: "Done"))
        #expect(rig.workspace.openedURLs == [rig.calculator], "opened through open_app, which the gate runs without asking")
        #expect(calls == 4) // ui_observe, open_app, ui_observe (no window yet), ui_observe
    }

    @Test("an app that never opens pauses as not open, after one attempt to open it")
    func neverOpens() async {
        let rig = Rig()
        for _ in 0..<200 { rig.observations.enqueueFailure(DesktopObservationError.applicationNotRunning("Calculator")) }
        var calls = 0
        let result = await rig.run(calls: &calls)
        guard case .paused(.stepFailed(_, let reason)) = result else { Issue.record("expected a pause, got \(result)"); return }
        #expect(reason.contains("Calculator isn't open"))
        #expect(rig.pauseReason == .appNotOpen)
        #expect(rig.workspace.openedURLs.count == 1)
    }

    @Test("a refused decision request pauses as Ivy failing to decide, not as the owner pausing")
    func decisionFailure() async {
        let rig = Rig()
        rig.decisions.enqueueFailure(URLError(.badServerResponse))
        var calls = 0
        let result = await rig.run(calls: &calls)
        guard case .paused(.stepFailed(_, let reason)) = result else { Issue.record("expected a pause, got \(result)"); return }
        #expect(reason.hasPrefix("Model decision invalid or rejected"))
        #expect(rig.pauseReason == .decisionFailed)
    }

    @Test("other observation failures say so instead of blaming a changed target", arguments: [
        (DesktopObservationError.timeout, ComputerControlPauseReason.observationFailed),
        (DesktopObservationError.accessibilityPermissionDenied, ComputerControlPauseReason.permissionRevoked),
    ])
    func namedReasons(error: DesktopObservationError, reason: ComputerControlPauseReason) async {
        let rig = Rig()
        rig.observations.fail(error)
        var calls = 0
        _ = await rig.run(calls: &calls)
        #expect(rig.pauseReason == reason)
        #expect(rig.workspace.openedURLs.isEmpty)
    }
}
