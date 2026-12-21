import Foundation
import os

/// Graduated trust: the owner's standing answers to approval cards, per category. Session grants live in memory
/// until Ivy quits or `sessionLifetime` passes; "always" grants are saved as JSON in Ivy's Application Support folder
/// (which `file_op` cannot reach). Every grant, use, expiry and revocation is appended to `audit.jsonl` next to it,
/// without call arguments.
///
/// The app can list and revoke grants. Creating one is internal: only `InteractiveSafetyGate` does it, after the
/// owner clicked a grant button on a card for a grantable category.
public final class TrustStore: Sendable {
    public enum Level: String, Codable, Sendable {
        /// Until Ivy quits, and never longer than `sessionLifetime`.
        case session
        /// Until revoked; survives relaunch.
        case always
    }

    /// Ivy lives in the menu bar for weeks; "this session" must not mean that long.
    public static let sessionLifetime: TimeInterval = 8 * 60 * 60

    /// Posted (object: the store) after grants change, from whichever thread changed them.
    public static let didChange = Notification.Name("IvyTrustStoreDidChange")

    public struct Grant: Codable, Sendable, Identifiable, Equatable {
        public let id: UUID
        public let category: String
        public let level: Level
        public let createdAt: Date
        /// The approval request whose card the owner answered.
        public let source: UUID
        /// In memory and in the audit log only; the saved file keeps the count from the last grant or revoke.
        public internal(set) var useCount: Int
        public internal(set) var lastUsedAt: Date?

        public var displayName: String { TrustPolicy.displayName(for: category) }
        public var expiresAt: Date? { level == .session ? createdAt.addingTimeInterval(TrustStore.sessionLifetime) : nil }
    }

    /// One line of `audit.jsonl`. Identifiers and timestamps only: never what a call did or contained.
    struct AuditEvent: Codable, Equatable {
        enum Kind: String, Codable { case created, used, revoked, expired }
        let at: Date
        let event: Kind
        let grant: UUID
        let category: String
        let level: Level
        let source: UUID
    }

    private struct State: Sendable {
        var grants: [Grant]
        var notice: String?
    }

    /// Nil keeps everything in memory (tests, temporary sessions).
    public let directory: URL?
    private let now: @Sendable () -> Date
    private let state: OSAllocatedUnfairLock<State>

    public static var defaultDirectory: URL {
        FileConversationStore.defaultDirectory.deletingLastPathComponent().appendingPathComponent("Trust", isDirectory: true)
    }

    var grantsURL: URL? { directory?.appendingPathComponent("grants.json") }
    var auditURL: URL? { directory?.appendingPathComponent("audit.jsonl") }

    public init(directory: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.now = now
        let (grants, notice) = Self.load(directory?.appendingPathComponent("grants.json"), now: now)
        state = OSAllocatedUnfairLock(initialState: State(grants: grants, notice: notice))
    }

    /// Active grants; expired session grants are dropped (and logged) first.
    public var grants: [Grant] {
        state.withLock { s in
            purgeExpired(&s)
            return s.grants
        }
    }

    /// Set when the saved grants couldn't be read or written.
    public var notice: String? { state.withLock { $0.notice } }

    /// Takes effect for the very next request: the gate reads the store on every call. If saving fails the grant
    /// stays revoked for this launch and `notice` says it may return after a relaunch.
    public func revoke(_ id: UUID) {
        let changed = state.withLock { s -> Bool in
            guard let index = s.grants.firstIndex(where: { $0.id == id }) else { return false }
            let removed = s.grants.remove(at: index)
            record(.revoked, removed)
            if removed.level == .always { save(&s, failure: "A revoked grant couldn't be saved, so it may return when Ivy restarts. Revoke it again then") }
            return true
        }
        if changed { announce() }
    }

    public func revokeAll() {
        state.withLock { s in
            s.grants.forEach { record(.revoked, $0) }
            s.grants = []
            save(&s, failure: "Revoked grants couldn't be saved, so some may return when Ivy restarts. Revoke them again then")
        }
        announce()
    }

    /// What runs without a card from the start (the owner's choice, 2026-12-21: "ask only before harmful things"):
    /// everything that reads, or creates or arranges something the owner can see and undo, and runs no code. Granted
    /// once as "always", exactly as if the owner had clicked Always allow on each card, so Trust lists them with Revoke
    /// and a revoked one stays revoked.
    public static let everyday: [String] = [
        "calendar_event", "reminders:create", "reminders:complete", "notes:create", "mail:draft",
        "window:move", "window:tile", "network_bluetooth:wifi_on",
        "notes:read", "contacts", "clipboard:read", "screenshot", "mail_inbox", "remember", "schedule_followup",
        "git_write:stage", "git_write:unstage",
    ]
    /// The first list, granted by builds that wrote an empty marker.
    static let firstEveryday: Set<String> = [
        "calendar_event", "reminders:create", "reminders:complete", "notes:create", "mail:draft",
        "window:move", "window:tile", "network_bluetooth:wifi_on",
    ]

    /// Grants each `everyday` category the first time a saved store sees it; the marker file lists the ones already
    /// granted, so later additions arrive once and a revoked one never returns. A memory-only store gets none.
    public func grantEverydayOnce() {
        guard let directory else { return }
        let marker = directory.appendingPathComponent("everyday-granted")
        let previous: Set<String> = (try? String(contentsOf: marker, encoding: .utf8)).map { text in
            text.isEmpty ? Self.firstEveryday : Set(text.split(separator: "\n").map(String.init))
        } ?? []
        let new = Self.everyday.filter { !previous.contains($0) }
        guard !new.isEmpty else { return }
        let source = UUID()
        for id in new where !grants.contains(where: { $0.category == id && $0.level == .always }) {
            grant(TrustCategory(id: id, displayName: TrustPolicy.displayName(for: id)), level: .always, source: source)
        }
        do {
            try ensureDirectory()
            try previous.union(new).sorted().joined(separator: "\n").write(to: marker, atomically: true, encoding: .utf8)
        } catch {
            print("[TRUST] couldn't record the everyday grants: \(error.localizedDescription)")
        }
    }

    /// Called only by `InteractiveSafetyGate` after the owner's click, and once by `grantEverydayOnce`. A locked
    /// category is never granted.
    @discardableResult
    func grant(_ category: TrustCategory, level: Level, source: UUID) -> Grant? {
        guard TrustPolicy.isGrantable(category.id) else { return nil }
        let grant = state.withLock { s in
            // One grant per category: a new answer replaces the old one.
            for old in s.grants where old.category == category.id { record(.revoked, old) }
            s.grants.removeAll { $0.category == category.id }
            let grant = Grant(id: UUID(), category: category.id, level: level, createdAt: now(), source: source,
                              useCount: 0, lastUsedAt: nil)
            s.grants.append(grant)
            record(.created, grant)
            save(&s, failure: "A new grant couldn't be saved; it lasts until Ivy quits")
            return grant
        }
        announce()
        return grant
    }

    /// Whether an active grant covers this category, without recording a use (a plan deciding whether to ask first).
    public func isGranted(_ categoryID: String) -> Bool {
        TrustPolicy.isGrantable(categoryID) && grants.contains { $0.category == categoryID }
    }

    /// The active grant for this category with the use recorded, or nil: ask the owner. Fails closed when the use
    /// can't be written to the audit log. Never rewrites `grants.json`.
    func use(_ categoryID: String) -> Grant? {
        guard TrustPolicy.isGrantable(categoryID) else { return nil }
        let grant = state.withLock { s -> Grant? in
            purgeExpired(&s)
            guard let index = s.grants.firstIndex(where: { $0.category == categoryID }),
                  record(.used, s.grants[index]) else { return nil }
            s.grants[index].useCount += 1
            s.grants[index].lastUsedAt = now()
            return s.grants[index]
        }
        if grant != nil { announce() }
        return grant
    }

    // MARK: - Files (called with the lock held, so writes stay in order)

    private func announce() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private func purgeExpired(_ s: inout State) {
        let current = now()
        let expired = s.grants.filter { ($0.expiresAt ?? .distantFuture) <= current }
        guard !expired.isEmpty else { return }
        expired.forEach { record(.expired, $0) }
        s.grants.removeAll { ($0.expiresAt ?? .distantFuture) <= current }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private func ensureDirectory() throws {
        guard let directory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// Writes the always grants. On failure the in-memory state stands and `notice` explains.
    private func save(_ s: inout State, failure: String) {
        guard let url = grantsURL else { return }
        do {
            try ensureDirectory()
            try Self.encoder().encode(s.grants.filter { $0.level == .always }).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            print("[TRUST] couldn't save grants: \(error.localizedDescription)")
            s.notice = "\(failure): \(error.localizedDescription)"
        }
    }

    /// False when the event couldn't be written (memory-only stores always succeed).
    @discardableResult
    private func record(_ kind: AuditEvent.Kind, _ grant: Grant) -> Bool {
        print("[TRUST] \(kind.rawValue) category=\(grant.category) grant=\(grant.id) level=\(grant.level.rawValue)")
        guard let url = auditURL else { return true }
        let event = AuditEvent(at: now(), event: kind, grant: grant.id, category: grant.category, level: grant.level, source: grant.source)
        do {
            try ensureDirectory()
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: try Self.encoder().encode(event) + Data("\n".utf8))
            try handle.close()
            return true
        } catch {
            print("[TRUST] couldn't append to the audit log: \(error.localizedDescription)")
            return false
        }
    }

    /// Unreadable → set aside and no grants (fail closed), like an unreadable personalization profile. Entries
    /// that could never have been granted (a locked category, a session grant) are dropped, and only the newest
    /// grant per category is kept.
    private static func load(_ url: URL?, now: () -> Date) -> ([Grant], String?) {
        guard let url, let data = FileManager.default.contents(atPath: url.path) else { return ([], nil) }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let saved = try decoder.decode([Grant].self, from: data)
            var newest: [String: Grant] = [:]
            for grant in saved where grant.level == .always && TrustPolicy.isGrantable(grant.category) {
                if let kept = newest[grant.category], kept.createdAt >= grant.createdAt { continue }
                newest[grant.category] = grant
            }
            let kept = saved.filter { newest[$0.category]?.id == $0.id }
            if kept.count != saved.count {
                print("[TRUST] ignored \(saved.count - kept.count) saved grant(s) that can't be granted or are duplicates")
            }
            return (kept, nil)
        } catch {
            print("[TRUST] saved grants are unreadable, so none apply: \(error.localizedDescription)")
            return ([], quarantine(url, now: now()))
        }
    }

    private static func quarantine(_ url: URL, now: Date) -> String {
        let day = ISO8601DateFormatter.string(from: now, timeZone: .current, formatOptions: [.withFullDate])
        let folder = url.deletingLastPathComponent().appendingPathComponent("Quarantine/\(day)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent("grants-\(UUID().uuidString).json"))
            return "Your saved trust settings couldn't be read and were set aside in \(folder.path). Ivy will ask before every action again."
        } catch {
            print("[TRUST] unreadable grants could not be set aside: \(error.localizedDescription)")
            return "Your saved trust settings couldn't be read. Ivy will ask before every action again."
        }
    }
}
