import Foundation
import os
import IvyCore
#if os(macOS)
import AppKit
#endif

/// Production implementation of PhysicalTakeoverMonitoring that observes physical macOS mouse and keyboard events.
public final class SystemPhysicalTakeoverMonitor: PhysicalTakeoverMonitoring, @unchecked Sendable {
    private struct State: @unchecked Sendable {
        var isMonitoring: Bool = false
        var onTakeover: (@Sendable (ComputerControlPauseReason) -> Void)? = nil
        var lastSyntheticEventTime: Date = .distantPast
        #if os(macOS)
        var monitorTokens: [Any] = []
        #endif
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Ivy's events are recognised by their tag. This short window after Ivy posts input only covers an event whose
    /// tag didn't survive delivery; it no longer has to cover a busy main thread.
    static let syntheticGraceInterval: TimeInterval = 0.1

    /// Whether an event the global monitor saw is the user's.
    static func isTakeover(eventUserData: Int64?, secondsSinceSyntheticInput: TimeInterval) -> Bool {
        eventUserData != SystemComputerInputDriver.syntheticEventTag && secondsSinceSyntheticInput > syntheticGraceInterval
    }

    public init() {}

    deinit {
        stopMonitoring()
    }

    public var isMonitoring: Bool {
        state.withLock { $0.isMonitoring }
    }

    public func notifySyntheticEvent() {
        state.withLock { s in
            s.lastSyntheticEventTime = Date()
        }
    }

    /// Clicking and dragging in another app is a takeover; merely moving the pointer is not, since the user
    /// moves it across other apps on the way to Ivy's own approval card (roadmap: typing/clicking/dragging).
    static let takeoverMouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .leftMouseDragged]

    public func startMonitoring(onTakeover: @escaping @Sendable (ComputerControlPauseReason) -> Void) {
        state.withLock { s in
            guard !s.isMonitoring else { return }
            s.isMonitoring = true
            s.onTakeover = onTakeover

            #if os(macOS)
            let mouseMask = Self.takeoverMouseEvents
            let keyMask: NSEvent.EventTypeMask = [.keyDown]

            if let mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseMask, handler: { [weak self] event in
                self?.handlePhysicalEvent(userData: event.cgEvent?.getIntegerValueField(.eventSourceUserData))
            }) {
                s.monitorTokens.append(mouseMonitor)
            }

            if let keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: keyMask, handler: { [weak self] event in
                self?.handlePhysicalEvent(userData: event.cgEvent?.getIntegerValueField(.eventSourceUserData))
            }) {
                s.monitorTokens.append(keyMonitor)
            }
            #endif
        }
    }

    public func stopMonitoring() {
        state.withLock { s in
            s.isMonitoring = false
            s.onTakeover = nil
            #if os(macOS)
            for token in s.monitorTokens {
                NSEvent.removeMonitor(token)
            }
            s.monitorTokens.removeAll()
            #endif
        }
    }

    private func handlePhysicalEvent(userData: Int64?) {
        let (callback, isMon, lastTime) = state.withLock { s -> ((@Sendable (ComputerControlPauseReason) -> Void)?, Bool, Date) in
            return (s.onTakeover, s.isMonitoring, s.lastSyntheticEventTime)
        }

        guard isMon, let callback else { return }
        if Self.isTakeover(eventUserData: userData, secondsSinceSyntheticInput: Date().timeIntervalSince(lastTime)) {
            callback(.userTakeover)
        }
    }
}
