import SwiftUI
import IvyCore

struct ToolCardView: View {
    let execution: ToolExecution
    @State private var expanded = false

    init(execution: ToolExecution, initiallyExpanded: Bool = false) {
        self.execution = execution
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                if let category = execution.allowedByGrant {
                    Label("Allowed by your standing grant (\(category)). Revoke it in Trust › Allowed without asking.", systemImage: "checkmark.shield")
                        .font(IvyTheme.labelFont).foregroundStyle(.secondary)
                } else if let app = execution.allowedForTask {
                    Label("A routine action in \(app), which you approved for this task. Listed in Trust › Done without asking.",
                          systemImage: "checkmark.shield")
                        .font(IvyTheme.labelFont).foregroundStyle(.secondary)
                }
                Text("Arguments").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Text(execution.arguments).font(IvyTheme.codeFont).textSelection(.enabled)
                if let output = execution.output {
                    Text("Output").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Text(output).font(IvyTheme.codeFont).textSelection(.enabled)
                } else {
                    Text("Waiting for approval or running…").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "wrench.and.screwdriver").foregroundStyle(.secondary)
                Text(execution.name).font(.callout.weight(.medium))
                if execution.allowedByGrant != nil {
                    Image(systemName: "checkmark.shield").foregroundStyle(.secondary)
                        .help("Allowed by your standing grant")
                        .accessibilityLabel("Allowed by your standing grant")
                }
                Spacer()
                if execution.status == .running { ProgressView().controlSize(.mini) }
                Label(execution.status.rawValue.capitalized, systemImage: symbol)
                    .font(IvyTheme.labelFont)
                    .foregroundStyle(execution.status == .failed ? IvyTheme.danger : Color.secondary)
            }
            .frame(minHeight: 28)
        }
        .padding(12)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary, lineWidth: 1))
        .accessibilityIdentifier("ivy.tool.\(execution.id)")
    }

    private var symbol: String {
        switch execution.status {
        case .running: "clock"
        case .succeeded: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        }
    }
}

/// Tool cards share the timeline without becoming model messages or persisted raw payloads.
struct ChatFeedView: View {
    let messages: [ChatMessage]
    @ObservedObject var activity: ToolActivity
    var onApplyDiff: ((String) -> Void)?

    var body: some View {
        ForEach(ChatFeedTimeline.items(messages: messages, records: activity.records)) { item in
            switch item {
            case .message(let message):
                MessageRowView(message: message, onApplyDiff: onApplyDiff)
            case .tool(let execution): ToolCardView(execution: execution)
            }
        }
    }
}
