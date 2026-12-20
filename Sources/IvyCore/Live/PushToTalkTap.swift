import Foundation

/// The voice shortcut does two things (docs/design/UI-V2.md, "2. Summon"). A press released within `window` with no
/// speech heard is a tap: it sends nothing to Gemini and the app opens Summon. Every other press is push-to-talk.
public struct PushToTalkTap: Sendable, Equatable {
    /// How long a tap may last. Zero turns taps off: every press is push-to-talk.
    public let window: Duration

    /// Production: 0.35 s.
    public static let summon = PushToTalkTap(window: .milliseconds(350))
    public static let off = PushToTalkTap(window: .zero)

    public init(window: Duration) {
        self.window = window
    }

    /// True for a press held at most `window` with no speech heard. While the key is still down, `heldFor` is the
    /// time so far: a press that may still become a tap keeps its audio back.
    public func isTap(heldFor held: Duration, heardSpeech: Bool) -> Bool {
        window > .zero && !heardSpeech && held <= window
    }
}
