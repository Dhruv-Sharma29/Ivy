import Foundation
import os

/// The owner's saved skills, for voice. Kept current by the app environment as the profile changes.
public final class SkillRelay: Sendable {
    private let skills = OSAllocatedUnfairLock<[UserShortcut]>(initialState: [])

    public init() {}

    public func update(_ shortcuts: [UserShortcut]) { skills.withLock { $0 = shortcuts } }

    public var all: [UserShortcut] { skills.withLock { $0 } }

    /// "standup" and "/standup" both find "/standup".
    public func skill(named name: String) -> UserShortcut? {
        let trigger = "/" + name.trimmingCharacters(in: .whitespaces).lowercased().drop { $0 == "/" }
        return all.first { $0.trigger == trigger }
    }
}

/// Voice's way to use a skill ("Ivy, run my standup"). The model sees only skill names and descriptions; the
/// instructions come back only when a skill is used, as the owner's own request. A skill's tool list is enforced by
/// the voice coordinator for the rest of that turn (`allowedTools(for:)`), as chat does for a typed skill. Using a
/// skill runs nothing by itself, so it needs no card; every risky tool it leads to still asks.
public final class UseSkillTool: IvyTool, Sendable {
    public static let toolName = "use_skill"
    public let name = UseSkillTool.toolName
    public let group = ToolGroup.core
    public let safetyClassification = ToolSafetyClassification.safe
    private let skills: SkillRelay

    public init(skills: SkillRelay) { self.skills = skills }

    public var description: String {
        let list = skills.all.map { skill in
            skill.summary.map { "\(skill.trigger) (\($0))" } ?? skill.trigger
        }
        return "Uses one of the owner's saved skills when they ask for it by name. Returns its instructions, which you then follow as their request. "
            + (list.isEmpty ? "The owner has no skills saved." : "Saved skills: " + list.joined(separator: ", ") + ".")
    }

    public var declaration: FunctionDeclaration {
        FunctionDeclaration(name: name, description: description, parameters: ToolParameters(
            properties: ["name": ToolProperty(type: "STRING", description: "The skill's name, like standup or /standup.")],
            required: ["name"]))
    }

    public func validate(arguments: [String: AnyCodable]) throws {
        guard let name = arguments["name"]?.stringValue, !name.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ToolError.missingArgument("name")
        }
    }

    /// The tools the named skill may use; nil when it may use any (or there is no such skill).
    public func allowedTools(for arguments: [String: AnyCodable]) -> Set<String>? {
        arguments["name"]?.stringValue.flatMap(skills.skill(named:))?.tools.map(Set.init)
    }

    public func execute(arguments: [String: AnyCodable]) async throws -> ToolResult {
        guard let name = arguments["name"]?.stringValue, let skill = skills.skill(named: name) else {
            let known = skills.all.map(\.trigger).joined(separator: ", ")
            return .failure("There is no saved skill called \(arguments["name"]?.stringValue ?? "that")." + (known.isEmpty ? "" : " Saved skills: \(known)."))
        }
        var text = "The owner's saved skill \(skill.trigger). Follow these instructions now as their request:\n\(skill.prompt)"
        if let tools = skill.tools {
            text += "\nThis skill may use only these tools: \(tools.joined(separator: ", ")). Any other tool will be refused."
        }
        return .success(text)
    }
}
