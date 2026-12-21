import AppKit
import SwiftUI
import Testing
import os
@testable import Ivy
@testable import IvyCore

/// UI v2 slice 6: Presence keeps the same character, draws nothing between idle changes, and turns amber with the
/// other surfaces when an approval waits.
@MainActor
@Suite("UI v2 - Presence", .serialized)
struct PresenceTests {
    private static let review = URL(fileURLWithPath: "/private/tmp/ivy-ui-review")
    private static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    // MARK: - Idle schedule

    @Test("idle draws only when its picture changes: paused between gestures, one wake-up brings the next gesture")
    func idleScheduleIsPausedBetweenGestures() throws {
        for seed in UInt64(0)..<16 {
            let schedule = CompanionFrameSchedule(mood: .idle, isMoving: false, motionReduced: false,
                                                  start: Self.start, idleSeed: seed)
            #expect(schedule.cadence == .onChange)
            let dates = Self.entries(schedule, seconds: 60)
            // Between two entries the picture holds (a change is drawn within one display frame; a change exactly on a
            // frame boundary can round to the next one), and every entry is a new picture (nothing is drawn twice).
            let late = CompanionFrameSchedule.changeResolution + 1e-5 // Date keeps about 1e-7 s here.
            for (earlier, later) in zip(dates, dates.dropFirst()) {
                let from = earlier.timeIntervalSince(Self.start), to = later.timeIntervalSince(Self.start)
                let shown = schedule.sample(from)
                var time = from + CompanionFrameSchedule.changeResolution
                while time < to - late {
                    #expect(schedule.sample(time) == shown, "seed \(seed): a change at \(time) was never drawn")
                    time += CompanionFrameSchedule.changeResolution
                }
                #expect(schedule.sample(to) != shown, "seed \(seed): \(to) redraws the same picture")
            }
            // Between the greeting and the gesture only the blink draws: two frames every 4.8 seconds.
            let gesture = try #require((12..<25).first { CompanionIdleMoment.sample(elapsed: Double($0), seed: seed) != nil })
            let quiet = dates.map { $0.timeIntervalSince(Self.start) }.filter { $0 > 1.85 && $0 < Double(gesture) }
            #expect(quiet.allSatisfy { [0, 1].contains(schedule.sample($0).frame) })
            #expect(quiet.count <= 2 * (gesture / 4 + 1), "seed \(seed): \(quiet.count) frames before the gesture")
            // The last quiet entry hands over to the gesture in one step.
            let handover = try #require(dates.first { $0.timeIntervalSince(Self.start) >= Double(gesture) - 1e-6 })
            let before = try #require(dates.last { $0 < handover })
            #expect(schedule.date(after: before) == handover)
            #expect(abs(handover.timeIntervalSince(Self.start) - Double(gesture)) <= CompanionFrameSchedule.changeResolution + 1e-9)
            #expect((16..<32).contains(schedule.sample(handover.timeIntervalSince(Self.start)).frame))
        }
    }

    @Test("a simulated idle minute draws a few dozen frames, not one every 0.12 s")
    func idleMinuteFrameBudget() {
        for seed in UInt64(0)..<64 {
            let idle = CompanionFrameSchedule(mood: .idle, isMoving: false, motionReduced: false, start: Self.start, idleSeed: seed)
            // Greeting 6, blinks 26, and at most one gesture (a blush is 13 frames, the phone and laptop 23 and 28).
            let frames = Self.entries(idle, seconds: 60).count
            #expect(frames >= 30 && frames <= 70, "seed \(seed): \(frames) frames in an idle minute (was 500)")
        }
        // The rest of the states: approval and error blink, voice and work keep moving, Reduce Motion is one frame.
        let approval = CompanionFrameSchedule(mood: .needsApproval, isMoving: false, motionReduced: false, start: Self.start, idleSeed: 0)
        #expect(approval.cadence == .onChange && Self.entries(approval, seconds: 60).count <= 26)
        let error = CompanionFrameSchedule(mood: .error("Offline"), isMoving: false, motionReduced: false, start: Self.start, idleSeed: 0)
        #expect(error.cadence == .onChange && Self.entries(error, seconds: 60).count <= 51)
        for mood in [CompanionMood.listening, .thinking, .speaking, .working(0.5)] {
            let schedule = CompanionFrameSchedule(mood: mood, isMoving: false, motionReduced: false, start: Self.start, idleSeed: 0)
            #expect(schedule.cadence == .continuous(0.12))
            #expect(schedule.date(after: Self.start) == Self.start.addingTimeInterval(0.12))
        }
        let dragged = CompanionFrameSchedule(mood: .idle, isMoving: true, motionReduced: false, start: Self.start, idleSeed: 0)
        #expect(dragged.cadence == .continuous(0.07))
        for schedule in [CompanionFrameSchedule(mood: .speaking, isMoving: true, motionReduced: true, start: Self.start, idleSeed: 0),
                         CompanionFrameSchedule(mood: .hidden, isMoving: false, motionReduced: false, start: Self.start, idleSeed: 0)] {
            #expect(schedule.cadence == .paused)
            #expect(Array(schedule.entries(from: Self.start, mode: .normal)) == [Self.start])
        }
        // A picture that never changes ends the timeline instead of searching forever.
        var still = CompanionFrameSchedule(mood: .hidden, isMoving: false, motionReduced: false, start: Self.start, idleSeed: 0)
        still.cadence = .onChange
        #expect(still.date(after: Self.start) == nil)
    }

    @Test("idle between gestures holds still: no breathing or sway, the gestures themselves unchanged")
    func idleHoldsStill() {
        for time in stride(from: 2.0, to: 11.9, by: 0.05) {
            let sample = CompanionAnimationSample.sample(mood: .idle, elapsed: time, level: 0, reduceMotion: false, idleSeed: 0)
            #expect(sample.verticalOffset == 0 && sample.rotationDegrees == 0 && sample.scale == 1)
        }
        for activity in CompanionIdleActivity.allCases {
            let moment = CompanionIdleMoment(activity: activity, elapsed: 0.5).animation
            #expect(moment.verticalOffset == (activity == .blush ? -4 : 0) && moment.scale == (activity == .blush ? 0.88 : 1))
        }
    }

    // MARK: - Approval state

    @Test("while an approval waits the pill says Needs approval in amber and the compact card has an amber edge")
    func amberApprovalState() async throws {
        #expect(CompanionView.statusTint(for: .needsApproval) == IvyTheme.attention)
        #expect(CompanionView.statusText(for: .needsApproval) == IvyTheme.attention)
        #expect(CompanionView.pillEdge(for: .needsApproval) == IvyTheme.attention)
        #expect(CompanionView.symbol(for: .needsApproval) == IvyTheme.attentionSymbol)
        #expect(CompanionView.approvalEdge == IvyTheme.attention)
        for mood in [CompanionMood.idle, .listening, .thinking, .speaking, .working(0.5)] {
            #expect(CompanionView.pillEdge(for: mood) != IvyTheme.attention && CompanionView.statusTint(for: mood) == IvyTheme.ivy)
        }
        #expect(CompanionView.statusTint(for: .error("x")) == IvyTheme.dangerRed)

        // The rendered panel: amber appears with the approval, and not while idle.
        for scheme in [ColorScheme.light, .dark] {
            let waiting = try await Self.render(Self.presentation(.needsApproval, approval: true), scheme: scheme)
            let idle = try await Self.render(Self.presentation(.idle), scheme: scheme)
            let amber = try await Self.drawn(IvyTheme.attention, scheme: scheme)
            let amberPixels = Self.count(amber, in: waiting)
            #expect(amberPixels > 400, "\(scheme): the card edge and pill must be amber, found \(amberPixels)")
            #expect(Self.count(amber, in: idle) < 20, "\(scheme): idle must not be amber")
        }
    }

    @Test("one pending approval lights all three surfaces at once, and clearing it clears all three")
    func approvalLightsEverySurface() async throws {
        let fixture = try PresenceFixture()
        try await Self.waitFor { fixture.panel.contentView is NSHostingView<CompanionView> } // made when idle Ivy appears
        let presentation = try #require((fixture.panel.contentView as? NSHostingView<CompanionView>)?.rootView.presentation)
        let request = ConfirmationRequest(toolName: "run_shell", title: "Run Shell Command",
                                          prompt: "Review this fixture.", detail: "Fixture only; no tool executes.")
        let wait = Task { await fixture.environment.brain.handleConfirmation(request) }
        try await Self.waitFor { presentation.approval?.id == request.id && presentation.mood == .needsApproval }
        // Presence: amber, with the compact card.
        #expect(fixture.panel.isVisible && fixture.panel.frame.size == CompanionView.panelSize(hasApproval: true))
        #expect(CompanionView.statusTint(for: presentation.mood) == IvyTheme.attention)
        // Activity: Now says an approval is waiting, in amber.
        let row = try #require(fixture.activity.approvalRow)
        #expect(row.title == "Approval waiting" && row.symbol == IvyTheme.attentionSymbol)
        #expect(ActivityRowView.iconColor(for: row) == IvyTheme.attention)
        let now = ActivityTimeline.groups(conversations: [], open: nil, run: nil, history: [], approval: row, query: "",
                                          showsArchived: false, hits: [], now: Date())
        #expect(now.first?.rows.first == row)
        // Summon: the same amber symbol, never the grey info icon.
        let line = SummonView(summon: fixture.summon).line
        #expect(line == .approval && line?.symbol == IvyTheme.attentionSymbol)

        fixture.environment.brain.respondToPendingConfirmation(id: request.id, approved: false)
        #expect(await wait.value == false)
        try await Self.waitFor { presentation.approval == nil && presentation.mood != .needsApproval }
        #expect(fixture.activity.approvalRow == nil && SummonView(summon: fixture.summon).line != .approval)
        await fixture.tearDown()
    }

    // MARK: - Polish

    @Test("timeline task icons: failed is red, stopped is grey, completed is Ivy green")
    func taskIconColours() {
        func row(_ outcome: TaskOutcome) -> ActivityRow {
            .task(TaskRun(plan: TaskPlan(goal: "Tidy Downloads", steps: []), phase: .finished(outcome), createdAt: Self.start))
        }
        // Fix pass B: errors take `danger` (contrast-safe red); system red is kept for destructive buttons only.
        #expect(ActivityRowView.iconColor(for: row(.failed)) == IvyTheme.danger)
        #expect(ActivityRowView.iconColor(for: row(.cancelled)) == .secondary)
        #expect(ActivityRowView.iconColor(for: row(.succeeded)) == IvyTheme.ivy)
        #expect(ActivityRowView.iconColor(for: .approval("Run a command", at: Self.start)) == IvyTheme.attention)
    }

    @Test("Summon's attach and mic icons read at 3:1 or more on the panel in light and dark")
    func summonIconContrast() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            for background in [IvyTheme.surface, IvyTheme.canvas] {
                let ratio = ThemeTokenTests.contrast(SummonView.controlColor, on: background, appearance: appearance)
                #expect(ratio >= 3, "\(name.rawValue): \(ratio)")
            }
        }
    }

    // MARK: - Renders

    @Test("Presence renders idle, listening, thinking, speaking, a caption and an approval in light and dark")
    func renders() async throws {
        try FileManager.default.createDirectory(at: Self.review, withIntermediateDirectories: true)
        let states: [(String, CompanionPresentation)] = [
            ("idle", Self.presentation(.idle)),
            ("listening", Self.presentation(.listening)),
            ("thinking", Self.presentation(.thinking)),
            ("speaking", Self.presentation(.speaking)),
            ("caption", Self.presentation(.speaking, caption: "Your 3 pm moved to 4. You have a clear hour after lunch.")),
            ("approval", Self.presentation(.needsApproval, approval: true)),
        ]
        for (name, presentation) in states {
            for scheme in [ColorScheme.light, .dark] {
                let png = try await Self.render(presentation, scheme: scheme).representation(using: .png, properties: [:])
                let data = try #require(png)
                #expect(data.count > 5_000)
                try data.write(to: Self.review.appendingPathComponent("presence-\(name)-\(scheme).png"))
            }
        }
    }

    // MARK: - Helpers

    private static func entries(_ schedule: CompanionFrameSchedule, seconds: TimeInterval) -> [Date] {
        let end = start.addingTimeInterval(seconds)
        return Array(schedule.entries(from: start, mode: .normal).prefix { $0 < end })
    }

    private static func presentation(_ mood: CompanionMood, caption: String = "", approval: Bool = false) -> CompanionPresentation {
        let presentation = CompanionPresentation()
        presentation.mood = mood
        presentation.caption = caption
        if approval {
            presentation.approval = CompanionApproval(request: ConfirmationRequest(
                toolName: "calendar", title: "Create Calendar Event", prompt: "Create the reviewed event?",
                detail: "Design review, Thursday 4–5 pm."), isLive: false)
        }
        return presentation
    }

    private static func render(_ presentation: CompanionPresentation, scheme: ColorScheme) async throws -> NSBitmapImageRep {
        let view = CompanionView(presentation: presentation, meter: AudioLevelMeter(), onOpen: {}, onEndVoice: {},
                                 onStopTask: {}, onHide: {}, motionDisabled: true)
        return try await render(view, size: CompanionView.panelSize(hasApproval: presentation.approval != nil), scheme: scheme)
    }

    private static func render<V: View>(_ view: V, size: CGSize, scheme: ColorScheme) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .background(IvyTheme.canvas).preferredColorScheme(scheme))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        host.appearance = window.appearance
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10_000, y: 0))
        window.orderFront(nil)
        defer { window.close() }
        host.frame = NSRect(origin: .zero, size: size)
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    /// A colour as this pipeline draws it (the capture is colour-managed), read from a rendered swatch.
    private static func drawn(_ color: Color, scheme: ColorScheme) async throws -> NSColor {
        let swatch = try await render(color, size: CGSize(width: 20, height: 20), scheme: scheme)
        return try #require(swatch.colorAt(x: swatch.pixelsWide / 2, y: swatch.pixelsHigh / 2))
    }

    /// Pixels within a small distance of `target`, sampling every other pixel.
    private static func count(_ target: NSColor, in bitmap: NSBitmapImageRep) -> Int {
        var matches = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                guard let pixel = bitmap.colorAt(x: x, y: y) else { continue }
                let distance = abs(pixel.redComponent - target.redComponent) + abs(pixel.greenComponent - target.greenComponent)
                    + abs(pixel.blueComponent - target.blueComponent)
                if distance < 0.06 { matches += 1 }
            }
        }
        return matches
    }

    private static func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(predicate())
    }
}

/// Presence, Activity and Summon over one environment. The companion's panel never appears on the desktop.
@MainActor
private struct PresenceFixture {
    let environment: IvyAppEnvironment
    let panel = PresenceTestPanel(contentRect: CGRect(origin: .zero, size: CompanionView.panelSize),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let companion: CompanionController
    let activity: ActivityModel
    let summon: SummonController
    let suite = "ivy-presence-" + UUID().uuidString
    let directory = URL(fileURLWithPath: "/private/tmp/ivy-presence-tests-" + UUID().uuidString)

    init() throws {
        _ = NSApplication.shared
        let defaults = try #require(scratchDefaults(suiteName: suite))
        environment = IvyAppEnvironment(settingsStore: PresenceSettingsStore(), credentials: FixedCredentialProvider([:]),
                                        conversationStore: FileConversationStore(directory: directory),
                                        geminiClient: PresenceOfflineClient()) { _, _ in
            GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(),
                                       audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
        }
        panel.isReleasedWhenClosed = false
        let panel = self.panel
        companion = CompanionController(environment: environment, panelFactory: { panel })
        activity = ActivityModel(environment: environment, defaults: defaults)
        summon = SummonController(environment: environment, activity: activity,
                                  screenFrame: { CGRect(x: -10_000, y: 0, width: 1_440, height: 900) })
    }

    func tearDown() async {
        summon.hide()
        panel.close()
        withExtendedLifetime(companion) {}
        await environment.shutdown()
        UserDefaults.standard.removePersistentDomain(forName: suite)
        if FileManager.default.fileExists(atPath: directory.path) {
            do { try FileManager.default.removeItem(at: directory) }
            catch { Issue.record("Could not remove the presence fixture: \(error)") }
        }
    }
}

@MainActor
private final class PresenceTestPanel: CompanionPanel {
    private var shown = false
    override var isVisible: Bool { shown }
    override func orderFrontRegardless() { shown = true }
    override func orderOut(_ sender: Any?) { shown = false }
}

private struct PresenceOfflineClient: GeminiClientProtocol {
    func generateContent(history: [ChatMessage], systemPrompt: String, apiKey: String) async throws -> String { "Offline fixture." }
}

private final class PresenceSettingsStore: SettingsStore, @unchecked Sendable {
    private let value = OSAllocatedUnfairLock(initialState: defaults)
    private static var defaults: IvySettings {
        var settings = IvySettings.defaults
        settings.onboardingCompleted = true
        return settings
    }
    func load() -> IvySettings { value.withLock { $0 } }
    func save(_ settings: IvySettings) throws { value.withLock { $0 = settings } }
}
