import SwiftUI
import IvyCore

/// Activity's sidebar: one searchable timeline of conversations and tasks, with Now on top.
struct SidebarView: View {
    @ObservedObject var model: ActivityModel
    @ObservedObject var library: ConversationLibrary
    @ObservedObject var brain: IvyBrain
    @ObservedObject var tasks: TaskEngine
    @ObservedObject var liveVoiceCoordinator: GeminiLiveVoiceCoordinator
    @ObservedObject var workspaces: WorkspaceModel
    /// The day the timeline is grouped against; fixed in tests.
    var now: () -> Date = Date.init
    /// The macOS 14 search field; set in tests to exercise it on newer systems.
    let usesHeaderSearchField: Bool

    init(model: ActivityModel, now: @escaping () -> Date = Date.init,
         usesHeaderSearchField: Bool = ActivitySearch.needsHeaderField) {
        let environment = model.environment
        self.model = model
        self.library = environment.library
        self.brain = environment.brain
        self.tasks = environment.tasks
        self.liveVoiceCoordinator = environment.liveCoordinator
        self.workspaces = environment.workspaces
        self.now = now
        self.usesHeaderSearchField = usesHeaderSearchField
    }

    private var openConversation: ActivityRow {
        let id = brain.conversationID
        if let entry = library.entries.first(where: { $0.id == id }) { return .conversation(entry) }
        let title = brain.messages.isEmpty ? "New Conversation" : brain.currentConversation.displayTitle
        return ActivityRow(selection: .conversation(id), title: title, subtitle: "Not saved yet",
                           symbol: "square.and.pencil", date: now())
    }

    var groups: [ActivityGroup] {
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return ActivityTimeline.groups(
            conversations: library.entries, open: openConversation, run: tasks.run, history: tasks.history,
            approval: model.approvalRow, query: query, showsArchived: model.showsArchived,
            hits: query.isEmpty ? [] : library.search(query), now: now())
    }

    var body: some View {
        timeline(groups)
        .modifier(ActivitySearch(query: $model.query, isFocused: $model.isSearchFocused, usesHeaderField: usesHeaderSearchField))
        .toolbar {
            ToolbarItem {
                WorkspaceMenu(workspaces: workspaces, tasks: tasks)
            }
            ToolbarItem {
                Toggle(isOn: $model.showsArchived) { Label("Show Archived", systemImage: "archivebox") }
                    .help(model.showsArchived ? "Show the timeline" : "Show archived conversations")
            }
            ToolbarItem {
                Button("New Conversation", systemImage: "square.and.pencil", action: model.newConversation)
                    .disabled(!model.canStartConversation)
                    .help("New Conversation (⌘N)")
            }
        }
        .onAppear { library.refresh() }
        .alert("Conversation Could Not Be Updated", isPresented: errorShown) {
            Button("OK", role: .cancel, action: library.dismissError)
        } message: { Text(library.lastError ?? "") }
        .alert("Rename Conversation", isPresented: renameShown) {
            TextField("Title", text: $model.renameText)
            Button("Rename", action: model.commitRename)
            Button("Cancel", role: .cancel) { model.renaming = nil }
        } message: {
            Text("Leave it empty to let Ivy name it.")
        }
        .confirmationDialog("Delete \u{201C}\(model.deleting?.title ?? "")\u{201D}?", isPresented: deleteShown) {
            Button("Delete", role: .destructive, action: model.confirmDelete)
            Button("Cancel", role: .cancel) { model.deleting = nil }
        } message: {
            Text("This permanently removes the conversation. Archive it instead to keep it out of the way.")
        }
        .accessibilityIdentifier("ivy.activity.timeline")
    }

    private func timeline(_ groups: [ActivityGroup]) -> some View {
        List(selection: $model.selection) {
            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.rows) { row in
                        ActivityRowView(row: row, onStop: stopAction(for: row))
                            .tag(row.selection)
                            .contextMenu { menu(for: row) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if groups.allSatisfy(\.rows.isEmpty) {
                ContentUnavailableView(emptyTitle, systemImage: model.showsArchived ? "archivebox" : "magnifyingglass")
            }
        }
    }

    private func stopAction(for row: ActivityRow) -> (() -> Void)? {
        guard row.task?.isActive == true else { return nil }
        return model.stopTask
    }

    private var emptyTitle: String {
        if model.showsArchived { return model.query.isEmpty ? "No Archived Conversations" : "No Archived Matches" }
        return "No Matches"
    }

    private var errorShown: Binding<Bool> {
        Binding(get: { library.lastError != nil }, set: { if !$0 { library.dismissError() } })
    }

    private var renameShown: Binding<Bool> {
        Binding(get: { model.renaming != nil }, set: { if !$0 { model.renaming = nil } })
    }

    private var deleteShown: Binding<Bool> {
        Binding(get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } })
    }

    @ViewBuilder
    private func menu(for row: ActivityRow) -> some View {
        if let entry = row.conversation {
            Button(entry.isPinned ? "Unpin" : "Pin") { model.togglePinned(entry) }
            Button(entry.isArchived ? "Unarchive" : "Archive") { model.toggleArchived(entry) }
                .disabled(!model.canReplace(entry))
            Button("Rename…") { model.beginRename(entry) }
            Menu("Export") {
                Button("Markdown…") { model.export(entry, format: .markdown) }
                Button("JSON…") { model.export(entry, format: .json) }
            }
            Divider()
            Button("Delete…", role: .destructive) { model.requestDelete(entry) }
                .disabled(!model.canReplace(entry))
        } else if let run = row.task, run.isActive {
            Button("Stop Task", action: model.stopTask)
        }
    }
}

/// A timeline row: symbol, title and a one-line subtitle. The running task keeps its Stop button in view.
struct ActivityRowView: View {
    let row: ActivityRow
    var onStop: (() -> Void)?
    /// `.increased` on the selected row, whose ivy fill hides amber and green (1.04:1).
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        HStack(spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).lineLimit(1)
                    if !row.subtitle.isEmpty {
                        Text(row.subtitle)
                            .font(IvyTheme.labelFont)
                            .foregroundStyle(Self.subtitleColor(for: row, prominence: prominence))
                            .lineLimit(1)
                    }
                }
            } icon: {
                Image(systemName: row.symbol)
                    .foregroundStyle(Self.iconColor(for: row, prominence: prominence))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Self.accessibilityLabel(for: row))
            Spacer(minLength: 0)
            if let onStop {
                Button("Stop", role: .destructive, action: onStop)
                    .controlSize(.small)
                    .help("Stop the task: the running step ends and nothing else runs")
            }
        }
        .padding(.vertical, 4)
        .help(row.title)
    }

    /// One colour, one meaning: amber needs you, red failed, grey was stopped, Ivy green for the rest. On a selected
    /// row everything is `.primary`, the only colour that reads on the selection.
    static func iconColor(for row: ActivityRow, prominence: BackgroundProminence = .standard) -> Color {
        if prominence == .increased { return .primary }
        if row.needsAttention { return IvyTheme.attention }
        switch row.task?.phase {
        case .finished(.failed)?: return IvyTheme.danger
        case .finished(.cancelled)?: return .secondary
        default: return IvyTheme.ivy
        }
    }

    static func subtitleColor(for row: ActivityRow, prominence: BackgroundProminence = .standard) -> Color {
        if prominence == .increased { return .primary }
        return row.needsAttention ? IvyTheme.attention : .secondary
    }

    /// The kind and pinned state come first, so VoiceOver says what the symbol shows.
    static func accessibilityLabel(for row: ActivityRow) -> String {
        if row.needsAttention { return "Approval waiting: \(row.subtitle)" }
        let kind = row.task != nil ? "Task" : "Conversation"
        let pinned = row.conversation?.isPinned == true ? ", pinned" : ""
        return row.subtitle.isEmpty ? "\(kind)\(pinned): \(row.title)" : "\(kind)\(pinned): \(row.title), \(row.subtitle)"
    }
}

/// The sidebar's search field, and ⌘F to focus it. `searchFocused` needs macOS 15; on 14 the field is a plain header
/// `TextField`, which `@FocusState` can focus.
struct ActivitySearch: ViewModifier {
    @Binding var query: String
    @Binding var isFocused: Bool
    /// The macOS 14 path; set in tests to exercise it on newer systems.
    var usesHeaderField = ActivitySearch.needsHeaderField
    @FocusState private var focused: Bool

    static var needsHeaderField: Bool {
        if #available(macOS 15, *) { false } else { true }
    }

    static let prompt = "Search conversations and tasks"

    func body(content: Self.Content) -> some View {
        field(content)
            .onChange(of: isFocused, initial: true) { focused = isFocused }
            .onChange(of: focused) { isFocused = focused }
    }

    @ViewBuilder private func field(_ content: Self.Content) -> some View {
        if !usesHeaderField, #available(macOS 15, *) {
            content
                .searchable(text: $query, placement: .sidebar, prompt: Self.prompt)
                .searchFocused($focused)
        } else {
            content.safeAreaInset(edge: .top, spacing: 0) {
                TextField(Self.prompt, text: $query, prompt: Text(Self.prompt))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($focused)
                    .onExitCommand { query = "" }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .accessibilityIdentifier("ivy.activity.search")
            }
        }
    }
}
