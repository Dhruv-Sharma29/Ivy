import SwiftUI
import IvyCore

/// Updated in place, so real state changes preserve the companion's view and animation lifetime.
@MainActor
final class CompanionPresentation: ObservableObject {
    @Published var mood: CompanionMood = .hidden
    @Published var caption = ""
    @Published var isMoving = false
    @Published var approval: CompanionApproval?
}

/// A small pixel-art character with explicit status. Appearance never changes the approval flow.
struct CompanionView: View {
    @ObservedObject var presentation: CompanionPresentation
    /// Only the sprite reads the levels, so only the sprite redraws when they change.
    let meter: AudioLevelMeter
    let onOpen: () -> Void
    let onEndVoice: () -> Void
    let onStopTask: () -> Void
    let onHide: () -> Void
    /// Embedders can request a still preview; the system's Reduce Motion always remains authoritative.
    var motionDisabled = false
    var onDrop: () -> Void = {}
    var onContentLayout: (CGRect) -> Void = { _ in }
    var onConfirm: (CompanionApproval, ConfirmationDecision) -> Void = { _, _ in }

    static let panelSize = CGSize(width: 280, height: 224)
    static func panelSize(hasApproval: Bool) -> CGSize {
        hasApproval ? CGSize(width: 280, height: 240 + approvalCardSize.height - 88) : panelSize
    }
    /// Room for the reason, up to `ConfirmationCardView.compactDetailLimit` of detail, and the buttons.
    static let approvalCardSize = CGSize(width: 228, height: 150)
    /// The compact card's edge: amber, because it needs you.
    static let approvalEdge = IvyTheme.attention
    private var mood: CompanionMood { presentation.mood }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if !presentation.caption.isEmpty, mood == .speaking {
                bubble(presentation.caption, lines: 3)
            }
            if case .error(let message) = mood { bubble(message, lines: 2) }
            VStack(alignment: .trailing, spacing: 4) {
                character
                if let approval = presentation.approval {
                    // The pill stays in sight, outside the drag surface, so the card's controls keep their clicks.
                    statusPill.accessibilityHidden(true) // The character's label already says an approval waits.
                    ConfirmationCardView(request: approval.request, compact: true, onReview: onOpen) { decision in
                        onConfirm(approval, decision)
                    }
                    .frame(width: Self.approvalCardSize.width, height: Self.approvalCardSize.height)
                    .ivyGlass(cornerRadius: IvyTheme.cardRadius, forceOpaque: true)
                    .overlay {
                        RoundedRectangle(cornerRadius: IvyTheme.cardRadius).strokeBorder(Self.approvalEdge, lineWidth: 1.5)
                    }
                    .id(approval.id)
                    .accessibilityIdentifier("ivy.companion.approval")
                }
            }
        }
        // Track the visible stack before padding and the fixed transparent panel frame.
        .overlay {
            CompanionDragHandle(onOpen: {}, onEndVoice: {}, onStopTask: {}, onHide: {},
                                onMoving: { _ in }, onDrop: {}, onLayout: onContentLayout, isInteractive: false)
                .accessibilityHidden(true)
        }
        .padding(8)
        .frame(width: Self.panelSize(hasApproval: presentation.approval != nil).width,
               height: Self.panelSize(hasApproval: presentation.approval != nil).height, alignment: .bottomTrailing)
        .ivyGlassGroup(spacing: 8)
    }

    /// The character, with its status pill when no approval card is showing. Both drag.
    private var character: some View {
        Button(action: onOpen) {
            VStack(spacing: 4) {
                CompanionSpriteView(mood: mood, meter: meter, motionDisabled: motionDisabled, isMoving: presentation.isMoving)
                if presentation.approval == nil { statusPill }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CompanionButtonStyle())
        .contextMenu {
            Button("Open Ivy", action: onOpen)
            Button("End Voice Session", action: onEndVoice)
            Button("Stop Task", action: onStopTask)
            Divider()
            Button("Hide for Now", action: onHide)
        }
        .help("Drag Ivy to move. Click to open. Right-click for actions.")
        .accessibilityLabel(mood.accessibilityDescription)
        .accessibilityHint("Click to open Ivy. Drag to move.")
        .accessibilityIdentifier("ivy.companion")
        // Only the character and status pill drag. Approval controls retain normal pointer routing.
        .overlay {
            CompanionDragHandle(onOpen: onOpen, onEndVoice: onEndVoice, onStopTask: onStopTask, onHide: onHide,
                                onMoving: { presentation.isMoving = $0 }, onDrop: onDrop)
                .accessibilityHidden(true)
        }
    }

    private var statusPill: some View {
        VStack(spacing: 4) {
            Label {
                Text(status).foregroundStyle(Self.statusText(for: mood))
            } icon: {
                Image(systemName: Self.symbol(for: mood)).foregroundStyle(Self.statusTint(for: mood))
            }
            .font(IvyTheme.labelFont)
            if case .working(let progress) = mood {
                ProgressView(value: max(0, min(1, progress)))
                    .progressViewStyle(.linear).frame(width: 82)
                    .tint(IvyTheme.ivy).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        // Always opaque, as `ivyGlass(forceOpaque:)` would be, but a true capsule: a radius-100 rectangle left
        // slivers beside the stroke.
        .background(IvyTheme.surface, in: .capsule)
        .overlay { Capsule().strokeBorder(Self.pillEdge(for: mood)) }
        .clipShape(.capsule)
    }

    private func bubble(_ text: String, lines: Int) -> some View {
        Text(text).font(IvyTheme.voiceFont).foregroundStyle(.primary)
            .multilineTextAlignment(.leading).lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: 260, alignment: .leading)
            .ivyGlass(cornerRadius: IvyTheme.bubbleRadius, forceOpaque: true)
            .overlay { RoundedRectangle(cornerRadius: IvyTheme.bubbleRadius).strokeBorder(Color.primary.opacity(0.08)) }
            .help(text)
    }

    private var status: String {
        switch mood {
        case .hidden, .idle: "Ivy · Ready"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .working(let progress): "Working · \(Int(max(0, min(1, progress)) * 100))%"
        case .needsApproval: "Needs approval"
        case .error: "Needs attention"
        }
    }

    static func symbol(for mood: CompanionMood) -> String {
        switch mood {
        case .hidden, .idle: "leaf"
        case .listening: "mic"
        case .thinking: "ellipsis"
        case .speaking: "speaker.wave.2"
        case .working: "checklist"
        case .needsApproval: IvyTheme.attentionSymbol
        case .error: "exclamationmark.circle"
        }
    }

    /// The pill's symbol: amber while an approval waits, red for an error, Ivy green otherwise.
    static func statusTint(for mood: CompanionMood) -> Color {
        switch mood {
        case .needsApproval: IvyTheme.attention
        case .error: IvyTheme.dangerRed
        default: IvyTheme.ivy
        }
    }

    /// The pill's words take the colour only when they need you.
    static func statusText(for mood: CompanionMood) -> Color {
        switch mood {
        case .needsApproval, .error: statusTint(for: mood)
        default: .primary
        }
    }

    static func pillEdge(for mood: CompanionMood) -> Color {
        mood == .needsApproval ? IvyTheme.attention : Color.primary.opacity(0.08)
    }
}

private struct CompanionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}
