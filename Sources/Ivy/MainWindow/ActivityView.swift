import SwiftUI
import IvyCore

/// The Activity window: the timeline beside the selected conversation or task. The detail pane is always the same
/// `ChatPaneView`, so its approval sheet stays up whatever the timeline selects.
struct ActivityView: View {
    @ObservedObject var model: ActivityModel
    @ObservedObject var brain: IvyBrain
    @ObservedObject var liveVoiceCoordinator: GeminiLiveVoiceCoordinator
    @ObservedObject var tasks: TaskEngine
    @ObservedObject var router: AppRouter
    let windowController: MainWindowController?
    /// A value snapshot, so hiding or showing the window re-evaluates the detail and its sheet.
    let isWorkingInBackground: Bool
    @State private var columns = NavigationSplitViewVisibility.all

    init(model: ActivityModel, windowController: MainWindowController? = nil) {
        let environment = model.environment
        self.model = model
        self.brain = environment.brain
        self.liveVoiceCoordinator = environment.liveCoordinator
        self.tasks = environment.tasks
        self.router = environment.router
        self.windowController = windowController
        self.isWorkingInBackground = windowController?.isWorkingInBackground ?? false
    }

    var body: some View {
        let environment = model.environment
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 340)
        } detail: {
            VStack(spacing: 0) {
                if let error = router.navigationError {
                    HStack {
                        Label(error, systemImage: "info.circle")
                        Spacer()
                        Button("Dismiss", action: router.dismissNavigationError)
                    }
                    .padding(12)
                    .background(.regularMaterial)
                }
                ChatPaneView(brain: brain, liveVoiceCoordinator: liveVoiceCoordinator,
                             proactive: environment.proactive, attachments: environment.attachments, tasks: tasks,
                             library: environment.library, destination: model.detail,
                             selectedTaskID: model.selectedTaskID, promptRequest: model.promptRequest,
                             windowController: windowController,
                             onShowChat: model.showCurrentConversation, onShowTask: model.showTask)
            }
            .navigationSplitViewColumnWidth(min: 400, ideal: 760)
        }
        .navigationSplitViewStyle(.balanced)
        .tint(IvyTheme.ivy)
        .frame(minWidth: 720, minHeight: 480)
        .onAppear {
            if liveVoiceCoordinator.isLiveRequest || router.chatNavigationID != nil { model.showCurrentConversation() }
        }
        // Not while a push-to-talk press may still be a tap: its brief connection would move the selection.
        .onChange(of: liveVoiceCoordinator.isLiveRequest) { _, live in
            if live { model.showCurrentConversation() }
        }
        .onChange(of: router.chatNavigationID) { model.showCurrentConversation() }
        .accessibilityIdentifier("ivy.activity")
    }
}

/// Every Activity action, for the menu bar. The same buttons are hosted in tests to press their shortcuts.
struct ActivityCommandButtons: View {
    enum Kind { case file, find, task }
    let group: Kind
    @ObservedObject var model: ActivityModel
    @ObservedObject var brain: IvyBrain
    @ObservedObject var library: ConversationLibrary
    @ObservedObject var tasks: TaskEngine
    @ObservedObject var liveVoiceCoordinator: GeminiLiveVoiceCoordinator
    var openActivity: () -> Void

    init(_ group: Kind, model: ActivityModel, openActivity: @escaping () -> Void) {
        let environment = model.environment
        self.group = group
        self.model = model
        self.brain = environment.brain
        self.library = environment.library
        self.tasks = environment.tasks
        self.liveVoiceCoordinator = environment.liveCoordinator
        self.openActivity = openActivity
    }

    var body: some View {
        switch group {
        case .file: fileCommands
        case .find:
            Button("Find Conversations and Tasks…", action: model.find)
                .keyboardShortcut("f")
        case .task:
            Button("Stop Task", action: model.stopTask)
                .keyboardShortcut(".")
                .disabled(!model.canStopTask)
        }
    }

    @ViewBuilder private var fileCommands: some View {
        Button("New Conversation", action: model.newConversation)
            .keyboardShortcut("n")
            .disabled(!model.canStartConversation)
        Button("New Task", action: model.newTask)
        Button("Open Activity", action: openActivity)
            .keyboardShortcut("o")
        Divider()
        let entry = model.selectedConversation
        Button(entry?.isArchived == true ? "Unarchive" : "Archive") {
            if let entry { model.toggleArchived(entry) }
        }
        .disabled(entry.map { !model.canReplace($0) } ?? true)
        Menu("Export") {
            Button("Markdown…") { if let entry { model.export(entry, format: .markdown) } }
            Button("JSON…") { if let entry { model.export(entry, format: .json) } }
        }
        .disabled(entry == nil)
    }
}
