import Foundation

/// What a desktop task may do in its app without an approval card. The owner approves the app once, on the task's
/// scope card; routine input there then runs on that approval. Everything else still asks: dragging (it can move
/// files), pointer input at a bare point, any shortcut with ⌘, ⌃ or ⌥, Return, Enter, Delete and Escape (send,
/// confirm, erase), text with a line break (it can send), and clicks on a control whose label sounds destructive.
/// The preflight's checks (fresh observation, same window and target, app in front, no password field) run either way;
/// only the card is skipped.
public enum DesktopTaskAllowance {
    static let askingKeys: Set<String> = ["return", "enter", "delete", "backspace", "forward_delete", "forwarddelete",
                                          "escape", "esc"]
    static let destructiveWords: Set<String> = [
        "delete", "remove", "erase", "trash", "clear", "empty", "discard", "reset", "format", "overwrite", "replace",
        "send", "submit", "post", "publish", "share", "reply", "forward", "invite",
        "pay", "buy", "purchase", "order", "checkout", "subscribe", "unsubscribe", "transfer", "donate",
        "confirm", "accept", "allow", "approve", "agree", "install", "uninstall", "update", "restart",
        "quit", "close", "sign", "log", "logout", "block", "report", "archive", "move",
    ]

    /// True when `tool` with `arguments` may run on the task's app approval. `target` is the control a click lands on.
    public static func isRoutine(tool: String, arguments: [String: AnyCodable], target: UIElementSnapshot?) -> Bool {
        switch tool {
        case "ui_click":
            guard let target else { return false }
            return !soundsDestructive(target)
        case "ui_scroll", "ui_move":
            return true
        case "ui_type":
            guard let text = arguments["text"]?.stringValue else { return false }
            return !text.contains(where: \.isNewline)
        case "ui_key":
            let modifiers = (arguments["modifiers"]?.arrayValue ?? []).map { $0.stringValue?.lowercased() }
            guard modifiers.allSatisfy({ $0 == "shift" }),
                  let key = arguments["key"]?.stringValue?.lowercased().trimmingCharacters(in: .whitespaces) else { return false }
            return !askingKeys.contains(key)
        default:
            return false
        }
    }

    static func soundsDestructive(_ element: UIElementSnapshot) -> Bool {
        let label = [element.title, element.value].compactMap { $0 }.joined(separator: " ").lowercased()
        return label.split { !$0.isLetter }.contains { destructiveWords.contains(String($0)) }
    }
}
