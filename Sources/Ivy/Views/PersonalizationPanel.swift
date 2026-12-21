import SwiftUI
import UniformTypeIdentifiers
import IvyCore

/// Settings › Ivy › More about you: emoji, region, about me, favourite apps, custom instructions and skills.
/// Personality and answer length sit above it in the Ivy group (`personalityChoices`, `answerLengthChoices`).
/// What Ivy remembers is in Trust (`MemorySection`). Nothing here can change what Ivy is allowed to do.
struct PersonalizationPanel: View {
    @ObservedObject var model: PersonalizationModel
    /// The tools this Ivy has, for checking an imported skill's tool list.
    var knownTools: Set<String> = []

    @State private var instructions = ""
    @State private var about: [String: String] = [:]
    @State private var apps: [String: String] = [:]
    @State private var newTrigger = ""
    @State private var newPrompt = ""
    @State private var newSummary = ""
    /// An imported skill waiting for the owner to read it and choose Add Skill.
    @State private var reviewing: SkillFile.Imported?
    @State private var errorText: String?
    @State private var savedText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsToggle(title: "Occasional emoji", isOn: Binding(get: { model.profile.useEmoji }, set: { model.setUseEmoji($0) }))
            Divider()

            RegionalPreferencesView()

            Divider()

            DisclosureGroup("About you") {
                ForEach(PersonalizationProfile.AboutField.editableCases, id: \.self) { field in
                    TextField(field.label, text: aboutBinding(field.rawValue))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveAbout)
                }
                Button("Save", action: saveAbout).controlSize(.small)
                Text("No addresses, ID numbers or passwords: Ivy refuses to store them.")
                    .font(IvyTheme.labelFont).foregroundStyle(.secondary)
            }

            DisclosureGroup("Favourite apps") {
                ForEach(PersonalizationProfile.AppRole.allCases, id: \.self) { role in
                    TextField("My \(role.rawValue) (app name)", text: appBinding(role.rawValue))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveApps)
                }
                Button("Save", action: saveApps).controlSize(.small)
            }

            DisclosureGroup("Custom instructions") {
                TextEditor(text: $instructions)
                    .font(.body)
                    .frame(height: 70)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                HStack {
                    Text("\(instructions.count)/\(PersonalizationProfile.maxCustomInstructions)")
                        .font(IvyTheme.labelFont).foregroundStyle(.secondary)
                    Spacer()
                    Button("Save", action: saveInstructions).controlSize(.small)
                }
            }

            DisclosureGroup("Skills") {
                ForEach(model.profile.shortcuts) { skill in
                    HStack(alignment: .top) {
                        Text(skill.trigger).font(IvyTheme.codeFont)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(skill.summary ?? skill.prompt).font(IvyTheme.labelFont).foregroundStyle(.secondary).lineLimit(2)
                            if let tools = skill.tools {
                                Text("Only: " + tools.joined(separator: ", ")).font(IvyTheme.labelFont).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Export…") { exportSkill(skill) }.controlSize(.small)
                        Button { model.removeShortcut(skill.id) } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(skill.trigger)")
                    }
                }
                HStack {
                    TextField("/standup", text: $newTrigger).textFieldStyle(.roundedBorder).frame(width: 90)
                    TextField("What it asks Ivy", text: $newPrompt).textFieldStyle(.roundedBorder)
                }
                HStack {
                    TextField("Description (optional)", text: $newSummary).textFieldStyle(.roundedBorder)
                    Button("Add", action: addShortcut).controlSize(.small)
                    Button("Import Skill…", action: importSkill).controlSize(.small)
                }
                Text("Type a skill as a message, like /standup, to send its instructions. A skill with a tool list may use only those tools. It never approves anything for you: risky steps still ask.")
                    .font(IvyTheme.labelFont).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .sheet(item: Binding(get: { reviewing.map(SkillReview.init) }, set: { if $0 == nil { reviewing = nil } })) { review in
                SkillReviewSheet(imported: review.imported) {
                    attempt("Skill added.") {
                        try model.addShortcut(trigger: review.imported.skill.trigger, prompt: review.imported.skill.prompt,
                                              summary: review.imported.skill.summary, tools: review.imported.skill.tools)
                    }
                    reviewing = nil
                }
            }

            HStack {
                Button("Export…", action: exportProfile)
                Button("Import…", action: importProfile)
                Spacer()
                Button("Reset", role: .destructive) { model.reset(); loadDrafts() }
            }
            .controlSize(.small)

            if let errorText {
                Text(errorText).font(IvyTheme.labelFont).foregroundStyle(IvyTheme.danger).fixedSize(horizontal: false, vertical: true)
            } else if let savedText {
                PositiveLabel(title: savedText).font(IvyTheme.labelFont)
            }
            if let notice = model.notice {
                Text(notice).font(IvyTheme.labelFont).foregroundStyle(IvyTheme.attention).fixedSize(horizontal: false, vertical: true)
            }
            Text("Changes apply to chat now and to the next voice session.")
                .font(IvyTheme.labelFont).foregroundStyle(.secondary)
        }
        .font(.body)
        .disclosureGroupStyle(SettingsDisclosureStyle())
        .onAppear(perform: loadDrafts)
    }

    var personalityChoices: SettingsChoiceCards<Int> {
        SettingsChoiceCards(title: "Personality", detail: "Choose Ivy’s tone.",
            selection: Binding(get: { model.profile.sass }, set: { model.setSass($0) }),
            options: [(0, "Polite", "Kind and direct"), (1, "Light", "Gentle humor"),
                      (2, "Ivy", "Playful sarcasm"), (3, "Roast", "Sharper teasing"),
                      (PersonalizationProfile.conciergeSass, "Concierge", "Courteous and composed")])
    }

    var answerLengthChoices: SettingsChoiceCards<PersonalizationProfile.ResponseLength> {
        SettingsChoiceCards(title: "Answer length", detail: "How much detail to include in a reply.",
            selection: Binding(get: { model.profile.responseLength }, set: { model.setResponseLength($0) }),
            options: [(.brief, "Brief", "Just the essentials"), (.balanced, "Balanced", "Helpful context"),
                      (.detailed, "Detailed", "More explanation")])
    }

    // MARK: - Drafts

    private func aboutBinding(_ key: String) -> Binding<String> {
        Binding(get: { about[key] ?? "" }, set: { about[key] = $0 })
    }

    private func appBinding(_ key: String) -> Binding<String> {
        Binding(get: { apps[key] ?? "" }, set: { apps[key] = $0 })
    }

    private func loadDrafts() {
        instructions = model.profile.customInstructions
        about = model.profile.aboutMe
        apps = model.profile.favoriteApps
    }

    private func attempt(_ success: String, _ action: () throws -> Void) {
        do {
            try action()
            errorText = nil
            savedText = success
        } catch {
            errorText = error.localizedDescription
            savedText = nil
        }
    }

    private func saveAbout() {
        attempt("Saved.") {
            try model.update { $0.aboutMe = about.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty } }
        }
        about = model.profile.aboutMe
    }

    private func saveApps() {
        attempt("Saved.") {
            try model.update { $0.favoriteApps = apps.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty } }
        }
        apps = model.profile.favoriteApps
    }

    private func saveInstructions() {
        attempt("Saved.") { try model.update { $0.customInstructions = instructions } }
    }

    private func addShortcut() {
        attempt("Skill added.") {
            try model.addShortcut(trigger: newTrigger, prompt: newPrompt, summary: newSummary.isEmpty ? nil : newSummary)
        }
        if errorText == nil {
            newTrigger = ""
            newPrompt = ""
            newSummary = ""
        }
    }

    private func exportSkill(_ skill: UserShortcut) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(skill.trigger.dropFirst()) + "." + SkillFile.fileExtension
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt("Exported \(skill.trigger).") { try SkillFile.export(skill).write(to: url, options: .atomic) }
    }

    /// Reads a file the owner picks and shows it for review; nothing is added until they choose Add Skill.
    private func importSkill() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: SkillFile.fileExtension) ?? .json, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt("") { reviewing = try SkillFile.read(Data(contentsOf: url), knownTools: knownTools) }
        if errorText == nil { savedText = nil }
    }

    // MARK: - Import / export (user-chosen files only)

    private func exportProfile() {
        // What Ivy remembers has its own export in the Memory section.
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Ivy Personalization.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt("Exported.") { try model.exportData().write(to: url, options: .atomic) }
    }

    private func importProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt("Imported.") {
            let dropped = try model.importData(Data(contentsOf: url))
            if !dropped.isEmpty { throw PersonalizationError.invalid("Imported, but some fields were dropped: " + dropped.joined(separator: " ")) }
        }
        loadDrafts()
    }
}

/// Identity for the review sheet.
struct SkillReview: Identifiable {
    let imported: SkillFile.Imported
    var id: String { imported.skill.trigger }
}

/// Everything an imported skill would do, shown in full before it is added. Someone else wrote it.
struct SkillReviewSheet: View {
    let imported: SkillFile.Imported
    let add: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add \(imported.skill.trigger)?").font(IvyTheme.titleFont)
            if let summary = imported.skill.summary { Text(summary).foregroundStyle(.secondary) }
            Text(imported.skill.tools.map { "May use only: " + $0.joined(separator: ", ") } ?? "May use any of Ivy's tools.")
                .font(.callout)
            Text("Instructions").font(IvyTheme.labelFont).foregroundStyle(.secondary)
            ScrollView {
                Text(imported.skill.prompt).font(IvyTheme.codeFont).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 120, maxHeight: 240)
            ForEach(imported.notes, id: \.self) { note in
                Label(note, systemImage: IvyTheme.attentionSymbol).foregroundStyle(IvyTheme.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Someone else wrote this. Read it before adding: Ivy will send these instructions as your message whenever you type \(imported.skill.trigger). Risky steps still ask.")
                .font(IvyTheme.labelFont).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Add Skill", action: add).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
