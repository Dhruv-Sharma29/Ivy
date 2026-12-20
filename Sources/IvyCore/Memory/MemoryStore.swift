import Foundation
import os

public enum MemoryStoreError: Error, LocalizedError, Equatable, Sendable {
    /// The file on disk couldn't be read, so it is never written over.
    case unreadableFile(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let path):
            "Ivy's memory file couldn't be read, so nothing is saved over it. Move or fix \(path), then restart Ivy."
        }
    }
}

/// Everything `memory.json` holds.
public struct MemoryContents: Equatable, Sendable {
    public var facts: [MemoryFact]
    /// Learned preferences (Phase 13) already moved in, so the move runs once per preference even if the profile
    /// couldn't be cleared or the fact was deleted since.
    public var migratedPreferenceIDs: Set<UUID>

    public init(facts: [MemoryFact] = [], migratedPreferenceIDs: Set<UUID> = []) {
        self.facts = facts
        self.migratedPreferenceIDs = migratedPreferenceIDs
    }
}

public protocol MemoryStore: Sendable {
    /// Never throws. A missing file means nothing stored. An unreadable one means nothing and a notice, and `save`
    /// then refuses, so the file is never overwritten. `skipped` counts entries that couldn't be decoded.
    func load() -> (contents: MemoryContents, skipped: Int, notice: String?)
    func save(_ contents: MemoryContents) throws
    /// Copies the file as it is now out of the way, before a save would drop entries it still holds. Nil when
    /// there is nothing on disk to copy.
    func keepCopy() throws -> URL?
}

/// `Application Support/Ivy/Memory/memory.json`, private to the user and out of `file_op`'s reach.
public struct FileMemoryStore: MemoryStore {
    static let currentSchemaVersion = 1
    public let fileURL: URL

    public static var defaultDirectory: URL {
        FileConversationStore.defaultDirectory.deletingLastPathComponent().appendingPathComponent("Memory", isDirectory: true)
    }

    public init(directory: URL = FileMemoryStore.defaultDirectory) {
        fileURL = directory.appendingPathComponent("memory.json")
    }

    private struct Saved: Encodable {
        let schemaVersion: Int
        let facts: [MemoryFact]
        let migratedPreferenceIDs: [UUID]
    }

    private struct Loaded: Decodable {
        /// One fact that can't be decoded is left out (and counted), not the whole file.
        struct Entry: Decodable {
            let fact: MemoryFact?
            init(from decoder: Decoder) throws { fact = try? MemoryFact(from: decoder) }
        }
        let schemaVersion: Int
        let facts: [Entry]
        let migratedPreferenceIDs: [UUID]

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
            facts = try c.decode([Entry].self, forKey: .facts)
            // Absent in files written before the move was recorded.
            migratedPreferenceIDs = try c.decodeIfPresent([UUID].self, forKey: .migratedPreferenceIDs) ?? []
        }

        private enum CodingKeys: String, CodingKey { case schemaVersion, facts, migratedPreferenceIDs }
    }

    public func load() -> (contents: MemoryContents, skipped: Int, notice: String?) {
        do {
            guard let loaded = try read() else { return (MemoryContents(), 0, nil) }
            let facts = loaded.facts.compactMap(\.fact)
            return (MemoryContents(facts: facts, migratedPreferenceIDs: Set(loaded.migratedPreferenceIDs)), loaded.facts.count - facts.count, nil)
        } catch {
            print("[MEMORY] load_failed reason=unreadable")
            return (MemoryContents(), 0, MemoryStoreError.unreadableFile(fileURL.path).localizedDescription)
        }
    }

    public func save(_ contents: MemoryContents) throws {
        // Checked on every write, not remembered from launch: whatever is on disk now must be readable.
        do { _ = try read() } catch { throw MemoryStoreError.unreadableFile(fileURL.path) }
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let saved = Saved(schemaVersion: Self.currentSchemaVersion, facts: contents.facts,
                          migratedPreferenceIDs: contents.migratedPreferenceIDs.sorted { $0.uuidString < $1.uuidString })
        try encoder.encode(saved).write(to: fileURL, options: .atomic)
        // The new contents are on disk now, so a failure here mustn't report the save as failed.
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            print("[MEMORY] chmod_failed reason=\(error.localizedDescription)")
        }
    }

    public func keepCopy() throws -> URL? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let day = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        let folder = fileURL.deletingLastPathComponent().appendingPathComponent("Quarantine/\(day)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let copy = folder.appendingPathComponent("memory-\(UUID().uuidString).json")
        try FileManager.default.copyItem(at: fileURL, to: copy)
        return copy
    }

    /// Nil when there is no file. Throws when there is one that can't be read or comes from a newer Ivy.
    private func read() throws -> Loaded? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        guard let data = FileManager.default.contents(atPath: fileURL.path) else { throw CocoaError(.fileReadNoPermission) }
        let loaded = try JSONDecoder().decode(Loaded.self, from: data)
        guard loaded.schemaVersion <= Self.currentSchemaVersion else { throw ConversationStoreError.newerSchema(loaded.schemaVersion) }
        return loaded
    }
}

public final class InMemoryMemoryStore: MemoryStore, Sendable {
    private let state: OSAllocatedUnfairLock<MemoryContents>

    public init(_ facts: [MemoryFact] = [], migratedPreferenceIDs: Set<UUID> = []) {
        state = OSAllocatedUnfairLock(initialState: MemoryContents(facts: facts, migratedPreferenceIDs: migratedPreferenceIDs))
    }

    public var contents: MemoryContents { state.withLock { $0 } }
    public func load() -> (contents: MemoryContents, skipped: Int, notice: String?) { (contents, 0, nil) }
    public func save(_ contents: MemoryContents) throws { state.withLock { $0 = contents } }
    public func keepCopy() throws -> URL? { nil }
}
