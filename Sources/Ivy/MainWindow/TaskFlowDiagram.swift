import SwiftUI
import IvyCore

/// The plan as a quiet timeline: one row per step, its status on a line that shows the order, details on demand.
/// The engine runs steps one at a time, top to bottom.
struct TaskFlowDiagram: View {
    let steps: [TaskStep]
    var phase: TaskPhase? = nil
    var expandedDetails = false
    /// Off where the surrounding card already titles the plan.
    var showsTitle = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsTitle { Text("Steps").font(.headline) }
            if steps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if let phase {
                        Label(TaskRunDisplay.status(phase), systemImage: TaskRunDisplay.symbol(phase)).font(.body.weight(.medium))
                    }
                    Text(phase == .planning ? "Ivy is preparing the steps." : "No executable steps were produced.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                    TaskFlowNode(step: step, number: index + 1, isLast: index == steps.count - 1,
                                 order: Self.orderNote(for: index, in: steps), expandedDetails: expandedDetails)
                }
            }
            if phase == .awaitingApproval {
                Text("Ivy runs one step at a time. Risky actions still need your approval.")
                    .font(IvyTheme.labelFont).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("ivy.task.flow")
    }

    /// "After step 1 and 3" when a step waits on something other than the step just above it; nil otherwise,
    /// since the timeline already shows that order.
    static func orderNote(for index: Int, in steps: [TaskStep]) -> String? {
        let dependsOn = steps[index].dependsOn
        guard !dependsOn.isEmpty, dependsOn != (index > 0 ? [steps[index - 1].id] : []) else { return nil }
        let numbers = dependsOn.map { id in steps.firstIndex { $0.id == id }.map { String($0 + 1) } ?? id }
        return "After step " + ListFormatter.localizedString(byJoining: numbers)
    }
}

struct TaskFlowNode: View {
    let step: TaskStep
    let number: Int
    var isLast = true
    var order: String? = nil
    var expandedDetails = false
    @State private var detailsOpen = false

    private var showsDetails: Bool { expandedDetails || detailsOpen }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 4) {
                glyph.frame(width: 20, height: 20)
                if !isLast { Rectangle().fill(.separator).frame(width: 1) }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(SecretRedactor.redact(step.title)).font(.body.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button { detailsOpen.toggle() } label: {
                        Image(systemName: "chevron.right").rotationEffect(.degrees(showsDetails ? 90 : 0))
                            .frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .disabled(expandedDetails)
                    .help(showsDetails ? "Hide Details" : "Show Details")
                    .accessibilityLabel(showsDetails ? "Hide Details" : "Show Details")
                }
                if let caption {
                    Text(caption).font(.callout).foregroundStyle(captionColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showsDetails { details.padding(.top, 4) }
            }
            .padding(.bottom, isLast ? 0 : 16)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(number): \(SecretRedactor.redact(step.title)), \(statusText)")
        .accessibilityIdentifier("ivy.task.step.\(step.id)")
    }

    @ViewBuilder private var glyph: some View {
        if step.status == .running {
            ProgressView().controlSize(.small)
        } else {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(color)
        }
    }

    /// The status in words, except for a plain success (its checkmark says it), the reason a step stopped,
    /// and its order when that isn't the line above.
    private var caption: String? {
        var parts: [String] = []
        switch step.status {
        case .succeeded: break
        case .failed(let reason), .skipped(let reason):
            let reason = SecretRedactor.redact(reason)
            // "Skipped by you." already says it; don't print "Skipped: Skipped by you."
            parts.append(reason.lowercased().hasPrefix(statusText.lowercased()) ? reason : "\(statusText): \(reason)")
        default: parts.append(statusText)
        }
        if let order { parts.append(order) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var captionColor: Color {
        if case .failed = step.status { return IvyTheme.danger }
        return .secondary
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            detail("Tool", step.tool)
            detail("Arguments", arguments)
            if let output = step.output, !output.isEmpty { detail("Output", SecretRedactor.redact(output)) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: IvyTheme.codeRadius))
    }

    private func detail(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(IvyTheme.labelFont).foregroundStyle(.secondary)
            Text(value).font(IvyTheme.codeFont).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var statusText: String {
        switch step.status {
        case .pending: "Waiting"
        case .running: "Running"
        case .succeeded: "Done"
        case .failed: "Failed"
        case .skipped: "Skipped"
        case .cancelled: "Stopped"
        }
    }

    private var symbol: String {
        switch step.status {
        case .pending: "circle"
        case .running: "circle.dotted"
        case .succeeded: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        case .skipped: "arrow.uturn.right.circle"
        case .cancelled: "minus.circle"
        }
    }

    private var color: Color {
        switch step.status {
        case .succeeded, .running: IvyTheme.ivy
        case .failed: IvyTheme.danger
        default: .secondary
        }
    }

    private var arguments: String {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let safe = TaskStep.persistedArguments(for: step.tool, arguments: step.arguments)
            return SecretRedactor.redact(String(decoding: try encoder.encode(safe), as: UTF8.self))
        } catch {
            return "Couldn't display arguments: \(error.localizedDescription)"
        }
    }
}
