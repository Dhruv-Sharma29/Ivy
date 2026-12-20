import SwiftUI
import IvyCore

/// Activity's task detail: the selected task's thread (goal, live plan or report) and the follow-up composer.
struct TasksWorkspaceView: View {
    @ObservedObject var tasks: TaskEngine
    @ObservedObject var session: TaskWorkspaceSession
    var selectedTaskID: UUID? = nil
    let blocked: Bool
    var onSelect: ((UUID?) -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        if session.thread.isEmpty {
                            ContentUnavailableView("New Task", systemImage: "checklist",
                                description: Text("Describe a goal. Ivy drafts a plan, and nothing runs until you approve it."))
                                .frame(maxWidth: .infinity, minHeight: 240)
                        }
                        ForEach(session.thread) { run in
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    Spacer(minLength: 32)
                                    VStack(alignment: .trailing, spacing: 6) {
                                        Text("You").font(IvyTheme.labelFont).foregroundStyle(.secondary)
                                        Text(run.goal).textSelection(.enabled)
                                            .padding(14).background(IvyTheme.indigo.opacity(0.10), in: RoundedRectangle(cornerRadius: IvyTheme.bubbleRadius))
                                    }
                                }
                                Label("Ivy · " + TaskRunDisplay.status(run.phase), systemImage: "leaf")
                                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                                if run.id == tasks.run?.id && run.isActive {
                                    TaskCardView(engine: tasks, expanded: true)
                                } else {
                                    TaskReportView(run: run, showsGoal: false)
                                }
                            }
                            .id(run.id)
                        }
                        Color.clear.frame(height: 1).id("latest-task")
                    }
                    .padding(.horizontal, 24).padding(.vertical, 20)
                    .frame(maxWidth: 900).frame(maxWidth: .infinity)
                    .ivyGlassGroup()
                }
                .onChange(of: session.selectedTaskID) {
                    if let id = session.thread.last?.id {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .top) }
                    }
                }
                .onChange(of: tasks.run?.phase) {
                    if tasks.run?.isActive == false, tasks.run?.id == session.selectedRun?.id {
                        proxy.scrollTo("latest-task", anchor: .bottom)
                    }
                }
            }
            // Keep native glass and expanded report text inside the scrolling viewport.
            .clipped()
            VStack(spacing: 0) {
                if let error = session.error {
                    HStack(alignment: .top) {
                        Label(error, systemImage: "exclamationmark.triangle").font(.callout)
                        Spacer(minLength: 8)
                        Button("Dismiss", action: session.dismissError)
                    }
                    .padding(.horizontal, 24)
                }
                MessageInputBar(text: $session.draft, isThinking: blocked || session.isSubmitting,
                    placeholder: session.selectedRun == nil ? "Describe a task…" : "Plan a follow-up…",
                    onSend: send)
                Text(blocked ? "You can draft a task now. Finish or stop the active request before sending it." : "Send a goal to draft a plan. Review it before choosing Run this plan.")
                    .font(IvyTheme.labelFont).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.bottom, 12)
            }
            .frame(maxWidth: 900).frame(maxWidth: .infinity)
            .ivyGlassGroup()
        }
        .onAppear { if let selectedTaskID { session.select(selectedTaskID) } }
        .onChange(of: selectedTaskID) { if let selectedTaskID { session.select(selectedTaskID) } }
        .onChange(of: session.selectedTaskID) { if let id = session.selectedTaskID { onSelect?(id) } }
        .accessibilityIdentifier("ivy.workspace.tasks")
    }

    func send() { Task { await session.send(blocked: blocked) } }
}

struct TaskReportView: View {
    let run: TaskRun
    var showsGoal = true

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Label(TaskRunDisplay.status(run.phase), systemImage: TaskRunDisplay.symbol(run.phase))
                    .font(.callout.weight(.medium)).foregroundStyle(IvyTheme.moss)
                if showsGoal { Text(run.goal).font(.title2.weight(.semibold)).textSelection(.enabled) }
                Text(run.finishedAt ?? run.createdAt, format: .dateTime.month(.abbreviated).day().year().hour().minute())
                    .font(IvyTheme.labelFont).foregroundStyle(.secondary)
            }
            Divider()
            TaskFlowDiagram(steps: run.plan.steps, phase: run.phase)
            if let report = run.report, !report.isEmpty {
                Divider()
                Text("Result").font(.headline)
                MessageBlocksView(text: report)
            }
        }
        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
        .ivyGlass(cornerRadius: IvyTheme.cardRadius)
    }

}
