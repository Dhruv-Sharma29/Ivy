import Testing
import Foundation
@testable import IvyCore

/// `Fixtures/Settings-v1.1.json` is a v1.1 settings blob with every field off its default, written by hand from the
/// schema the encoder had at 82fdd1f (same keys, same order). UI v2 must load it: kept settings keep their values,
/// fixed and removed ones land on the values in docs/design/UI-V2.md ("5. Settings"), whatever the file said.
@Suite("UI v2 - v1.1 settings migration")
@MainActor
struct SettingsMigrationTests {
    private func v11() throws -> IvySettings {
        let url = try #require(Bundle.module.url(forResource: "Settings-v1.1", withExtension: "json"))
        return try JSONDecoder().decode(IvySettings.self, from: Data(contentsOf: url))
    }

    @Test("every kept setting keeps its value, and a re-encode round-trips without the cut keys")
    func keptSettings() throws {
        let settings = try v11()
        let placement = try #require(settings.companionPlacement)
        #expect(placement.displayID == 2 && placement.horizontal == 0.25 && placement.vertical == 0.75)
        let expected = IvySettings(
            persistConversationHistory: false, pushToTalkShortcut: .controlOptionCommandSpace, wakeWordEnabled: true,
            voiceResponseLength: .brief, proactiveBriefing: true, briefingMinutes: 435, briefingIncludesCalendar: true,
            headsUpCalendars: ["Work"], quietHoursEnabled: false, quietStartMinutes: 1380, quietEndMinutes: 420,
            launchAtLogin: true, visionExcludedApps: ["1Password", "Banking"],
            companionEnabled: false, companionPlacement: placement, onboardingCompleted: true)
        #expect(settings == expected)

        let encoded = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(IvySettings.self, from: encoded) == settings)
        let keys = Set(try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any]).keys)
        let cut: Set<String> = [
            "restoreLastConversation", "echoCancellation", "pushToTalkEnabled", "showLiveTranscript", "saveVoiceTranscripts",
            "autoTitleConversations", "voicePatience", "voiceSpeakingPace", "ttsSpeed", "ttsStability", "ttsStyle",
            "pauseWakeWordWhenLocked", "loneIvyBargeIn", "proactiveEnabled", "proactiveReminders", "proactiveCalendar",
            "headsUpMinutes", "alwaysShowInDock", "visionTextOnly", "visionMaskSecrets", "visionKeepTextFromImages",
            "companionShowWhileIdle", "companionCorner",
            // UI v2 slice 5: Summon replaced the command bar and screen-help hotkeys.
            "screenHelpHotkeyEnabled", "commandBarHotkeyEnabled",
        ]
        #expect(keys.isDisjoint(with: cut))
    }

    @Test("the removed command-bar and screen-help hotkey keys are read past, whatever they said")
    func removedHotkeyKeys() throws {
        // The v1.1 fixture has both off; a file with both on loads the same way. Summon replaced both hotkeys.
        let url = try #require(Bundle.module.url(forResource: "Settings-v1.1", withExtension: "json"))
        let raw = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(raw.contains("\"screenHelpHotkeyEnabled\": false") && raw.contains("\"commandBarHotkeyEnabled\": false"))
        let turnedOn = raw.replacingOccurrences(of: "\"screenHelpHotkeyEnabled\": false", with: "\"screenHelpHotkeyEnabled\": true")
            .replacingOccurrences(of: "\"commandBarHotkeyEnabled\": false", with: "\"commandBarHotkeyEnabled\": true")
        #expect(try JSONDecoder().decode(IvySettings.self, from: Data(turnedOn.utf8)) == (try v11()))
        let onlyRemoved = #"{"screenHelpHotkeyEnabled":true,"commandBarHotkeyEnabled":true}"#
        #expect(try JSONDecoder().decode(IvySettings.self, from: Data(onlyRemoved.utf8)) == .defaults)
    }

    @Test("vision and the Morning briefing land on the spec's values")
    func fixedModelValues() throws {
        let settings = try v11()
        // Secrets always masked; text-only and keeping image text at today's defaults (off).
        #expect(settings.visionPolicy == VisionPolicy(textOnly: false, maskSecrets: true, keepTextInHistory: false,
                                                      excludedApps: ["1Password", "Banking"]))
        // proactiveEnabled / proactiveCalendar fold into the routine: on behind a master switch that was on, with the calendar.
        let routine = Routine.morningBriefing(settings: settings, lastRunDay: nil)
        #expect(routine.isEnabled && routine.minutes == 435 && routine.steps == [.calendarToday, .pending])
    }

    @Test("the app behaves as the fixed values say, whatever the file said")
    func fixedBehaviour() async throws {
        let conversations = InMemoryConversationStore()
        let saved = Conversation(id: UUID(), createdAt: Date(timeIntervalSince1970: 1),
                                 chatMessages: [ChatMessage(role: .user, text: "earlier", timestamp: Date(timeIntervalSince1970: 1))])
        try conversations.save(saved)
        let hotkey = MockGlobalHotkeyManager()
        let env = IvyAppEnvironment(settingsStore: InMemorySettingsStore(try v11()), credentials: FixedCredentialProvider([:]),
                                    conversationStore: conversations, wakeWordListener: SilentWakeListener()) { _, _ in
            GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(), audioPlayer: MockLiveAudioPlayer(),
                                       wakeWordDetector: MockWakeWordDetector(), hotkeyManager: hotkey)
        }
        #expect(env.brain.conversationID == saved.id, "restoreLastConversation: on")
        #expect(env.brain.autoTitles, "autoTitleConversations: on")
        #expect(!env.brain.savesVoiceTranscripts, "saveVoiceTranscripts follows save history (off here)")
        #expect(hotkey.isRegistered && hotkey.registeredShortcut == PushToTalkShortcut.controlOptionCommandSpace.hotkey,
                "pushToTalkEnabled: on, with the kept shortcut")
        #expect(!env.liveCoordinator.loneIvyInterrupts, "loneIvyBargeIn: default (off)")
        let instruction = try #require(env.liveCoordinator.systemInstructionProvider?())
        #expect(instruction.contains("one or two short sentences"), "answer length is kept (brief)")
        #expect(!instruction.contains("brisk pace"), "voiceSpeakingPace: normal")
        // proactiveEnabled / proactiveReminders: no master switch; what the owner asks for is accepted.
        try env.proactive.add(ProactiveTrigger(kind: .reminder, schedule: .at(Date().addingTimeInterval(3600)), message: "x",
                                               createdBy: .user, createdAt: Date()))
        // pauseWakeWordWhenLocked: on.
        await env.wakeWord.waitUntilSettled()
        #expect(env.wakeWord.status == .listening)
        await env.handle(.screenLocked)
        await env.wakeWord.waitUntilSettled()
        #expect(env.wakeWord.status == .paused)
        await env.shutdown()
    }
}

@Suite("UI v2 - ElevenLabs removal")
@MainActor
struct RetiredCredentialTests {
    @Test("launch deletes a stored ElevenLabs key, leaves Gemini alone, and is fine with nothing to delete")
    func retiredKeyIsDeleted() throws {
        let keychain = InMemoryKeychainStore()
        try keychain.save(Data("eleven".utf8), for: .elevenLabsAPIKey)
        try keychain.save(Data("gemini".utf8), for: .geminiAPIKey)
        let credentials = KeychainCredentialProvider(keychain: keychain, environment: [:])
        IvyAppEnvironment.removeRetiredCredentials(from: credentials)
        #expect(!keychain.exists(.elevenLabsAPIKey))
        #expect(credentials.credential(for: .geminiAPIKey) == "gemini")
        IvyAppEnvironment.removeRetiredCredentials(from: credentials)
        // A provider that refuses (a read-only test provider) is logged, not fatal.
        IvyAppEnvironment.removeRetiredCredentials(from: FixedCredentialProvider([:]))
        #expect(CredentialKey.current == [.geminiAPIKey])
    }
}

private final class SilentWakeListener: WakeWordListening, Sendable {
    func start(onWake: @escaping @Sendable () -> Void) async throws {}
    func stop() async {}
}
