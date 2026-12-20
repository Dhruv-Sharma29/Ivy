import Foundation

/// One thing a routine gathers. A closed list: a saved file naming any other step can't be read (and is set
/// aside), so a routine can never be made to do something the owner couldn't pick here.
public enum RoutineStep: String, Codable, CaseIterable, Sendable {
    /// Today's remaining events from the calendars the owner named, read locally (not a model tool). Needs calendar
    /// heads-ups on, as the old briefing did.
    case calendarToday
    /// Apple Reminders due by the end of today or overdue: the `reminders` tool's `list`, through the tool dispatcher.
    case remindersDue
    /// What's waiting on the owner: Ivy's own reminders due today, queued routine approvals, tasks waiting for them,
    /// and held notifications.
    case pending

    public var displayName: String {
        switch self {
        case .calendarToday: return "Today's calendar"
        case .remindersDue: return "Reminders due"
        case .pending: return "Waiting for you"
        }
    }
}

/// A fixed list of steps the owner picked, run once a day at a time they chose. The model only words the summary
/// (text in, text out); it never calls a tool from a routine.
public struct Routine: Codable, Identifiable, Equatable, Sendable {
    /// The daily briefing from before routines existed becomes this one.
    public static let morningBriefingID = UUID(uuidString: "6D0B1E5A-0000-4000-8000-000000000001")!
    public static let maxHistory = 30

    public let id: UUID
    public var name: String
    public var isEnabled: Bool
    /// Local wall-clock time, in minutes after midnight.
    public var minutes: Int
    /// Calendar numbering (1 = Sunday). Empty means every day.
    public var weekdays: Set<Int>
    public var steps: [RoutineStep]
    /// Day (yyyy-MM-dd, local) it last ran, so it runs once a day.
    public var lastRunDay: String?
    /// Newest last, at most `maxHistory`.
    public var history: [RoutineRun]

    public init(id: UUID = UUID(), name: String, isEnabled: Bool, minutes: Int, weekdays: Set<Int> = [],
                steps: [RoutineStep], lastRunDay: String? = nil, history: [RoutineRun] = []) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.minutes = minutes
        self.weekdays = weekdays
        self.steps = steps
        self.lastRunDay = lastRunDay
        self.history = history
    }

    /// The briefing as the old settings described it, with the same contents: on/off and time carry over, every day;
    /// the calendar only if heads-ups were on (the old gate), and Ivy's own items. Apple Reminders is new, so it starts
    /// off. `lastRunDay` carries over too, so upgrading on a day the briefing already ran doesn't run it again.
    public static func morningBriefing(settings: IvySettings, lastRunDay: String?) -> Routine {
        Routine(id: morningBriefingID, name: "Morning briefing", isEnabled: settings.proactiveBriefing,
                minutes: settings.briefingMinutes, steps: (settings.proactiveCalendar ? [.calendarToday] : []) + [.pending],
                lastRunDay: lastRunDay)
    }

    /// Enabled, today is one of its days, its time has come, and it hasn't run today. A run missed while the Mac
    /// slept or Ivy was closed happens at the first check after (the same day only).
    public func isDue(at date: Date, calendar: Calendar) -> Bool {
        isEnabled && lastRunDay != Self.dayKey(date, calendar) && hasReachedTime(at: date, calendar: calendar)
            && (weekdays.isEmpty || weekdays.contains(calendar.component(.weekday, from: date)))
    }

    /// Its time of day has come (a "Run now" before it leaves the scheduled run in place).
    public func hasReachedTime(at date: Date, calendar: Calendar) -> Bool {
        calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date) >= minutes
    }

    /// The first moment of the next day; DST days are 23 or 25 hours long.
    static func endOfDay(_ date: Date, _ calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
    }

    static func dayKey(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// One run, for the owner to check that a routine really ran every day.
public struct RoutineRun: Codable, Identifiable, Equatable, Sendable {
    public enum Outcome: Codable, Equatable, Sendable {
        case ok
        case failed(String)
        /// A risky call was held for the owner's approval instead of running.
        case queued
    }

    public struct StepResult: Codable, Equatable, Sendable {
        public let step: RoutineStep
        public let outcome: Outcome
    }

    public let id: UUID
    public let date: Date
    public let steps: [StepResult]
    /// Shown as a notification (false: held for the digest, a duplicate, or not delivered).
    public let delivered: Bool

    public init(id: UUID = UUID(), date: Date, steps: [StepResult], delivered: Bool) {
        self.id = id
        self.date = date
        self.steps = steps
        self.delivered = delivered
    }
}

/// A risky call a routine met while the owner was away. It did not run. Review sends exactly this call through
/// the normal interactive gate, so the owner sees the usual card. No display text is stored: what the owner sees is
/// always rebuilt from the tool and its arguments.
public struct QueuedApproval: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let toolName: String
    /// Already validated by the tool.
    public let arguments: [String: AnyCodable]
    public let routineID: UUID
    public let queuedAt: Date

    public init(id: UUID = UUID(), toolName: String, arguments: [String: AnyCodable], routineID: UUID, queuedAt: Date) {
        self.id = id
        self.toolName = toolName
        self.arguments = arguments
        self.routineID = routineID
        self.queuedAt = queuedAt
    }

    /// The same call (tool and arguments), whenever and by whichever run it was queued.
    func isSameCall(as other: QueuedApproval) -> Bool {
        toolName == other.toolName && arguments == other.arguments
    }
}

/// Everything saved under Application Support/Ivy/Routines.
public struct RoutineState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public var schemaVersion = RoutineState.currentSchemaVersion
    public var routines: [Routine] = []
    public var approvals: [QueuedApproval] = []

    public init(routines: [Routine] = [], approvals: [QueuedApproval] = []) {
        self.routines = routines
        self.approvals = approvals
    }
}
