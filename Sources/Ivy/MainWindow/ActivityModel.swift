import Foundation
import Combine
import IvyCore

/// Activity's selection and the actions its sidebar, toolbar and menu bar share. The library, brain and task engine
/// do the work. This decides what is selected, restores it, and refuses the switches that would cancel an approval.
@MainActor
final class ActivityModel: ObservableObject {
    static let selectionKey = "ivy.activity.selection"
    typealias Exporter = @MainActor (ConversationLibrary, UUID, String, ConversationExporter.Format) -> Void

    @Published var selection: ActivitySelection? {
        didSet { selectionDidChange(from: oldValue) }
    }
    @Published var query = ""
    @Published var showsArchived = false
    @Published var isSearchFocused = false
    @Published var renaming: ConversationSummary?
    @Published var renameText = ""
    @Published var deleting: ConversationSummary?
    @Published private(set) var promptRequest: WorkspacePrompt?

    let environment: IvyAppEnvironment
    /// Brings the Activity window forward.
    var onShow: () -> Void
    private let defaults: UserDefaults
    private let exporter: Exporter
    /// What the "Approval waiting" row showed, so the detail stays put after the approval is answered.
    private var lastApprovalOwner: ActivitySelection?

    init(environment: IvyAppEnvironment, defaults: UserDefaults = DemoMode.defaults,
         exporter: @escaping Exporter = ConversationFileExport.run, onShow: @escaping () -> Void = {}) {
        self.environment = environment
        self.defaults = defaults
        self.exporter = exporter
        self.onShow = onShow
        restoreSelection()
    }

    private var brain: IvyBrain { environment.brain }
    private var library: ConversationLibrary { environment.library }
    private var tasks: TaskEngine { environment.tasks }

    // MARK: - Approvals

    /// Opening or starting another conversation denies a pending tool approval (`IvyBrain.load`), so those switches
    /// wait until it is answered.
    var hasPendingConfirmation: Bool {
        brain.pendingConfirmation != nil || environment.liveCoordinator.pendingConfirmation != nil
    }

    /// The conversation or task a pending approval belongs to. Chat waits while a task is active, so a chat-gate
    /// request during a run is one of the run's steps.
    var approvalOwner: ActivitySelection? {
        let run = tasks.run
        if environment.liveCoordinator.pendingConfirmation != nil { return .conversation(brain.conversationID) }
        if brain.pendingConfirmation != nil {
            if let run, run.isActive, run.phase != .awaitingApproval { return .task(run.id) }
            return .conversation(brain.conversationID)
        }
        if let run, run.phase == .awaitingApproval { return .task(run.id) }
        return nil
    }

    var approvalRow: ActivityRow? {
        guard approvalOwner != nil else { return nil }
        if let request = environment.liveCoordinator.pendingConfirmation ?? brain.pendingConfirmation {
            return .approval(request.companionReason, at: request.createdAt)
        }
        return .approval(Self.planReason(tasks.run?.goal ?? ""), at: tasks.run?.createdAt ?? Date())
    }

    nonisolated static func planReason(_ goal: String) -> String { "Review the plan: \(goal)" }

    /// "Review Approval…" (menu bar) and Summon's approval line: opens Activity on the waiting approval, whose sheet
    /// is where it is answered. This never answers anything itself.
    var canReviewApproval: Bool { approvalOwner != nil }

    func reviewApproval() {
        guard canReviewApproval else { return }
        selection = .approval
        onShow()
    }

    // MARK: - Selection

    /// The selection with the approval row resolved to what it belongs to.
    var resolvedSelection: ActivitySelection? {
        selection == .approval ? (approvalOwner ?? lastApprovalOwner) : selection
    }

    var detail: ActivityDetail {
        switch resolvedSelection {
        case .conversation: .chat
        case .task, .newTask: .tasks
        case .approval, nil: .home
        }
    }

    var selectedTaskID: UUID? {
        if case .task(let id) = resolvedSelection { return id }
        return nil
    }

    /// The saved conversation the menu bar's Archive and Export act on.
    var selectedConversation: ConversationSummary? {
        guard case .conversation(let id) = resolvedSelection else { return nil }
        return library.entries.first { $0.id == id }
    }

    private func selectionDidChange(from old: ActivitySelection?) {
        guard selection != old else { return }
        if case .conversation(let id) = selection, id != brain.conversationID {
            guard !hasPendingConfirmation, library.open(id) else {
                selection = old
                return
            }
        }
        if selection == .approval { lastApprovalOwner = approvalOwner }
        if let saved = selection?.savedValue {
            defaults.set(saved, forKey: Self.selectionKey)
        } else if selection == nil {
            defaults.removeObject(forKey: Self.selectionKey)
        }
    }

    private func restoreSelection() {
        guard let saved = defaults.string(forKey: Self.selectionKey).flatMap(ActivitySelection.init(savedValue:)) else { return }
        switch saved {
        case .conversation(let id):
            guard library.entries.contains(where: { $0.id == id }), library.open(id) else { return }
        case .task(let id):
            guard tasks.run?.id == id || tasks.history.contains(where: { $0.id == id }) else { return }
        case .approval, .newTask:
            return
        }
        selection = saved
    }

    func showCurrentConversation() {
        selection = .conversation(brain.conversationID)
    }

    func showTask(_ id: UUID?) {
        selection = id.map(ActivitySelection.task) ?? .newTask
    }

    // MARK: - Commands

    var canStartConversation: Bool { !hasPendingConfirmation }
    var canStopTask: Bool { tasks.run?.isActive == true }

    func newConversation() {
        guard canStartConversation else { return }
        library.newConversation()
        showCurrentConversation()
        onShow()
    }

    func newTask() {
        promptRequest = WorkspacePrompt(text: "/agent ")
        onShow()
    }

    func find() {
        isSearchFocused = true
        onShow()
    }

    func stopTask() {
        guard canStopTask else { return }
        tasks.cancel()
    }

    // MARK: - Conversation actions

    /// Archiving or deleting the open conversation replaces it, which would deny its pending approval.
    func canReplace(_ entry: ConversationSummary) -> Bool {
        entry.id != brain.conversationID || !hasPendingConfirmation
    }

    func togglePinned(_ entry: ConversationSummary) {
        library.setPinned(entry.id, !entry.isPinned)
    }

    func toggleArchived(_ entry: ConversationSummary) {
        guard canReplace(entry) else { return }
        library.setArchived(entry.id, !entry.isArchived)
        if selection == .conversation(entry.id) { showCurrentConversation() }
    }

    func beginRename(_ entry: ConversationSummary) {
        renameText = entry.title
        renaming = entry
    }

    func commitRename() {
        if let renaming { library.rename(renaming.id, to: renameText) }
        renaming = nil
    }

    func requestDelete(_ entry: ConversationSummary) {
        guard canReplace(entry) else { return }
        deleting = entry
    }

    func confirmDelete() {
        guard let entry = deleting else { return }
        deleting = nil
        guard canReplace(entry) else { return }
        library.delete(entry.id)
        if selection == .conversation(entry.id) { showCurrentConversation() }
    }

    func export(_ entry: ConversationSummary, format: ConversationExporter.Format) {
        exporter(library, entry.id, entry.title, format)
    }
}
