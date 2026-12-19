import Testing
import Foundation
import CoreGraphics
@testable import IvyCore

/// Roadmap 21.5: the production graph wires one coordinator through chat's dispatcher, and only the user's
/// plan approval authorizes a desktop scope. Offline fixtures only; this is not real-app acceptance.
@MainActor
@Suite("21.5 Computer control wiring")
struct ComputerControlWiringTests {
    /// Lets read-only tools through and declines anything risky, like a user who never presses Do it.
    private struct DeclineRiskyGate: SafetyGateProtocol {
        func evaluate(tool: any IvyTool, call: FunctionCall) async -> SafetyDecision {
            tool.safetyClassification == .safe ? .approve : .reject(reason: "Declined")
        }
    }

    private static let calculator = ComputerControlScope(bundleIdentifier: "com.apple.calculator", isAuthorized: true)
    private static let finish = ModelTurnResponse(text: #"{"decision":"finish","summary":"Calculator shows 4"}"#)
    private static let ask = ModelTurnResponse(text: #"{"decision":"ask","reason":"Which numbers?"}"#)

    private func environment(_ provider: Phase21Provider, driver: MockComputerInputDriver = MockComputerInputDriver()) -> IvyAppEnvironment {
        IvyAppEnvironment(settingsStore: InMemorySettingsStore(), credentials: FixedCredentialProvider([:]),
                          conversationStore: InMemoryConversationStore(), modelProvider: provider,
                          computerInputDriver: driver, desktopObservation: MockDesktopObservationProvider()) { _, _ in
            GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(),
                                       audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
        }
    }

    /// A task engine whose coordinator decides through the real Gemini decision provider over a scripted model.
    private func desktopEngine(_ provider: Phase21Provider, session: ComputerControlSession,
                               coordinated: Bool = true) -> (TaskEngine, ComputerControlCoordinator) {
        let key = UIElementSnapshot(id: "key_4", role: "AXButton", title: "4", frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        let observation = MockDesktopObservationProvider(defaultElements: [key])
        let driver = MockComputerInputDriver()
        let registry = ToolRegistry(tools: ComputerControlTools.all(session: session, driver: driver, observationProvider: observation))
        let dispatcher = ToolDispatcher(registry: registry, safetyGate: DeclineRiskyGate(), permissions: MockPermissionManager())
        let coordinator = ComputerControlCoordinator(session: session, decisionProvider: GeminiComputerDecisionProvider(provider: provider),
                                                     dispatcher: dispatcher, observationProvider: observation, driver: driver)
        let engine = TaskEngine(planner: ModelTaskPlanner(provider: provider), dispatcher: dispatcher, denyPendingConfirmation: {})
        if coordinated { engine.setCoordinator(coordinator) }
        return (engine, coordinator)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        var attempts = 0
        while !condition() && attempts < 200 {
            try await Task.sleep(for: .milliseconds(10))
            attempts += 1
        }
    }

    private func isPaused(_ engine: TaskEngine) -> Bool {
        if case .paused = engine.run?.phase { true } else { false }
    }

    @Test("The production graph injects one coordinator that dispatches through chat's SafetyGate")
    func environmentWiring() async throws {
        let env = environment(Phase21Provider([]))
        let registry = env.brain.toolDispatcher.registry
        #expect(env.computerControl.dispatcher === env.brain.toolDispatcher)
        #expect(ToolRegistry.desktopPrimitives.allSatisfy(registry.hasTool(named:)))

        let declared = (registry.toolDeclarations + registry.toolDeclarations(for: Set(ToolGroup.allCases)))
            .flatMap(\.functionDeclarations).map(\.name)
        #expect(!declared.isEmpty)
        #expect(declared.allSatisfy { !ToolRegistry.desktopPrimitives.contains($0) })
        #expect(registry.toolNames(in: .system).allSatisfy { !ToolRegistry.desktopPrimitives.contains($0) })

        // Nothing is active until the plan card is approved; approval starts the injected coordinator's session.
        #expect(env.computerControl.session.state.isActive == false)
        await env.tasks.startAdaptiveDesktop(goal: "Add 2 and 2", scope: Self.calculator)
        #expect(env.computerControl.session.state.isActive == false)
        env.tasks.approvePlan()
        #expect(env.computerControl.session.state.isActive)
        env.tasks.cancel()
        #expect(env.computerControl.session.state.isActive == false)
    }

    @Test("Chat cannot run a desktop primitive even when the model asks for one")
    func chatRefusesPrimitive() async {
        let click = FunctionCall(name: "ui_click", args: ["x": AnyCodable(10.0), "y": AnyCodable(10.0)])
        let provider = Phase21Provider([ModelTurnResponse(functionCalls: [click]), ModelTurnResponse(text: "I can't do that from chat.")])
        let driver = MockComputerInputDriver()
        let env = environment(provider, driver: driver)
        env.brain.autoTitles = false
        await env.brain.send("Click the button")
        await env.brain.waitForMaintenance()

        #expect(driver.recordedEvents.isEmpty)
        #expect(env.brain.pendingConfirmation == nil)
        let refusal = await provider.requests.flatMap(\.history).compactMap(\.functionResponse).first
        #expect(refusal?.response["error"]?.stringValue?.contains("Desktop actions run only") == true)
        #expect(env.brain.messages.last?.text == "I can't do that from chat.")
    }

    @Test("A prepared plan cannot contain a desktop primitive")
    func planRejectsPrimitive() {
        let registry = environment(Phase21Provider([])).brain.toolDispatcher.registry
        let step = TaskStep(id: "1", title: "Click", tool: "ui_click", arguments: ["x": AnyCodable(1.0), "y": AnyCodable(1.0)])
        #expect(throws: PlanValidationError.forbiddenTool(step: "1", tool: "ui_click")) {
            try PlanValidator.validate([step], registry: registry, budget: TaskBudget())
        }
    }

    @Test("Only approving the plan authorizes the app scope; decisions use the model boundary")
    func approvalAuthorizesScope() async throws {
        let provider = Phase21Provider([Self.finish])
        let session = ComputerControlSession()
        let (engine, _) = desktopEngine(provider, session: session)

        await engine.startAdaptiveDesktop(goal: "Add 2 and 2", scope: Self.calculator)
        #expect(engine.run?.plan.scope?.isAuthorized == false)
        #expect(session.state.isActive == false)

        engine.approvePlan()
        #expect(engine.run?.plan.scope?.isAuthorized == true)
        try await waitUntil { engine.run?.isActive == false }
        #expect(engine.run?.phase == .finished(.succeeded))
        #expect(engine.run?.report == "Calculator shows 4")
        #expect(await provider.requests.map(\.purpose) == [.computerControl])
        #expect(session.state.isActive == false)
    }

    @Test("Approving a desktop task with no coordinator fails visibly and runs nothing")
    func missingCoordinator() async {
        let provider = Phase21Provider([Self.finish])
        let (engine, _) = desktopEngine(provider, session: ComputerControlSession(), coordinated: false)
        await engine.startAdaptiveDesktop(goal: "Add 2 and 2", scope: Self.calculator)
        engine.approvePlan()
        #expect(engine.run?.phase == .finished(.failed))
        #expect(engine.run?.report?.contains("isn't available") == true)
        #expect(await provider.requests.isEmpty)
    }

    @Test("Retry after a pause resumes the same session and finishes")
    func retryResumes() async throws {
        let provider = Phase21Provider([Self.ask, Self.finish])
        let (engine, _) = desktopEngine(provider, session: ComputerControlSession())
        await engine.startAdaptiveDesktop(goal: "Add", scope: Self.calculator)
        engine.approvePlan()
        try await waitUntil { isPaused(engine) }
        engine.resolvePause(.retry)
        try await waitUntil { engine.run?.isActive == false }
        #expect(engine.run?.phase == .finished(.succeeded))
    }

    @Test("A stopped session cannot be resumed by Retry; the next approval starts clean")
    func stoppedSessionDoesNotResume() async throws {
        let provider = Phase21Provider([Self.ask, Self.finish])
        let session = ComputerControlSession()
        let (engine, coordinator) = desktopEngine(provider, session: session)
        await engine.startAdaptiveDesktop(goal: "Add", scope: Self.calculator)
        engine.approvePlan()
        try await waitUntil { isPaused(engine) }

        coordinator.cancel() // e.g. Stop on the control panel
        engine.resolvePause(.retry)
        #expect(engine.run?.phase == .finished(.failed))
        #expect(engine.run?.report?.contains("can't resume") == true)

        await engine.startAdaptiveDesktop(goal: "Add", scope: Self.calculator)
        engine.approvePlan()
        #expect(coordinator.isCancelled == false)
        try await waitUntil { engine.run?.isActive == false }
        #expect(engine.run?.phase == .finished(.succeeded))
    }

    @Test("Stop right after approval leaves the task cancelled and asks the model nothing")
    func stopImmediatelyAfterApproval() async throws {
        let provider = Phase21Provider([Self.finish])
        let session = ComputerControlSession()
        let (engine, _) = desktopEngine(provider, session: session)
        await engine.startAdaptiveDesktop(goal: "Add", scope: Self.calculator)
        engine.approvePlan()
        engine.cancel()
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.run?.phase == .finished(.cancelled))
        #expect(session.state.isActive == false)
        #expect(await provider.requests.isEmpty)
    }
}
