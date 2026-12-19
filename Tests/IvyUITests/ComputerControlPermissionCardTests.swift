import AppKit
import SwiftUI
import Testing
import Vision
@testable import Ivy
@testable import IvyCore

/// Roadmap 21.5: denied Accessibility is shown on the task card with Open Settings and Retry, and the control
/// panel appears as soon as a session reports its first status. Offline only; not real-app acceptance.
@MainActor
@Suite("21.5 Computer control permission card and panel", .serialized)
struct ComputerControlPermissionCardTests {
    private struct DeclineRiskyGate: SafetyGateProtocol {
        func evaluate(tool: any IvyTool, call: FunctionCall) async -> SafetyDecision {
            tool.safetyClassification == .safe ? .approve : .reject(reason: "Declined")
        }
    }

    /// Text a person would read on the rendered card (AppKit-backed buttons included).
    private func visibleText(_ host: NSView) throws -> String {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = try #require(bitmap.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    /// Renders a card in an offscreen window and returns the text a person would read on it.
    private func renderedText(_ card: TaskCardView) async throws -> String {
        let host = NSHostingView(rootView: card.frame(width: 640).background(IvyTheme.canvas))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 260), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.setFrameOrigin(CGPoint(x: -10000, y: 0))
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        return try visibleText(host)
    }

    private func desktopEngine(permissions: MockPermissionManager = MockPermissionManager()) -> TaskEngine {
        let session = ComputerControlSession()
        let observation = MockDesktopObservationProvider()
        let dispatcher = ToolDispatcher(registry: ToolRegistry(tools: ComputerControlTools.all(session: session, driver: MockComputerInputDriver(),
                                                                                              observationProvider: observation, apps: MockRunningApplications())),
                                        safetyGate: DeclineRiskyGate(), permissions: permissions)
        let coordinator = ComputerControlCoordinator(session: session, decisionProvider: MockComputerDecisionProvider(),
                                                     dispatcher: dispatcher, observationProvider: observation, apps: MockRunningApplications())
        let engine = TaskEngine(planner: ModelTaskPlanner(provider: GeminiModelProvider(client: URLSessionGeminiClient(),
                                                                                         credentials: FixedCredentialProvider([:]))),
                                dispatcher: dispatcher, denyPendingConfirmation: {})
        engine.setCoordinator(coordinator)
        return engine
    }

    @Test("A desktop plan card names the app, its limits and how to stop before approval")
    func scopeReviewCard() async throws {
        let engine = desktopEngine()
        await engine.startAdaptiveDesktop(goal: "Add 2 and 2", scope: ComputerControlScope(bundleIdentifier: "com.apple.calculator"))
        let shown = try await renderedText(TaskCardView(engine: engine))
        #expect(shown.contains("Allow control of Calculator"), "\(shown)")
        #expect(shown.contains("Ivy will control Calculator only"), "\(shown)")
        #expect(shown.contains("never approve"), "\(shown)")
        #expect(shown.contains("provider for this task"), "\(shown)") // fast OCR may read "AI" as "Al"
        #expect(!shown.contains("Run this plan"), "\(shown)")
        engine.cancel()
    }

    @Test("A run paused on denied Accessibility offers Open Settings, Stop and Retry")
    func permissionCard() async throws {
        let permissions = MockPermissionManager()
        permissions.setRequestResponse(.denied, for: .accessibility)
        let engine = desktopEngine(permissions: permissions)
        await engine.startAdaptiveDesktop(goal: "Add 2 and 2", scope: ComputerControlScope(bundleIdentifier: "com.apple.calculator"))
        engine.approvePlan()
        for _ in 0..<200 where engine.run?.phase != .paused(.permission(.accessibility)) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(engine.run?.phase == .paused(.permission(.accessibility)))

        let shown = try await renderedText(TaskCardView(engine: engine))
        #expect(shown.contains("Open Settings"), "\(shown)")
        #expect(shown.contains("Retry"), "\(shown)")
        #expect(shown.contains("Stop"), "\(shown)")
        #expect(shown.contains("Accessibility access is off"), "\(shown)")
        engine.cancel()
    }

    @Test("The first status of a session shows the panel; later statuses update it")
    func firstStatusShowsPanel() {
        let session = ComputerControlSession()
        _ = session.start(goal: "Add", scope: ComputerControlScope(bundleIdentifier: "com.apple.calculator", isAuthorized: true))
        let takeover = MockPhysicalTakeoverMonitor()
        let controller = ComputerControlPanelController(session: session, takeoverMonitor: takeover, stopHotkey: MockGlobalHotkeyManager())
        #expect(!takeover.isMonitoring)

        controller.updateStatus("Observing com.apple.calculator...")
        #expect(takeover.isMonitoring)
        #expect(controller.feedbackState.statusText == "Observing com.apple.calculator...")

        controller.updateStatus("Checking the result")
        #expect(controller.feedbackState.statusText == "Checking the result")
        controller.stop()
        #expect(!takeover.isMonitoring)
    }

    @Test("The panel's Stop and Resume go to the task when routed; otherwise they act on the session")
    func panelRouting() {
        let session = ComputerControlSession()
        _ = session.start(goal: "Add", scope: ComputerControlScope(bundleIdentifier: "com.apple.calculator", isAuthorized: true))
        let controller = ComputerControlPanelController(session: session, takeoverMonitor: MockPhysicalTakeoverMonitor(), stopHotkey: MockGlobalHotkeyManager())
        var routed: [String] = []
        controller.onStop = { routed.append("stop") }
        controller.onResume = { routed.append("resume") }
        controller.requestResume()
        controller.requestStop()
        #expect(routed == ["resume", "stop"])
        #expect(session.state.isActive) // routed: the task engine decides, not the panel

        controller.onStop = nil
        controller.requestStop()
        #expect(!session.state.isActive)
    }

    @Test("Moving the pointer is not a takeover; clicking or dragging in another app is")
    func takeoverEvents() {
        let mask = SystemPhysicalTakeoverMonitor.takeoverMouseEvents
        #expect(!mask.contains(.mouseMoved))
        #expect(mask.contains(.leftMouseDown) && mask.contains(.rightMouseDown) && mask.contains(.leftMouseDragged))
    }
}
