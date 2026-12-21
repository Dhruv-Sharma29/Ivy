import AppKit
import SwiftUI
import Testing
import os
@testable import Ivy
@testable import IvyCore

/// UI v2 slice 5: Summon replaces the command bar. Offscreen, SwiftUI buttons have no AppKit view to click, so button
/// tests call the method the button calls; the text field is a real AppKit field and is typed into.
@MainActor
@Suite("UI v2 - Summon", .serialized)
struct SummonTests {
    private static let review = URL(fileURLWithPath: "/private/tmp/ivy-ui-review")
    /// A screen far left of every real display, so tests never flash a panel at the owner.
    private static let offscreen = CGRect(x: -10_000, y: 0, width: 1_440, height: 900)

    @Test("tapping the voice shortcut opens Summon and sends no audio and no request to Gemini")
    func tapOpensPanel() async throws {
        let fixture = try Fixture()
        let summon = fixture.summon
        #expect(!summon.isVisible)
        let live = fixture.environment.liveCoordinator
        await live.beginPushToTalk()
        try await waitFor { live.state == .listening }
        fixture.clock.advance(.milliseconds(120))
        await live.endPushToTalk()
        #expect(summon.isVisible)
        #expect(fixture.live.sentAudioChunks.isEmpty && fixture.live.audioInputEndCount == 0 && live.state == .idle)
        await fixture.tearDown()
    }

    @Test("a tap while a voice approval waits opens Summon pointing at it, and the approval still waits")
    func tapDuringVoiceApproval() async throws {
        let fixture = try Fixture()
        let live = fixture.environment.liveCoordinator
        await live.startSession()
        try await waitFor { live.state == .listening }
        let request = ConfirmationRequest(toolName: "run_shell", title: "Run a command", prompt: "Fixture only", detail: "date")
        let answer = Task { await live.handleConfirmation(request) }
        try await waitFor { live.pendingConfirmation?.id == request.id }
        await live.beginPushToTalk()
        fixture.clock.advance(.milliseconds(120))
        await live.endPushToTalk()
        #expect(fixture.summon.isVisible && SummonView(summon: fixture.summon).line == .approval)
        #expect(live.pendingConfirmation?.id == request.id && live.state == .toolConfirmation)
        live.respondToPendingConfirmation(id: request.id, approved: false)
        #expect(await answer.value == false)
        await fixture.tearDown()
    }

    @Test("a tap doesn't move Activity's selection; a hold past the tap window opens the voice conversation")
    func tapKeepsActivitySelection() async throws {
        let fixture = try Fixture()
        let live = fixture.environment.liveCoordinator
        let activity = fixture.activity
        activity.selection = .newTask
        let window = try await host(ActivityView(model: activity), size: NSSize(width: 900, height: 600))
        defer { window.close() }
        await live.beginPushToTalk()
        try await waitFor { live.state == .listening }
        try await Task.sleep(for: .milliseconds(50))
        fixture.clock.advance(.milliseconds(120))
        await live.endPushToTalk()
        try await Task.sleep(for: .milliseconds(50))
        #expect(activity.selection == .newTask && live.state == .idle, "a tap's brief connection moves nothing")
        fixture.summon.hide()

        await live.beginPushToTalk()
        try await waitFor { live.state == .listening }
        fixture.clock.advance(.milliseconds(400))
        let capture = try #require(live.audioCapture as? MockAudioCapture)
        capture.simulateAudioChunk(Data((0..<640).map { $0.isMultiple(of: 2) ? UInt8(0) : UInt8(64) }))
        try await waitFor { activity.selection == .conversation(fixture.environment.brain.conversationID) }
        await live.stopSession()
        await fixture.tearDown()
    }

    @Test("the panel's view doesn't keep Summon alive")
    func noRetainCycle() async throws {
        let fixture = try Fixture()
        weak var released: SummonController?
        do {
            let summon = SummonController(environment: fixture.environment, activity: fixture.activity,
                                          screenFrame: { Self.offscreen })
            summon.show()
            summon.hide()
            released = summon
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(released == nil)
        await fixture.tearDown()
    }

    @Test("the panel is a 560 pt non-activating panel without a minimize button, centred in the upper third")
    func panelShape() async throws {
        let fixture = try Fixture()
        fixture.summon.show()
        let panel = try #require(fixture.summon.panel)
        #expect(panel.styleMask.contains(.nonactivatingPanel) && !panel.styleMask.contains(.miniaturizable))
        #expect(panel.level == .floating && !panel.canBecomeMain && panel.canBecomeKey)
        #expect(panel.frame.width == SummonController.width)
        let screen = Self.offscreen
        #expect(abs(panel.frame.midX - screen.midX) <= 1)
        let origin = SummonController.origin(for: CGSize(width: 560, height: 60), in: screen)
        #expect(origin.x + 280 == screen.midX && origin.y + 30 == screen.maxY - screen.height / 6, "middle of the upper third")
        await fixture.tearDown()
    }

    @Test("Esc, clicking elsewhere and Ivy becoming inactive each hide the panel")
    func hiding() async throws {
        let fixture = try Fixture()
        let summon = fixture.summon
        summon.show()
        let panel = try #require(summon.panel)
        panel.cancelOperation(nil)
        #expect(!summon.isVisible, "Esc")
        summon.show()
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        #expect(!summon.isVisible, "Ivy became inactive")
        summon.show()
        summon.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        #expect(!summon.isVisible, "clicked elsewhere")
        await fixture.tearDown()
    }

    @Test("Return sends through the brain, shortcuts expand there, and the reply line opens its conversation")
    func returnSends() async throws {
        let fixture = try Fixture()
        try fixture.environment.personalization.addShortcut(trigger: "/standup", prompt: "Summarise my day.")
        let summon = fixture.summon
        let window = try await host(SummonView(summon: summon), size: NSSize(width: 560, height: 120))
        try type("/standup for the team", in: window)
        let brain = fixture.environment.brain
        try await waitFor { brain.messages.contains { $0.role == .model } }
        window.close()
        #expect(brain.messages.first { $0.role == .user }?.text == "Summarise my day.\n\nfor the team")
        #expect(fixture.client.asked == ["Summarise my day.\n\nfor the team"])
        #expect(summon.session.text.isEmpty)
        #expect(SummonView(summon: summon).line == .reply(SummonClient.reply))

        summon.show()
        summon.openReply()
        #expect(!summon.isVisible && fixture.opened.value == 1)
        #expect(fixture.activity.selection == .conversation(brain.conversationID))
        await fixture.tearDown()
    }

    @Test("/agent starts a task and opens Activity on it; its plan approval stays in Activity")
    func agentOpensTask() async throws {
        let fixture = try Fixture()
        let summon = fixture.summon
        summon.session.text = "/agent tidy my downloads"
        await summon.send()
        let run = try #require(fixture.environment.tasks.run)
        #expect(run.phase == .awaitingApproval && fixture.activity.selection == .task(run.id) && fixture.opened.value == 1)
        #expect(SummonView(summon: summon).line == .approval)
        await fixture.tearDown()
    }

    @Test("Attach screen is screen help: front window, question pre-filled, nothing sent, excluded apps refused")
    func attachScreen() async throws {
        let fixture = try Fixture()
        let summon = fixture.summon
        let tray = fixture.environment.attachments
        #expect(summon.canAttachScreen)
        await summon.attachScreen()
        #expect(fixture.capturer.targets == [.frontWindow] && tray.attachments.count == 1)
        #expect(summon.session.text == "What am I looking at?" && tray.suggestedPrompt == nil)
        #expect(fixture.environment.brain.messages.isEmpty, "nothing is sent until Return")

        // A draft is kept; the question is only a suggestion.
        tray.clear()
        summon.session.text = "Keep my draft"
        await summon.attachScreen()
        #expect(summon.session.text == "Keep my draft" && tray.attachments.count == 1)

        // A password manager in front: refused before anything is captured.
        tray.clear()
        fixture.capturer.front = "1Password"
        await summon.attachScreen()
        #expect(tray.attachments.isEmpty && fixture.capturer.targets.count == 2)
        #expect(tray.lastError?.contains("1Password") == true)
        await fixture.tearDown()
    }

    @Test("a pending approval shows one line that opens Activity; the panel never answers it")
    func approvalLine() async throws {
        let fixture = try Fixture()
        let summon = fixture.summon
        let brain = fixture.environment.brain
        let turn = Task { await brain.send("Run the shell fixture") }
        try await waitFor { brain.pendingConfirmation != nil }
        let request = try #require(brain.pendingConfirmation)
        #expect(SummonView(summon: summon).line == .approval)
        #expect(!summon.canAttachScreen)
        let window = try await host(SummonView(summon: summon), size: NSSize(width: 560, height: 120))
        window.close()
        #expect(brain.pendingConfirmation?.id == request.id, "showing Summon never answers an approval")
        summon.show()
        summon.openApproval()
        #expect(!summon.isVisible && fixture.opened.value == 1 && fixture.activity.selection == .approval)
        #expect(brain.pendingConfirmation?.id == request.id)
        brain.respondToPendingConfirmation(id: request.id, approved: false)
        await turn.value
        await fixture.tearDown()
    }

    @Test("the mic starts a voice session and ends it; typing waits until voice ends")
    func mic() async throws {
        let fixture = try Fixture()
        let summon = fixture.summon
        let live = fixture.environment.liveCoordinator
        await summon.toggleVoice()
        #expect(live.state.isLive)
        summon.session.text = "Keep this"
        await summon.send()
        #expect(summon.session.text == "Keep this" && fixture.environment.brain.messages.isEmpty)
        #expect(SummonView(summon: summon).line == .notice("End voice before sending a typed request."))
        await summon.toggleVoice()
        #expect(!live.state.isLive)
        await fixture.tearDown()
    }

    @Test("the menu shows the voice shortcut the owner chose")
    func menuHint() {
        #expect(PushToTalkShortcut.controlOptionSpace.menuModifiers == [.control, .option])
        #expect(PushToTalkShortcut.controlOptionCommandSpace.menuModifiers == [.control, .option, .command])
    }

    @Test("Summon renders empty, typing, with a reply and with an approval waiting, in light and dark")
    func renders() async throws {
        try FileManager.default.createDirectory(at: Self.review, withIntermediateDirectories: true)
        let fixture = try Fixture()
        let summon = fixture.summon
        let brain = fixture.environment.brain
        func render(_ state: String) async throws {
            for scheme in [ColorScheme.light, .dark] {
                try await snapshot(SummonView(summon: summon), scheme: scheme,
                                   url: Self.review.appendingPathComponent("summon-\(state)-\(scheme).png"))
            }
        }
        #expect(SummonView(summon: summon).line == nil)
        try await render("empty")
        summon.session.text = "What's on my calendar this afternoon?"
        try await render("typing")
        await summon.send()
        #expect(SummonView(summon: summon).line == .reply(SummonClient.reply))
        try await render("reply")
        let turn = Task { await brain.send("Run the shell fixture") }
        try await waitFor { brain.pendingConfirmation != nil }
        try await render("approval")
        brain.denyPendingConfirmation()
        await turn.value
        await fixture.tearDown()
    }

    // MARK: - Helpers

    private func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(predicate())
    }

    /// Types into the AppKit field SwiftUI made for the `TextField` and presses Return.
    private func type(_ text: String, in window: NSWindow) throws {
        func fields(_ view: NSView) -> [NSTextField] {
            [(view as? NSTextField)].compactMap { $0 }.filter(\.isEditable) + view.subviews.flatMap(fields)
        }
        let content = try #require(window.contentView)
        let field = try #require(fields(content).first { $0.placeholderString == "Ask Ivy" })
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        field.sendAction(field.action, to: field.target)
    }

    private func host<V: View>(_ view: V, size: NSSize, scheme: ColorScheme = .light) async throws -> NSWindow {
        // Glass draws in its own layer, which an offscreen capture skips; the opaque surface is what Reduce
        // Transparency shows.
        let host = NSHostingView(rootView: view.environment(\.ivyOpaqueSurfaces, true).padding(20)
            .frame(width: size.width + 40, height: size.height, alignment: .top)
            .background(IvyTheme.canvas).preferredColorScheme(scheme))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: size.width + 40, height: size.height)),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        host.appearance = window.appearance
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10_000, y: 0))
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        return window
    }

    private func snapshot<V: View>(_ view: V, scheme: ColorScheme, url: URL) async throws {
        let window = try await host(view, size: NSSize(width: 560, height: 140), scheme: scheme)
        defer { window.close() }
        let content = try #require(window.contentView)
        window.displayIfNeeded()
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(png.count > 5_000, "a rendered panel must contain real interface content")
        try png.write(to: url)
    }
}

/// One environment with a tap-aware voice shortcut, a scripted model and a fake screen. Nothing leaves the test.
@MainActor
private struct Fixture {
    let environment: IvyAppEnvironment
    let summon: SummonController
    let activity: ActivityModel
    let client = SummonClient()
    let capturer = SummonCapturer()
    let live = MockGeminiLiveSession()
    let clock = SummonClock()
    let opened = SummonCounter()
    let suite = "ivy-summon-" + UUID().uuidString

    init() throws {
        _ = NSApplication.shared
        let defaults = try #require(scratchDefaults(suiteName: suite))
        let (live, clock) = (self.live, self.clock)
        environment = IvyAppEnvironment(settingsStore: SummonSettingsStore(), credentials: FixedCredentialProvider([.geminiAPIKey: "fixture"]),
                                        conversationStore: TemporaryConversationStore(), geminiClient: client,
                                        screenCapturer: capturer, visionPipeline: VisionPipeline(recognizer: SummonNoText()),
                                        taskPlanner: SummonPlanner()) { _, _ in
            GeminiLiveVoiceCoordinator(session: live, audioCapture: MockAudioCapture(), audioPlayer: MockLiveAudioPlayer(),
                                       wakeWordDetector: MockWakeWordDetector(), pushToTalkTap: .summon,
                                       pushToTalkNow: { clock.now })
        }
        let opened = self.opened
        activity = ActivityModel(environment: environment, defaults: defaults, onShow: { opened.increment() })
        summon = SummonController(environment: environment, activity: activity, screenFrame: { CGRect(x: -10_000, y: 0, width: 1_440, height: 900) })
    }

    func tearDown() async {
        summon.hide()
        await environment.shutdown()
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
}

/// Replies in one long line; "shell" in the first request proposes a shell command, which needs approval.
private final class SummonClient: GeminiClientProtocol, Sendable {
    static let reply = "Three meetings this afternoon, and the design review moved to 4 pm, so you have a clear hour after lunch."
    private let state = OSAllocatedUnfairLock(initialState: (asked: [String](), proposed: false))
    var asked: [String] { state.withLock { $0.asked } }

    func generateContent(history: [ChatMessage], systemPrompt: String, apiKey: String) async throws -> String { Self.reply }

    func generateContent(history: [ChatMessage], systemPrompt: String,
                         tools: [ToolDeclarationWrapper]?, apiKey: String) async throws -> ModelTurnResponse {
        let question = history.last { $0.role == .user }?.text ?? ""
        let propose = state.withLock { s -> Bool in
            guard !s.proposed else { return false }
            s.asked.append(question)
            s.proposed = question.contains("shell")
            return s.proposed
        }
        return propose
            ? ModelTurnResponse(functionCalls: [FunctionCall(name: "run_shell", args: ["command": .string("echo fixture")])])
            : ModelTurnResponse(text: Self.reply)
    }
}

private final class SummonCapturer: ScreenContextCapturing, Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (front: "Xcode", targets: [CaptureTarget]()))
    var front: String {
        get { state.withLock { $0.front } }
        set { state.withLock { $0.front = newValue } }
    }
    var targets: [CaptureTarget] { state.withLock { $0.targets } }
    func frontmostOtherApp() async -> String? { front }
    func capture(_ target: CaptureTarget) async throws -> CapturedScreen {
        let app = state.withLock { s -> String in
            s.targets.append(target)
            return s.front
        }
        let context = try #require(ImageProcessing.rgbContext(width: 320, height: 200))
        context.setFillColor(CGColor(gray: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
        return CapturedScreen(png: try ImageProcessing.jpeg(try #require(context.makeImage())), app: app)
    }
}

private struct SummonNoText: TextRecognizing {
    func recognize(_ image: Data) async throws -> [RecognizedText] { [] }
}

/// Proposes a plan only; the tests never approve it.
private struct SummonPlanner: TaskPlanning {
    func plan(goal: String, context: String, tools: [FunctionDeclaration]) async throws -> String {
        #"{"steps":[{"id":"1","title":"List the downloads folder","tool":"run_shell","arguments":{"command":"echo fixture"}}]}"#
    }
}

private final class SummonClock: Sendable {
    private let start = ContinuousClock.now
    private let offset = OSAllocatedUnfairLock(initialState: Duration.zero)
    var now: ContinuousClock.Instant { start + offset.withLock { $0 } }
    func advance(_ duration: Duration) { offset.withLock { $0 += duration } }
}

private final class SummonCounter: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}

private final class SummonSettingsStore: SettingsStore, Sendable {
    private let value = OSAllocatedUnfairLock(initialState: {
        var settings = IvySettings.defaults
        settings.onboardingCompleted = true
        return settings
    }())
    func load() -> IvySettings { value.withLock { $0 } }
    func save(_ settings: IvySettings) throws { value.withLock { $0 = settings } }
}
