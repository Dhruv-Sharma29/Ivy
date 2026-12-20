import SwiftUI
import AppKit

/// A common ivy leaf, drawn pointing up and to the left: the middle lobe's tip is the top-left corner of the frame,
/// which is the hotspot. Five pointed lobes (the middle one longest, two side lobes, two smaller basal lobes) meet in
/// a heart-shaped base at a short curved stem, with veins fanning from the stem into each lobe. The small trail
/// leaves use a three-lobed version. Everything stays within 45 degrees of the axis, so nothing pokes past the tip.
struct IvyLeafShape: Shape {
    enum Part { case blade, veins, stem, smallBlade, smallVeins }
    var part: Part

    private typealias Point = (u: Double, v: Double)
    private typealias Segment = (to: Point, controls: [Point])

    /// One side of the outline, from the tip round to where the stem joins; the other side mirrors it.
    private static let lobes: [Segment] = [
        ((11, 4.5), [(5, 4.5)]),                  // middle lobe's edge, into the first notch
        ((14.5, 10.5), [(11.5, 7.5)]),            // side lobe tip
        ((19.5, 8), [(18, 11)]),                  // notch before the basal lobe
        ((25, 11.5), [(21, 9)]),                  // basal lobe tip
        ((25.5, 0), [(29, 8), (30.5, 2.5)])       // round the base and into the heart-shaped notch
    ]
    private static let smallLobes: [Segment] = [
        ((12, 5), [(5.5, 5)]),
        ((17, 11), [(13.5, 8)]),
        ((26, 0), [(25, 12), (30, 2.5)])
    ]
    /// Veins run from the stem junction toward each lobe tip and stop short of it.
    private static let veinEnds: [Point] = [(3, 0), (16, 7.5), (16, -7.5), (23.5, 9), (23.5, -9)]
    private static let smallVeinEnds: [Point] = [(4, 0), (16.5, 7.5), (16.5, -7.5)]

    func path(in rect: CGRect) -> Path {
        let s = rect.width / 32
        // u runs from the tip along the leaf's axis, v across it.
        func at(_ p: Point, _ side: Double = 1) -> CGPoint {
            let v = p.v * side
            return CGPoint(x: rect.minX + (p.u + v) / 2.squareRoot() * s, y: rect.minY + (p.u - v) / 2.squareRoot() * s)
        }
        var path = Path()
        func add(_ to: Point, _ controls: [Point], side: Double) {
            if controls.count == 2 {
                path.addCurve(to: at(to, side), control1: at(controls[0], side), control2: at(controls[1], side))
            } else {
                path.addQuadCurve(to: at(to, side), control: at(controls[0], side))
            }
        }
        func outline(_ segments: [Segment]) {
            path.move(to: at((0, 0)))
            for segment in segments { add(segment.to, segment.controls, side: 1) }
            let starts: [Point] = [(0, 0)] + segments.dropLast().map(\.to)
            for (segment, start) in zip(segments, starts).reversed() {
                add(start, segment.controls.reversed(), side: -1)
            }
            path.closeSubpath()
        }
        func veins(from junction: Point, to ends: [Point]) {
            for end in ends {
                path.move(to: at(junction))
                path.addLine(to: at(end))
            }
        }
        switch part {
        case .blade: outline(Self.lobes)
        case .smallBlade: outline(Self.smallLobes)
        case .veins: veins(from: (24.5, 0), to: Self.veinEnds)
        case .smallVeins: veins(from: (24, 0), to: Self.smallVeinEnds)
        case .stem:
            path.move(to: at((25.5, 0)))
            path.addQuadCurve(to: at((33.5, 3.5)), control: at((30.5, 0.5)))
        }
        return path
    }
}

/// The cursor's own greens. They are the leaf's own art, separate from `IvyTheme.ivy`.
enum LeafCursorPalette {
    /// Deep ivy green in light mode, a brighter green in dark mode.
    static let blade = adaptive(light: (0.13, 0.42, 0.20), dark: (0.30, 0.66, 0.34))
    static let bladeShade = adaptive(light: (0.09, 0.33, 0.15), dark: (0.22, 0.55, 0.27))
    static let vein = adaptive(light: (0.80, 0.93, 0.76), dark: (0.86, 0.96, 0.82))
    static let stem = adaptive(light: (0.07, 0.25, 0.11), dark: (0.20, 0.45, 0.22))

    private static func adaptive(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}

/// One ivy leaf in green, with a white outline so it reads on dark backgrounds and a dark green body and shadow for
/// light ones. `simple` is the three-lobed leaf the trail uses.
struct IvyLeafGlyph: View {
    var simple = false

    var body: some View {
        let blade = IvyLeafShape(part: simple ? .smallBlade : .blade)
        ZStack {
            IvyLeafShape(part: .stem)
                .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            IvyLeafShape(part: .stem)
                .stroke(LeafCursorPalette.stem, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            blade
                .fill(LinearGradient(colors: [LeafCursorPalette.blade, LeafCursorPalette.bladeShade],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            blade
                .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.25, lineJoin: .round))
            IvyLeafShape(part: simple ? .smallVeins : .veins)
                .stroke(LeafCursorPalette.vein, style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
        }
        .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
    }
}

/// Ivy's cursor over a whole display: the leaf at its hotspot, a ring at the tip after a click, and the small leaves
/// a glide sheds. With no state it draws nothing and runs no timeline.
struct LeafCursorView: View {
    static let size: CGFloat = 32
    static let trailSize: CGFloat = 13

    let state: LeafCursorState?
    /// Deterministic preview; the system preference always takes precedence.
    var forceReduceMotion = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Whether the timeline is asking for frames. Hidden, paused or Reduce Motion: no.
    static func isTimelineRunning(_ state: LeafCursorState?, reduceMotion: Bool) -> Bool {
        state?.animates(reduceMotion: reduceMotion) ?? false
    }

    var body: some View {
        if let state {
            let reduced = reduceMotion || forceReduceMotion
            // 30 frames a second is plenty for a breeze, and half the work of the display's rate.
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !Self.isTimelineRunning(state, reduceMotion: reduced))) { context in
                LeafPoseView(pose: state.pose(at: context.date, reduceMotion: reduced))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// One frame of the cursor, in display-local points.
struct LeafPoseView: View {
    let pose: LeafPose

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(pose.trail.indices, id: \.self) { index in
                let leaf = pose.trail[index]
                IvyLeafGlyph(simple: true)
                    .frame(width: LeafCursorView.trailSize, height: LeafCursorView.trailSize)
                    .rotationEffect(.degrees(leaf.angle))
                    .opacity(leaf.opacity)
                    .offset(x: leaf.center.x - LeafCursorView.trailSize / 2, y: leaf.center.y - LeafCursorView.trailSize / 2)
            }
            if let pulse = pose.pulse {
                let diameter = 8 + 24 * pulse
                Circle()
                    .stroke(LeafCursorPalette.blade, lineWidth: 2)
                    .frame(width: diameter, height: diameter)
                    .opacity(0.8 * (1 - pulse))
                    .offset(x: pose.tip.x - diameter / 2, y: pose.tip.y - diameter / 2)
            }
            IvyLeafGlyph()
                .frame(width: LeafCursorView.size, height: LeafCursorView.size)
                .scaleEffect(pose.scale, anchor: .topLeading)
                .rotationEffect(.degrees(pose.angle), anchor: .topLeading)
                .opacity(pose.opacity)
                .offset(x: pose.tip.x, y: pose.tip.y)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
