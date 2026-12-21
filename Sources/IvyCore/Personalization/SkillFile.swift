import Foundation

/// A skill shared as a `.ivyskill` file: JSON with the trigger, a description, the instructions and an optional tool
/// list. Import only reads a file the owner picked; the app shows everything in it before adding it, because the
/// instructions were written by someone else. A tool list can only narrow what the skill may use, and risky tools
/// still ask.
public enum SkillFile {
    public static let format = "ivy-skill"
    public static let version = 1
    public static let fileExtension = "ivyskill"
    public static let maxBytes = 64 * 1024

    private struct Payload: Codable {
        var format: String
        var version: Int
        var trigger: String
        var description: String?
        var instructions: String
        var tools: [String]?
    }

    public enum ImportError: LocalizedError, Equatable {
        case tooLarge
        case notASkill
        case newerVersion(Int)
        case invalid(String)

        public var errorDescription: String? {
            switch self {
            case .tooLarge: "That file is larger than a skill can be (64 KB)."
            case .notASkill: "That file isn't an Ivy skill."
            case .newerVersion(let version): "That skill is from a newer Ivy (format \(version)). Update Ivy to import it."
            case .invalid(let why): why
            }
        }
    }

    /// What an import produced: the skill, and anything dropped from it, in words for the owner.
    public struct Imported: Equatable, Sendable {
        public let skill: UserShortcut
        public let notes: [String]
    }

    public static func export(_ skill: UserShortcut) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Payload(format: format, version: version, trigger: skill.trigger, description: skill.summary,
                                          instructions: skill.prompt, tools: skill.tools))
    }

    /// `knownTools` are the tools this Ivy has; other names are dropped with a note.
    public static func read(_ data: Data, knownTools: Set<String>) throws -> Imported {
        guard data.count <= maxBytes else { throw ImportError.tooLarge }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data), payload.format == format else {
            throw ImportError.notASkill
        }
        guard payload.version <= version else { throw ImportError.newerVersion(payload.version) }
        let trigger = payload.trigger.trimmingCharacters(in: .whitespaces).lowercased()
        let normalized = trigger.hasPrefix("/") ? trigger : "/" + trigger
        guard UserShortcut.isValidTrigger(normalized) else {
            throw ImportError.invalid("The skill's name, \"\(payload.trigger)\", isn't a slash and a short word like /standup.")
        }
        let instructions = payload.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instructions.isEmpty, instructions.count <= PersonalizationProfile.maxShortcutPrompt else {
            throw ImportError.invalid("The instructions must be 1–\(PersonalizationProfile.maxShortcutPrompt) characters.")
        }
        if let reason = SensitiveDataDetector.reason(instructions) {
            throw ImportError.invalid("The instructions look like they contain \(reason), so Ivy won't keep them.")
        }
        var notes: [String] = []
        var tools: [String]?
        if let requested = payload.tools {
            let clean = UserShortcut.cleanTools(requested)
            let kept = clean.filter(knownTools.contains)
            let dropped = Set(requested.map { $0.trimmingCharacters(in: .whitespaces) }).subtracting(kept).sorted()
            if !dropped.isEmpty { notes.append("Dropped tools this Ivy doesn't have or never lets a skill use: \(dropped.joined(separator: ", ")).") }
            if kept.isEmpty, !requested.isEmpty {
                throw ImportError.invalid("None of the skill's tools are available here, so it couldn't do anything.")
            }
            tools = kept
        }
        let skill = UserShortcut(trigger: normalized, prompt: instructions, summary: payload.description, tools: tools)
        guard let clean = skill.sanitized() else { throw ImportError.invalid("The skill couldn't be read.") }
        if payload.description != nil, clean.summary == nil { notes.append("The description was dropped.") }
        return Imported(skill: clean, notes: notes)
    }
}
