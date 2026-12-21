import SwiftUI
import UniformTypeIdentifiers
import IvyCore

/// Settings › Ivy › More about you: emoji, region, about me, favourite apps, custom instructions and shortcuts.
/// Personality and answer length sit above it in the Ivy group (`personalityChoices`, `answerLengthChoices`).
/// What Ivy remembers is in Trust (`MemorySection`). Nothing here can change what Ivy is allowed to do.
struct PersonalizationPanel: View {
    @ObservedObject var model: PersonalizationModel

    @State private var instructions = ""
    @State private var about: [String: String] = [:]
    @State private var apps: [String: String] = [:]
    @State private var newTrigger = ""
    @State private var newPrompt = ""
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

            DisclosureGroup("Shortcuts") {
                ForEach(model.profile.shortcuts) { shortcut in
                    HStack(alignment: .top) {
                        Text(shortcut.trigger).font(.system(size: 11, design: .monospaced))
                        Text(shortcut.prompt).font(IvyTheme.labelFont).foregroundStyle(.secondary).lineLimit(2)
                        Spacer()
                        Button { model.removeShortcut(shortcut.id) } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(shortcut.trigger)")
                    }
                }
                HStack {
                    TextField("/standup", text: $newTrigger).textFieldStyle(.roundedBorder).frame(width: 90)
                    TextField("What it asks Ivy", text: $newPrompt).textFieldStyle(.roundedBorder)
                    Button("Add", action: addShortcut).controlSize(.small)
                }
                Text("Type the shortcut as a message to send its text. It never approves anything for you.")
                    .font(IvyTheme.labelFont).foregroundStyle(.secondary)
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
        attempt("Shortcut added.") { try model.addShortcut(trigger: newTrigger, prompt: newPrompt) }
        if errorText == nil {
            newTrigger = ""
            newPrompt = ""
        }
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
