import Foundation
import os

/// Routines and the approvals they queued, saved as one private JSON file under Application Support/Ivy/Routines
/// (which `file_op` cannot reach). Sendable so `UnattendedSafetyGate` can queue from the tool dispatcher.
///
/// Fails closed: an unreadable or newer file is set aside (never deleted), and the routines seeded in its place
/// are switched off until the owner turns them back on. If it can't be set aside, nothing is written this launch,
/// so the original is never overwritten.
public final class RoutineStore: Sendable {
    public static let maxApprovals = 50
    /// The only tools a routine step can call. A saved approval for anything else was not made by Ivy.
    static let producibleTools: Set<String> = ["reminders"]

    /// What happened to a risky call handed to `queue`.
    enum QueueResult: Equatable, Sendable {
        case queued
        /// The same call is already waiting.
        case alreadyWaiting
        /// The queue is full: nothing was added and nothing was dropped.
        case full
    }

    private struct Box: Sendable {
        var state: RoutineState
        /// No file was found (first launch with routines), or it was set aside: `seed` fills it in.
        var needsSeed: Bool
        var loadFailed: Bool
        /// False after a file that couldn't be set aside: it must not be overwritten.
        var canSave = true
        var notice: String?
    }

    /// Nil keeps everything in memory (tests, temporary sessions).
    public let directory: URL?
    private let box: OSAllocatedUnfairLock<Box>

    public static var defaultDirectory: URL {
        FileConversationStore.defaultDirectory.deletingLastPathComponent().appendingPathComponent("Routines", isDirectory: true)
    }

    var fileURL: URL? { directory?.appendingPathComponent("routines.json") }

    /// `now` dates the quarantine folder.
    public init(directory: URL? = nil, now: () -> Date = { Date() }) {
        self.directory = directory
        box = OSAllocatedUnfairLock(initialState: Self.load(directory?.appendingPathComponent("routines.json"), now: now()))
    }

    public var state: RoutineState { box.withLock { $0.state } }
    public var routines: [Routine] { state.routines }
    public var approvals: [QueuedApproval] { state.approvals }
    /// Set when the file couldn't be read or written, or held entries Ivy couldn't have made.
    public var notice: String? { box.withLock { $0.notice } }

    public func dismissNotice() {
        box.withLock { $0.notice = nil }
    }

    /// Whether Review may ever send this tool: never a desktop primitive or a tool tasks may not call.
    static func isReviewable(_ toolName: String) -> Bool {
        !ToolRegistry.desktopPrimitives.contains(toolName) && !PlanValidator.forbiddenTools.contains(toolName)
    }

    /// Fills in the starting routines when there was no file, then saves: from here on the file is the source of
    /// truth. After an unreadable file they start switched off (fail closed). Does nothing otherwise.
    func seed(_ routines: [Routine]) {
        mutate { b -> Bool? in
            guard b.needsSeed else { return nil }
            b.needsSeed = false
            b.state.routines = b.loadFailed ? routines.map { var r = $0; r.isEnabled = false; return r } : routines
            print("[ROUTINE] seeded count=\(routines.count) enabled=\(b.state.routines.filter(\.isEnabled).count) afterFailure=\(b.loadFailed)")
            return true
        }
    }

    /// Owner edits from settings (on/off, time, days, steps). History and the last run stay as they are.
    func update(_ routine: Routine) {
        mutate { b -> Bool? in
            guard let index = b.state.routines.firstIndex(where: { $0.id == routine.id }) else { return nil }
            var edited = routine
            edited.history = b.state.routines[index].history
            edited.lastRunDay = b.state.routines[index].lastRunDay
            b.state.routines[index] = edited
            return true
        }
    }

    /// Records the day as run (never moves it back). Done before the steps run, so a crash mid-run can't make it run
    /// twice in a day; also how the engine's own record of the old briefing's day is carried over.
    func markRan(_ id: UUID, day: String) {
        mutate { b -> Bool? in
            guard let index = b.state.routines.firstIndex(where: { $0.id == id }),
                  day > (b.state.routines[index].lastRunDay ?? "") else { return nil }
            b.state.routines[index].lastRunDay = day
            return true
        }
    }

    func record(_ run: RoutineRun, for id: UUID) {
        mutate { b -> Bool? in
            guard let index = b.state.routines.firstIndex(where: { $0.id == id }) else { return nil }
            b.state.routines[index].history = Array((b.state.routines[index].history + [run]).suffix(Routine.maxHistory))
            return true
        }
    }

    /// Queues a risky call for the owner, once. A full queue refuses it rather than dropping an older one.
    @discardableResult
    func queue(_ approval: QueuedApproval) -> QueueResult {
        let result = box.withLock { b -> QueueResult in
            if b.state.approvals.contains(where: { $0.isSameCall(as: approval) }) { return .alreadyWaiting }
            if b.state.approvals.count >= Self.maxApprovals { return .full }
            b.state.approvals.append(approval)
            save(&b)
            return .queued
        }
        if result == .full { print("[ROUTINE] approval_refused reason=queue_full routine=\(approval.routineID)") }
        return result
    }

    /// Removes and returns it (Review takes it out before the card; Dismiss throws it away).
    func takeApproval(_ id: UUID) -> QueuedApproval? {
        mutate { b -> QueuedApproval? in
            b.state.approvals.firstIndex { $0.id == id }.map { b.state.approvals.remove(at: $0) }
        }
    }

    // MARK: - File

    /// Applies `change` and saves unless it returned nil (nothing changed).
    @discardableResult
    private func mutate<T: Sendable>(_ change: @Sendable (inout Box) -> T?) -> T? {
        box.withLock { b in
            guard let result = change(&b) else { return nil }
            save(&b)
            return result
        }
    }

    /// On a failed save the change stands for this launch and `notice` says so.
    private func save(_ b: inout Box) {
        guard b.canSave, let url = fileURL, let directory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(b.state).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            print("[ROUTINE] save_failed reason=io")
            b.notice = "Ivy's routines couldn't be saved, so changes last until Ivy quits: \(error.localizedDescription)"
        }
    }

    private static func load(_ url: URL?, now: Date) -> Box {
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            return Box(state: RoutineState(), needsSeed: true, loadFailed: false)
        }
        do {
            guard let data = FileManager.default.contents(atPath: url.path) else { throw CocoaError(.fileReadNoPermission) }
            let state = try JSONDecoder().decode(RoutineState.self, from: data)
            guard state.schemaVersion <= RoutineState.currentSchemaVersion else {
                throw ConversationStoreError.newerSchema(state.schemaVersion)
            }
            return sanitized(state)
        } catch {
            print("[ROUTINE] load_failed reason=unreadable")
            let (notice, moved) = quarantine(url, now: now)
            return Box(state: RoutineState(), needsSeed: true, loadFailed: true, canSave: moved, notice: notice)
        }
    }

    /// Keeps only what Ivy could have written: the Morning briefing (v1 has no other routine), and at most
    /// `maxApprovals` approvals for tools a step can call and Review may send. The rest is left out, with a notice.
    private static func sanitized(_ loaded: RoutineState) -> Box {
        var state = loaded
        var notices: [String] = []
        state.routines = loaded.routines.filter { $0.id == Routine.morningBriefingID }
        if state.routines.count != loaded.routines.count {
            notices.append("\(loaded.routines.count - state.routines.count) saved routine(s) Ivy doesn't recognise were ignored.")
        }
        let allowed = loaded.approvals.filter { producibleTools.contains($0.toolName) && isReviewable($0.toolName) }
        if allowed.count != loaded.approvals.count {
            notices.append("\(loaded.approvals.count - allowed.count) saved approval(s) for actions a routine can't take were ignored.")
        }
        state.approvals = Array(allowed.suffix(maxApprovals))
        if state.approvals.count != allowed.count {
            notices.append("Only the newest \(maxApprovals) waiting approvals were kept.")
        }
        if !notices.isEmpty { print("[ROUTINE] load_filtered reason=unexpected_entries") }
        return Box(state: state, needsSeed: state.routines.isEmpty, loadFailed: false,
                   notice: notices.isEmpty ? nil : notices.joined(separator: " "))
    }

    /// Returns the notice, and whether the file was moved (if not, it must not be overwritten).
    private static func quarantine(_ url: URL, now: Date) -> (String, Bool) {
        let day = ISO8601DateFormatter.string(from: now, timeZone: .current, formatOptions: [.withFullDate])
        let folder = url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Quarantine/\(day)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent("routines-\(UUID().uuidString).json"))
            return ("Ivy's routines couldn't be read and were set aside in \(folder.path). They're switched off until you turn them back on.", true)
        } catch {
            print("[ROUTINE] quarantine_failed reason=io")
            return ("Ivy's routines couldn't be read or set aside, so they're switched off and nothing is saved until Ivy restarts.", false)
        }
    }
}
