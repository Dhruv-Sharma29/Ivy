import Foundation
import CoreGraphics
import IvyCore

/// What the leaf shows once Ivy's input for an action has been sent.
enum LeafCursorMark: Equatable {
    case click
    case typing

    init?(_ kind: ComputerControlActionKind) {
        switch kind {
        case .click, .drag: self = .click
        case .type, .key: self = .typing
        case .observe, .scroll, .move: return nil
        }
    }
}

/// The display an action's point is on, and the point in that display's overlay. Actions use global display
/// coordinates (top-left of the main display, y down); AppKit screen frames start bottom-left of it, y up.
struct LeafCursorPlacement: Equatable {
    /// AppKit frame of the display the overlay covers.
    let screen: CGRect
    /// The point in the overlay, top-left origin.
    let hotspot: CGPoint

    /// `screens` are AppKit frames with the main display (the one at the origin) first, as `NSScreen.screens` lists them.
    init?(point: CGPoint, screens: [CGRect]) {
        guard point.x.isFinite, point.y.isFinite, let main = screens.first else { return nil }
        func top(_ screen: CGRect) -> CGFloat { main.maxY - screen.maxY }
        guard let screen = screens.first(where: {
            CGRect(x: $0.minX, y: top($0), width: $0.width, height: $0.height).contains(point)
        }) else { return nil }
        self.screen = screen
        hotspot = CGPoint(x: point.x - screen.minX, y: point.y - top(screen))
    }
}

/// One small leaf blown off behind a moving cursor.
struct TrailLeaf: Equatable {
    var center: CGPoint
    var angle: Double
    var opacity: Double
}

/// How the leaf is drawn in one frame. Rotation and scale turn about the tip, so the tip never leaves `tip`.
struct LeafPose: Equatable {
    var tip: CGPoint
    var angle: Double
    var scale: Double
    var opacity: Double
    /// Progress of the click ring at the tip, 0 to 1.
    var pulse: Double?
    var trail: [TrailLeaf]
}

/// One cursor position and what happened there. A frame is a pure function of this and the time it is drawn, so
/// nothing ticks unless a timeline asks for frames.
struct LeafCursorState: Equatable {
    var hotspot: CGPoint
    /// Where a glide started; nil when the leaf appeared here.
    var origin: CGPoint?
    var movedAt: Date
    var mark: LeafCursorMark?
    var markedAt: Date = .distantPast
    var isPaused = false

    static let pausedOpacity = 0.45
    static let appearDuration = 0.18
    static let pulseDuration = 0.4
    static let settleDuration = 0.5
    static let trailLife = 0.9

    private var distance: Double {
        origin.map { hypot(hotspot.x - $0.x, hotspot.y - $0.y) } ?? 0
    }

    /// Longer moves take a little longer, never more than 0.7 s. No glide when the leaf is already there.
    var glideDuration: Double {
        distance < 2 ? 0 : min(0.7, 0.3 + distance / 2_000)
    }

    /// Two to four leaves drift off behind a glide, more for longer moves.
    var trailCount: Int {
        guard glideDuration > 0 else { return 0 }
        return distance < 120 ? 2 : distance < 480 ? 3 : 4
    }

    /// Whether frames change over time. Paused or Reduce Motion: a still leaf, so the timeline stops.
    func animates(reduceMotion: Bool) -> Bool {
        !isPaused && !reduceMotion
    }

    func pose(at date: Date, reduceMotion: Bool) -> LeafPose {
        if isPaused {
            return LeafPose(tip: hotspot, angle: 0, scale: 1, opacity: Self.pausedOpacity, pulse: nil, trail: [])
        }
        if reduceMotion {
            return LeafPose(tip: hotspot, angle: 0, scale: 1, opacity: 1, pulse: nil, trail: [])
        }
        let t = date.timeIntervalSinceReferenceDate
        var sway = 1.0
        var scale = 1 + 0.03 * sin(2 * .pi * t / 4.3)
        var pulse: Double?
        if let mark {
            let length = mark == .click ? Self.pulseDuration : Self.settleDuration
            let p = date.timeIntervalSince(markedAt) / length
            if p >= 0 && p < 1 {
                let bump = sin(.pi * p)
                switch mark {
                case .click:
                    pulse = p
                    scale *= 1 - 0.12 * bump
                case .typing:
                    sway = 1 - 0.85 * bump
                    scale *= 1 - 0.05 * bump
                }
            }
        }
        // A breeze: a slow swing with a quicker shiver on top.
        var angle = sway * (6 * sin(2 * .pi * t / 3.4) + 1.8 * sin(2 * .pi * t / 1.45 + 0.9))
        let elapsed = date.timeIntervalSince(movedAt)
        guard let origin else {
            let opacity = min(1, max(0, elapsed / Self.appearDuration))
            return LeafPose(tip: hotspot, angle: angle, scale: scale, opacity: opacity, pulse: pulse, trail: [])
        }
        guard glideDuration > 0 else {
            return LeafPose(tip: hotspot, angle: angle, scale: scale, opacity: 1, pulse: pulse, trail: [])
        }
        let p = min(1, max(0, elapsed / glideDuration))
        angle += 9 * sin(p * .pi * 4) * (1 - p) // flutter while it travels
        return LeafPose(tip: glidePoint(from: origin, progress: p), angle: angle, scale: scale, opacity: 1,
                        pulse: pulse, trail: trail(from: origin, elapsed: elapsed))
    }

    /// The glide rides a soft arc, bowed upward like something carried on air, easing in and out.
    func glidePoint(from origin: CGPoint, progress: Double) -> CGPoint {
        let e = progress * progress * (3 - 2 * progress)
        let dx = hotspot.x - origin.x, dy = hotspot.y - origin.y
        let length = max(hypot(dx, dy), 1)
        var normal = CGPoint(x: -dy / length, y: dx / length)
        if normal.y > 0 || (normal.y == 0 && normal.x > 0) { normal = CGPoint(x: -normal.x, y: -normal.y) }
        let lift = min(length * 0.2, 60)
        let control = CGPoint(x: (origin.x + hotspot.x) / 2 + normal.x * lift, y: (origin.y + hotspot.y) / 2 + normal.y * lift)
        let u = 1 - e
        return CGPoint(x: u * u * origin.x + 2 * u * e * control.x + e * e * hotspot.x,
                       y: u * u * origin.y + 2 * u * e * control.y + e * e * hotspot.y)
    }

    /// Leaves shed along the path drift back the way the cursor came, flutter, sink a little and fade.
    private func trail(from origin: CGPoint, elapsed: Double) -> [TrailLeaf] {
        let count = trailCount
        let dx = origin.x - hotspot.x, dy = origin.y - hotspot.y
        let length = max(hypot(dx, dy), 1)
        let back = CGPoint(x: dx / length, y: dy / length)
        return (0..<count).compactMap { index in
            let shedAt = glideDuration * Double(index + 1) / Double(count + 1)
            let age = (elapsed - shedAt) / Self.trailLife
            guard age >= 0 && age < 1 else { return nil }
            let start = glidePoint(from: origin, progress: shedAt / glideDuration)
            let side: Double = index.isMultiple(of: 2) ? 1 : -1
            return TrailLeaf(
                center: CGPoint(x: start.x + back.x * 28 * age + side * 6 * sin(age * .pi * 2),
                                y: start.y + back.y * 28 * age + 22 * age * age),
                angle: side * (40 + 160 * age),
                opacity: 0.75 * (1 - age)
            )
        }
    }
}
