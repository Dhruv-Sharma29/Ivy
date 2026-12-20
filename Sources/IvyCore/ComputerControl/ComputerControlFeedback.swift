import Foundation
import CoreGraphics
import os

/// State representation for the computer control status panel and target highlight overlay.
public struct ComputerControlFeedbackState: Equatable, Sendable {
    public var statusText: String
    public var targetAppName: String
    public var targetFrame: CGRect?
    public var targetPoint: CGPoint?
    public var stepCount: Int
    public var maxSteps: Int
    public var isPaused: Bool
    public var pauseReason: ComputerControlPauseReason?

    public init(
        statusText: String = "Ready",
        targetAppName: String = "Desktop",
        targetFrame: CGRect? = nil,
        targetPoint: CGPoint? = nil,
        stepCount: Int = 0,
        maxSteps: Int = 20,
        isPaused: Bool = false,
        pauseReason: ComputerControlPauseReason? = nil
    ) {
        self.statusText = statusText
        self.targetAppName = targetAppName
        self.targetFrame = targetFrame
        self.targetPoint = targetPoint
        self.stepCount = stepCount
        self.maxSteps = maxSteps
        self.isPaused = isPaused
        self.pauseReason = pauseReason
    }
}

/// Protocol for managing feedback panel updates and highlights.
@MainActor
public protocol ComputerControlFeedbackManaging: AnyObject {
    func updateStatus(_ status: String)
    func updateTarget(element: UIElementSnapshot?, point: CGPoint?)
    func clearTarget()
    /// Ivy's input for an approved action was just sent (the cursor marks a click or typing).
    func didSendInput(_ kind: ComputerControlActionKind)
    func pause(reason: ComputerControlPauseReason)
    func resume()
    func stop()
}

/// Hermetic mock of ComputerControlFeedbackManaging for unit testing.
@MainActor
public final class MockComputerControlFeedbackManager: ComputerControlFeedbackManaging {
    public private(set) var statusUpdates: [String] = []
    public private(set) var targetUpdates: [(element: UIElementSnapshot?, point: CGPoint?)] = []
    public private(set) var clearTargetCount = 0
    public private(set) var sentInputs: [ComputerControlActionKind] = []
    public private(set) var pauseCount = 0
    public private(set) var resumeCount = 0
    public private(set) var stopCount = 0

    public init() {}

    public func updateStatus(_ status: String) {
        statusUpdates.append(status)
    }

    public func updateTarget(element: UIElementSnapshot?, point: CGPoint?) {
        targetUpdates.append((element, point))
    }

    public func clearTarget() {
        clearTargetCount += 1
    }

    public func didSendInput(_ kind: ComputerControlActionKind) {
        sentInputs.append(kind)
    }

    public func pause(reason: ComputerControlPauseReason) {
        pauseCount += 1
    }

    public func resume() {
        resumeCount += 1
    }

    public func stop() {
        stopCount += 1
    }
}

/// Protocol for detecting real physical mouse and keyboard inputs to pause autonomous control immediately.
public protocol PhysicalTakeoverMonitoring: Sendable {
    /// Indicates whether global event monitoring is currently active.
    var isMonitoring: Bool { get }

    /// Starts monitoring for physical inputs and triggers `onTakeover` when real user activity is detected.
    func startMonitoring(onTakeover: @escaping @Sendable (ComputerControlPauseReason) -> Void)

    /// Stops monitoring.
    func stopMonitoring()

    /// Notifies the monitor that a synthetic event was produced by Ivy, preventing false-positive takeover pauses.
    func notifySyntheticEvent()
}

/// Offline mock for PhysicalTakeoverMonitoring for hermetic testing.
public final class MockPhysicalTakeoverMonitor: PhysicalTakeoverMonitoring, @unchecked Sendable {
    private struct State {
        var isMonitoring: Bool = false
        var onTakeover: (@Sendable (ComputerControlPauseReason) -> Void)? = nil
        var syntheticEventsCount: Int = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var isMonitoring: Bool {
        state.withLock { $0.isMonitoring }
    }

    public var syntheticEventsCount: Int {
        state.withLock { $0.syntheticEventsCount }
    }

    public func startMonitoring(onTakeover: @escaping @Sendable (ComputerControlPauseReason) -> Void) {
        state.withLock { s in
            s.isMonitoring = true
            s.onTakeover = onTakeover
        }
    }

    public func stopMonitoring() {
        state.withLock { s in
            s.isMonitoring = false
            s.onTakeover = nil
        }
    }

    public func notifySyntheticEvent() {
        state.withLock { s in
            s.syntheticEventsCount += 1
        }
    }

    public func simulatePhysicalTakeover(reason: ComputerControlPauseReason = .userTakeover) {
        let callback = state.withLock { $0.onTakeover }
        callback?(reason)
    }
}
