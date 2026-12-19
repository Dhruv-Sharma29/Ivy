import Testing
import Foundation
import CoreGraphics
import SwiftUI
import os
@testable import IvyCore
@testable import Ivy

@Suite("Phase 19.4 - Computer Control Panel and Takeover Tests")
@MainActor
struct ComputerControlPanelTests {

    private func makeSession(authorized: Bool = true) -> ComputerControlSession {
        let session = ComputerControlSession()
        let scope = ComputerControlScope(
            bundleIdentifier: "com.apple.Calculator",
            processIdentifier: 9999,
            isAuthorized: authorized
        )
        _ = session.start(goal: "Compute taxes", scope: scope)
        return session
    }

    @Test("Feedback state holds and updates status, targets, and progress")
    func feedbackStateManagement() {
        var state = ComputerControlFeedbackState(
            statusText: "Observing Calculator",
            targetAppName: "Calculator",
            targetFrame: CGRect(x: 100, y: 100, width: 200, height: 150),
            targetPoint: CGPoint(x: 200, y: 175),
            stepCount: 2,
            maxSteps: 20,
            isPaused: false
        )

        #expect(state.statusText == "Observing Calculator")
        #expect(state.targetAppName == "Calculator")
        #expect(state.stepCount == 2)
        #expect(state.maxSteps == 20)
        #expect(!state.isPaused)
        #expect(state.targetFrame == CGRect(x: 100, y: 100, width: 200, height: 150))
        #expect(state.targetPoint == CGPoint(x: 200, y: 175))

        state.isPaused = true
        state.pauseReason = .userTakeover
        #expect(state.isPaused)
        #expect(state.pauseReason == .userTakeover)
    }

    @Test("Mock physical takeover monitor detects real physical user input")
    func physicalTakeoverMonitoring() {
        let monitor = MockPhysicalTakeoverMonitor()
        #expect(!monitor.isMonitoring)

        let detectedReason = OSAllocatedUnfairLock<ComputerControlPauseReason?>(initialState: nil)
        monitor.startMonitoring { reason in
            detectedReason.withLock { $0 = reason }
        }
        #expect(monitor.isMonitoring)

        monitor.notifySyntheticEvent()
        #expect(monitor.syntheticEventsCount == 1)

        monitor.simulatePhysicalTakeover(reason: .userTakeover)
        let observed = detectedReason.withLock { $0 }
        #expect(observed == .userTakeover)

        monitor.stopMonitoring()
        #expect(!monitor.isMonitoring)
    }

    @Test("Controller initializes, updates status, and responds to takeover on MainActor")
    @MainActor
    func panelControllerLifecycle() async throws {
        let session = makeSession()
        let takeover = MockPhysicalTakeoverMonitor()
        let controller = ComputerControlPanelController(session: session, takeoverMonitor: takeover, stopHotkey: MockGlobalHotkeyManager())

        #expect(session.state.isActive)
        #expect(!takeover.isMonitoring)

        // Show panel
        controller.show(initialStatus: "Finding Calculator display")
        #expect(takeover.isMonitoring)
        #expect(controller.feedbackState.statusText == "Finding Calculator display")
        #expect(controller.feedbackState.targetAppName == "com.apple.Calculator")
        #expect(!controller.feedbackState.isPaused)

        // Update target
        controller.update(
            status: "Clicking button 5",
            targetFrame: CGRect(x: 50, y: 50, width: 40, height: 40),
            targetPoint: CGPoint(x: 70, y: 70),
            step: 3
        )
        #expect(controller.feedbackState.statusText == "Clicking button 5")
        #expect(controller.feedbackState.stepCount == 3)
        #expect(controller.feedbackState.targetPoint == CGPoint(x: 70, y: 70))

        // Physical takeover while Ivy is posting an approved action's input triggers pause
        session.setDeliveringInput(true)
        takeover.simulatePhysicalTakeover(reason: .userTakeover)
        session.setDeliveringInput(false)
        for _ in 0..<30 {
            if controller.feedbackState.isPaused { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(controller.feedbackState.isPaused)
        #expect(controller.feedbackState.pauseReason == .userTakeover)
        #expect(!session.state.isActive) // Session is paused

        // Resume
        controller.resume()
        #expect(!controller.feedbackState.isPaused)
        #expect(session.state.isActive)

        // User Pause
        controller.pause(reason: .userRequested)
        #expect(controller.feedbackState.isPaused)
        #expect(controller.feedbackState.pauseReason == .userRequested)

        // Stop
        controller.stop(reason: "Finished task")
        #expect(!takeover.isMonitoring)
        #expect(!session.state.isActive)
    }

    @Test("The panel tells its takeover monitor about Ivy's own input, so a click Ivy sends is not a takeover")
    func syntheticInputReachesMonitor() {
        let session = makeSession()
        let takeover = MockPhysicalTakeoverMonitor()
        let controller = ComputerControlPanelController(session: session, takeoverMonitor: takeover, stopHotkey: MockGlobalHotkeyManager())
        session.noteSyntheticInput()
        session.noteSyntheticInput()
        #expect(takeover.syntheticEventsCount == 2)
        withExtendedLifetime(controller) {}
    }

    @Test("Ivy's tagged events never count as a takeover; untagged ones do outside a 0.1 s grace")
    func takeoverIgnoresTaggedEvents() {
        let tag = SystemComputerInputDriver.syntheticEventTag
        #expect(!SystemPhysicalTakeoverMonitor.isTakeover(eventUserData: tag, secondsSinceSyntheticInput: 60))
        #expect(SystemPhysicalTakeoverMonitor.isTakeover(eventUserData: 0, secondsSinceSyntheticInput: 1))
        #expect(SystemPhysicalTakeoverMonitor.isTakeover(eventUserData: nil, secondsSinceSyntheticInput: 0.2))
        #expect(!SystemPhysicalTakeoverMonitor.isTakeover(eventUserData: 0, secondsSinceSyntheticInput: 0.05))
    }

    @Test("The target highlight is registered as click-through and taken off screen before pointer input")
    func highlightHiddenBeforePointerInput() async throws {
        try #require(NSScreen.main != nil, "needs a display for the overlay window")
        let session = makeSession()
        let controller = ComputerControlPanelController(session: session, takeoverMonitor: MockPhysicalTakeoverMonitor(), stopHotkey: MockGlobalHotkeyManager())
        controller.update(status: "Clicking 4", targetPoint: CGPoint(x: 70, y: 70))
        #expect(controller.isHighlightVisible)
        #expect(session.clickThroughWindowNumbers.count == 1)

        await session.prepareForPointerInput()
        #expect(!controller.isHighlightVisible)
        #expect(session.clickThroughWindowNumbers.isEmpty)
        // A status update while the click is being posted must not bring the highlight back.
        controller.update(status: "Clicking 4")
        #expect(!controller.isHighlightVisible)
        controller.hide()
    }

    @Test("Clicks and keys while no approved input is being posted never pause; during it they pause the task")
    func takeoverOnlyDuringInput() async throws {
        let session = makeSession()
        let takeover = MockPhysicalTakeoverMonitor()
        let controller = ComputerControlPanelController(session: session, takeoverMonitor: takeover, stopHotkey: MockGlobalHotkeyManager())
        let routed = OSAllocatedUnfairLock<[ComputerControlPauseReason]>(initialState: [])
        controller.onPause = { reason in routed.withLock { $0.append(reason) } }
        controller.show(initialStatus: "Waiting for approval")

        takeover.simulatePhysicalTakeover(reason: .userTakeover) // e.g. the user takes a screenshot while the card waits
        try await Task.sleep(for: .milliseconds(50))
        #expect(routed.withLock { $0 }.isEmpty)
        #expect(session.state.isActive)

        session.setDeliveringInput(true)
        takeover.simulatePhysicalTakeover(reason: .userTakeover)
        session.setDeliveringInput(false)
        for _ in 0..<50 where routed.withLock({ $0 }).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(routed.withLock { $0 } == [.userTakeover]) // to the task, so a waiting card is denied and Resume works
        controller.hide()
    }

    @Test("⌃⌥⌘. is held only while the panel is up, and pressing it stops the task")
    func stopShortcutStopsTask() async throws {
        let hotkey = MockGlobalHotkeyManager()
        let controller = ComputerControlPanelController(session: makeSession(), takeoverMonitor: MockPhysicalTakeoverMonitor(),
                                                        stopHotkey: hotkey)
        let stops = OSAllocatedUnfairLock(initialState: 0)
        controller.onStop = { stops.withLock { $0 += 1 } }
        #expect(!hotkey.isRegistered)

        controller.show(initialStatus: "Working")
        #expect(hotkey.registeredShortcut == .desktopStop)
        hotkey.simulateKeyDown()
        for _ in 0..<50 where stops.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(stops.withLock { $0 } == 1)

        controller.hide()
        #expect(!hotkey.isRegistered) // the combination goes back to other apps
    }

    @Test("Two of the user's Escape presses close together stop the task; one, slow ones, or Ivy's own don't")
    func doubleEscapeStops() {
        let controller = ComputerControlPanelController(session: makeSession(), takeoverMonitor: MockPhysicalTakeoverMonitor(),
                                                        stopHotkey: MockGlobalHotkeyManager())
        var stops = 0
        controller.onStop = { stops += 1 }
        let t0 = Date(timeIntervalSince1970: 1_000)

        controller.handleEscape(at: t0, synthetic: false)
        controller.handleEscape(at: t0.addingTimeInterval(1.0), synthetic: false) // too slow: starts a new pair
        #expect(stops == 0)
        controller.handleEscape(at: t0.addingTimeInterval(1.1), synthetic: true) // Ivy's own ui_key escape
        #expect(stops == 0)
        controller.handleEscape(at: t0.addingTimeInterval(1.4), synthetic: false)
        #expect(stops == 1)
        controller.handleEscape(at: t0.addingTimeInterval(1.5), synthetic: false) // a third press starts over
        #expect(stops == 1)
    }

    @Test("SwiftUI panel view renders active and paused states")
    func panelViewRendering() {
        var pauseCalled = false
        var resumeCalled = false
        var stopCalled = false

        let activeView = ComputerControlPanelView(
            statusText: "Clicking digit 9",
            targetAppName: "Calculator",
            stepCount: 4,
            maxSteps: 20,
            isPaused: false,
            onPause: { pauseCalled = true },
            onResume: { resumeCalled = true },
            onStop: { stopCalled = true }
        )
        #expect(activeView.targetAppName == "Calculator")
        #expect(activeView.stepCount == 4)
        #expect(!activeView.isPaused)

        activeView.onPause()
        #expect(pauseCalled)

        let pausedView = ComputerControlPanelView(
            statusText: "Observing Calculator",
            targetAppName: "Calculator",
            stepCount: 4,
            maxSteps: 20,
            isPaused: true,
            pauseReason: .userTakeover,
            onPause: { },
            onResume: { resumeCalled = true },
            onStop: { stopCalled = true }
        )
        #expect(pausedView.isPaused)
        #expect(pausedView.pauseReason == .userTakeover)

        pausedView.onResume()
        #expect(resumeCalled)

        pausedView.onStop()
        #expect(stopCalled)
    }

    @Test("Target highlight view conforms to hit testing rules")
    func targetHighlightHitTesting() {
        let highlightWithRect = TargetHighlightView(
            frameRect: CGRect(x: 100, y: 100, width: 80, height: 30)
        )
        #expect(highlightWithRect.frameRect != nil)

        let highlightWithPoint = TargetHighlightView(
            point: CGPoint(x: 150, y: 200)
        )
        #expect(highlightWithPoint.point != nil)
    }
}
