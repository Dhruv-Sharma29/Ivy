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

    init(model: ActivityModel, now: @escaping () -> Date = Date.init) {
        let environment = model.environment
        self.model = model
        self.library = environment.library
        self.brain = environment.brain
        self.tasks = environment.tasks
        self.liveVoiceCoordinator = environment.liveCoordinator
        self.workspaces = environment.workspaces
        self.now = now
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
        .searchable(text: $model.query, placement: .sidebar, prompt: "Search conversations and tasks")
        .modifier(ActivitySearchFocus(isFocused: $model.isSearchFocused))
        .safeAreaInset(edge: .bottom) {
            WorkspaceMenu(workspaces: workspaces, tasks: tasks)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
        .toolbar {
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

    var body: some View {
        HStack(spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).lineLimit(1)
                    if !row.subtitle.isEmpty {
                        Text(row.subtitle)
                            .font(IvyTheme.labelFont)
                            .foregroundStyle(row.needsAttention ? IvyTheme.attention : .secondary)
                            .lineLimit(1)
                    }
                }
            } icon: {
                Image(systemName: row.symbol)
                    .foregroundStyle(Self.iconColor(for: row))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(row.needsAttention ? "Approval waiting: \(row.subtitle)" : "\(row.title), \(row.subtitle)")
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

    /// One colour, one meaning: amber needs you, red failed, grey was stopped, Ivy green for the rest.
    static func iconColor(for row: ActivityRow) -> Color {
        if row.needsAttention { return IvyTheme.attention }
        switch row.task?.phase {
        case .finished(.failed)?: return IvyTheme.dangerRed
        case .finished(.cancelled)?: return .secondary
        default: return IvyTheme.ivy
        }
    }
}

/// ⌘F focuses the sidebar's search field. `searchFocused` needs macOS 15; on 14 the field is still one click away.
struct ActivitySearchFocus: ViewModifier {
    @Binding var isFocused: Bool
    @FocusState private var focused: Bool

    func body(content: Self.Content) -> some View {
        focusable(content)
            .onChange(of: isFocused, initial: true) { focused = isFocused }
            .onChange(of: focused) { isFocused = focused }
    }

    @ViewBuilder private func focusable(_ content: Self.Content) -> some View {
        if #available(macOS 15, *) {
            content.searchFocused($focused)
        } else {
            content
        }
    }
}
