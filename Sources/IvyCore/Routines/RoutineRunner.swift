import Foundation
import Combine

/// Runs a routine's fixed steps and keeps its history. `ProactiveEngine` decides *when* (master switch, quiet
/// hours, time, weekdays, once a day); this decides *what*. Every tool call goes through a `ToolDispatcher` with an
/// `UnattendedSafetyGate` and permissions that are only read, never requested: no card, no grant, no system prompt.
@MainActor
public final class RoutineRunner: ObservableObject {
    @Published public private(set) var routines: [Routine] = []
    /// Risky calls queued while the owner was away ("Waiting for you").
    @Published public private(set) var approvals: [QueuedApproval] = []
    @Published public private(set) var notice: String?
    @Published public private(set) var runningID: UUID?

    /// True from a Review click until its card is answered; another Review waits.
    @Published public private(set) var isReviewing = false

    /// Tasks waiting on the owner, one line each (set by the app).
    public var pendingTasks: () -> [String] = { [] }
    /// Chat's confirmation path with no trust store (the app builds it): Review always shows the usual card, never
    /// with grant buttons, and never uses a grant. Nil (tests, temporary graphs) means Review does nothing.
    public var reviewDispatcher: ToolDispatcher?
    /// True while chat is busy, a card is open or a task is running: a Review card would interfere, so it waits.
    public var isBusy: () -> Bool = { false }
    /// Whether the card that just closed was answered by the owner (false: cancelled, paused or replaced).
    public var cardAnsweredByOwner: () -> Bool = { true }
    /// After a reviewed call finished (or was declined on its card).
    public var onReviewed: ((FunctionCall, FunctionResponse) -> Void)?

    let store: RoutineStore
    private let signals: ProactiveSignals
    private let settings: () -> IvySettings
    private let tools: ToolRegistry?
    private let permissions: StatusOnlyPermissions

    /// `tools` is where `remindersDue` finds the `reminders` tool (the app passes a registry holding only that); nil
    /// means the step fails.
    public init(store: RoutineStore = RoutineStore(), signals: ProactiveSignals, settings: @escaping () -> IvySettings,
                tools: ToolRegistry? = nil, permissions: PermissionManaging = SystemPermissionManager()) {
        self.store = store
        self.signals = signals
        self.settings = settings
        self.tools = tools
        self.permissions = StatusOnlyPermissions(permissions)
        refresh()
    }

    func seed(_ routines: [Routine]) {
        store.seed(routines)
        refresh()
    }

    func markRan(_ id: UUID, day: String) {
        store.markRan(id, day: day)
        refresh()
    }

    func due(at date: Date, calendar: Calendar) -> [Routine] {
        routines.filter { $0.isDue(at: date, calendar: calendar) }
    }

    // MARK: - Owner actions

    /// Settings edits: on/off, time, days, steps.
    public func update(_ routine: Routine) {
        store.update(routine)
        refresh()
    }

    /// "Stop these" on the notification.
    public func setEnabled(_ id: UUID, _ isEnabled: Bool) {
        guard var routine = routines.first(where: { $0.id == id }) else { return }
        routine.isEnabled = isEnabled
        update(routine)
    }

    /// Review's dispatcher: chat's card (same confirmation provider, policy, registry and permissions) but no trust
    /// store, so it always asks, never offers grant buttons, and never uses or creates a grant. Its calls show in
    /// chat's activity feed. Nil when chat has no interactive gate.
    public static func reviewDispatcher(from chat: ToolDispatcher) -> ToolDispatcher? {
        guard let gate = chat.safetyGate as? InteractiveSafetyGate else { return nil }
        let review = ToolDispatcher(registry: chat.registry, safetyGate: InteractiveSafetyGate(
            confirmationProvider: gate.confirmationProvider, policy: gate.policy, trust: nil), permissions: chat.permissions)
        review.activity.destination = chat.activity
        return review
    }

    /// The card the owner would see, rebuilt from the tool and arguments (stored text is never shown).
    public func card(for approval: QueuedApproval) -> ConfirmationRequest? {
        guard let tool = tools?.tool(named: approval.toolName) else { return nil }
        return InteractiveSafetyGate.confirmationRequest(tool: tool, call: FunctionCall(name: approval.toolName, args: approval.arguments))
    }

    /// Sends exactly the queued call through the review dispatcher, so the owner gets the usual card. The approval
    /// leaves the list first; it comes back if the card closes without the owner's answer.
    @discardableResult
    public func review(_ id: UUID) async -> FunctionResponse? {
        guard let dispatcher = reviewDispatcher, !isReviewing, !isBusy(), store.approvals.contains(where: { $0.id == id }) else { return nil }
        isReviewing = true
        defer {
            isReviewing = false
            refresh()
        }
        guard let approval = store.takeApproval(id) else { return nil }
        refresh()
        let call = FunctionCall(name: approval.toolName, args: approval.arguments)
        guard RoutineStore.isReviewable(call.name) else {
            // Mirrors chat: desktop actions and tools tasks may not call are never sent from here.
            print("[ROUTINE] review_refused reason=forbidden_tool approval=\(approval.id)")
            let refused = FunctionResponse(name: call.name, response: [
                "error": AnyCodable("Routines can't ask for this action. Nothing was done."), "success": AnyCodable(false)])
            onReviewed?(call, refused)
            return refused
        }
        print("[ROUTINE] review approval=\(approval.id) routine=\(approval.routineID) tool=\(approval.toolName)")
        let response = await dispatcher.dispatch(call)
        if response.response["rejected"]?.boolValue == true, !cardAnsweredByOwner() {
            store.queue(approval)
            print("[ROUTINE] requeued reason=card_not_answered approval=\(approval.id)")
        }
        onReviewed?(call, response)
        return response
    }

    public func dismiss(_ id: UUID) {
        guard let approval = store.takeApproval(id) else { return }
        print("[ROUTINE] dismissed approval=\(approval.id) routine=\(approval.routineID)")
        refresh()
    }

    public func dismissNotice() {
        store.dismissNotice()
        refresh()
    }

    // MARK: - Running

    static let nothingToday = "Nothing scheduled for today."

    /// Runs the steps and hands `deliver` the collected lines twice: tagged as untrusted data for the model, and plain
    /// for the fallback (both without links). `deliver` words and shows it and says whether it was shown. Only a
    /// scheduled run, or a "Run now" at or after the routine's time, marks the day as run.
    func run(_ id: UUID, at date: Date, calendar: Calendar, marksDay: Bool, ivyReminders: [String], heldNotifications: Int,
             deliver: (_ forModel: String, _ plain: String) async -> Bool) async {
        guard runningID == nil, let routine = routines.first(where: { $0.id == id }) else { return }
        runningID = id
        defer {
            runningID = nil
            refresh()
        }
        if marksDay { store.markRan(id, day: Routine.dayKey(date, calendar)) }
        print("[ROUTINE] run_started routine=\(id) steps=\(routine.steps.count) scheduled=\(marksDay)")
        var lines: [String] = []
        var results: [RoutineRun.StepResult] = []
        for step in routine.steps {
            let (text, outcome) = await perform(step, routineID: id, at: date, calendar: calendar,
                                                ivyReminders: ivyReminders, heldNotifications: heldNotifications)
            lines += text.map { Self.clean($0) }.filter { !$0.isEmpty }
            results.append(RoutineRun.StepResult(step: step, outcome: outcome))
        }
        let delivered = await deliver(lines.isEmpty ? Self.nothingToday : lines.map(Self.tagged).joined(separator: "\n"),
                                      lines.isEmpty ? Self.nothingToday : lines.joined(separator: "\n"))
        store.record(RoutineRun(date: date, steps: results, delivered: delivered), for: id)
        print("[ROUTINE] run_finished routine=\(id) delivered=\(delivered) "
              + results.map { "\($0.step.rawValue)=\(Self.code($0.outcome))" }.joined(separator: " "))
    }

    private func perform(_ step: RoutineStep, routineID: UUID, at date: Date, calendar: Calendar,
                         ivyReminders: [String], heldNotifications: Int) async -> ([String], RoutineRun.Outcome) {
        switch step {
        case .calendarToday:
            let settings = settings()
            guard settings.proactiveCalendar else { return ([], .failed("Calendar heads-ups are off in Proactive settings.")) }
            let names = Set(settings.headsUpCalendars.map { $0.lowercased() })
            guard !names.isEmpty else { return ([], .failed("No calendars are chosen in Proactive settings.")) }
            guard permissions.status(for: .calendar) == .authorized else {
                return ([], .failed("Calendar access is off for Ivy (System Settings › Privacy & Security › Calendars)."))
            }
            let events = signals.events(from: date, to: Routine.endOfDay(date, calendar)).filter { names.contains($0.calendar.lowercased()) }
            return (events.prefix(10).map {
                "\($0.start.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: calendar.timeZone))) — \($0.title)"
            }, .ok)

        case .remindersDue:
            guard let tools, tools.hasTool(named: "reminders") else { return ([], .failed("Reminders aren't available.")) }
            let dispatcher = ToolDispatcher(registry: tools, safetyGate: UnattendedSafetyGate(store: store, routineID: routineID, now: { date }),
                                            permissions: permissions)
            let response = await dispatcher.dispatch(FunctionCall(name: "reminders", args: ["action": AnyCodable("list"), "due": AnyCodable("today")]))
            if response.response["success"]?.boolValue == true {
                // Only a list with reminders in it carries a summary; "none due" adds no line.
                guard response.response["summary"] != nil else { return ([], .ok) }
                let found = (response.response["result"]?.stringValue ?? "").components(separatedBy: .newlines)
                return (found.map { "Reminder: \($0)" }, .ok)
            }
            let error = response.response["error"]?.stringValue
            if error == UnattendedSafetyGate.queuedReason { return ([], .queued) }
            return ([], .failed(error ?? "The reminders list failed."))

        case .pending:
            var lines = ivyReminders
            let queued = store.approvals
            if !queued.isEmpty {
                lines.append("\(queued.count) action(s) are waiting for your approval: "
                             + queued.prefix(5).map { card(for: $0)?.title ?? $0.toolName }.joined(separator: "; "))
            }
            lines += pendingTasks()
            if heldNotifications > 0 { lines.append("\(heldNotifications) notification(s) were held for you.") }
            return (lines, .ok)
        }
    }

    // MARK: - Untrusted text

    /// Titles come from the owner's apps and can say anything: links and markdown links are removed before they reach
    /// the model or a notification, and the text is kept on one line. Also cleans `mail_inbox`'s answer, off the main actor.
    nonisolated static func clean(_ text: String) -> String {
        UntrustedPageSecurity.singleLine(text)
            .replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b([a-z][a-z0-9+.-]*://|www\.)\S*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// `clean` for each line of a multi-line text (the briefing as shown and stored).
    nonisolated static func clean(multiline text: String) -> String {
        text.components(separatedBy: .newlines).map { clean($0) }.joined(separator: "\n")
    }

    /// One line of data for the model: fenced as untrusted, and unable to close the fence or fake Ivy's own markers.
    static func tagged(_ line: String) -> String {
        UntrustedPageSecurity.untrusted(SystemPromptBuilder.defused(line))
    }

    /// The `pending` step's line for a task waiting on the owner; nothing for one that is running or finished.
    public static func waiting(_ run: TaskRun?) -> [String] {
        switch run?.phase {
        case .awaitingApproval?: return ["A task's plan is waiting for your approval: \(run?.goal ?? "")"]
        case .paused?: return ["A task is paused until you choose what to do: \(run?.goal ?? "")"]
        default: return []
        }
    }

    /// Reason codes for the log: never step content.
    private static func code(_ outcome: RoutineRun.Outcome) -> String {
        switch outcome {
        case .ok: return "ok"
        case .failed: return "failed"
        case .queued: return "queued"
        }
    }

    private func refresh() {
        let state = store.state
        if routines != state.routines { routines = state.routines }
        if approvals != state.approvals { approvals = state.approvals }
        let notice = store.notice
        if self.notice != notice { self.notice = notice }
    }
}
