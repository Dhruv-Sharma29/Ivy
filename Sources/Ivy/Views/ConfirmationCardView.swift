import SwiftUI
import IvyCore

public struct ConfirmationCardView: View {
    public let request: ConfirmationRequest
    public let onConfirm: (ConfirmationDecision) -> Void
    private let compact: Bool
    /// Opens the full card (the main window's sheet). Offered instead of "Do it" when this card can't approve.
    private let onReview: () -> Void
    @State private var hasResponded: Bool = false

    public init(request: ConfirmationRequest, compact: Bool = false, onReview: @escaping () -> Void = {},
                onConfirm: @escaping (ConfirmationDecision) -> Void) {
        self.request = request
        self.compact = compact
        self.onReview = onReview
        self.onConfirm = onConfirm
    }

    /// The longest `detail` the compact card tries to show. Anything longer is approved on the full card.
    static let compactDetailLimit = (characters: 160, lines: 4)
    static let compactDetailFont = Font.system(size: 12)

    /// Nothing is approved without its content on screen. The compact card can approve only a short `detail`, and
    /// only when the laid-out text fits whole (see `compactBody`); a longer one, or one whose exact text matters most
    /// (`requiresFullReview`), is approved on the full card, which the compact card offers to open instead.
    static func canApprove(_ request: ConfirmationRequest, compact: Bool) -> Bool {
        guard compact else { return true }
        return !request.requiresFullReview && fitsCompact(request.detail)
    }

    static func fitsCompact(_ detail: String) -> Bool {
        detail.count <= compactDetailLimit.characters
            && detail.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count <= compactDetailLimit.lines
    }

    public var body: some View {
        Group {
            if compact { compactBody } else { fullBody }
        }
        .padding(compact ? 10 : 12)
        .tint(IvyTheme.ivy)
    }

    private var reasonText: some View {
        Text(compact ? request.companionReason : request.title)
            .font(.system(size: compact ? 12 : 13, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help([request.companionReason, request.title, request.prompt, request.detail].joined(separator: "\n\n"))
            .accessibilityIdentifier("ivy.approval.reason")
    }

    /// The real layout decides: "Do it" appears only in the arrangement that shows every line of the detail, and
    /// `ViewThatFits` picks it only when that whole arrangement fits the card. Otherwise the card offers Review.
    @ViewBuilder private var compactBody: some View {
        if Self.canApprove(request, compact: true) {
            ViewThatFits(in: .vertical) {
                compactLayout(showingDetail: true)
                compactLayout(showingDetail: false)
            }
        } else {
            compactLayout(showingDetail: false)
        }
    }

    private func compactLayout(showingDetail: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            reasonText
            if showingDetail, !request.detail.isEmpty {
                // What is being approved: full-strength text (secondary measured 3.95:1 on the light surface).
                Text(verbatim: request.detail)
                    .font(Self.compactDetailFont)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("ivy.approval.details")
            }
            HStack(spacing: 8) {
                cancelButton
                if showingDetail {
                    approveButton
                    if let category = request.trustCategory { compactGrantMenu(category) }
                } else {
                    reviewButton
                }
            }
        }
    }

    private var fullBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            reasonText
            if request.requiresFullReview {
                Text(verbatim: request.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("ivy.approval.details")
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                cancelButton
                approveButton
            }
            if let category = request.trustCategory {
                TrustGrantButtons(category: category, respond: respond).disabled(hasResponded)
            }
        }
    }

    private var cancelButton: some View {
        Button(role: .cancel) {
            respond(.deny)
        } label: {
            Text("Cancel")
                .frame(minWidth: compact ? 48 : 64, maxWidth: compact ? .infinity : nil,
                       minHeight: compact ? 28 : nil)
        }
        .companionApprovalButtonStyle(compact: compact, prominent: false)
        .keyboardShortcut(.escape, modifiers: [])
        .disabled(hasResponded)
        .accessibilityHint("Refuses this action. Nothing will run.")
        .accessibilityIdentifier("ivy.approval.cancel")
    }

    private var reviewButton: some View {
        Button(action: onReview) {
            Text("Review…")
                .bold()
                .onIvyLabel()
                .frame(minWidth: 48, maxWidth: .infinity, minHeight: 28)
        }
        .companionApprovalButtonStyle(compact: compact, prominent: true)
        // No keyboard shortcut: Command Return must never approve, or even look like it does, from here.
        .disabled(hasResponded)
        .accessibilityHint("Opens Ivy to show exactly what this will do before you approve it.")
        .accessibilityIdentifier("ivy.approval.review")
    }

    private var approveButton: some View {
        Group {
            Button {
                respond(.allowOnce)
            } label: {
                Text("Do it")
                    .bold()
                    .onIvyLabel()
                    .frame(minWidth: compact ? 48 : 64, maxWidth: compact ? .infinity : nil,
                           minHeight: compact ? 28 : nil)
            }
            .companionApprovalButtonStyle(compact: compact, prominent: true)
            .tint(IvyTheme.ivy)
            // Deliberate chord, not plain Return: a stray Return while typing must never approve a risky action.
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(hasResponded)
            .accessibilityLabel("Do it")
            .accessibilityHint("Approves and runs this action. Shortcut: Command Return.")
            .accessibilityIdentifier("ivy.approval.confirm")
        }
    }

    /// The companion card has no room for another button, so the session answer sits behind a menu that names the
    /// category. "Always allow" is offered only on the full card and sheet, behind its second confirmation.
    private func compactGrantMenu(_ category: TrustCategory) -> some View {
        Menu {
            Button(TrustGrantButtons.sessionTitle(category)) { respond(.allowForSession) }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(hasResponded)
        .accessibilityLabel("More approval options")
        .accessibilityIdentifier("ivy.approval.more")
    }

    private func respond(_ decision: ConfirmationDecision) {
        guard !hasResponded else { return }
        hasResponded = true
        onConfirm(decision)
    }
}

/// "Allow for this session" and "Always allow" for a grantable category. "Always" asks once more, naming the
/// category, because it outlives this card and this launch.
struct TrustGrantButtons: View {
    let category: TrustCategory
    let respond: (ConfirmationDecision) -> Void
    @State private var confirmingAlways = false

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(Self.sessionTitle(category)) { respond(.allowForSession) }
                .help("Ivy may \(category.displayName) without asking until it quits, for at most 8 hours.")
                .accessibilityIdentifier("ivy.approval.allowSession")
            Button("Always Allow…") { confirmingAlways = true }
                .help("Ivy may \(category.displayName) without asking until you revoke it in \(Self.revokePlace).")
                .accessibilityIdentifier("ivy.approval.allowAlways")
        }
        .controlSize(.small)
        .confirmationDialog("Always allow Ivy to \(category.displayName) without asking?", isPresented: $confirmingAlways) {
            Button("Always Allow") { respond(.allowAlways) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can revoke this at any time in \(Self.revokePlace).")
        }
    }

    /// Where standing answers are listed and revoked.
    static let revokePlace = "Trust › \(TrustSection.allowed.rawValue)"

    static func sessionTitle(_ category: TrustCategory) -> String {
        "Allow for this session: \(category.displayName)"
    }
}

/// Companion decisions stay legible even when this floating panel isn't the active window.
private extension View {
    @ViewBuilder func companionApprovalButtonStyle(compact: Bool, prominent: Bool) -> some View {
        if compact { self.buttonStyle(CompanionDecisionStyle(prominent: prominent)) }
        else { self.ivyGlassButtonStyle(prominent: prominent) }
    }
}

private struct CompanionDecisionStyle: ButtonStyle {
    let prominent: Bool
    func makeBody(configuration: Configuration) -> some View {
        CompanionDecisionLabel(configuration: configuration, prominent: prominent)
    }
}

private struct CompanionDecisionLabel: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(prominent ? IvyTheme.onIvy : Color.primary)
            .background(prominent ? IvyTheme.ivy : Color.primary.opacity(hovering && isEnabled ? 0.12 : 0.06),
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.6 : 0.10))
            }
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
            .onHover { hovering = $0 }
    }
}
