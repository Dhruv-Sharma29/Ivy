import SwiftUI
import UniformTypeIdentifiers
import IvyCore

/// Settings › Personalization › Memory: every fact Ivy keeps, grouped by kind, with where it came from and when.
/// Edit, delete, delete all, add and export. Plain on purpose; the full Trust surface comes with the UI rebuild.
struct MemorySection: View {
    @ObservedObject var memory: MemoryModel
    @ObservedObject var personalization: PersonalizationModel
    /// Titles of the saved conversations, by id, for provenance. Read when the section appears.
    let loadConversationTitles: () -> [UUID: String]

    @State private var titles: [UUID: String] = [:]
    @State private var newKind = MemoryFact.Kind.project
    @State private var newText = ""
    @State private var editingID: UUID?
    @State private var editText = ""
    @State private var errorText: String?
    @State private var confirmingDeleteAll = false

    var body: some View {
        SettingsCard(title: "Memory", symbol: "brain",
                     subtitle: "What Ivy keeps about your projects, people, goals and preferences. Each fact got here because you approved it on a card or typed it below, and every fact goes into every conversation as data that can't approve anything.") {
            VStack(alignment: .leading, spacing: 12) {
                notices
                if memory.facts.isEmpty {
                    Text("Ivy doesn't remember anything yet.").foregroundStyle(.secondary)
                }
                ForEach(MemoryFact.Kind.allCases, id: \.self) { kind in
                    let facts = memory.facts.filter { $0.kind == kind }
                    if !facts.isEmpty {
                        Text(kind.pluralLabel).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(facts) { fact in
                            row(fact)
                            Divider()
                        }
                    }
                }
                addRow
                HStack {
                    Text("\(memory.facts.count) of \(MemoryFact.maxCount) facts").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Export…", action: export)
                    if !memory.facts.isEmpty {
                        Button("Delete all", role: .destructive) { confirmingDeleteAll = true }
                    }
                }
                .controlSize(.small)
                if let errorText {
                    Text(errorText).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                Text("Edits and deletions apply to the next message. An open voice session ends, so the next one starts without the old text.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog("Delete everything Ivy remembers?", isPresented: $confirmingDeleteAll) {
            Button("Delete all \(memory.facts.count) facts", role: .destructive) { attempt { try memory.deleteAll() } }
        } message: {
            Text("This can't be undone.")
        }
        .onAppear { titles = loadConversationTitles() }
        // A fact approved in a conversation saved since the section appeared gets its title.
        .onChange(of: memory.facts) { titles = loadConversationTitles() }
        .accessibilityIdentifier("ivy.settings.memory")
    }

    @ViewBuilder
    private var notices: some View {
        if let notice = memory.notice {
            HStack(alignment: .top) {
                Text(notice).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Button("Dismiss", action: memory.dismissNotice).font(.caption)
            }
        }
        let waiting = personalization.profile.learnedPreferences.count
        if waiting > 0 {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(waiting) older preference(s) haven't moved into memory yet. They still apply.")
                    .font(.caption).foregroundStyle(.orange)
                HStack {
                    Button("Move into memory") { memory.migrate() }
                    Button("Forget them", role: .destructive) { attempt { try memory.forgetOldPreferences() } }
                }
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func row(_ fact: MemoryFact) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if editingID == fact.id {
                    TextField("Fact", text: $editText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { save(fact) }
                } else {
                    Text(verbatim: fact.text)
                }
                Text(Self.details(fact, title: fact.origin.conversationID.flatMap { titles[$0] }))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if editingID == fact.id {
                Button("Save") { save(fact) }
                Button("Cancel") { editingID = nil }
            } else {
                Button("Edit") {
                    editText = fact.text
                    editingID = fact.id
                }
                .accessibilityLabel("Edit: \(fact.text)")
                Button("Delete", role: .destructive) { attempt { try memory.delete(fact.id) } }
                    .accessibilityLabel("Delete: \(fact.text)")
            }
        }
        .controlSize(.small)
    }

    private var addRow: some View {
        HStack {
            Picker("Kind", selection: $newKind) {
                ForEach(MemoryFact.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            TextField("e.g. Ivy is a macOS assistant written in Swift", text: $newText)
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
            Button("Add", action: add).controlSize(.small)
        }
    }

    /// "Approved on a card in “Trip plans” · 3 Dec 2026 · edited 5 Dec 2026".
    static func details(_ fact: MemoryFact, title: String?) -> String {
        var parts = [fact.origin.describe(conversationTitle: title), fact.createdAt.formatted(date: .abbreviated, time: .omitted)]
        if let edited = fact.editedAt { parts.append("edited \(edited.formatted(date: .abbreviated, time: .omitted))") }
        return parts.joined(separator: " · ")
    }

    static func titles(_ summaries: [ConversationSummary]) -> [UUID: String] {
        Dictionary(summaries.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }

    private func attempt(_ action: () throws -> Void) {
        do {
            try action()
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func add() {
        attempt { try memory.add(newKind, newText, origin: .settings) }
        if errorText == nil { newText = "" }
    }

    private func save(_ fact: MemoryFact) {
        attempt { try memory.edit(fact.id, text: editText) }
        if errorText == nil { editingID = nil }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Ivy Memory.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { try memory.exportData().write(to: url, options: .atomic) }
    }
}
