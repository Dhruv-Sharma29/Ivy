import AppKit
import SwiftUI
import Testing
@testable import Ivy
@testable import IvyCore

@MainActor
@Suite("UI v2 colour, shape and type tokens", .serialized)
struct ThemeTokenTests {
    private static let appearances: [NSAppearance.Name] = [.aqua, .darkAqua, .accessibilityHighContrastAqua,
                                                            .accessibilityHighContrastDarkAqua]

    @Test("ivy, indigo and attention text reads at 4.5:1 or more on canvas and surface in every appearance")
    func textTokensContrast() throws {
        for name in Self.appearances {
            let appearance = try #require(NSAppearance(named: name))
            for (token, text) in [("ivy", IvyTheme.ivy), ("indigo", IvyTheme.indigo), ("attention", IvyTheme.attention)] {
                for (surfaceName, background) in [("canvas", IvyTheme.canvas), ("surface", IvyTheme.surface)] {
                    let ratio = Self.contrast(text, on: background, appearance: appearance)
                    #expect(ratio >= 4.5, "\(token) on \(surfaceName) in \(name.rawValue): \(ratio)")
                }
            }
            let onSprout = Self.contrast(IvyTheme.ivy, on: IvyTheme.sprout, appearance: appearance)
            #expect(onSprout >= 4.5, "ivy on sprout in \(name.rawValue): \(onSprout)")
        }
    }

    @Test("danger text, and attention on sprout, read at 4.5:1 or more in every appearance; system colours don't")
    func dangerAndAttentionOnSproutContrast() throws {
        for name in Self.appearances {
            let appearance = try #require(NSAppearance(named: name))
            for (surfaceName, background) in [("canvas", IvyTheme.canvas), ("surface", IvyTheme.surface)] {
                let ratio = Self.contrast(IvyTheme.danger, on: background, appearance: appearance)
                #expect(ratio >= 4.5, "danger on \(surfaceName) in \(name.rawValue): \(ratio)")
            }
            let attention = Self.contrast(IvyTheme.attention, on: IvyTheme.sprout, appearance: appearance)
            #expect(attention >= 4.5, "attention on sprout in \(name.rawValue): \(attention)")
        }
        let light = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))
        #expect(Self.close(Self.rgb(IvyTheme.danger, light), (0.72, 0.11, 0.11)))
        #expect(Self.close(Self.rgb(IvyTheme.danger, dark), (1.0, 0.50, 0.47)))
        // Why the tokens exist: system green, orange and red text fail on white.
        for system in [Color.green, .orange, .red] {
            #expect(Self.contrast(system, on: IvyTheme.surface, appearance: light) < 4.5)
        }
    }

    @Test("labels on an ivy fill: white, canvas and onIvy on light ivy; canvas and onIvy on dark ivy")
    func textOnIvyContrast() throws {
        let light = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))
        #expect(Self.contrast(.white, on: IvyTheme.ivy, appearance: light) >= 4.5)
        // Prominent buttons and the annotation label put canvas-coloured text on ivy in both appearances.
        #expect(Self.contrast(IvyTheme.canvas, on: IvyTheme.ivy, appearance: light) >= 4.5)
        #expect(Self.contrast(IvyTheme.canvas, on: IvyTheme.ivy, appearance: dark) >= 4.5)
        for appearance in [light, dark] {
            #expect(Self.contrast(IvyTheme.onIvy, on: IvyTheme.ivy, appearance: appearance) >= 4.5)
        }
    }

    @Test("tokens resolve to the spec's values and risk keeps its old name")
    func tokenValues() throws {
        let light = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))
        #expect(Self.close(Self.rgb(IvyTheme.ivy, light), (0.12, 0.40, 0.20)))
        #expect(Self.close(Self.rgb(IvyTheme.ivy, dark), (0.40, 0.74, 0.46)))
        #expect(Self.close(Self.rgb(IvyTheme.sprout, light), (0.90, 0.95, 0.91)))
        #expect(Self.close(Self.rgb(IvyTheme.sprout, dark), (0.16, 0.25, 0.19)))
        #expect(Self.close(Self.rgb(IvyTheme.indigo, light), (0.22, 0.33, 0.66)))
        #expect(Self.close(Self.rgb(IvyTheme.indigo, dark), (0.55, 0.67, 0.96)))
        for appearance in [light, dark] {
            #expect(Self.close(Self.rgb(IvyTheme.riskAmber, appearance), Self.rgb(IvyTheme.attention, appearance)))
        }
        #expect(IvyTheme.cardRadius == 12)
        #expect(IvyTheme.bubbleRadius == 16)
    }

    @Test("an approval card and a settings row render with the new tokens in light and dark")
    func tokenSnapshots() async throws {
        let directory = URL(fileURLWithPath: "/private/tmp/ivy-ui-review")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let request = ConfirmationRequest(toolName: "calendar_event", title: "Create Calendar Event",
            prompt: "Add ‘Project review’ to your calendar on 2026-10-09 at 10:00?",
            detail: "Title: Project review\nDate/Time: 2026-10-09 10:00")
        for scheme in [ColorScheme.light, .dark] {
            let view = VStack(alignment: .leading, spacing: 16) {
                Text("Approval card").font(IvyTheme.titleFont)
                ConfirmationCardView(request: request) { _ in }
                    .ivyGlass(cornerRadius: IvyTheme.cardRadius)
                    .overlay { RoundedRectangle(cornerRadius: IvyTheme.cardRadius).strokeBorder(IvyTheme.attention) }
                Text("Settings row").font(IvyTheme.labelFont).foregroundStyle(.secondary)
                SettingsCard(title: "Voice", symbol: "mic") {
                    SettingsToggle(title: "\u{201C}Hey Ivy\u{201D}", detail: "Listen on-device for the wake word.",
                                   isOn: .constant(true))
                    SettingsChoiceCards(title: "Answer length", detail: "How much Ivy says.", selection: .constant(1),
                                        options: [(0, "Brief", "One line."), (1, "Normal", "A few lines.")])
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .tint(IvyTheme.ivy)
            .environment(\.ivyOpaqueSurfaces, true)
            // The offscreen window is never key; draw controls as they look in Ivy's active window.
            .environment(\.controlActiveState, .key)
            .background(IvyTheme.canvas)
            let png = try await render(view, scheme: scheme, size: NSSize(width: 520, height: 560))
            #expect(png.count > 5_000, "the snapshot must contain real interface content")
            try png.write(to: directory.appendingPathComponent("ui-v2-tokens-\(scheme == .light ? "light" : "dark").png"))
        }
        // A disabled or inactive prominent button keeps the system's own label colour.
        let fallback = HStack {
            Button {} label: { Text("Do it").onIvyLabel() }.disabled(true)
            Button {} label: { Text("Do it").onIvyLabel() }.environment(\.controlActiveState, .inactive)
        }
        .buttonStyle(.borderedProminent).tint(IvyTheme.ivy).padding(20).background(IvyTheme.canvas)
        #expect(try await render(fallback, scheme: .light, size: NSSize(width: 240, height: 80)).count > 500)
    }

    // MARK: - Helpers

    private func render<V: View>(_ view: V, scheme: ColorScheme, size: NSSize) async throws -> Data {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).preferredColorScheme(scheme))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        host.appearance = window.appearance
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10000, y: 0))
        window.orderFront(nil)
        defer { window.close() }
        host.frame = NSRect(origin: .zero, size: size)
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private typealias RGB = (r: Double, g: Double, b: Double)

    private static func rgb(_ color: Color, _ appearance: NSAppearance) -> RGB {
        var resolved: NSColor = .black
        appearance.performAsCurrentDrawingAppearance {
            resolved = NSColor(color).usingColorSpace(.sRGB) ?? .black
        }
        return (Double(resolved.redComponent), Double(resolved.greenComponent), Double(resolved.blueComponent))
    }

    /// WCAG 2 relative luminance of an sRGB colour.
    private static func luminance(_ c: RGB) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    private static func close(_ a: RGB, _ b: RGB) -> Bool {
        abs(a.r - b.r) < 0.002 && abs(a.g - b.g) < 0.002 && abs(a.b - b.b) < 0.002
    }

    static func contrast(_ foreground: Color, on background: Color, appearance: NSAppearance) -> Double {
        let a = luminance(rgb(foreground, appearance)), b = luminance(rgb(background, appearance))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
