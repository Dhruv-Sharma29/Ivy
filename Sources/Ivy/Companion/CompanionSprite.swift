import SwiftUI
import IvyCore

/// Frames are read left-to-right from a 4 × 4 sheet. Each pose owns a consistent pair.
enum CompanionPose: Int, CaseIterable {
    case idle, listening, thinking, speaking, working, approval, error, greeting

    init(mood: CompanionMood) {
        switch mood {
        case .hidden, .idle: self = .idle
        case .listening: self = .listening
        case .thinking: self = .thinking
        case .speaking: self = .speaking
        case .working: self = .working
        case .needsApproval: self = .approval
        case .error: self = .error
        }
    }

    var firstFrame: Int { rawValue * 2 }
}

/// Pure sampling keeps animation deterministic and lets Reduce Motion bypass every moving property.
struct CompanionAnimationSample: Equatable {
    let frame: Int
    let verticalOffset: Double
    let scale: Double
    var rotationDegrees: Double = 0

    static func sample(mood: CompanionMood, elapsed: TimeInterval, level: Float, reduceMotion: Bool, isMoving: Bool = false,
                       idleSeed: UInt64? = nil) -> Self {
        let pose = CompanionPose(mood: mood)
        guard !reduceMotion, mood.isVisible else {
            return Self(frame: pose.firstFrame, verticalOffset: 0, scale: 1)
        }
        let time = elapsed.isFinite ? max(0, elapsed) : 0
        let audio = level.isFinite ? Double(max(0, min(1, level))) : 0
        if isMoving {
            let step = sin(time * .pi / 0.28)
            let base = pose == .idle ? CompanionPose.greeting.firstFrame : pose.firstFrame
            let alternate = pose == .speaking ? (audio > 0.025 ? 1 : 0) : (step >= 0 ? 0 : 1)
            return Self(frame: base + alternate,
                        verticalOffset: -abs(step) * 4, scale: 1.025, rotationDegrees: step * 4)
        }
        if mood == .idle, let idleSeed, let moment = CompanionIdleMoment.sample(elapsed: time, seed: idleSeed) {
            return moment.animation
        }
        let frame: Int
        switch pose {
        case .idle:
            if time < 1.8 {
                frame = CompanionPose.greeting.firstFrame + (time.truncatingRemainder(dividingBy: 0.6) < 0.3 ? 0 : 1)
            } else {
                frame = pose.firstFrame + (time.truncatingRemainder(dividingBy: 4.8) > 4.62 ? 1 : 0)
            }
        case .approval:
            frame = pose.firstFrame + (time.truncatingRemainder(dividingBy: 4.8) > 4.62 ? 1 : 0)
        case .speaking:
            // The open mouth follows actual playback level; silence never looks like invented speech.
            frame = pose.firstFrame + (audio > 0.025 ? 1 : 0)
        case .working:
            frame = pose.firstFrame + (time.truncatingRemainder(dividingBy: 0.9) < 0.45 ? 0 : 1)
        case .listening, .thinking, .error, .greeting:
            frame = pose.firstFrame + (time.truncatingRemainder(dividingBy: 2.4) < 1.2 ? 0 : 1)
        }
        // Idle holds still between its greeting, blinks and gestures, so an idle Ivy draws almost nothing
        // (`CompanionFrameSchedule`). Approval and error were already still apart from their two frames.
        let breathing = pose == .approval || pose == .error || pose == .idle ? 0 : sin(time * .pi / 1.8) * 1.2
        let isVoice = pose == .listening || pose == .speaking
        return Self(frame: frame, verticalOffset: breathing, scale: 1 + (isVoice ? audio * 0.025 : 0))
    }
}

/// When the sprite needs a new frame. Idle, a waiting approval and an error change picture only at a greeting frame,
/// a blink or an idle gesture frame, so their timeline lists exactly those moments and SwiftUI draws nothing in
/// between: the next change is one wake-up, not a frame every 0.12 s. Voice, thinking, work and dragging move
/// continuously. Reduce Motion and a hidden companion draw once.
struct CompanionFrameSchedule: TimelineSchedule, Equatable {
    enum Cadence: Equatable {
        case paused
        case continuous(TimeInterval)
        case onChange
    }

    /// One display frame: a change is drawn on the first frame that shows it.
    static let changeResolution: TimeInterval = 1.0 / 60
    /// A picture that hasn't changed for this long ends the timeline instead of searching forever.
    static let changeHorizon: TimeInterval = 60

    let mood: CompanionMood
    let start: Date
    let idleSeed: UInt64
    var cadence: Cadence

    init(mood: CompanionMood, isMoving: Bool, motionReduced: Bool, start: Date, idleSeed: UInt64) {
        self.mood = mood
        self.start = start
        self.idleSeed = idleSeed
        if motionReduced || !mood.isVisible {
            cadence = .paused
        } else if isMoving {
            cadence = .continuous(0.07)
        } else {
            switch mood {
            case .idle, .needsApproval, .error: cadence = .onChange
            case .hidden, .listening, .thinking, .speaking, .working: cadence = .continuous(0.12)
            }
        }
    }

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(schedule: self, upcoming: startDate)
    }

    struct Entries: Sequence, IteratorProtocol {
        let schedule: CompanionFrameSchedule
        var upcoming: Date?

        mutating func next() -> Date? {
            guard let date = upcoming else { return nil }
            upcoming = schedule.date(after: date)
            return date
        }
    }

    /// The next moment the sprite must be drawn after `date`, or nil when it never changes again.
    func date(after date: Date) -> Date? {
        switch cadence {
        case .paused:
            return nil
        case .continuous(let interval):
            return date.addingTimeInterval(interval)
        case .onChange:
            let elapsed = date.timeIntervalSince(start)
            let shown = sample(elapsed)
            var step = 1
            while Double(step) * Self.changeResolution <= Self.changeHorizon {
                // Judge the date the view will sample: a Date rounds, and a change must not land just before it.
                let candidate = start.addingTimeInterval(elapsed + Double(step) * Self.changeResolution)
                if sample(candidate.timeIntervalSince(start)) != shown { return candidate }
                step += 1
            }
            return nil
        }
    }

    /// What the sprite shows at `elapsed`; level is zero because these moods never follow audio.
    func sample(_ elapsed: TimeInterval) -> CompanionAnimationSample {
        CompanionAnimationSample.sample(mood: mood, elapsed: elapsed, level: 0, reduceMotion: false, idleSeed: idleSeed)
    }
}

/// Decode once and extract the source grid without smoothing or repeatedly decoding on animation ticks.
@MainActor
enum CompanionSpriteSheet {
    static let frames: [NSImage] = {
        guard let url = Bundle.module.url(forResource: "IvyCompanionSprites", withExtension: "png"),
              let image = NSImage(contentsOf: url),
              let sheet = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        return (0..<16).compactMap { index in
            let left = sheet.width * (index % 4) / 4
            let right = sheet.width * (index % 4 + 1) / 4
            let top = sheet.height * (index / 4) / 4
            let bottom = sheet.height * (index / 4 + 1) / 4
            guard let frame = sheet.cropping(to: CGRect(x: left, y: top, width: right - left, height: bottom - top)) else { return nil }
            return NSImage(cgImage: frame, size: NSSize(width: 96, height: 96))
        }
    }()

    static let idleFrames: [NSImage] = {
        guard let url = Bundle.module.url(forResource: "IvyCompanionIdleSprites", withExtension: "png"),
              let image = NSImage(contentsOf: url),
              let sheet = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        // Only the phone and laptop rows are extracted; the retired third row is unused.
        return (0..<8).compactMap { index in
            let left = sheet.width * (index % 4) / 4
            let right = sheet.width * (index % 4 + 1) / 4
            let top = sheet.height * (index / 4) / 3
            let bottom = sheet.height * (index / 4 + 1) / 3
            guard let frame = sheet.cropping(to: CGRect(x: left, y: top, width: right - left, height: bottom - top)) else { return nil }
            return NSImage(cgImage: frame, size: NSSize(width: 96, height: 96))
        }
    }()

    static let blushFrames: [NSImage] = {
        guard let url = Bundle.module.url(forResource: "IvyCompanionBlushSprites", withExtension: "png"),
              let image = NSImage(contentsOf: url),
              let sheet = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        // Source-sheet frame rectangles remove uneven transparent gutters, keeping feet aligned.
        // Each cutout has the same dimensions; the view preserves its aspect ratio at companion size.
        let frameBounds = [CGRect(x: 116, y: 58, width: 468, height: 547),
                           CGRect(x: 665, y: 58, width: 468, height: 547),
                           CGRect(x: 116, y: 656, width: 468, height: 547),
                           CGRect(x: 665, y: 656, width: 468, height: 547)]
        return frameBounds.compactMap { bounds in
            guard let frame = sheet.cropping(to: bounds) else { return nil }
            return NSImage(cgImage: frame, size: NSSize(width: CGFloat(frame.width), height: CGFloat(frame.height)))
        }
    }()

    static func image(for frame: Int) -> NSImage? {
        if frames.indices.contains(frame) { return frames[frame] }
        let idleIndex = frame - 16
        if idleFrames.indices.contains(idleIndex) { return idleFrames[idleIndex] }
        let blushIndex = frame - 28
        if blushFrames.indices.contains(blushIndex) { return blushFrames[blushIndex] }
        return nil
    }
}

struct CompanionSpriteView: View {
    let mood: CompanionMood
    @ObservedObject var meter: AudioLevelMeter
    var motionDisabled = false
    var isMoving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // A timestamp belongs to this view's lifetime, rather than to the parent model's state.
    @State private var startedAt = Date()
    @State private var idleSeed = UInt64.random(in: .min ... .max)

    private var pose: CompanionPose { CompanionPose(mood: mood) }
    private var motionReduced: Bool { reduceMotion || motionDisabled }
    private var level: Float {
        switch mood {
        case .listening: meter.inputLevel
        case .speaking: meter.outputLevel
        default: 0
        }
    }

    var body: some View {
        TimelineView(CompanionFrameSchedule(mood: mood, isMoving: isMoving, motionReduced: motionReduced,
                                            start: startedAt, idleSeed: idleSeed)) { timeline in
            let sample = CompanionAnimationSample.sample(mood: mood, elapsed: timeline.date.timeIntervalSince(startedAt),
                                                         level: level, reduceMotion: motionReduced, isMoving: isMoving,
                                                         idleSeed: idleSeed)
            Group {
                if let frame = CompanionSpriteSheet.image(for: sample.frame) {
                    Image(nsImage: frame)
                        .resizable().interpolation(.none).scaledToFit()
                } else {
                    Image(nsImage: IvyLogoImage.template).resizable().scaledToFit().foregroundStyle(IvyTheme.moss)
                }
            }
            .frame(width: 96, height: 96)
            .scaleEffect(sample.scale, anchor: .bottom)
            .rotationEffect(.degrees(sample.rotationDegrees), anchor: .bottom)
            .offset(y: sample.verticalOffset)
        }
        .onAppear { resetClock() }
        .onChange(of: pose) { resetClock() }
        .onChange(of: mood.isVisible) { resetClock() }
        .onChange(of: isMoving) { resetClock() }
        .onChange(of: motionReduced) { resetClock() }
        .accessibilityHidden(true)
    }

    private func resetClock() {
        startedAt = Date()
        if mood == .idle, !isMoving { idleSeed = UInt64.random(in: .min ... .max) }
    }
}
