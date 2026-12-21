import Foundation

/// Demo mode, for screenshots and demos: launched with `IVY_DEMO_DATA=<folder>` (see `scripts/run-ivy-demo.sh`),
/// Ivy keeps every store in that folder instead of Application Support/Ivy, keeps its settings and window state in a
/// separate defaults suite, uses no API key, and doesn't register a login item or back up data. The owner's
/// conversations, memory, trust grants, settings and keys are never read or changed. An empty demo folder is filled
/// with invented content on first launch.
public enum DemoMode {
    public static let environmentKey = "IVY_DEMO_DATA"
    public static let defaultsSuite = "com.ivy.assistant.demo"

    /// The demo folder, if this launch is a demo.
    public static var folder: URL? { folder(in: ProcessInfo.processInfo.environment) }

    static func folder(in environment: [String: String]) -> URL? {
        guard let path = environment[environmentKey]?.trimmingCharacters(in: .whitespaces), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    public static var isOn: Bool { folder != nil }

    /// Settings and window state: the demo suite in a demo, the app's own defaults otherwise.
    public static var defaults: UserDefaults {
        isOn ? (UserDefaults(suiteName: defaultsSuite) ?? .standard) : .standard
    }

    /// Fills an empty demo folder with invented conversations, a finished task and memory facts. Returns false and
    /// writes nothing when the folder already holds conversations, so a demo you arranged is kept.
    @discardableResult
    public static func seedIfEmpty(_ folder: URL, now: Date = Date()) throws -> Bool {
        let conversations = folder.appendingPathComponent("Conversations", isDirectory: true)
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: conversations.path)) ?? []
        guard !existing.contains(where: { $0.hasSuffix(".json") }) else { return false }

        let store = FileConversationStore(directory: conversations)
        func conversation(_ title: String, ago: TimeInterval, pinned: Bool = false, _ lines: [(MessageRole, String)]) -> Conversation {
            let start = now.addingTimeInterval(-ago)
            var result = Conversation(id: UUID(), createdAt: start, chatMessages: lines.enumerated().map { index, line in
                ChatMessage(role: line.0, text: line.1, timestamp: start.addingTimeInterval(Double(index) * 20))
            })
            result.title = title
            result.isPinned = pinned
            return result
        }
        try store.save(conversation("Plan a focus hour", ago: 600, pinned: true, [
            (.user, "Block an hour tomorrow afternoon for deep work and remind me ten minutes before."),
            (.model, "Done. \"Focus hour\" is on your calendar tomorrow from 3 to 4 PM, with a reminder at 2:50."),
        ]))
        try store.save(conversation("Swift concurrency notes", ago: 7_200, [
            (.user, "Summarise what changed in how I should write actors."),
            (.model, "Keep shared state on one actor, avoid holding state across an await you don't control, and cancel work when its owner goes away."),
        ]))
        try store.save(conversation("Weekend hike checklist", ago: 90_000, [
            (.user, "Make a short checklist for a day hike."),
            (.model, "Water, snacks, a map, a light jacket, sunscreen, a charged phone and a small first-aid kit."),
        ]))

        var steps = [
            TaskStep(id: "1", title: "List files in Downloads", tool: "file_op"),
            TaskStep(id: "2", title: "Move PDFs into Documents", tool: "file_op"),
            TaskStep(id: "3", title: "Open the Documents folder", tool: "open_app"),
        ]
        for index in steps.indices { steps[index].status = .succeeded }
        var task = TaskRun(plan: TaskPlan(goal: "Tidy the Downloads folder", steps: steps), phase: .finished(.succeeded),
                           createdAt: now.addingTimeInterval(-3_600))
        task.finishedAt = now.addingTimeInterval(-3_540)
        task.report = "Moved 4 PDFs from Downloads into Documents. **Nothing was deleted.**"
        try FileTaskStore(directory: folder.appendingPathComponent("Tasks", isDirectory: true)).save(task)

        try FileMemoryStore(directory: folder.appendingPathComponent("Memory", isDirectory: true)).save(MemoryContents(facts: [
            MemoryFact(kind: .project, text: "Working on a Swift 6 macOS app.", origin: .settings, createdAt: now),
            MemoryFact(kind: .preference, text: "Prefers short answers in the morning.", origin: .settings, createdAt: now),
            MemoryFact(kind: .goal, text: "Record the demo video this week.", origin: .settings, createdAt: now),
        ]))
        return true
    }
}
