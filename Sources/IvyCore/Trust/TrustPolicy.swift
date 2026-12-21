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
/// - `clipboard:write` (pastejacking: a planted command the owner later pastes);
/// - `network_bluetooth:wifi_off` (it cuts Ivy off, so Ivy can't undo it).
/// Since 2026-12-21 (the owner: "ask only before harmful things") private reads, memory and follow-ups are
/// grantable too: they read, or add something the owner can see and delete. A link opened right after a private read
/// still asks (`InteractiveSafetyGate`), so read data can't be sent to a website unasked.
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
        "notes:read": "read notes",
        "contacts": "look up contacts",
        "clipboard:read": "read the clipboard",
        "screenshot": "look at your screen",
        "mail_inbox": "read your Mail inbox",
        "remember": "remember facts about you",
        "schedule_followup": "schedule follow-up reminders",
    ]

    /// Reads of the owner's private data. After one, a link asks before it opens.
    static let privateReads: Set<String> = ["notes:read", "contacts", "clipboard:read", "screenshot", "mail_inbox"]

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
