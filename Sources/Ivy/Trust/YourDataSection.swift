import SwiftUI
import UniformTypeIdentifiers
import IvyCore

/// Trust › Your data: saved history, the apps Ivy never sees, diagnostics and deleting every conversation.
struct YourDataSection: View {
    let environment: IvyAppEnvironment
    @ObservedObject var settings: SettingsModel
    @ObservedObject var library: ConversationLibrary
    // Observed only so the delete button follows a waiting approval.
    @ObservedObject private var brain: IvyBrain
    @ObservedObject private var live: GeminiLiveVoiceCoordinator
    @ObservedObject private var tasks: TaskEngine
    @State private var exportMessage: String?
    @State private var confirmingDelete = false

    init(environment: IvyAppEnvironment, settings: SettingsModel, library: ConversationLibrary) {
        self.environment = environment
        self.settings = settings
        self.library = library
        brain = environment.brain
        live = environment.liveCoordinator
        tasks = environment.tasks
    }

    /// Deleting the open conversation clears it, which would silently deny a waiting approval. Answer it first.
    var canDeleteAll: Bool { !library.entries.isEmpty && !environment.hasPendingApproval }

    var body: some View {
        Section {
            Toggle(isOn: saveHistory) {
                Text("Save conversations")
                Text("Keep your chats, and what was said by voice, on this Mac.")
            }
            Button("Delete All Conversations…", role: .destructive) { confirmingDelete = true }
                .disabled(!canDeleteAll)
                .confirmationDialog("Delete all \(library.entries.count) conversations?", isPresented: $confirmingDelete) {
                    Button("Delete All", role: .destructive, action: deleteAll)
                } message: {
                    Text("This permanently removes every saved conversation, archived ones too. It can't be undone.")
                }
            if environment.hasPendingApproval {
                Text("An approval is waiting. Answer it before deleting conversations.").foregroundStyle(.secondary)
            }
            if let error = library.lastError {
                Text(error).foregroundStyle(IvyTheme.danger).fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Conversation history")
        }
        Section {
            TextField("Apps", text: excludedApps, prompt: Text("App names, separated by commas"))
                .accessibilityLabel("Apps never shown to Ivy")
        } header: {
            Text("Apps never shown to Ivy")
        } footer: {
            Text("Ivy never captures your screen while one of these apps is in front. Text that looks like a key or token is always masked before sharing. Text recognition happens on this Mac, and images are never saved in history.")
        }
        Section {
            HStack(spacing: 12) {
                Button("Export Diagnostics…", action: exportDiagnostics)
                Button("Show Data Folder") {
                    NSWorkspace.shared.open(FileConversationStore.defaultDirectory.deletingLastPathComponent())
                }
            }
            if let exportMessage { Text(exportMessage).foregroundStyle(.secondary) }
        } header: {
            Text("Diagnostics")
        } footer: {
            Text("Export a report to help troubleshoot Ivy. Keys and conversations are left out.")
        }
    }

    var saveHistory: Binding<Bool> { $settings.settings.persistConversationHistory }

    var excludedApps: Binding<String> {
        Binding(
            get: { settings.settings.visionExcludedApps.joined(separator: ", ") },
            set: { settings.settings.visionExcludedApps = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        )
    }

    /// Only after the confirmation. Each deletion is `ConversationLibrary.delete`, which reports its own failure.
    /// An approval that arrived while the dialog was open is never denied this way: nothing is deleted.
    func deleteAll() {
        guard !environment.hasPendingApproval else { return }
        library.refresh()
        for entry in library.entries { library.delete(entry.id) }
    }

    /// The report is built and redacted in IvyCore; the user picks where it goes.
    func diagnosticsReport() -> String {
        let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Ivy.log")
        return DiagnosticsReport.build(
            settings: settings.settings, credentials: environment.credentials, permissions: SystemPermissionManager(),
            logTail: DiagnosticsReport.tail(of: logURL), crashReportCount: CrashDiagnosticsCollector.storedReportCount,
            wakeStats: (environment.wakeWord.wakeCount, environment.wakeWord.unansweredWakeCount))
    }

    private func exportDiagnostics() {
        let report = diagnosticsReport()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Ivy Diagnostics.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(report.utf8).write(to: url, options: .atomic)
            exportMessage = "Saved to \(url.path)."
        } catch {
            exportMessage = "Couldn't save: \(error.localizedDescription)"
        }
    }
}
