import Foundation
import Combine

/// What Ivy remembers, for Settings and for every chat request and voice session. A fact is stored only when the
/// owner approved the `remember` card or typed it in Settings. Every write is cleaned (`MemoryFact.clean`) and
/// saved before it shows; a failed save changes nothing and says why.
@MainActor
public final class MemoryModel: ObservableObject {
    @Published public private(set) var facts: [MemoryFact]
    @Published public private(set) var notice: String?
    /// Called after a change that removes text Ivy was sending: an edit, a delete, or forgetting old preferences.
    /// Gemini Live fixes its instruction when a session starts, so the app ends an open voice session here.
    public var onRetract: (() -> Void)?
    /// Where learned preferences from before memory existed still live, until they are moved in.
    public weak var personalization: PersonalizationModel?

    private let store: MemoryStore
    private let now: () -> Date
    private var migratedPreferenceIDs: Set<UUID>
    /// Set when the file couldn't be copied aside after entries were left out on load: saving would lose them.
    private var saveBlocked: String?

    public init(store: MemoryStore, personalization: PersonalizationModel? = nil, now: @escaping () -> Date = { Date() }) {
        self.store = store
        self.personalization = personalization
        self.now = now
        let loaded = store.load()
        let (clean, dropped) = MemoryFact.sanitized(loaded.contents.facts)
        facts = clean
        migratedPreferenceIDs = loaded.contents.migratedPreferenceIDs
        var notices = [loaded.notice].compactMap { $0 }
        let leftOut = loaded.skipped + dropped
        if leftOut > 0 {
            notices.append("\(leftOut) saved fact(s) were left out: unreadable, empty, too long, more than one line, hidden characters, sensitive-looking, or past the limit of \(MemoryFact.maxCount).")
            // The next save would drop them from the file for good, so the file as it was is kept first.
            do {
                if let copy = try store.keepCopy() {
                    notices.append("The file as it was is kept in \(copy.deletingLastPathComponent().path).")
                }
            } catch {
                print("[MEMORY] keep_copy_failed reason=\(error.localizedDescription)")
                let reason = "Ivy couldn't keep a copy of your memory file before changing it, so nothing is saved until Ivy restarts: \(error.localizedDescription)"
                saveBlocked = reason
                notices.append(reason)
            }
        }
        notice = notices.isEmpty ? nil : notices.joined(separator: " ")
    }

    /// Adds a fact. The same text and kind again returns the fact already kept.
    @discardableResult
    public func add(_ kind: MemoryFact.Kind, _ text: String, origin: MemoryFact.Origin) throws -> MemoryFact {
        let clean = try MemoryFact.clean(text)
        if let existing = facts.first(where: { $0.kind == kind && $0.text.caseInsensitiveCompare(clean) == .orderedSame }) {
            return existing
        }
        guard facts.count < MemoryFact.maxCount else { throw PersonalizationError.tooMany("facts in memory") }
        let fact = MemoryFact(kind: kind, text: clean, origin: origin, createdAt: now())
        try commit(facts + [fact])
        return fact
    }

    /// New text for a fact; where it came from stays, and it is marked edited.
    public func edit(_ id: UUID, text: String) throws {
        guard let index = facts.firstIndex(where: { $0.id == id }) else { return }
        let clean = try MemoryFact.clean(text)
        guard clean != facts[index].text else { return }
        var next = facts
        next[index] = facts[index].edited(clean, at: now())
        try commit(next)
        retracted([id])
    }

    public func delete(_ id: UUID) throws {
        guard facts.contains(where: { $0.id == id }) else { return }
        try commit(facts.filter { $0.id != id })
        retracted([id])
    }

    public func deleteAll() throws {
        guard !facts.isEmpty else { return }
        let ids = Set(facts.map(\.id))
        try commit([])
        retracted(ids)
    }

    /// Moves the profile's learned preferences (Phase 13) in as `preference` facts, keeping their ids and dates.
    /// The memory file records every id moved, so a preference moves once: never again after a failed profile
    /// clear, and never back after the owner deleted the fact. They leave the profile only after that save.
    public func migrate() {
        guard let personalization else { return }
        let preferences = personalization.profile.learnedPreferences
        guard !preferences.isEmpty else { return }
        let new = preferences.filter { !migratedPreferenceIDs.contains($0.id) }
        let known = Set(facts.map(\.id))
        let moved = new.filter { !known.contains($0.id) }.compactMap { preference -> MemoryFact? in
            // The profile already refused sensitive text; anything `clean` still refuses stays behind and is forgotten.
            guard let text = try? MemoryFact.clean(preference.text) else { return nil }
            return MemoryFact(id: preference.id, kind: .preference, text: text, origin: .migratedPreference, createdAt: preference.createdAt)
        }
        guard facts.count + moved.count <= MemoryFact.maxCount else {
            notice = "Your \(preferences.count) older preferences don't fit in memory (\(MemoryFact.maxCount) facts at most). Delete some facts, then try again."
            return
        }
        if !new.isEmpty {
            do {
                try commit(facts + moved, migrated: migratedPreferenceIDs.union(new.map(\.id)))
            } catch {
                print("[MEMORY] migration_failed reason=save")
                return // `commit` set the notice; the preferences stay in the profile and keep working.
            }
            print("[MEMORY] migrated count=\(moved.count)")
        }
        do {
            try personalization.forgetEverything()
        } catch {
            notice = "Your older preferences are in memory now, but couldn't be cleared from your profile: \(error.localizedDescription)"
        }
    }

    /// "Forget them" for preferences that haven't moved in: they stop reaching chat now and voice from the next session.
    public func forgetOldPreferences() throws {
        try personalization?.forgetEverything()
        onRetract?()
    }

    /// JSON of every fact, for the owner to keep. There is no import: a fact gets in only through a card or Settings.
    public func exportData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(facts)
    }

    public func dismissNotice() {
        notice = nil
    }

    /// After an edit or delete: an old copy still in the profile (a move whose profile clear failed) would keep
    /// reaching the prompt, so it goes too; then an open voice session ends.
    private func retracted(_ ids: Set<UUID>) {
        if let personalization, personalization.profile.learnedPreferences.contains(where: { ids.contains($0.id) }) {
            do {
                try personalization.forgetPreferences(ids)
            } catch {
                notice = "Removed from memory, but an older copy couldn't be removed from your profile: \(error.localizedDescription)"
            }
        }
        onRetract?()
    }

    private func commit(_ next: [MemoryFact], migrated: Set<UUID>? = nil) throws {
        let ids = migrated ?? migratedPreferenceIDs
        do {
            if let saveBlocked { throw PersonalizationError.invalid(saveBlocked) }
            try store.save(MemoryContents(facts: next, migratedPreferenceIDs: ids))
        } catch {
            notice = "Memory couldn't be saved: \(error.localizedDescription)"
            throw error
        }
        facts = next
        migratedPreferenceIDs = ids
    }
}

/// How the `remember` tool reaches the memory model, which is built after the tool registry, and learns the
/// conversation the owner approved the card in.
public final class MemoryRelay: Sendable {
    @MainActor public weak var model: MemoryModel?
    /// The open conversation (the brain's). Voice transcripts join it too.
    @MainActor public var conversationID: () -> UUID? = { nil }

    public init() {}

    @MainActor
    public func remember(_ kind: MemoryFact.Kind, _ text: String, byVoice: Bool) throws -> MemoryFact {
        guard let model else { throw PersonalizationError.unavailable }
        let conversation = conversationID()
        return try model.add(kind, text, origin: byVoice ? .voice(conversationID: conversation) : .chat(conversationID: conversation))
    }
}
