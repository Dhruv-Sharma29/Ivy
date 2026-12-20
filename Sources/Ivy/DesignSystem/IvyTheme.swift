import SwiftUI

/// Neutral workspace surfaces with Ivy green as the one accent. Green means "go / Ivy", `attention` amber means
/// "needs you", red means destructive. Indigo stays for information only.
enum IvyTheme {
    /// Primary actions, selection, focus, toggles and the app's tint.
    static let ivy = adaptive(light: (0.12, 0.40, 0.20), dark: (0.40, 0.74, 0.46))
    /// Text and symbols on an `ivy` fill: white in light, dark canvas in dark (white on light green fails contrast).
    static let onIvy = adaptive(light: (1.0, 1.0, 1.0), dark: (0.105, 0.115, 0.13))
    /// Selected-row and badge fill behind `ivy` content.
    static let sprout = adaptive(light: (0.90, 0.95, 0.91), dark: (0.16, 0.25, 0.19))
    /// Secondary accent for information (never an action).
    static let indigo = adaptive(light: (0.22, 0.33, 0.66), dark: (0.55, 0.67, 0.96))
    /// A pending approval, a risk or a warning. Light is nudged from (0.64, 0.36, 0.00) so it reads at 4.5:1 on `sprout`.
    static let attention = adaptive(light: (0.63, 0.355, 0.00), dark: (0.98, 0.72, 0.30))
    /// The one symbol for "an approval is waiting", in `attention`, on every surface that shows it.
    static let attentionSymbol = "exclamationmark.triangle.fill"
    static let moss = adaptive(light: (0.22, 0.31, 0.54), dark: (0.72, 0.78, 0.90))
    static let canvas = adaptive(light: (0.97, 0.97, 0.98), dark: (0.105, 0.115, 0.13))
    static let surface = adaptive(light: (1.0, 1.0, 1.0), dark: (0.15, 0.16, 0.18))
    static let sidebar = adaptive(light: (0.94, 0.95, 0.96), dark: (0.13, 0.14, 0.16))
    static let sectionAccent = moss
    static let riskAmber = attention
    /// Error text and symbols: 4.5:1 or more on canvas and surface, where system red is 3.57:1 on white.
    static let danger = adaptive(light: (0.72, 0.11, 0.11), dark: (1.0, 0.50, 0.47))
    /// Destructive buttons only; text and status use `danger`.
    static let dangerRed = Color.red

    static let cardRadius: CGFloat = 12
    static let bubbleRadius: CGFloat = 16
    static let codeRadius: CGFloat = 8

    /// Window and section titles.
    static let titleFont = Font.system(size: 20, weight: .semibold)
    /// Body text, the macOS default.
    static let bodyFont = Font.system(size: 13)
    /// Ivy's own voice: empty states, onboarding, captions.
    static let voiceFont = Font.system(size: 15, weight: .semibold)
    /// Labels; nothing goes below this size.
    static let labelFont = Font.system(size: 11, weight: .medium)
    /// Code and commands only.
    static let codeFont = Font.system(size: 12, design: .monospaced)

    private static func adaptive(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            var c = isDark ? dark : light
            if match == .accessibilityHighContrastAqua {
                c = c.0 + c.1 + c.2 > 2.4 ? (1, 1, 1) : (c.0 * 0.8, c.1 * 0.8, c.2 * 0.8)
            }
            if match == .accessibilityHighContrastDarkAqua {
                c = c.0 + c.1 + c.2 < 0.8 ? (0, 0, 0) : (sqrt(c.0), sqrt(c.1), sqrt(c.2))
            }
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}
