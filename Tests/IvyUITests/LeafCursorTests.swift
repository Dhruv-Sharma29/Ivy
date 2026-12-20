import Testing
import Foundation
import CoreGraphics
import SwiftUI
import AppKit
import os
@testable import IvyCore
@testable import Ivy

@Suite("Ivy's leaf cursor during desktop control")
@MainActor
struct LeafCursorTests {
    /// The main display, and a second one to its right whose top sits 280 pt above the main display's top.
    static let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1440, y: 100, width: 1920, height: 1080)]

    private func makeSession(active: Bool = true) -> ComputerControlSession {
        let session = ComputerControlSession()
        if active {
            _ = session.start(goal: "Add numbers", scope: ComputerControlScope(bundleIdentifier: "com.apple.calculator",
                                                                               processIdentifier: 9999, isAuthorized: true))
        }
        return session
    }

    private func makeCursor(reduceMotion: Bool = false, now: @escaping () -> Date = { Date() }) -> LeafCursorController {
        LeafCursorController(screens: { Self.screens }, reduceMotion: { reduceMotion }, now: now)
    }

    private func makePanel(_ session: ComputerControlSession, cursor: LeafCursorController,
                           takeover: MockPhysicalTakeoverMonitor = MockPhysicalTakeoverMonitor()) -> ComputerControlPanelController {
        ComputerControlPanelController(session: session, takeoverMonitor: takeover, stopHotkey: MockGlobalHotkeyManager(), cursor: cursor)
    }

    @Test("The overlay is click-through, never key or main, on every space, and kept out of captures and hit-tests")
    func overlayIsInert() throws {
        try #require(NSScreen.main != nil, "needs a display for the overlay window")
        let session = makeSession()
        let cursor = makeCursor()
        let panel = makePanel(session, cursor: cursor)
        panel.updateTarget(element: nil, point: CGPoint(x: 120, y: 120))
        let window = try #require(cursor.panel)
        defer { panel.hide() }

        #expect(window.ignoresMouseEvents)
        #expect(!window.canBecomeKey && !window.canBecomeMain)
        #expect(window.styleMask.contains(.nonactivatingPanel) && window.styleMask.contains(.borderless))
        #expect(window.collectionBehavior.contains(.canJoinAllSpaces) && window.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(window.sharingType == .none)
        #expect(window.windowNumber > 0)
        #expect(CaptureExclusion.contains(CGWindowID(window.windowNumber)))
        // The click's hit-test looks past the leaf, which stays on the target while the input is sent.
        #expect(session.clickThroughWindowNumbers.contains(window.windowNumber))
        panel.clearTarget()
        #expect(cursor.isShowing)
        #expect(session.clickThroughWindowNumbers == [window.windowNumber])
    }

    @Test("Only an approved, running session shows the leaf; pause, takeover and stop hide it")
    func showsOnlyDuringApprovedSession() async throws {
        try #require(NSScreen.main != nil, "needs a display for the overlay window")
        let idle = makeSession(active: false)
        let idleCursor = makeCursor()
        makePanel(idle, cursor: idleCursor).updateTarget(element: nil, point: CGPoint(x: 50, y: 50))
        #expect(!idleCursor.isShowing && idleCursor.panel == nil)

        let session = makeSession()
        let cursor = makeCursor()
        let takeover = MockPhysicalTakeoverMonitor()
        let panel = makePanel(session, cursor: cursor, takeover: takeover)
        panel.show(initialStatus: "Working")
        panel.updateTarget(element: nil, point: CGPoint(x: 50, y: 50))
        #expect(cursor.isShowing && cursor.panel?.isVisible == true)

        panel.pause(reason: .userRequested)
        #expect(!cursor.isShowing && !cursor.isAnimating)
        #expect(cursor.state?.pose(at: Date(), reduceMotion: false).opacity == LeafCursorState.pausedOpacity) // still and dimmed
        for _ in 0..<100 where cursor.panel?.isVisible == true { try await Task.sleep(for: .milliseconds(10)) }
        #expect(cursor.panel?.isVisible == false && cursor.state == nil)
        // A paused session moves nothing.
        panel.updateTarget(element: nil, point: CGPoint(x: 80, y: 80))
        #expect(!cursor.isShowing)

        panel.resume()
        panel.updateTarget(element: nil, point: CGPoint(x: 80, y: 80))
        #expect(cursor.isShowing)
        session.setDeliveringInput(true)
        takeover.simulatePhysicalTakeover(reason: .userTakeover)
        session.setDeliveringInput(false)
        for _ in 0..<100 where cursor.isShowing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!cursor.isShowing)

        panel.resume()
        panel.updateTarget(element: nil, point: CGPoint(x: 90, y: 90))
        #expect(cursor.isShowing)
        panel.stop() // what the task does on finish, failure and Stop
        #expect(cursor.state == nil && cursor.panel?.isVisible == false && !cursor.isAnimating)
    }

    @Test("In a run: the leaf is on the target while the approval card waits, pulses on the click, and goes on finish")
    func followsTheLoop() async throws {
        try #require(NSScreen.main != nil, "needs a display for the overlay window")
        let session = ComputerControlSession()
        let button = UIElementSnapshot(id: "btn_7", role: "AXButton", title: "7", frame: CGRect(x: 100, y: 100, width: 40, height: 40))
        let observations = MockDesktopObservationProvider(defaultElements: [button])
        let apps = MockRunningApplications()
        let cursor = makeCursor()
        let panel = makePanel(session, cursor: cursor)
        let gate = CardGate(cursor: cursor)
        let dispatcher = ToolDispatcher(
            registry: ToolRegistry(tools: ComputerControlTools.all(session: session, driver: MockComputerInputDriver(),
                                                                   observationProvider: observations, apps: apps)),
            safetyGate: gate, permissions: MockPermissionManager())
        let decisions = MockComputerDecisionProvider()
        decisions.enqueue(.action(FunctionCall(name: "ui_click", args: ["element_id": AnyCodable("btn_7")]), explanation: "Press 7"))
        decisions.enqueue(.finish(summary: "Pressed 7"))
        let coordinator = ComputerControlCoordinator(session: session, decisionProvider: decisions, dispatcher: dispatcher,
                                                     observationProvider: observations, feedbackController: panel, apps: apps)
        let scope = ComputerControlScope(bundleIdentifier: "com.apple.calculator", processIdentifier: apps.pid, isAuthorized: true)
        _ = coordinator.begin(goal: "Press 7", scope: scope)

        let result = await coordinator.runLoop(runID: UUID(), goal: "Press 7", scope: scope, budget: TaskBudget(maxSteps: 5, maxToolCalls: 10),
                                               onStepCreated: { _ in }, onStepUpdated: { _ in }, onToolCallDispatched: {},
                                               isTaskCancelled: { false })
        #expect(result == .succeeded(summary: "Pressed 7"))
        #expect(gate.hotspotsAtCard.withLock { $0 } == [CGPoint(x: 120, y: 120)])
        #expect(cursor.state?.hotspot == CGPoint(x: 120, y: 120))
        #expect(cursor.state?.mark == .click)

        coordinator.cancel() // the task closes the session on any ending but a pause
        #expect(cursor.state == nil && cursor.panel?.isVisible == false)
    }

    @Test("The tip lands on the action's point on either of two displays, and off-display points hide it")
    func hotspotOnTwoDisplays() throws {
        let main = try #require(LeafCursorPlacement(point: CGPoint(x: 100, y: 50), screens: Self.screens))
        #expect(main.screen == Self.screens[0] && main.hotspot == CGPoint(x: 100, y: 50))
        // The second display's top is at y = 900 - 1180 = -280 in global coordinates.
        let second = try #require(LeafCursorPlacement(point: CGPoint(x: 1500, y: -200), screens: Self.screens))
        #expect(second.screen == Self.screens[1] && second.hotspot == CGPoint(x: 60, y: 80))
        let edge = try #require(LeafCursorPlacement(point: CGPoint(x: 1440, y: 0), screens: Self.screens))
        #expect(edge.screen == Self.screens[1] && edge.hotspot == CGPoint(x: 0, y: 280))
        let left = try #require(LeafCursorPlacement(point: CGPoint(x: -640, y: 500),
                                                    screens: Self.screens + [CGRect(x: -1280, y: -200, width: 1280, height: 1024)]))
        #expect(left.hotspot == CGPoint(x: 640, y: 424))
        #expect(LeafCursorPlacement(point: CGPoint(x: 100, y: 950), screens: Self.screens) == nil)
        #expect(LeafCursorPlacement(point: CGPoint(x: CGFloat.nan, y: 0), screens: Self.screens) == nil)
        #expect(LeafCursorPlacement(point: .zero, screens: []) == nil)
    }

    @Test("Moving to the other display puts the overlay on it; the tip never leaves the hotspot at rest")
    func controllerFollowsDisplays() throws {
        try #require(NSScreen.main != nil, "needs a display for the overlay window")
        let cursor = makeCursor()
        defer { cursor.hide() }
        cursor.move(to: CGPoint(x: 1500, y: -200))
        #expect(cursor.panel?.frame == Self.screens[1])
        #expect(cursor.state?.hotspot == CGPoint(x: 60, y: 80) && cursor.state?.origin == nil) // fades in, no glide across displays
        cursor.move(to: CGPoint(x: 1600, y: -100))
        #expect(cursor.state?.origin != nil) // same display: glides
        cursor.move(to: CGPoint(x: 5_000, y: 5_000))
        #expect(cursor.state == nil)

        // The leaf's tip is the frame's top-left corner, which rotation and scale turn about.
        let blade = IvyLeafShape(part: .blade).path(in: CGRect(x: 0, y: 0, width: 32, height: 32)).boundingRect
        #expect(abs(blade.minX) < 0.01 && abs(blade.minY) < 0.01)
        let resting = LeafCursorState(hotspot: CGPoint(x: 10, y: 20), movedAt: .distantPast)
        for seconds in stride(from: 0.0, to: 8, by: 0.37) {
            #expect(resting.pose(at: Date(timeIntervalSinceReferenceDate: seconds), reduceMotion: false).tip == CGPoint(x: 10, y: 20))
        }
    }

    @Test("A glide arcs from the old point to the new one and sheds two to four leaves that fade")
    func glideAndTrail() throws {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let glide = LeafCursorState(hotspot: CGPoint(x: 400, y: 300), origin: CGPoint(x: 100, y: 300), movedAt: start)
        #expect(glide.pose(at: start, reduceMotion: false).tip == CGPoint(x: 100, y: 300))
        #expect(glide.pose(at: start.addingTimeInterval(glide.glideDuration), reduceMotion: false).tip == CGPoint(x: 400, y: 300))
        #expect(glide.pose(at: start.addingTimeInterval(glide.glideDuration / 2), reduceMotion: false).tip.y < 300) // bowed upward
        let shed = (0..<40).map { glide.pose(at: start.addingTimeInterval(Double($0) * 0.05), reduceMotion: false).trail.count }
        #expect(shed.max() == glide.trailCount && glide.trailCount == 3)
        #expect(shed.last == 0) // all faded within two seconds
        #expect(LeafCursorState(hotspot: CGPoint(x: 50, y: 0), origin: .zero, movedAt: start).trailCount == 2)
        #expect(LeafCursorState(hotspot: CGPoint(x: 900, y: 0), origin: .zero, movedAt: start).trailCount == 4)
        #expect(LeafCursorState(hotspot: CGPoint(x: 1, y: 0), origin: .zero, movedAt: start).trailCount == 0)

        var clicked = LeafCursorState(hotspot: .zero, movedAt: .distantPast)
        clicked.mark = .click
        clicked.markedAt = start
        #expect(clicked.pose(at: start.addingTimeInterval(0.1), reduceMotion: false).pulse != nil)
        #expect(clicked.pose(at: start.addingTimeInterval(0.5), reduceMotion: false).pulse == nil)
    }

    @Test("Typing calms the sway for a moment; a move to the same point doesn't glide")
    func typingSettlesAndNoGlideInPlace() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let resting = LeafCursorState(hotspot: CGPoint(x: 50, y: 50), movedAt: .distantPast)
        var typing = resting
        typing.mark = .typing
        typing.markedAt = start
        let mid = start.addingTimeInterval(LeafCursorState.settleDuration / 2)
        let calm = typing.pose(at: mid, reduceMotion: false), free = resting.pose(at: mid, reduceMotion: false)
        #expect(abs(calm.angle) < abs(free.angle) && calm.scale < free.scale && calm.tip == free.tip)

        let inPlace = LeafCursorState(hotspot: CGPoint(x: 50, y: 50), origin: CGPoint(x: 50.5, y: 50), movedAt: start)
        let pose = inPlace.pose(at: start, reduceMotion: false)
        #expect(pose.tip == CGPoint(x: 50, y: 50) && pose.opacity == 1 && pose.trail.isEmpty)
    }

    @Test("Reduce Motion: no sway, no trail, no glide, and no timeline")
    func reduceMotionIsStill() throws {
        try #require(NSScreen.main != nil, "needs a display for the overlay window")
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let glide = LeafCursorState(hotspot: CGPoint(x: 400, y: 300), origin: CGPoint(x: 100, y: 300), movedAt: start)
        for step in 0..<10 {
            let pose = glide.pose(at: start.addingTimeInterval(Double(step) * 0.1), reduceMotion: true)
            #expect(pose == LeafPose(tip: CGPoint(x: 400, y: 300), angle: 0, scale: 1, opacity: 1, pulse: nil, trail: []))
        }
        let swaying = Set((0..<10).map { glide.pose(at: start.addingTimeInterval(Double($0) * 0.3), reduceMotion: false).angle })
        #expect(swaying.count > 1)

        let cursor = makeCursor(reduceMotion: true)
        defer { cursor.hide() }
        cursor.move(to: CGPoint(x: 100, y: 100))
        cursor.move(to: CGPoint(x: 600, y: 400))
        #expect(cursor.isShowing && !cursor.isAnimating)
        #expect(cursor.state?.origin == nil) // jumps instead of gliding
    }

    @Test("No timeline runs while the leaf is hidden or paused, and marks do nothing then")
    func hiddenCostsNothing() async throws {
        try #require(NSScreen.main != nil, "needs a display for the overlay window")
        let cursor = makeCursor()
        #expect(!cursor.isAnimating && cursor.panel == nil)
        cursor.mark(.click)
        cursor.pause()
        #expect(cursor.state == nil)
        #expect(!LeafCursorView.isTimelineRunning(nil, reduceMotion: false))

        cursor.move(to: CGPoint(x: 100, y: 100))
        #expect(cursor.isAnimating)
        cursor.mark(.type)
        #expect(cursor.state?.mark == .typing)
        cursor.mark(.scroll)
        #expect(cursor.state?.mark == .typing)
        cursor.hide()
        #expect(!cursor.isAnimating && cursor.state == nil)

        cursor.move(to: CGPoint(x: 100, y: 100))
        cursor.pause()
        #expect(!cursor.isAnimating)
        cursor.mark(.click)
        #expect(cursor.state?.mark == nil)
        cursor.move(to: CGPoint(x: 200, y: 100)) // the next action brings it back before the fade completes
        try await Task.sleep(for: LeafCursorController.pauseFade + .milliseconds(100))
        #expect(cursor.isShowing && cursor.panel?.isVisible == true)
        cursor.hide()
    }

    @Test("Rendered leaf in light and dark")
    func leafSnapshot() async throws {
        let directory = URL(fileURLWithPath: "/private/tmp/ivy-ui-review")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let glide = LeafCursorState(hotspot: CGPoint(x: 330, y: 60), origin: CGPoint(x: 200, y: 110), movedAt: start)
        var clicked = LeafCursorState(hotspot: CGPoint(x: 410, y: 60), movedAt: .distantPast)
        clicked.mark = .click
        clicked.markedAt = start
        var paused = LeafCursorState(hotspot: CGPoint(x: 490, y: 60), movedAt: .distantPast)
        paused.isPaused = true
        let scene = ZStack(alignment: .topLeading) {
            IvyLeafGlyph().frame(width: 128, height: 128).offset(x: 20, y: 20)
            LeafCursorView(state: LeafCursorState(hotspot: CGPoint(x: 170, y: 60), movedAt: .distantPast), forceReduceMotion: true)
            LeafPoseView(pose: glide.pose(at: start.addingTimeInterval(0.4), reduceMotion: false))
            LeafPoseView(pose: clicked.pose(at: start.addingTimeInterval(0.12), reduceMotion: false))
            LeafPoseView(pose: paused.pose(at: start, reduceMotion: false))
        }
        for scheme in [ColorScheme.light, .dark] {
            let png = try await render(scene.background(IvyTheme.canvas), scheme: scheme, size: NSSize(width: 580, height: 170))
            try png.write(to: directory.appendingPathComponent("leaf-cursor-\(scheme).png"))
        }
    }

    private func render<V: View>(_ view: V, scheme: ColorScheme, size: NSSize) async throws -> Data {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .topLeading))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        host.appearance = window.appearance
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10_000, y: 0))
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }
}

/// Approves every card, noting where the leaf was while the click's card was up.
private final class CardGate: SafetyGateProtocol, Sendable {
    let cursor: LeafCursorController
    let hotspotsAtCard = OSAllocatedUnfairLock<[CGPoint]>(initialState: [])

    init(cursor: LeafCursorController) {
        self.cursor = cursor
    }

    func evaluate(tool: any IvyTool, call: FunctionCall) async -> SafetyDecision {
        if call.name == "ui_click" {
            let hotspot = await MainActor.run { cursor.isShowing ? cursor.state?.hotspot : nil }
            hotspotsAtCard.withLock { $0.append(hotspot ?? CGPoint(x: -1, y: -1)) }
        }
        return .approve
    }
}
