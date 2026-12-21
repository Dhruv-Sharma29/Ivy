import Foundation
import os

/// What Ivy did without showing a card: calls a standing grant allowed, routine desktop actions in an app the owner
/// approved for a task, and apps it opened. Shown in Trust › Done without asking. Each entry is one line in the
/// card's own words with secrets redacted, at most `maxLength` characters; the newest `maxEntries` are kept in
/// `actions.json` next to the grants (0600), and the owner can clear them.
public final class ActionLog: Sendable {
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let at: Date
        /// What was done: "Click '7' in Calculator".
        public let action: String
        /// Why it didn't ask: "Your standing grant: create reminders".
        public let why: String
    }

    public static let maxEntries = 200
    public static let maxLength = 160
    /// Safe tools that change something on screen; read-only safe tools aren't logged.
    static let loggedSafeTools: Set<String> = ["open_app", "open_url"]
    /// Posted (object: the log) after it changes, from whichever thread changed it.
    public static let didChange = Notification.Name("IvyActionLogDidChange")

    private let url: URL?
    private let now: @Sendable () -> Date
    private let state: OSAllocatedUnfairLock<[Entry]>

    /// Nil keeps the log in memory (tests, temporary sessions).
    public init(directory: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        url = directory?.appendingPathComponent("actions.json")
        self.now = now
        let saved = url.flatMap { FileManager.default.contents(atPath: $0.path) }
            .flatMap { try? Self.decoder().decode([Entry].self, from: $0) } ?? []
        state = OSAllocatedUnfairLock(initialState: Array(saved.suffix(Self.maxEntries)))
    }

    /// Newest first.
    public var entries: [Entry] { state.withLock { $0.reversed() } }

    public func append(action: String, why: String) {
        let entry = Entry(id: UUID(), at: now(), action: Self.line(action), why: Self.line(why))
        state.withLock { entries in
            entries.append(entry)
            entries = Array(entries.suffix(Self.maxEntries))
            save(entries)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    public func clear() {
        state.withLock { entries in
            entries = []
            save(entries)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// The card's words for a call: what it would have asked about.
    static func describe(tool: IvyTool, call: FunctionCall) -> String {
        if tool.name == "open_app", let name = call.args["name"]?.stringValue { return "Open \(name)" }
        if tool.name == "open_url", let url = call.args["url"]?.stringValue { return "Open \(url.prefix(120))" }
        let request = InteractiveSafetyGate.confirmationRequest(tool: tool, call: call)
        if let reason = request.reason { return reason }
        // Desktop cards say "Ivy is about to click element '7' … in Calculator. Do it or chicken out?"
        let lead = "Ivy is about to "
        guard request.prompt.hasPrefix(lead) else { return request.title }
        var sentence = String(request.prompt.dropFirst(lead.count))
        if let end = sentence.range(of: ". ", options: .backwards) { sentence = String(sentence[..<end.lowerBound]) }
        return sentence.prefix(1).uppercased() + sentence.dropFirst()
    }

    static func line(_ text: String) -> String {
        let single = SecretRedactor.redact(text).components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return single.count > maxLength ? String(single.prefix(maxLength - 1)) + "…" : single
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Called with the lock held, so writes stay in order. A failed write leaves the in-memory log standing.
    private func save(_ entries: [Entry]) {
        guard let url else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(entries).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            print("[TRUST] couldn't save the action log: \(error.localizedDescription)")
        }
    }
}
