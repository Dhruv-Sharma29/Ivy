import SwiftUI
import IvyCore

/// Observes registration independently so a failed shortcut change is visible immediately.
struct PushToTalkRegistrationView: View {
    @ObservedObject var status: PushToTalkShortcutStatus

    var body: some View {
        if let error = status.error {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(IvyTheme.danger)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ivy.ptt.registration-error")
        } else {
            PositiveLabel(title: "Global shortcut registered", systemImage: "checkmark.circle")
                .font(.callout)
                .accessibilityIdentifier("ivy.ptt.registered")
        }
    }
}

/// Each permission's state, with a deep link on the ones not granted and one to Privacy & Security at the bottom.
/// Re-read when the user comes back from System Settings.
struct PermissionsSection: View {
    var permissionManager: PermissionManaging = SystemPermissionManager()
    let types: [PermissionType]
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    @State private var refresh = 0

    static let privacyURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")

    var body: some View {
        Section {
            ForEach(types, id: \.self) { type in
                PermissionRow(type: type, state: permissionManager.status(for: type), open: open)
            }
            .id(refresh)
            Button("Open Privacy & Security", action: openPrivacy)
                .buttonStyle(.link)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    refresh += 1
                }
        } header: {
            Text("System access")
        } footer: {
            Text("You control access in System Settings. Ivy only asks when a feature needs it.")
        }
    }

    func openPrivacy() {
        if let url = Self.privacyURL { open(url) }
    }
}

struct PermissionRow: View {
    let type: PermissionType
    let state: PermissionState
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// The deep link to this permission's pane in System Settings › Privacy & Security.
    func openSettings() {
        if let url = type.settingsURL { open(url) }
    }

    /// Granted rows need nothing; "Unsupported" has nothing to grant.
    var offersSettings: Bool { state == .denied || state == .restricted || state == .notDetermined }

    var body: some View {
        HStack {
            Text(type.displayName)
            Spacer()
            badge
            if offersSettings {
                Button("Open System Settings", action: openSettings)
                    .buttonStyle(.link)
                    .accessibilityLabel("Open System Settings for \(type.displayName)")
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var badge: some View {
        switch state {
        case .authorized:
            PositiveLabel(title: "Allowed").font(.callout.weight(.medium))
        case .denied:
            Text("Denied").font(.callout.weight(.medium)).foregroundStyle(IvyTheme.danger)
        case .restricted:
            Text("Restricted").font(.callout.weight(.medium)).foregroundStyle(IvyTheme.attention)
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
                SecureField(key.displayName, text: $draft,
                            prompt: Text(source == .missing ? "Paste key" : "Paste a new key to replace"))
                    .labelsHidden()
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
                    .font(IvyTheme.labelFont)
                    .foregroundStyle(IvyTheme.danger)
            }
        }
        .onAppear { source = credentials.source(for: key) }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch source {
        case .keychain:
            PositiveLabel(title: "Saved in Keychain", systemImage: "lock.fill")
                .font(IvyTheme.labelFont)
        case .environment:
            Label("From environment", systemImage: "terminal").foregroundStyle(IvyTheme.attention)
                .font(IvyTheme.labelFont)
        case .missing:
            Label("Not set", systemImage: "exclamationmark.triangle.fill").foregroundStyle(IvyTheme.attention)
                .font(IvyTheme.labelFont)
        case .keychainInaccessible:
            Label("Keychain access denied. Paste the key again to fix", systemImage: "lock.trianglebadge.exclamationmark")
                .foregroundStyle(IvyTheme.danger)
                .font(IvyTheme.labelFont)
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
