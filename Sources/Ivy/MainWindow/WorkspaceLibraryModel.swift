import Foundation
import IvyCore

/// What the Activity sidebar has selected. Only saved items survive a relaunch.
enum ActivitySelection: Hashable {
    /// The "Approval waiting" row; the detail shows whatever the approval belongs to.
    case approval
    /// A task being drafted that has no run yet.
    case newTask
    case conversation(UUID)
    case task(UUID)

    var savedValue: String? {
        switch self {
        case .conversation(let id): "conversation:\(id.uuidString)"
        case .task(let id): "task:\(id.uuidString)"
        case .approval, .newTask: nil
        }
    }

    init?(savedValue: String) {
        let parts = savedValue.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let id = UUID(uuidString: parts[1]) else { return nil }
        switch parts[0] {
        case "conversation": self = .conversation(id)
        case "task": self = .task(id)
        default: return nil
        }
    }
}

/// What the detail pane shows. `home` is the empty state: nothing is selected.
enum ActivityDetail: Equatable {
    case home, chat, tasks
}

/// One row of the Activity timeline: a conversation, a task, or the approval waiting for the owner.
struct ActivityRow: Identifiable, Equatable {
    let selection: ActivitySelection
    let title: String
    let subtitle: String
    let symbol: String
    let date: Date
    var conversation: ConversationSummary?
    var task: TaskRun?
    var needsAttention = false
    var id: ActivitySelection { selection }

    static func conversation(_ entry: ConversationSummary, snippet: String? = nil) -> Self {
        Self(selection: .conversation(entry.id), title: entry.title, subtitle: snippet ?? entry.preview,
             symbol: entry.isPinned ? "pin" : "bubble.left", date: entry.updatedAt, conversation: entry)
    }

    static func task(_ run: TaskRun) -> Self {
        Self(selection: .task(run.id), title: run.goal, subtitle: TaskRunDisplay.progress(run),
             symbol: TaskRunDisplay.symbol(run.phase), date: run.finishedAt ?? run.createdAt, task: run)
    }

    static func approval(_ detail: String, at date: Date) -> Self {
        Self(selection: .approval, title: "Approval waiting", subtitle: detail,
             symbol: "exclamationmark.triangle.fill", date: date, needsAttention: true)
    }
}

struct ActivityGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let rows: [ActivityRow]
}

/// Builds the sidebar: Now (approval, running task, open conversation), Pinned, then one group per day with
/// conversations and finished tasks mixed. Search and the archive filter replace Now and Pinned with matches only.
enum ActivityTimeline {
    static func groups(conversations: [ConversationSummary], open: ActivityRow?, run: TaskRun?, history: [TaskRun],
                       approval: ActivityRow?, query: String, showsArchived: Bool, hits: [ConversationSearchResult],
                       now: Date, calendar: Calendar = .current) -> [ActivityGroup] {
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let filtered = searching || showsArchived
        var groups: [ActivityGroup] = []
        var shown = Set<ActivitySelection>()
        let activeRun = run.flatMap { $0.isActive ? $0 : nil }

        if !filtered {
            let nowRows = [approval, activeRun.map(ActivityRow.task), open].compactMap { $0 }
            shown.formUnion(nowRows.map(\.selection))
            groups.append(ActivityGroup(id: "now", title: "Now", rows: nowRows))
        }

        let snippets = Dictionary(hits.map { ($0.conversationID, $0.snippet) }, uniquingKeysWith: { first, _ in first })
        let conversationRows = conversations
            .filter { $0.isArchived == showsArchived && (!searching || snippets[$0.id] != nil) }
            .map { ActivityRow.conversation($0, snippet: searching ? snippets[$0.id] : nil) }
            .filter { !shown.contains($0.selection) }

        if !filtered {
            let pinned = conversationRows.filter { $0.conversation?.isPinned == true }
            if !pinned.isEmpty { groups.append(ActivityGroup(id: "pinned", title: "Pinned", rows: pinned)) }
            shown.formUnion(pinned.map(\.selection))
        }

        var taskRows: [ActivityRow] = []
        if !showsArchived {
            var seen = Set<UUID>()
            let candidates = (searching ? [activeRun].compactMap { $0 } : []) + history.filter { !$0.isActive }
            taskRows = candidates
                .filter { seen.insert($0.id).inserted && (!searching || TaskRunDisplay.matches($0, query: query)) }
                .map(ActivityRow.task)
                .filter { !shown.contains($0.selection) }
        }

        let dated = (conversationRows.filter { !shown.contains($0.selection) } + taskRows).sorted {
            $0.date != $1.date ? $0.date > $1.date : String(describing: $0.selection) < String(describing: $1.selection)
        }
        var days: [(Date, [ActivityRow])] = []
        for row in dated {
            let day = calendar.startOfDay(for: row.date)
            if days.last?.0 == day { days[days.count - 1].1.append(row) } else { days.append((day, [row])) }
        }
        groups += days.map { day, rows in
            ActivityGroup(id: "day-\(Int(day.timeIntervalSince1970))", title: dayTitle(day, now: now, calendar: calendar), rows: rows)
        }
        return groups
    }

    static func dayTitle(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        return sameYear ? day.formatted(.dateTime.weekday(.wide).month(.wide).day())
                        : day.formatted(.dateTime.month(.wide).day().year())
    }
}

enum TaskRunDisplay {
    static func status(_ phase: TaskPhase) -> String {
        switch phase {
        case .planning: "Planning"
        case .awaitingApproval: "Needs approval"
        case .running: "Running"
        case .paused: "Paused"
        case .finished(.succeeded): "Completed"
        case .finished(.failed): "Failed"
        case .finished(.cancelled): "Stopped"
        }
    }

    static func symbol(_ phase: TaskPhase) -> String {
        switch phase {
        case .planning: "sparkle"
        case .awaitingApproval: "hand.raised"
        case .running: "arrow.triangle.2.circlepath"
        case .paused: "pause.circle"
        case .finished(.succeeded): "checkmark.circle"
        case .finished(.failed): "exclamationmark.circle"
        case .finished(.cancelled): "stop.circle"
        }
    }

    /// The status, with the running step's place in the plan while it runs.
    static func progress(_ run: TaskRun) -> String {
        guard case .running = run.phase, let index = run.plan.steps.firstIndex(where: { $0.status == .running }) else {
            return status(run.phase)
        }
        return "\(status(run.phase)) · step \(index + 1) of \(run.plan.steps.count)"
    }

    static func matches(_ run: TaskRun, query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy {
            "\(run.goal) \(run.report ?? "") \(status(run.phase))".localizedStandardContains(String($0))
        }
    }
}

struct WorkspacePrompt: Identifiable {
    let id = UUID()
    let text: String
}
