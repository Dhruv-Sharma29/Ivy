import SwiftUI
import IvyCore

/// Trust › Your data: the triggers Ivy is holding and a log of everything it did on its own initiative. Ivy only
/// notifies about what the owner asked for, started or switched on. The routine itself is in Settings.
struct ProactiveActivitySection: View {
    @ObservedObject var proactive: ProactiveEngine
    @State private var errorText: String?

    var body: some View {
        Section {
            let pending = proactive.triggers.filter(\.isEnabled)
            if pending.isEmpty {
                Text("Nothing scheduled. Ask Ivy to remind you of something.").foregroundStyle(.secondary)
            }
            ForEach(pending) { trigger in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(trigger.message).lineLimit(2)
                        Text(Self.describe(trigger)).font(IvyTheme.labelFont).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { proactive.remove(trigger.id) }
                        .accessibilityLabel("Remove \(trigger.message)")
                }
            }
            Button("Watch a Folder…", action: watchFolder)
                .help("Notify me when something new appears in a folder I choose")
            if let errorText {
                Text(errorText).foregroundStyle(IvyTheme.danger)
            }
        } header: {
            Text("Waiting to notify you")
        }
        Section {
            let recent = Array(proactive.activity.suffix(10).reversed())
            if recent.isEmpty {
                Text("Ivy hasn't spoken first yet.").foregroundStyle(.secondary)
            }
            ForEach(recent) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.message).lineLimit(2)
                    Text("\(entry.date.formatted(date: .abbreviated, time: .shortened)) · \(Self.outcome(entry.outcome)) · \(entry.reason)")
                        .font(IvyTheme.labelFont).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        } header: {
            Text("What Ivy did on its own")
        } footer: {
            Text("The last 10 notifications Ivy sent, held or skipped, and why.")
        }
    }

    /// The folder is always one the user picked in the open panel; Ivy never chooses it.
    private func watchFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Watch"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try proactive.add(ProactiveTrigger(
                kind: .watch, schedule: .whenCondition, condition: .fileAppeared(folder: url.path),
                message: "New in \(url.lastPathComponent)", createdBy: .user, createdAt: proactive.currentDate))
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }

    static func describe(_ trigger: ProactiveTrigger) -> String {
        switch (trigger.schedule, trigger.condition) {
        case (.at(let date), _):
            return date.formatted(date: .abbreviated, time: .shortened)
        case (.daily(let hour, let minute, _), _):
            return String(format: "Every day at %02d:%02d", hour, minute)
        case (_, .appLaunched(let app)?): return "When \(app) opens"
        case (_, .appQuit(let app)?): return "When \(app) quits"
        case (_, .batteryBelow(let percent)?): return "When the battery drops below \(percent)%"
        case (_, .fileAppeared(let folder)?): return "When something new appears in \(folder)"
        case (.whenCondition, nil): return "Waiting"
        }
    }

    static func outcome(_ outcome: ProactiveActivity.Outcome) -> String {
        switch outcome {
        case .delivered: return "shown"
        case .deferred: return "held for the digest"
        case .duplicate: return "skipped (already shown)"
        case .disabled: return "skipped (turned off)"
        }
    }
}
