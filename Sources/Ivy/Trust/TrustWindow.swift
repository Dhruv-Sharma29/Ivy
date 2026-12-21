import SwiftUI
import IvyCore

/// Opens the Trust window from the menu bar item and from the link in Settings.
@MainActor
enum TrustWindow {
    static let id = "trust"
    /// Installed by the menu bar label: the one view that is always on screen and has the scene's `openWindow`.
    static var openWindow: (() -> Void)?

    static func show() {
        openWindow?()
        NSApp.activate()
    }
}

/// The Trust window's sidebar. The last one shown is restored the next time the window opens.
enum TrustSection: String, CaseIterable, Identifiable {
    case allowed = "Allowed without asking"
    case log = "Done without asking"
    case memory = "What Ivy remembers"
    case permissions = "Mac permissions"
    case data = "Your data"

    static let storageKey = "ivy.trust.section"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .allowed: "checkmark.shield"
        case .log: "list.bullet.clipboard"
        case .memory: "brain"
        case .permissions: "lock.shield"
        case .data: "externaldrive"
        }
    }
}

/// What Ivy may do without asking, what it remembers, the Mac permissions it has, and your data.
struct TrustWindowView: View {
    let environment: IvyAppEnvironment
    /// Shows Ivy's menu bar and Dock icon while this window is open.
    let activationPolicy: WindowActivationPolicy?
    @AppStorage var selection: TrustSection

    init(environment: IvyAppEnvironment, defaults: UserDefaults = DemoMode.defaults, activationPolicy: WindowActivationPolicy? = nil) {
        self.environment = environment
        self.activationPolicy = activationPolicy
        _selection = AppStorage(wrappedValue: .allowed, TrustSection.storageKey, store: defaults)
    }

    var body: some View {
        NavigationSplitView {
            List(TrustSection.allCases, selection: Binding<TrustSection?>(get: { selection }, set: { if let new = $0 { selection = new } })) { section in
                Label(section.rawValue, systemImage: section.symbol)
                    .padding(.vertical, 4)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 260)
            .accessibilityLabel("Trust sections")
        } detail: {
            Form {
                content
            }
            .formStyle(.grouped)
        }
        .navigationTitle("Trust")
        .navigationSubtitle(selection.rawValue)
        .frame(minWidth: 640, minHeight: 440)
        .tint(IvyTheme.ivy)
        .onAppear { activationPolicy?.opened(.trust) }
        .background(WorkspaceWindowReader { activationPolicy?.track($0, as: .trust) })
        .accessibilityIdentifier("ivy.trust")
    }

    @ViewBuilder
    private var content: some View {
        switch selection {
        case .allowed:
            TrustSettingsSection(trust: environment.trust)
            AlwaysAsksSection()
        case .log:
            ActionLogSection(log: environment.actionLog)
        case .memory:
            MemorySection(memory: environment.memory, personalization: environment.personalization) {
                MemorySection.titles(environment.conversationStore.list())
            }
        case .permissions:
            PermissionsSection(types: PermissionType.allCases)
        case .data:
            YourDataSection(environment: environment, settings: environment.settings, library: environment.library)
            ProactiveActivitySection(proactive: environment.proactive)
        }
    }
}
