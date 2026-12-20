import SwiftUI
import IvyCore

/// A small grey heading.
struct SectionHeading: View {
    let title: String
    var body: some View {
        Text(title).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
    }
}

struct KeysSection: View {
    let credentials: CredentialProvider
    let onChange: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsCard(title: "Gemini", symbol: "sparkles", subtitle: "Connect chat and live voice conversations.") {
                CredentialRow(key: .geminiAPIKey, credentials: credentials, onChange: onChange)
            }
            Text("Keys go straight to the macOS Keychain. Ivy never shows them again.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct HistorySettingsSection: View {
    @ObservedObject var settings: SettingsModel

    var body: some View {
        SettingsCard(title: "Conversation history", symbol: "clock.arrow.circlepath") {
            SettingsToggle(title: "Save conversations", detail: "Keep your chats, and what was said by voice, on this Mac.", isOn: $settings.settings.persistConversationHistory)
        }
    }
}

struct GeneralSettingsSection: View {
    @ObservedObject var settings: SettingsModel
    var shortcutStatus: PushToTalkShortcutStatus? = nil

    var body: some View {
        VStack(spacing: 18) {
            SettingsCard(title: "On-screen companion", symbol: "leaf") {
                SettingsToggle(title: "Show the Ivy companion", detail: "An animated pixel-art Ivy stays on screen and reacts while listening, speaking or working. Respects Reduce Motion.", isOn: $settings.settings.companionEnabled)
            }
            SettingsCard(title: "Keyboard shortcuts", symbol: "command", subtitle: "Command bar changes take effect after restarting Ivy.") {
                Picker("Voice shortcut", selection: $settings.settings.pushToTalkShortcut) {
                    ForEach(PushToTalkShortcut.allCases, id: \.self) { shortcut in
                        Text(shortcut.label).tag(shortcut)
                    }
                }
                Text("Hold the shortcut to speak; release to send. Changes apply immediately.")
                    .font(.callout).foregroundStyle(.secondary)
                if let shortcutStatus {
                    PushToTalkRegistrationView(status: shortcutStatus)
                }
                Divider()
                SettingsToggle(title: "Quick command bar", detail: "Press ⌃⌥⌘K to open a quick prompt.", isOn: $settings.settings.commandBarHotkeyEnabled)
            }
        }
    }
}

/// Observes registration independently so a failed shortcut change is visible immediately.
struct PushToTalkRegistrationView: View {
    @ObservedObject var status: PushToTalkShortcutStatus

    var body: some View {
        if let error = status.error {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ivy.ptt.registration-error")
        } else {
            Label("Global shortcut registered", systemImage: "checkmark.circle")
                .font(.callout).foregroundStyle(.secondary)
                .accessibilityIdentifier("ivy.ptt.registered")
        }
    }
}

/// Live speaking style and wake phrase controls use separate, consistently aligned groups.
struct VoiceSettingsSection: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject var wakeWord: WakeWordController

    var body: some View {
        VStack(spacing: 18) {
            SettingsCard(title: "Live conversation", symbol: "waveform", subtitle: "Choose how Ivy speaks during a voice session.") {
                SettingsChoiceCards(title: "Answer length", detail: "How much detail to include in a reply.",
                    selection: $settings.settings.voiceResponseLength,
                    options: [(.brief, "Brief", "Just the essentials"), (.normal, "Normal", "Enough context"), (.detailed, "Detailed", "More explanation")])
                Text("Speaking preferences take effect after restarting Ivy.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            SettingsCard(title: "Hey Ivy", symbol: "ear", subtitle: "Hands-free access with an on-device wake phrase.") {
                SettingsToggle(title: "Wake with “Hey Ivy”", detail: "Keeps the microphone open, except while your Mac is locked. Wake detection stays on this Mac.", isOn: $settings.settings.wakeWordEnabled)
                if let wakeStatus {
                    Label(wakeStatus.text, systemImage: "mic")
                        .font(.callout).foregroundStyle(wakeStatus.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.body)
    }

    private var wakeStatus: (text: String, color: Color)? {
        switch wakeWord.status {
        case .off: return nil
        case .listening: return ("Listening for “Hey Ivy”.", IvyTheme.moss)
        case .paused: return ("Paused while a voice session is active.", .secondary)
        case .unavailable(let reason): return (reason, .orange)
        }
    }
}

/// What Ivy may see, and how. Capture only ever happens on a user action.
struct VisionSettingsSection: View {
    @ObservedObject var settings: SettingsModel

    var body: some View {
        VStack(spacing: 18) {
            SettingsCard(title: "Screen sharing", symbol: "rectangle.dashed", subtitle: "Ivy only captures your screen when you ask.") {
                SettingsToggle(title: "Screen-help shortcut", detail: "Press ⌃⌥⌘S. Restart Ivy after changing this shortcut.", isOn: $settings.settings.screenHelpHotkeyEnabled)
                Text("Text that looks like a key or token is always masked before sharing.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            SettingsCard(title: "Excluded apps", symbol: "eye.slash", subtitle: "Never capture while any of these apps is in front.") {
                TextField("App names, separated by commas", text: Binding(
                    get: { settings.settings.visionExcludedApps.joined(separator: ", ") },
                    set: { settings.settings.visionExcludedApps = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                ))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Excluded apps")
                Text("Text recognition happens on this Mac. Images are never saved in history.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Permission states with a deep link for anything denied; re-read when the user comes back from System Settings.
struct PermissionsSection: View {
    var permissionManager: PermissionManaging = SystemPermissionManager()
    let types: [PermissionType]
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Privacy permissions").font(.body.weight(.medium))
                Spacer()
                Button("Privacy Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .font(.caption)
                .buttonStyle(.link)
            }
            ForEach(types, id: \.self) { type in
                Divider()
                PermissionRow(type: type, state: permissionManager.status(for: type))
                    .frame(minHeight: 28)
            }
        }
        .id(refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh += 1
        }
    }
}

struct PermissionRow: View {
    let type: PermissionType
    let state: PermissionState

    var body: some View {
        HStack {
            Text(type.displayName)
                .font(.body)
            Spacer()
            if state == .denied || state == .restricted, let url = type.settingsURL {
                Button("Open Settings") { NSWorkspace.shared.open(url) }
                    .font(.callout)
                    .buttonStyle(.link)
                    .accessibilityLabel("Open \(type.displayName) settings")
            }
            badge
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var badge: some View {
        switch state {
        case .authorized:
            Text("Allowed").font(.callout.weight(.medium)).foregroundStyle(.green)
        case .denied:
            Text("Denied").font(.callout.weight(.medium)).foregroundStyle(.red)
        case .restricted:
            Text("Restricted").font(.callout.weight(.medium)).foregroundStyle(.orange)
        case .notDetermined:
            Text("Not requested").font(.callout).foregroundStyle(.secondary)
        case .unsupported:
            Text("Unsupported").font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// Paste-and-save field. The stored key is never displayed or kept in view state after saving.
struct CredentialRow: View {
    let key: CredentialKey
    let credentials: CredentialProvider
    let onChange: () -> Void

    @State private var draft = ""
    @State private var source: CredentialSource = .missing
    @State private var errorText: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(key.displayName)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                statusLabel
            }
            HStack(spacing: 6) {
                SecureField(source == .missing ? "Paste key" : "Paste a new key to replace", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.body)
                    .onSubmit(save)
                Button("Save", action: save)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if source == .keychain {
                    Button("Remove", role: .destructive, action: remove)
                }
            }
            .font(.body)
            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .onAppear { source = credentials.source(for: key) }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch source {
        case .keychain:
            Label("Saved in Keychain", systemImage: "lock.fill").foregroundStyle(.green)
                .font(.caption)
        case .environment:
            Label("From environment", systemImage: "terminal").foregroundStyle(.orange)
                .font(.caption)
        case .missing:
            Label("Not set", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .font(.caption)
        case .keychainInaccessible:
            Label("Keychain access denied. Paste the key again to fix", systemImage: "lock.trianglebadge.exclamationmark")
                .foregroundStyle(.red)
                .font(.caption)
        }
    }

    private func save() {
        do {
            try credentials.store(draft, for: key)
            errorText = nil
        } catch {
            errorText = "Couldn't save: \(error.localizedDescription)"
        }
        draft = ""
        refresh()
    }

    private func remove() {
        do {
            try credentials.remove(key)
            errorText = nil
        } catch {
            errorText = "Couldn't remove: \(error.localizedDescription)"
        }
        refresh()
    }

    private func refresh() {
        source = credentials.source(for: key)
        onChange()
    }
}
