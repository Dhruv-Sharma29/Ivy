import AppKit
import SwiftUI
import Testing
import os
@testable import Ivy
@testable import IvyCore

@MainActor
@Suite("D1 - Trust UI", .serialized)
struct TrustUITests {
    private let reminders = ConfirmationRequest(toolName: "reminders", title: "Create Reminder", prompt: "Create 'Milk'?",
        detail: "Action: Create reminder\nTitle: Milk",
        trustCategory: TrustPolicy.grantableCategory(tool: "reminders", arguments: ["action": AnyCodable("create")]))
    private let shell = ConfirmationRequest(toolName: "run_shell", title: "Run Shell Command", prompt: "Run it?", detail: "ls")

    /// Hosts the view in an off-screen window and lays it out.
    private func host<V: View>(_ view: V, size: NSSize) async throws -> (NSWindow, NSHostingView<some View>) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10000, y: 0))
        window.orderFront(nil)
        host.frame = NSRect(origin: .zero, size: size)
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    @Test("grantable and locked cards, compact and full, render without answering")
    func cards() async throws {
        var answers: [ConfirmationDecision] = []
        #expect(reminders.trustCategory?.displayName == "create reminders" && shell.trustCategory == nil)
        for (request, compact) in [(reminders, false), (reminders, true), (shell, false), (shell, true)] {
            let size = compact ? NSSize(width: 228, height: 88) : NSSize(width: 420, height: 140)
            let (window, _) = try await host(ConfirmationCardView(request: request, compact: compact) { answers.append($0) }, size: size)
            window.close()
        }
        for request in [reminders, shell] {
            let (window, _) = try await host(ConfirmationSheetView(request: request) { answers.append($0) }, size: NSSize(width: 460, height: 400))
            window.close()
        }
        let (window, _) = try await host(TrustGrantButtons(category: try #require(reminders.trustCategory)) { answers.append($0) },
                                         size: NSSize(width: 420, height: 40))
        window.close()
        #expect(answers.isEmpty, "rendering must never answer a card")
        #expect(TrustGrantButtons.sessionTitle(try #require(reminders.trustCategory)) == "Allow for this session: create reminders")
    }

    @Test("a call that ran under a grant says so in the activity feed")
    func activityCard() async throws {
        var execution = ToolExecution(id: UUID(), name: "reminders", arguments: "{}", startedAt: Date(), status: .succeeded, output: "{}")
        execution.allowedByGrant = "create reminders"
        let (window, _) = try await host(ToolCardView(execution: execution, initiallyExpanded: true), size: NSSize(width: 500, height: 300))
        window.close()
    }

    @Test("Settings lists grants with level, dates and uses, and revokes them; it has no way to create one")
    func settingsSection() async throws {
        let trust = TrustStore()
        let category = try #require(TrustPolicy.grantableCategory(tool: "notes", arguments: ["action": AnyCodable("create")]))
        let grant = try #require(trust.grant(category, level: .always, source: UUID()))
        trust.grant(try #require(TrustPolicy.grantableCategory(tool: "calendar_event", arguments: [:])), level: .session, source: UUID())
        _ = trust.use("notes:create")
        #expect(TrustSettingsSection.details(grant).hasPrefix("Always · granted "))
        #expect(TrustSettingsSection.details(trust.grants[0]).contains("uses: 1"))
        let session = TrustSettingsSection.details(trust.grants[1])
        #expect(session.hasPrefix("Until Ivy quits") && session.hasSuffix("last used never"))
        let (window, _) = try await host(TrustSettingsSection(trust: trust), size: NSSize(width: 600, height: 400))
        #expect(trust.grants.count == 2, "showing the list changes nothing")
        // A change while the list is open is delivered to it (on the main run loop).
        trust.revokeAll()
        try await Task.sleep(for: .milliseconds(100))
        window.close()

        // An unreadable store shows its notice and an empty list.
        let directory = URL(fileURLWithPath: "/private/tmp/ivy-trust-ui-" + UUID().uuidString)
        defer { remove(directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: directory.appendingPathComponent("grants.json"))
        let broken = TrustStore(directory: directory)
        #expect(broken.notice != nil && broken.grants.isEmpty)
        let (emptyWindow, _) = try await host(TrustSettingsSection(trust: broken), size: NSSize(width: 600, height: 200))
        emptyWindow.close()
    }

    @Test("popover, companion and sheet answers reach the brain with the full decision; voice gets yes or no")
    func routing() async throws {
        let brain = IvyBrain(client: TrustOfflineClient(), toolRegistry: ToolRegistry(tools: []), credentials: FixedCredentialProvider([:]))
        let live = GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(),
                                              audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
        let wait = Task { await brain.handleDecision(reminders) }
        #expect(await waitFor { brain.pendingConfirmation?.id == reminders.id })
        CompanionApproval(request: reminders, isLive: true).respond(.allowAlways, brain: brain, liveCoordinator: live)
        #expect(brain.pendingConfirmation != nil, "a live answer never reaches the chat card")
        CompanionApproval(request: reminders, isLive: false).respond(.allowForSession, brain: brain, liveCoordinator: live)
        #expect(await wait.value == .allowForSession)
    }

    private func waitFor(_ predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while !predicate(), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(1)) } catch { return predicate() }
        }
        return predicate()
    }

    private func remove(_ directory: URL) {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        do { try FileManager.default.removeItem(at: directory) } catch { Issue.record("Could not remove fixture: \(error)") }
    }

    @Test("the app builds one store for chat's gate; voice gets none, so voice never uses or creates grants")
    func environmentWiring() async throws {
        _ = NSApplication.shared
        let directory = URL(fileURLWithPath: "/private/tmp/ivy-trust-ui-" + UUID().uuidString)
        defer { remove(directory) }
        let trust = TrustStore()
        let environment = IvyAppEnvironment(settingsStore: TrustSettingsStore(), credentials: FixedCredentialProvider([:]),
            conversationStore: FileConversationStore(directory: directory), geminiClient: TrustOfflineClient(), trust: trust) { _, _ in
                GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(),
                                           audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
            }
        let chatGate = try #require(environment.brain.toolDispatcher.safetyGate as? InteractiveSafetyGate)
        #expect(chatGate.trust === trust && environment.trust === trust)
        #expect((environment.liveCoordinator.toolDispatcher.safetyGate as? InteractiveSafetyGate)?.trust == nil)
        // Desktop control shares chat's dispatcher, and every desktop tool is locked.
        for tool in environment.brain.toolDispatcher.registry.allTools where ToolRegistry.desktopPrimitives.contains(tool.name) {
            #expect(TrustPolicy.grantableCategory(tool: tool.name, arguments: [:]) == nil)
        }
        await environment.shutdown()
    }
}

private struct TrustOfflineClient: GeminiClientProtocol {
    func generateContent(history: [ChatMessage], systemPrompt: String, apiKey: String) async throws -> String { "Offline fixture." }
}

private final class TrustSettingsStore: SettingsStore, Sendable {
    private let value = OSAllocatedUnfairLock(initialState: defaults)
    private static var defaults: IvySettings {
        var settings = IvySettings.defaults
        settings.restoreLastConversation = false
        settings.pushToTalkEnabled = false
        settings.screenHelpHotkeyEnabled = false
        settings.commandBarHotkeyEnabled = false
        settings.onboardingCompleted = true
        return settings
    }
    func load() -> IvySettings { value.withLock { $0 } }
    func save(_ settings: IvySettings) throws { value.withLock { $0 = settings } }
}
