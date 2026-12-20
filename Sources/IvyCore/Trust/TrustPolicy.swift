import Foundation

/// A kind of risky call the owner may trust Ivy with: the tool name plus its `action` argument when it has one
/// (`reminders:create`), else the tool name (`calendar_event`). A grant for one category never covers another.
public struct TrustCategory: Sendable, Hashable {
    public let id: String
    /// Reads after "Ivy may …": "create reminders".
    public let displayName: String
}

/// Which categories can ever be granted. An allowlist: every tool or action not named here is locked (fail closed),
/// including tools added later. What stays grantable creates or arranges something visible and undoable, and runs
/// no code. Locked by design:
/// - anything that runs code: `run_shell`, `run_applescript`, `project_run`, and every git action that can fire
///   repository hooks (commit, branch create/switch, stash, stash pop, fetch, pull);
/// - every delete, and `file_op:write` (it can overwrite any file in scope, including launch agents);
/// - anything that sends or publishes in the owner's name (`github` posts, `git_remote:push`);
/// - all desktop control (`control_app`, `ui_*`);
/// - private reads that go to the model (`notes:read`, `contacts`, `mail:search`, `clipboard:read`, `screenshot`);
/// - quiet tampering: `clipboard:write` (pastejacking), `schedule_followup` (lasting notifications in the
///   model's words with a pre-filled prompt) and `remember` (lasting memory: every later request carries it);
/// - `network_bluetooth:wifi_off` (it cuts Ivy off, so Ivy can't undo it).
public enum TrustPolicy {
    static let grantable: [String: String] = [
        "calendar_event": "add calendar events",
        "reminders:create": "create reminders",
        "reminders:complete": "mark reminders complete",
        "notes:create": "create notes",
        "mail:draft": "open email drafts",
        "window:move": "move and resize windows",
        "window:tile": "tile windows",
        "network_bluetooth:wifi_on": "turn Wi-Fi on",
        // `git add` / `git restore --staged`; GitWriteTool runs these two with hooks and fsmonitor turned off.
        "git_write:stage": "stage files in git",
        "git_write:unstage": "unstage files in git",
    ]

    /// The category a call falls in, whether or not it can be granted.
    public static func categoryID(tool: String, arguments: [String: AnyCodable]) -> String {
        guard let action = arguments["action"]?.stringValue else { return tool }
        // Tools read `action` case-insensitively (`ToolArguments.choice`); anything else simply finds no grant.
        return "\(tool):\(action.lowercased())"
    }

    /// The call's category when the owner may grant it; nil when it is locked.
    public static func grantableCategory(tool: String, arguments: [String: AnyCodable]) -> TrustCategory? {
        let id = categoryID(tool: tool, arguments: arguments)
        return grantable[id].map { TrustCategory(id: id, displayName: $0) }
    }

    public static func isGrantable(_ categoryID: String) -> Bool { grantable[categoryID] != nil }

    public static func displayName(for categoryID: String) -> String { grantable[categoryID] ?? categoryID }
}
