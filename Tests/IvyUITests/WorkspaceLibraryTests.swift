import Foundation
import Testing
@testable import Ivy
@testable import IvyCore

/// The Library merged into Activity's timeline; these keep its scope, search and report checks.
@MainActor
@Suite("Activity timeline")
struct WorkspaceLibraryTests {
    private let date = Date(timeIntervalSince1970: 1_790_920_800)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private func groups(_ conversations: [ConversationSummary], tasks: [TaskRun] = [], run: TaskRun? = nil,
                        open: ActivityRow? = nil, approval: ActivityRow? = nil, query: String = "",
                        archived: Bool = false, hits: [ConversationSearchResult] = []) -> [ActivityGroup] {
        ActivityTimeline.groups(conversations: conversations, open: open, run: run, history: tasks, approval: approval,
                                query: query, showsArchived: archived, hits: hits, now: date, calendar: calendar)
    }

    private func titles(_ groups: [ActivityGroup]) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: groups.map { ($0.title, $0.rows.map(\.title)) })
    }

    @Test("Now leads with the approval, the running task and the open conversation; nothing appears twice")
    func nowGroup() {
        let open = ConversationSummary(id: UUID(), title: "Open chat", updatedAt: date, messageCount: 2)
        let other = ConversationSummary(id: UUID(), title: "Earlier chat", updatedAt: date.addingTimeInterval(-60), messageCount: 2)
        let pinned = ConversationSummary(id: UUID(), title: "Pinned chat", updatedAt: date.addingTimeInterval(-86_400 * 3),
                                         messageCount: 1, isPinned: true)
        let running = TaskRun(plan: TaskPlan(goal: "Tidy Downloads", steps: []), phase: .running(stepID: "1"), createdAt: date)
        var finished = TaskRun(plan: TaskPlan(goal: "Review files", steps: []), phase: .finished(.succeeded), createdAt: date)
        finished.finishedAt = date.addingTimeInterval(-30)
        let approval = ActivityRow.approval("Run the requested command", at: date)
        let result = groups([open, other, pinned], tasks: [finished, finished], run: running,
                            open: .conversation(open), approval: approval)
        #expect(result.map(\.title) == ["Now", "Pinned", "Today"])
        #expect(result[0].rows.map(\.selection) == [.approval, .task(running.id), .conversation(open.id)])
        #expect(result[0].rows[0].needsAttention && result[0].rows[0].symbol == "exclamationmark.triangle.fill")
        #expect(titles(result)["Pinned"] == ["Pinned chat"])
        #expect(titles(result)["Today"] == ["Review files", "Earlier chat"], "tasks and chats mix by time; duplicates drop")
        let all = result.flatMap(\.rows).map(\.selection)
        #expect(Set(all).count == all.count)
        #expect(result[0].rows[2].symbol == "bubble.left" && result[1].rows[0].symbol == "pin")
        #expect(result[2].rows[0].symbol == TaskRunDisplay.symbol(.finished(.succeeded)))
        let quiet = groups([], open: nil)
        #expect(quiet.map(\.title) == ["Now"] && quiet[0].rows.isEmpty)
    }

    @Test("older items group by day: Yesterday, then dated headings with the year when it differs")
    func dayGroups() {
        let yesterday = ConversationSummary(id: UUID(), title: "Yesterday's", updatedAt: date.addingTimeInterval(-86_400), messageCount: 1)
        let lastWeek = ConversationSummary(id: UUID(), title: "Last week", updatedAt: date.addingTimeInterval(-86_400 * 6), messageCount: 1)
        let lastYear = ConversationSummary(id: UUID(), title: "Last year", updatedAt: date.addingTimeInterval(-86_400 * 400), messageCount: 1)
        let result = groups([lastYear, yesterday, lastWeek])
        #expect(result.map(\.title).dropFirst().first == "Yesterday")
        #expect(result.count == 4 && result.map(\.rows.count) == [0, 1, 1, 1])
        #expect(result[3].title.contains(String(calendar.component(.year, from: lastYear.updatedAt))))
        #expect(!result[2].title.contains(String(calendar.component(.year, from: date))))
    }

    @Test("archived conversations appear only through the archive filter, which hides Now, Pinned and tasks")
    func archiveFilter() {
        let active = ConversationSummary(id: UUID(), title: "Weekly notes", updatedAt: date, messageCount: 2, isPinned: true)
        let archived = ConversationSummary(id: UUID(), title: "Archived notes", updatedAt: date, messageCount: 1,
                                           isPinned: true, isArchived: true)
        let report = TaskRun(plan: TaskPlan(goal: "Review files", steps: []), phase: .finished(.succeeded), createdAt: date)
        let normal = groups([active, archived], tasks: [report])
        #expect(!normal.flatMap(\.rows).contains { $0.title == archived.title })
        let filtered = groups([active, archived], tasks: [report], archived: true)
        #expect(filtered.flatMap(\.rows).map(\.title) == [archived.title])
        #expect(!filtered.contains { $0.title == "Now" || $0.title == "Pinned" })
    }

    @Test("search uses the library's hits for conversations and task text for tasks, with snippets as subtitles")
    func search() {
        let budget = ConversationSummary(id: UUID(), title: "Budget", updatedAt: date, messageCount: 2, preview: "Weekly review")
        let agenda = ConversationSummary(id: UUID(), title: "Agenda", updatedAt: date, messageCount: 2, preview: "Meeting notes")
        var invoices = TaskRun(plan: TaskPlan(goal: "Review invoices", steps: []), phase: .finished(.succeeded), createdAt: date)
        invoices.report = "Three receipts were found."
        let running = TaskRun(plan: TaskPlan(goal: "Collect receipts", steps: []), phase: .running(stepID: "1"), createdAt: date)
        let hit = ConversationSearchResult(conversationID: budget.id, title: budget.title, messageID: nil,
                                           snippet: "…the receipts total…", updatedAt: date)
        let result = groups([budget, agenda], tasks: [invoices], run: running, approval: .approval("x", at: date),
                            query: "receipts", hits: [hit])
        let rows = result.flatMap(\.rows)
        #expect(Set(rows.map(\.title)) == ["Budget", "Review invoices", "Collect receipts"])
        #expect(rows.first { $0.title == "Budget" }?.subtitle == hit.snippet)
        #expect(!result.contains { $0.title == "Now" }, "search shows matches only")
        #expect(groups([budget], query: "missing").flatMap(\.rows).isEmpty)
    }

    @Test("task rows keep real outcomes, searchable report text, step progress and timestamps")
    func reportMetadata() {
        let phases: [TaskPhase] = [.planning, .awaitingApproval, .running(stepID: "1"), .paused(.budget("Time limit")),
                                  .finished(.succeeded), .finished(.failed), .finished(.cancelled)]
        for phase in phases {
            var run = TaskRun(plan: TaskPlan(goal: "Review invoices", steps: []), phase: phase, createdAt: date)
            #expect(!TaskRunDisplay.status(phase).isEmpty && !TaskRunDisplay.symbol(phase).isEmpty)
            #expect(TaskRunDisplay.matches(run, query: "review INVOICES"))
            #expect(!TaskRunDisplay.matches(run, query: "missing"))
            run.report = "Three receipts were found."
            run.finishedAt = date.addingTimeInterval(5)
            #expect(TaskRunDisplay.matches(run, query: "review receipts"))
            let row = ActivityRow.task(run)
            #expect(row.date == run.finishedAt && row.subtitle == TaskRunDisplay.status(phase))
        }
        var steps = (1...4).map { TaskStep(id: String($0), title: "Step \($0)", tool: "file_op") }
        steps[1].status = .running
        let running = TaskRun(plan: TaskPlan(goal: "Tidy", steps: steps), phase: .running(stepID: "2"), createdAt: date)
        #expect(ActivityRow.task(running).subtitle == "Running · step 2 of 4")
        let unreported = TaskRun(plan: TaskPlan(goal: "Stopped task", steps: []), phase: .finished(.cancelled), createdAt: date)
        #expect(ActivityRow.task(unreported).date == date)
        for pinned in [false, true] {
            let entry = ConversationSummary(id: UUID(), title: "Notes", updatedAt: date, messageCount: 1,
                                            isPinned: pinned, preview: "Saved text")
            let row = ActivityRow.conversation(entry)
            #expect(row.subtitle == "Saved text" && row.date == date && row.conversation == entry)
        }
    }

    @Test("only saved conversations and tasks round-trip through the stored selection")
    func savedSelection() {
        let id = UUID()
        for selection in [ActivitySelection.conversation(id), .task(id)] {
            #expect(selection.savedValue.flatMap(ActivitySelection.init(savedValue:)) == selection)
        }
        #expect(ActivitySelection.approval.savedValue == nil && ActivitySelection.newTask.savedValue == nil)
        for bad in ["", "conversation", "task:not-a-uuid", "folder:\(id)"] {
            #expect(ActivitySelection(savedValue: bad) == nil)
        }
    }
}
