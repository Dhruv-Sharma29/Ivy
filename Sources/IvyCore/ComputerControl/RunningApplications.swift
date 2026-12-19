import Foundation
import CoreGraphics
import os
#if os(macOS)
import AppKit
import ApplicationServices
#endif

/// A running app a desktop scope resolved to.
public struct RunningApplication: Equatable, Sendable {
    public let processIdentifier: Int32
    public let bundleIdentifier: String

    public init(processIdentifier: Int32, bundleIdentifier: String) {
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
    }
}

/// What a proposed scope's identifier (a bundle id, or an app name from the front window) names.
public enum ScopeResolution: Equatable, Sendable {
    case bundle(String)
    case unknown
    /// The name belongs to several different apps; these are their bundle ids.
    case ambiguous([String])
}

/// Running-app lookups, hit-testing and activation, behind a seam so tests never touch real apps.
public protocol RunningApplicationsProviding: Sendable {
    /// Pins a proposed scope to one bundle id, once, before the user is asked to approve it.
    func resolveBundleIdentifier(_ identifier: String) async -> ScopeResolution
    /// The running process for a pinned bundle id. Names are never re-resolved here.
    func runningApplication(_ bundleIdentifier: String) async -> RunningApplication?
    /// The app's name for messages, also when it isn't running.
    func displayName(_ bundleIdentifier: String) async -> String
    func frontmostProcessIdentifier() async -> Int32?
    /// The process owning the UI element at a global point (top-left origin), as a click there would reach it.
    func processIdentifier(at point: CGPoint) async -> Int32?
    /// Asks the app to come forward; true once it is frontmost.
    func activate(_ processIdentifier: Int32) async -> Bool
}

#if os(macOS)
/// NSWorkspace and Accessibility lookups. Only production builds this; it activates real apps.
public struct SystemRunningApplications: RunningApplicationsProviding {
    public init() {}

    @MainActor
    public func resolveBundleIdentifier(_ identifier: String) async -> ScopeResolution {
        let running = NSWorkspace.shared.runningApplications
        if let app = running.first(where: { $0.bundleIdentifier?.caseInsensitiveCompare(identifier) == .orderedSame }),
           let bundleID = app.bundleIdentifier {
            return .bundle(bundleID)
        }
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) != nil { return .bundle(identifier) }
        let named = Set(running.filter { $0.localizedName?.caseInsensitiveCompare(identifier) == .orderedSame }
            .compactMap(\.bundleIdentifier))
        switch named.count {
        case 0: return .unknown
        case 1: return .bundle(named.first ?? identifier)
        default: return .ambiguous(named.sorted())
        }
    }

    /// Any running instance counts, menu-bar apps included; only activation needs a regular app.
    @MainActor
    public func runningApplication(_ bundleIdentifier: String) async -> RunningApplication? {
        let matches = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier?.caseInsensitiveCompare(bundleIdentifier) == .orderedSame
        }
        guard let app = matches.first(where: \.isActive) ?? matches.first, let bundleID = app.bundleIdentifier else { return nil }
        return RunningApplication(processIdentifier: app.processIdentifier, bundleIdentifier: bundleID)
    }

    @MainActor
    public func displayName(_ bundleIdentifier: String) async -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return bundleIdentifier }
        return url.deletingPathExtension().lastPathComponent
    }

    @MainActor
    public func frontmostProcessIdentifier() async -> Int32? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    public func processIdentifier(at point: CGPoint) async -> Int32? {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
              let element else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    /// macOS 14 activation is cooperative: Ivy (frontmost after the approval click) yields to the app, which then
    /// activates. It is asynchronous, so wait up to a second for the app to actually be in front.
    @MainActor
    public func activate(_ processIdentifier: Int32) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: processIdentifier), app.activationPolicy == .regular else { return false }
        NSApplication.shared.yieldActivation(to: app)
        guard app.activate(from: NSRunningApplication.current, options: []) else { return false }
        for _ in 0..<20 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier { return true }
            guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return false }
        }
        return false
    }
}
#endif

/// Offline stand-in: every bundle id is a running app (pid 4242), in front, owning every point, unless told otherwise.
public final class MockRunningApplications: RunningApplicationsProviding, Sendable {
    private struct State {
        var notRunning: Set<String> = []
        var resolutions: [String: ScopeResolution] = [:]
        var frontmost: Int32?
        var hitTest: Int32?
        var activationBringsForward = true
        var activations = 0
        /// Frontmost pids for the next reads, so a test can switch apps between checks.
        var scriptedReads: [Int32?] = []
    }

    public static let pid: Int32 = 4242
    public let pid: Int32
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(pid: Int32 = MockRunningApplications.pid, frontmost: Int32? = nil, activationBringsForward: Bool = true,
                notRunning: Set<String> = [], resolutions: [String: ScopeResolution] = [:]) {
        self.pid = pid
        state.withLock {
            $0.frontmost = frontmost ?? pid
            $0.hitTest = pid
            $0.activationBringsForward = activationBringsForward
            $0.notRunning = notRunning
            $0.resolutions = resolutions
        }
    }

    public var activations: Int { state.withLock { $0.activations } }

    /// The frontmost pid reported by the next reads, in order, before falling back to the current one.
    public func scriptFrontmostReads(_ reads: [Int32?]) { state.withLock { $0.scriptedReads = reads } }

    /// The process every point reports, e.g. another app's window covering the target.
    public func setHitTest(_ pid: Int32?) { state.withLock { $0.hitTest = pid } }

    public func resolveBundleIdentifier(_ identifier: String) async -> ScopeResolution {
        state.withLock { $0.resolutions[identifier] } ?? .bundle(identifier)
    }

    public func runningApplication(_ bundleIdentifier: String) async -> RunningApplication? {
        state.withLock { $0.notRunning.contains(bundleIdentifier) } ? nil
            : RunningApplication(processIdentifier: pid, bundleIdentifier: bundleIdentifier)
    }

    public func displayName(_ bundleIdentifier: String) async -> String { bundleIdentifier }

    public func frontmostProcessIdentifier() async -> Int32? {
        state.withLock { s in s.scriptedReads.isEmpty ? s.frontmost : s.scriptedReads.removeFirst() }
    }

    public func processIdentifier(at point: CGPoint) async -> Int32? { state.withLock { $0.hitTest } }

    public func activate(_ processIdentifier: Int32) async -> Bool {
        state.withLock { s in
            s.activations += 1
            if s.activationBringsForward { s.frontmost = processIdentifier }
            return s.activationBringsForward
        }
    }
}
