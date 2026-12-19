import SwiftUI
import IvyCore

/// Lists the owner's standing answers and revokes them. It never creates one: only the owner's click on an
/// approval card can.
struct TrustSettingsSection: View {
    let trust: TrustStore
    @State private var grants: [TrustStore.Grant] = []
    @State private var notice: String?

    var body: some View {
        SettingsCard(title: "Trust", symbol: "checkmark.shield",
                     subtitle: "Actions you let Ivy take without asking. Shell commands, scripts, deleting, sending and desktop control always ask.") {
            if let notice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }
            if grants.isEmpty {
                Text("Ivy asks before every risky action.").foregroundStyle(.secondary)
            } else {
                ForEach(grants) { grant in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ivy may \(grant.displayName)")
                            Text(Self.details(grant)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button("Revoke") {
                            trust.revoke(grant.id)
                            reload()
                        }
                        .accessibilityLabel("Revoke: \(grant.displayName)")
                    }
                    Divider()
                }
                Button("Revoke all", role: .destructive) {
                    trust.revokeAll()
                    reload()
                }
            }
        }
        .onAppear(perform: reload)
        // Grants are created, used and expire while Settings is open; the store posts from any thread.
        .onReceive(NotificationCenter.default.publisher(for: TrustStore.didChange, object: trust).receive(on: RunLoop.main)) { _ in
            reload()
        }
        .accessibilityIdentifier("ivy.settings.trust")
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
