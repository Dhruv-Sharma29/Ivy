import Combine
import Foundation

/// Explicit alternatives for the global voice shortcut; neither captures the screen. ⌘⇧Space was the default until
/// macOS 27 gave it to Apple Intelligence; a saved "commandShiftSpace" no longer decodes, so it falls back to the default.
public enum PushToTalkShortcut: String, Codable, CaseIterable, Sendable {
    case controlOptionSpace, controlOptionCommandSpace

    public var label: String {
        switch self {
        case .controlOptionSpace: "⌃⌥Space"
        case .controlOptionCommandSpace: "⌃⌥⌘Space"
        }
    }

    public var hotkey: HotkeyShortcut {
        switch self {
        case .controlOptionSpace: .defaultPushToTalk
        case .controlOptionCommandSpace: HotkeyShortcut(keyCode: 49, modifiers: [.control, .option, .command])
        }
    }
}

/// Registration feedback is separate from voice state: registration never opens the microphone.
@MainActor
public final class PushToTalkShortcutStatus: ObservableObject {
    @Published public internal(set) var error: String?
    public init() {}
}
