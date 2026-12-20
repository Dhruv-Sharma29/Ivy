import Foundation

/// One thing the owner asked Ivy to keep about their projects, people, goals or preferences, and where it came
/// from. Text only, one line, never anything sensitive. Every fact goes into every request as fenced data
/// (`SystemPromptBuilder`), so lasting memory can change what Ivy knows, never what it may do.
public struct MemoryFact: Codable, Equatable, Identifiable, Sendable {
    /// Every fact goes into every request, so the store holds no more facts than one prompt carries.
    public static let maxCount = 100
    public static let maxLength = 200
    /// Characters can hide any number of combining scalars; this bounds what a fact really costs.
    public static let maxScalars = 2 * maxLength

    public enum Kind: String, Codable, CaseIterable, Sendable {
        case project, person, goal, preference

        public var label: String {
            switch self {
            case .project: "Project"
            case .person: "Person"
            case .goal: "Goal"
            case .preference: "Preference"
            }
        }

        public var pluralLabel: String {
            switch self {
            case .project: "Projects"
            case .person: "People"
            case .goal: "Goals"
            case .preference: "Preferences"
            }
        }
    }

    /// Where a fact came from, recorded when it is stored. An edit keeps it.
    public enum Origin: Codable, Equatable, Sendable {
        /// The owner approved the `remember` card in a chat conversation.
        case chat(conversationID: UUID?)
        /// The owner approved the card during a voice session (voice transcripts join the open conversation).
        case voice(conversationID: UUID?)
        /// The owner typed it in Settings.
        case settings
        /// A learned preference saved before memory existed (Phase 13), moved here once.
        case migratedPreference

        public var conversationID: UUID? {
            switch self {
            case .chat(let id), .voice(let id): id
            case .settings, .migratedPreference: nil
            }
        }

        /// In plain words. `conversationTitle` is the conversation's title while it is still saved. Without one the
        /// conversation was deleted, or never saved (history off), so the wording claims neither.
        public func describe(conversationTitle: String?) -> String {
            let place = conversationTitle.map { "“\($0)”" } ?? "a conversation that is no longer saved"
            switch self {
            case .chat: return "Approved on a card in \(place)"
            case .voice: return "Approved on a card during a voice session in \(place)"
            case .settings: return "Added by you in Settings"
            case .migratedPreference: return "Saved before memory existed"
            }
        }
    }

    public let id: UUID
    public let kind: Kind
    public let text: String
    public let origin: Origin
    public let createdAt: Date
    public let editedAt: Date?

    public init(id: UUID = UUID(), kind: Kind, text: String, origin: Origin, createdAt: Date = Date(), editedAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.text = text
        self.origin = origin
        self.createdAt = createdAt
        self.editedAt = editedAt
    }

    /// The same fact with new text: its id, kind, origin and creation date stay.
    func edited(_ text: String, at date: Date) -> MemoryFact {
        MemoryFact(id: id, kind: kind, text: text, origin: origin, createdAt: createdAt, editedAt: date)
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, text, origin, createdAt, editedAt
    }

    /// Text and origin are required: a fact without them wasn't written by Ivy. Other fields fall back.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        origin = try c.decode(Origin.self, forKey: .origin)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        id = value(.id, UUID())
        kind = value(.kind, .preference)
        createdAt = value(.createdAt, Date())
        editedAt = value(.editedAt, nil)
    }

    /// The text as it may be stored, or why not. Every write path and every load goes through this: the tool,
    /// Settings add and edit, the move of old preferences, and loading the file.
    public static func clean(_ raw: String) throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isNewline) else { throw PersonalizationError.invalid("Keep a fact to one line.") }
        guard !text.isEmpty else { throw PersonalizationError.invalid("There's nothing to remember.") }
        guard text.count <= maxLength, text.unicodeScalars.count <= maxScalars else {
            throw PersonalizationError.invalid("Keep it under \(maxLength) characters.")
        }
        // Nothing that could disguise what the owner approved, or what reaches the prompt.
        if text.unicodeScalars.contains(where: isHidden) {
            throw PersonalizationError.invalid("A fact can't contain invisible, direction-changing or control characters.")
        }
        // A fact can't close the prompt's data fence or open a new one: refused, not stripped, so no nesting survives.
        let lowered = text.lowercased()
        if ["<<<", ">>>", "user_preferences"].contains(where: lowered.contains) {
            throw PersonalizationError.invalid("A fact can't contain <<<, >>> or USER_PREFERENCES.")
        }
        if let reason = SensitiveDataDetector.reason(text) { throw PersonalizationError.sensitive(reason) }
        return text
    }

    /// Control characters, the invisible and bidirectional set `ToolArguments.string` refuses, variation selectors
    /// and tag characters.
    static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return CharacterSet.controlCharacters.contains(scalar)
            || ToolArguments.invisibleScalars.contains(value)
            || (0xFE00...0xFE0F).contains(value) || (0xE0100...0xE01EF).contains(value)
            || (0xE0000...0xE007F).contains(value)
    }

    /// Loaded facts as they may be kept: cleaned text, unique ids, at most `maxCount` (the newest).
    /// `dropped` counts what was left out.
    static func sanitized(_ facts: [MemoryFact]) -> (facts: [MemoryFact], dropped: Int) {
        var seen = Set<UUID>()
        let valid = facts.compactMap { fact -> MemoryFact? in
            guard seen.insert(fact.id).inserted, let text = try? clean(fact.text) else { return nil }
            return MemoryFact(id: fact.id, kind: fact.kind, text: text, origin: fact.origin, createdAt: fact.createdAt, editedAt: fact.editedAt)
        }
        let kept = Array(valid.suffix(maxCount))
        return (kept, facts.count - kept.count)
    }
}
