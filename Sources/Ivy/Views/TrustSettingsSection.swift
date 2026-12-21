import SwiftUI
import IvyCore

/// Lists the owner's standing answers and revokes them. It never creates one: only the owner's click on an
/// approval card can.
struct TrustSettingsSection: View {
    let trust: TrustStore
    @State private var grants: [TrustStore.Grant] = []
    @State private var notice: String?

    var body: some View {
        Section {
            if let notice {
                Text(notice).foregroundStyle(.secondary)
            }
            if grants.isEmpty {
                Text("Ivy asks before every risky action, except routine steps in an app you approved for a desktop task.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(grants) { grant in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Ivy may \(grant.displayName)")
                        Text(Self.details(grant)).font(IvyTheme.labelFont).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("Revoke") { revoke(grant) }
                        .accessibilityLabel("Revoke: \(grant.displayName)")
                }
            }
            if !grants.isEmpty {
                Button("Revoke All", role: .destructive, action: trust.revokeAll)
            }
        } header: {
            Text("Your answers")
        } footer: {
            Text("Actions you let Ivy take without asking. Only your click on an approval card adds one.")
        }
        .onAppear(perform: reload)
        // Grants are created, used and expire while Settings is open; the store posts from any thread.
        .onReceive(NotificationCenter.default.publisher(for: TrustStore.didChange, object: trust).receive(on: RunLoop.main)) { _ in
            reload()
        }
        .accessibilityIdentifier("ivy.settings.trust")
    }

    /// The store posts `didChange`, which reloads the list.
    func revoke(_ grant: TrustStore.Grant) {
        trust.revoke(grant.id)
    }

    private func reload() {
        grants = trust.grants
        notice = trust.notice
    }

    static func details(_ grant: TrustStore.Grant) -> String {
        let level = grant.expiresAt.map { "Until Ivy quits or \($0.formatted(date: .omitted, time: .shortened))" } ?? "Always"
        let created = grant.createdAt.formatted(date: .abbreviated, time: .shortened)
        let lastUsed = grant.lastUsedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "never"
        return "\(level) · granted \(created) · uses: \(grant.useCount) · last used \(lastUsed)"
    }
}

/// One kind of action Ivy always asks about. The reasons live here, beside `TrustPolicy`'s locked groups; a test
/// checks that every example is a real tool and stays locked.
struct AlwaysAsk: Identifiable {
    let title: String
    let reason: String
    /// Category ids as `TrustPolicy.categoryID` writes them.
    let examples: [String]
    var id: String { title }

    static let all: [AlwaysAsk] = [
        AlwaysAsk(title: "Run code or scripts", reason: "Code can do anything your account can.",
                  examples: ["run_shell", "run_applescript", "project_run", "git_write:commit"]),
        AlwaysAsk(title: "Delete or overwrite files", reason: "A deleted or overwritten file may not come back.",
                  examples: ["file_op:delete", "file_op:write"]),
        AlwaysAsk(title: "Send or publish as you", reason: "Other people see it in your name, and it can't be unsent.",
                  examples: ["github:comment", "github:create_draft_pr", "git_remote:push"]),
        AlwaysAsk(title: "Risky steps in apps Ivy controls",
                  reason: "You approve the app once per task. Dragging, shortcuts, Return or Delete, text with a line break, and buttons like Delete, Send or Pay still ask every time.",
                  examples: ["ui_drag", "ui_key"]),
        AlwaysAsk(title: "Share private data with Gemini", reason: "Notes, contacts, mail, the clipboard and screenshots leave your Mac.",
                  examples: ["notes:read", "contacts", "mail_inbox", "clipboard:read", "screenshot"]),
        AlwaysAsk(title: "Leave something lasting", reason: "Clipboard changes, follow-ups and memories outlast the request.",
                  examples: ["clipboard:write", "schedule_followup", "remember"]),
        AlwaysAsk(title: "Turn Wi-Fi off", reason: "It cuts Ivy off, so Ivy couldn't turn it back on.",
                  examples: ["network_bluetooth:wifi_off"]),
    ]
}

/// Read-only: nothing here can be granted, whatever the owner answers on a card.
struct AlwaysAsksSection: View {
    var body: some View {
        Section {
            ForEach(AlwaysAsk.all) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                    Text(item.reason).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Always asks")
        } footer: {
            Text("Ivy asks every time before these, and you can't turn that off.")
        }
        .accessibilityIdentifier("ivy.trust.always-asks")
    }
}
