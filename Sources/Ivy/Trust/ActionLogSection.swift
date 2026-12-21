import SwiftUI
import IvyCore

/// Trust › Done without asking: what Ivy did with no card, newest first, and why it didn't ask.
struct ActionLogSection: View {
    let log: ActionLog
    @State private var entries: [ActionLog.Entry] = []

    var body: some View {
        Section {
            if entries.isEmpty {
                Text("Nothing yet. Apps Ivy opens, actions your standing answers allow, and routine steps in an app you approved for a desktop task show up here.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(entry.action)
                        Spacer(minLength: 8)
                        Text(entry.at, format: .dateTime.day().month(.abbreviated).hour().minute())
                            .font(IvyTheme.labelFont).foregroundStyle(.secondary)
                    }
                    Text(entry.why).font(.callout).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if !entries.isEmpty {
                Button("Clear Log", role: .destructive, action: log.clear)
            }
        } header: {
            Text("Done without asking")
        } footer: {
            Text("The last \(ActionLog.maxEntries) actions, kept on this Mac. Secrets are removed before anything is written.")
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: ActionLog.didChange, object: log).receive(on: RunLoop.main)) { _ in
            reload()
        }
        .accessibilityIdentifier("ivy.trust.action-log")
    }

    private func reload() { entries = log.entries }
}
