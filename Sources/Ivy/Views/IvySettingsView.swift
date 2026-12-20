import SwiftUI
import IvyCore

/// Ivy Settings: one page with the few things the owner changes. Privacy, memory and permissions are in Trust.
struct IvySettingsView: View {
    let environment: IvyAppEnvironment
    @ObservedObject var settings: SettingsModel
    @ObservedObject var wakeWord: WakeWordController
    @ObservedObject private var personalization: PersonalizationModel
    @State private var calendarsText = ""
    @State private var briefingExpanded: Bool
    @State private var moreAboutYouExpanded = false

    init(environment: IvyAppEnvironment, settings: SettingsModel, wakeWord: WakeWordController, briefingExpanded: Bool = false) {
        self.environment = environment
        self.settings = settings
        self.wakeWord = wakeWord
        self.personalization = environment.personalization
        _briefingExpanded = State(initialValue: briefingExpanded)
    }

    var body: some View {
        Form {
            Section {
                Picker("Voice shortcut", selection: voiceShortcut) {
                    ForEach(PushToTalkShortcut.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                PushToTalkRegistrationView(status: environment.pushToTalkShortcutStatus)
                Toggle(isOn: heyIvy) {
                    Text("Wake with “Hey Ivy”")
                    Text("Keeps the microphone open, except while your Mac is locked. Wake detection stays on this Mac.")
                }
                if let wakeStatus {
                    Label(wakeStatus.text, systemImage: "mic").foregroundStyle(wakeStatus.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Picker("Spoken answer length", selection: spokenAnswerLength) {
                    Text("Brief").tag(VoiceResponseLength.brief)
                    Text("Normal").tag(VoiceResponseLength.normal)
                    Text("Detailed").tag(VoiceResponseLength.detailed)
                }
            } header: {
                Text("Voice")
            } footer: {
                Text("Hold the shortcut to speak and release to send. Spoken answer length applies after restarting Ivy.")
            }

            Section("Ivy") {
                personalChoices.personalityChoices
                personalChoices.answerLengthChoices
                Toggle(isOn: showOnScreen) {
                    Text("Show Ivy on screen")
                    Text("The pixel-art Ivy reacts while listening, speaking or working. Respects Reduce Motion.")
                }
                DisclosureGroup("More about you", isExpanded: $moreAboutYouExpanded) {
                    personalChoices
                }
            }

            Section {
                RoutineSection(routines: environment.proactive.routines, part: .switchAndTime) { await runRoutine($0) }
                DisclosureGroup("Days, steps and review", isExpanded: $briefingExpanded) {
                    RoutineSection(routines: environment.proactive.routines, part: .details) { await runRoutine($0) }
                }
                TextField("Briefing calendars", text: $calendarsText, prompt: Text("Calendar names, separated by commas"))
                    .onSubmit(saveCalendars)
                    .onChange(of: calendarsText) { saveCalendars() }
                Toggle(isOn: quietHours) {
                    Text("Quiet hours")
                    Text("Notifications wait and arrive as one digest afterwards.")
                }
                if settings.settings.quietHoursEnabled {
                    MinutesTimePicker(title: "From", minutes: quietStart)
                    MinutesTimePicker(title: "To", minutes: quietEnd)
                }
            } header: {
                Text("Routines")
            } footer: {
                Text("Briefing calendars also drive a heads-up 10 minutes before each event. Clear the field to stop heads-ups. Ivy reads only each event's title and start time.")
            }

            Section {
                Toggle("Open Ivy at login", isOn: openAtLogin)
                CredentialRow(key: .geminiAPIKey, credentials: environment.credentials) { environment.brain.refreshCredentialStatus() }
                Toggle(isOn: commandBarShortcut) {
                    Text("Quick command bar")
                    Text("Press ⌃⌥⌘K to open a quick prompt.")
                }
                Toggle(isOn: screenHelpShortcut) {
                    Text("Screen-help shortcut")
                    Text("Press ⌃⌥⌘S to show Ivy your screen.")
                }
                Button("Show introduction") {
                    environment.onboarding.restart()
                    OnboardingWindowController.shared?.show()
                }
            } header: {
                Text("General")
            } footer: {
                Text("Your Gemini key goes straight to the macOS Keychain. Restart Ivy after changing the command bar or screen-help shortcut.")
            }

            Section {
                Button("Privacy, memory and permissions are in Trust…", action: TrustWindow.show)
                    .buttonStyle(.link)
            } footer: {
                Text("Ivy \(IvyVersion.displayVersion)")
                    .frame(maxWidth: .infinity)
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, idealWidth: 620, minHeight: 480, idealHeight: 720)
        .tint(IvyTheme.ivy)
        .navigationTitle("Ivy Settings")
        .onAppear { calendarsText = settings.settings.headsUpCalendars.joined(separator: ", ") }
        .accessibilityIdentifier("ivy.settings")
    }

    // MARK: - Bindings: every control on the page binds through one of these.

    var voiceShortcut: Binding<PushToTalkShortcut> { $settings.settings.pushToTalkShortcut }
    var heyIvy: Binding<Bool> { $settings.settings.wakeWordEnabled }
    var spokenAnswerLength: Binding<VoiceResponseLength> { $settings.settings.voiceResponseLength }
    var showOnScreen: Binding<Bool> { $settings.settings.companionEnabled }
    var quietHours: Binding<Bool> { $settings.settings.quietHoursEnabled }
    var quietStart: Binding<Int> { $settings.settings.quietStartMinutes }
    var quietEnd: Binding<Int> { $settings.settings.quietEndMinutes }
    var openAtLogin: Binding<Bool> { $settings.settings.launchAtLogin }
    var commandBarShortcut: Binding<Bool> { $settings.settings.commandBarHotkeyEnabled }
    var screenHelpShortcut: Binding<Bool> { $settings.settings.screenHelpHotkeyEnabled }
    /// Personality and answer length, plus the "More about you" extras it renders.
    var personalChoices: PersonalizationPanel { PersonalizationPanel(model: personalization) }

    private func runRoutine(_ id: UUID) async {
        await environment.proactive.runRoutineNow(id)
    }

    private func saveCalendars() {
        let names = calendarsText.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if names != settings.settings.headsUpCalendars {
            settings.settings.headsUpCalendars = names
        }
    }

    private var wakeStatus: (text: String, color: Color)? {
        switch wakeWord.status {
        case .off: nil
        case .listening: ("Listening for “Hey Ivy”.", IvyTheme.ivy)
        case .paused: ("Paused while a voice session is active.", .secondary)
        case .unavailable(let reason): (reason, IvyTheme.attention)
        }
    }
}
