import SwiftUI
import IvyCore

/// Summon's contents: one field (Return sends), Attach screen (⌘⇧S), the mic, and at most one line below. The line
/// never shows or answers an approval: it says one is waiting and opens Activity.
struct SummonView: View {
    /// The line under the field, most important first.
    enum Line: Equatable {
        case approval
        /// Why Return can't send right now.
        case notice(String)
        case working
        case reply(String)

        /// The approval's symbol is the same amber one the companion and Activity show.
        var symbol: String? {
            switch self {
            case .approval: IvyTheme.attentionSymbol
            case .notice: "info.circle"
            case .working, .reply: nil
            }
        }
    }

    /// Weak: the controller owns the panel that hosts this view.
    private weak var summon: SummonController?
    @ObservedObject private var brain: IvyBrain
    @ObservedObject private var tasks: TaskEngine
    @ObservedObject private var tray: AttachmentTray
    @ObservedObject private var live: GeminiLiveVoiceCoordinator
    @ObservedObject private var session: CommandBarSession
    private let onContentHeight: (CGFloat) -> Void
    @FocusState private var fieldFocused: Bool

    init(summon: SummonController, onContentHeight: @escaping (CGFloat) -> Void = { _ in }) {
        self.summon = summon
        self.onContentHeight = onContentHeight
        let environment = summon.environment
        _brain = ObservedObject(wrappedValue: environment.brain)
        _tasks = ObservedObject(wrappedValue: environment.tasks)
        _tray = ObservedObject(wrappedValue: environment.attachments)
        _live = ObservedObject(wrappedValue: environment.liveCoordinator)
        _session = ObservedObject(wrappedValue: summon.session)
    }

    /// Attach and the mic. A plain `.secondary` takes the ivy tint at secondary strength, which is pale green on
    /// the panel; full `ivy` reads at well over 3:1 in light and dark.
    static let controlColor = IvyTheme.ivy

    var line: Line? {
        if summon?.hasPendingApproval == true { return .approval }
        if let blocked = session.blocked { return .notice(blocked) }
        if brain.isThinking { return .working }
        let reply = brain.messages.last { $0.role == .model }?.text
            .split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        if let reply, !reply.isEmpty { return .reply(reply) }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "leaf.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(IvyTheme.ivy)
                    .accessibilityHidden(true)
                TextField("Ask Ivy", text: $session.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($fieldFocused)
                    .onSubmit { Task { await summon?.send() } }
                    .accessibilityLabel("Ask Ivy")
                    .accessibilityHint("Press Return to send")
                    .accessibilityIdentifier("ivy.summon.field")
                Button { Task { await summon?.attachScreen() } } label: {
                    Image(systemName: "macwindow.badge.plus")
                        .foregroundStyle(Self.controlColor)
                        .frame(width: 28, height: 28)
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .help("Attach the front window (⌘⇧S)")
                .accessibilityLabel("Attach screen")
                .accessibilityIdentifier("ivy.summon.attach")
                .disabled(summon?.canAttachScreen != true)
                Button { Task { await summon?.toggleVoice() } } label: {
                    Image(systemName: live.state.isLive ? "stop.circle.fill" : "mic")
                        .foregroundStyle(Self.controlColor)
                        .frame(width: 28, height: 28)
                }
                .help(VoiceSessionLabel.title(isLive: live.state.isLive))
                .accessibilityLabel(VoiceSessionLabel.title(isLive: live.state.isLive))
                .accessibilityIdentifier("ivy.summon.voice")
                .disabled(!live.state.isLive && brain.isThinking)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(minHeight: 44)

            AttachmentBar(tray: tray)
                .padding(.horizontal, 12)
                .padding(.bottom, tray.attachments.isEmpty && !tray.isWorking && tray.lastError == nil ? 0 : 8)

            if let line {
                Divider()
                lineView(line)
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .padding(.horizontal, 12)
            }
        }
        .buttonStyle(.borderless)
        .frame(width: SummonController.width, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .ivyGlass(cornerRadius: IvyTheme.cardRadius)
        .tint(IvyTheme.ivy)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onContentHeight($0) }
        .onAppear { fieldFocused = true }
        .onExitCommand { summon?.hide() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Summon Ivy")
    }

    @ViewBuilder
    private func lineView(_ line: Line) -> some View {
        switch line {
        case .approval:
            Button { summon?.openApproval() } label: {
                Label("Approval waiting in Ivy", systemImage: line.symbol ?? "")
                    .foregroundStyle(IvyTheme.attention)
            }
            // Opens Activity only. Approving still takes the sheet's own Do it (⌘Return there).
            .keyboardShortcut(.return, modifiers: [.command, .shift])
            .help("Review it in Activity (⌘⇧Return)")
            .accessibilityHint("Opens Activity, where you can review it. Shortcut: Command Shift Return.")
            .accessibilityIdentifier("ivy.summon.approval")
        case .notice(let text):
            Label(text, systemImage: line.symbol ?? "")
                .foregroundStyle(.secondary)
                .lineLimit(2)
        case .working:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Working on it…").foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        case .reply(let text):
            Button { summon?.openReply() } label: {
                HStack(spacing: 8) {
                    Text(text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.up.forward.app")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open this conversation in Activity")
            .accessibilityLabel("Latest reply: \(text)")
            .accessibilityHint("Opens the conversation in Activity")
            .accessibilityIdentifier("ivy.summon.reply")
        }
    }
}
