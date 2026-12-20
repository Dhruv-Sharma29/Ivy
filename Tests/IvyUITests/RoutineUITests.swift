import AppKit
import SwiftUI
import Testing
import os
@testable import Ivy
@testable import IvyCore

@MainActor
@Suite("D2 - Routines UI and wiring", .serialized)
struct RoutineUITests {
    private func host<V: View>(_ view: V, size: NSSize) async throws -> NSWindow {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10000, y: 0))
        window.orderFront(nil)
        host.frame = NSRect(origin: .zero, size: size)
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        return window
    }

    private func waitFor(_ predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while !predicate(), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(1)) } catch { return predicate() }
        }
        return predicate()
    }

    private func createApproval(_ title: String) -> QueuedApproval {
        QueuedApproval(toolName: "reminders", arguments: ["action": AnyCodable("create"), "title": AnyCodable(title)],
                       routineID: Routine.morningBriefingID, queuedAt: Date())
    }

    @Test("the section shows the routine, its last runs and what's waiting; showing it runs and changes nothing")
    func section() async throws {
        let store = RoutineStore()
        var routine = Routine.morningBriefing(settings: { var s = IvySettings.defaults; s.proactiveBriefing = true; return s }(), lastRunDay: nil)
        routine.weekdays = [2]
        store.seed([routine])
        let run = RoutineRun(date: Date(timeIntervalSince1970: 0), steps: [
            .init(step: .calendarToday, outcome: .ok), .init(step: .remindersDue, outcome: .failed("Reminders access is off.")),
            .init(step: .pending, outcome: .queued)], delivered: false)
        store.record(run, for: Routine.morningBriefingID)
        store.queue(createApproval("Pay rent"))
        store.queue(QueuedApproval(toolName: "unknown_tool", arguments: [:], routineID: Routine.morningBriefingID, queuedAt: Date()))
        let runner = RoutineRunner(store: store, signals: NoProactiveSignals(), settings: { .defaults },
                                   tools: ToolRegistry(tools: [RemindersTool()]))
        var ran: [UUID] = []
        let window = try await host(RoutineSection(routines: runner) { ran.append($0) }.padding(), size: NSSize(width: 600, height: 560))
        window.close()
        #expect(ran.isEmpty && runner.approvals.count == 2 && runner.routines[0].history == [run])

        let text = RoutineSection.describe(run)
        #expect(text.contains("not shown") && text.contains("Today's calendar ok"))
        #expect(text.contains("Reminders due failed (Reminders access is off.)") && text.contains("Waiting for you queued for you"))
        #expect(RoutineSection.shortDay(1) == Calendar.current.veryShortWeekdaySymbols[0])
    }

    @Test("a briefing in the chat is plain text; a reply is not")
    func briefingRow() async throws {
        let voice = VoicePlaybackManager(credentials: FixedCredentialProvider([:]))
        for proactive in [true, false] {
            let message = ChatMessage(role: .model, text: "[Details](https://x.example) **bold**", isProactive: proactive)
            let window = try await host(MessageRowView(message: message, voiceManager: voice), size: NSSize(width: 500, height: 160))
            window.close()
        }
    }

    @Test("the app wires routines to a reminders-only registry and chat's card with no trust; Review shows a card without grant buttons, even with a grant")
    func environmentWiring() async throws {
        _ = NSApplication.shared
        var settings = IvySettings.defaults
        settings.restoreLastConversation = false
        settings.pushToTalkEnabled = false
        settings.screenHelpHotkeyEnabled = false
        settings.commandBarHotkeyEnabled = false
        settings.onboardingCompleted = true
        settings.proactiveBriefing = true
        let trust = TrustStore()
        // A fake Reminders backend: even if the card were wrongly skipped, nothing reaches the real Reminders app.
        let reminders = NoRealReminders()
        let category = try #require(TrustPolicy.grantableCategory(tool: "reminders", arguments: ["action": AnyCodable("create")]))
        let grant = try #require(trust.grant(category, level: .always, source: UUID()))
        let environment = IvyAppEnvironment(settingsStore: TemporarySettingsStore(settings), credentials: FixedCredentialProvider([:]),
            conversationStore: TemporaryConversationStore(), routineStore: RoutineStore(), remindersExecutor: reminders, trust: trust) { _, _ in
                GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(),
                                           audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
            }
        let routines = environment.proactive.routines
        let review = try #require(routines.reviewDispatcher)
        #expect(review !== environment.brain.toolDispatcher)
        #expect((review.safetyGate as? InteractiveSafetyGate)?.trust == nil)
        #expect(review.registry === environment.brain.toolDispatcher.registry)
        #expect(routines.card(for: createApproval("x"))?.title == "Create Reminder", "the routine registry has reminders")
        #expect(routines.card(for: QueuedApproval(toolName: "run_shell", arguments: [:], routineID: UUID(), queuedAt: Date())) == nil,
                "and nothing else")
        #expect(routines.isBusy() == false && routines.pendingTasks().isEmpty)
        #expect(routines.routines.first?.isEnabled == true)

        // Review: the card shows, with no grant buttons, and the grant is not used. The owner says no.
        let pay = createApproval("Pay rent")
        routines.store.queue(pay)
        let reviewing = Task { await routines.review(pay.id) }
        #expect(await waitFor { environment.brain.pendingConfirmation != nil })
        let card = try #require(environment.brain.pendingConfirmation)
        #expect(card.title == "Create Reminder" && card.trustCategory == nil)
        #expect(routines.isBusy() && routines.isReviewing)
        environment.brain.respondToPendingConfirmation(id: card.id, decision: .deny)
        _ = await reviewing.value
        #expect(reminders.created.isEmpty, "the owner's No runs nothing")
        #expect(trust.grants == [grant], "no grant used or created")
        #expect(routines.approvals.isEmpty, "the owner's No removes it")

        // A card closed without the owner's answer (Stop, quit, another card) puts the item back.
        let call = createApproval("Call mum")
        routines.store.queue(call)
        let cancelled = Task { await routines.review(call.id) }
        #expect(await waitFor { environment.brain.pendingConfirmation != nil })
        environment.brain.denyPendingConfirmation()
        _ = await cancelled.value
        #expect(routines.approvals.map(\.id) == [call.id])
        routines.dismiss(call.id)

        let notes = environment.brain.toolNotes.count
        routines.onReviewed?(FunctionCall(name: "reminders"), FunctionResponse(name: "reminders", response: ["success": AnyCodable(false)]))
        #expect(environment.brain.toolNotes.count == notes + 1)

        environment.proactive.handle(.stop, triggerID: nil, kind: .briefing, body: "Your day")
        #expect(routines.routines.first?.isEnabled == false)
        #expect(environment.settings.settings.proactiveBriefing == true, "the old key is left alone")
        await environment.shutdown()
    }
}

/// Records creates instead of touching the real Reminders app.
private final class NoRealReminders: RemindersExecuting, Sendable {
    private let made = OSAllocatedUnfairLock(initialState: [String]())
    var created: [String] { made.withLock { $0 } }
    func incomplete() async throws -> [ReminderItem] { [] }
    func create(title: String, due: Date?) async throws -> String { made.withLock { $0.append(title) }; return "Inbox" }
    func complete(title: String) async throws -> Bool { true }
}
