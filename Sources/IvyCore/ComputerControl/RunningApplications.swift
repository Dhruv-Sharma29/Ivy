import Foundation
import CoreGraphics
import os
#if os(macOS)
import AppKit
import ApplicationServices
import Carbon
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

/// An on-screen window as the window server lists it.
public struct ScreenWindow: Equatable, Sendable {
    public let number: Int
    public let ownerPID: Int32
    public let bounds: CGRect
    /// The window server layer: 0 for ordinary app windows. System overlays sit above (the Dock's transparent
    /// full-screen window is at 20).
    public let layer: Int

    public init(number: Int, ownerPID: Int32, bounds: CGRect, layer: Int = 0) {
        self.number = number
        self.ownerPID = ownerPID
        self.bounds = bounds
        self.layer = layer
    }

    /// The fallback when macOS's own hit test can't answer or names Ivy: app windows on the normal layer, plus all of
    /// Ivy's own windows except the click-through ones. System overlays above the normal layer are left out: the Dock
    /// keeps a transparent full-screen window there, which made every point look covered.
    public static func owner(at point: CGPoint, in frontToBack: [ScreenWindow], ignoring clickThrough: Set<Int>,
                             ownPID: Int32) -> Int32? {
        owner(at: point, in: frontToBack.filter { $0.layer == 0 || $0.ownerPID == ownPID }, ignoring: clickThrough)
    }

    /// The owner of the frontmost window (list order is front to back) containing `point`. Only the listed
    /// click-through windows are looked past; any other window on top, Ivy's own panel and cards included, wins.
    public static func owner(at point: CGPoint, in frontToBack: [ScreenWindow], ignoring clickThrough: Set<Int>) -> Int32? {
        frontToBack.first { !clickThrough.contains($0.number) && $0.bounds.contains(point) }?.ownerPID
    }
}

/// What a proposed scope's identifier (a bundle id, or an app name from the front window) names.
public enum ScopeResolution: Equatable, Sendable {
    case bundle(String)
    case unknown
    /// The name belongs to several different apps; these are their bundle ids.
    case ambiguous([String])
    /// A menu-bar or background-only app: it can't be brought to the front, so it can't be controlled.
    case background(String)

    /// A running app as resolution sees it.
    public struct Candidate: Sendable {
        public let bundleID: String
        public let name: String?
        public let isRegular: Bool

        public init(bundleID: String, name: String?, isRegular: Bool) {
            self.bundleID = bundleID
            self.name = name
            self.isRegular = isRegular
        }
    }

    /// Running bundle ids first, then running app names, and only then an installed app, and only for an identifier
    /// that looks like a bundle id (has a "."), so a name can't be taken for an installed bundle.
    /// `installedIsRegular` is nil when no app with that bundle id is installed.
    public static func resolve(_ identifier: String, running: [Candidate], installedIsRegular: (String) -> Bool?) -> ScopeResolution {
        func same(_ a: String?) -> Bool { a?.caseInsensitiveCompare(identifier) == .orderedSame }
        func pinned(_ app: Candidate) -> ScopeResolution { app.isRegular ? .bundle(app.bundleID) : .background(app.bundleID) }
        if let app = running.first(where: { same($0.bundleID) }) { return pinned(app) }
        let named = running.filter { same($0.name) }
        let bundles = Set(named.map(\.bundleID))
        if bundles.count > 1 { return .ambiguous(bundles.sorted()) }
        if let app = named.first { return pinned(app) }
        if identifier.contains("."), let isRegular = installedIsRegular(identifier) {
            return isRegular ? .bundle(identifier) : .background(identifier)
        }
        return .unknown
    }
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
    /// The process whose window a click at a global point (top-left origin) would reach, looking past the given
    /// window numbers (Ivy's click-through highlight).
    func processIdentifier(at point: CGPoint, ignoringWindows: Set<Int>) async -> Int32?
    /// Asks the app to come forward; true once it is frontmost.
    func activate(_ processIdentifier: Int32) async -> Bool
    /// Whether some app has turned on Secure Input (a password field or a terminal's secure keyboard entry has
    /// focus). Keystrokes are refused while it is on, whichever app turned it on.
    func isSecureInputEnabled() async -> Bool
}

#if os(macOS)
/// NSWorkspace and Accessibility lookups. Only production builds this; it activates real apps.
public struct SystemRunningApplications: RunningApplicationsProviding {
    public init() {}

    @MainActor
    public func resolveBundleIdentifier(_ identifier: String) async -> ScopeResolution {
        let running = NSWorkspace.shared.runningApplications.compactMap { app in
            app.bundleIdentifier.map { ScopeResolution.Candidate(bundleID: $0, name: app.localizedName, isRegular: app.activationPolicy == .regular) }
        }
        return ScopeResolution.resolve(identifier, running: running) { bundleID in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
            let info = Bundle(url: url)?.infoDictionary ?? [:]
            func flag(_ key: String) -> Bool {
                (info[key] as? Bool) ?? ["1", "yes", "true"].contains((info[key] as? String)?.lowercased() ?? "")
            }
            return !flag("LSUIElement") && !flag("LSBackgroundOnly")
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

    /// Window z-order, not Accessibility: AX attributes content drawn by another process (an Open/Save panel's
    /// service, WebKit) to that process, while the window server routes the click by window.
    public func processIdentifier(at point: CGPoint, ignoringWindows: Set<Int>) async -> Int32? {
        // macOS's own answer to "which app gets a click here" (Accessibility, already granted for control). It looks
        // past windows that ignore the mouse, Ivy's cursor and highlight included.
        var element: AXUIElement?
        if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
           let element {
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success, pid != getpid() { return pid }
        }
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let windows = info.compactMap { window -> ScreenWindow? in
            guard let number = window[kCGWindowNumber as String] as? Int,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return ScreenWindow(number: number, ownerPID: pid, bounds: frame, layer: window[kCGWindowLayer as String] as? Int ?? 0)
        }
        return ScreenWindow.owner(at: point, in: windows, ignoring: ignoringWindows, ownPID: getpid())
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

    public func isSecureInputEnabled() async -> Bool { IsSecureEventInputEnabled() }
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
        var secureInput = false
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

    /// Secure Input as the next reads report it, e.g. a password prompt that took focus.
    public func setSecureInput(_ on: Bool) { state.withLock { $0.secureInput = on } }

    public func isSecureInputEnabled() async -> Bool { state.withLock { $0.secureInput } }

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

    public func processIdentifier(at point: CGPoint, ignoringWindows: Set<Int>) async -> Int32? { state.withLock { $0.hitTest } }

    public func activate(_ processIdentifier: Int32) async -> Bool {
        state.withLock { s in
            s.activations += 1
            if s.activationBringsForward { s.frontmost = processIdentifier }
            return s.activationBringsForward
        }
    }
}
