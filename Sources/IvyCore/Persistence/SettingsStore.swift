import Foundation
import Combine
import os

/// Non-secret user preferences. Credentials never go here — they live in the Keychain.
///
/// UI v2 cut the settings to the ones the owner changes. A field the cut fixed or removed is no longer a property:
/// its key in an older file is skipped when decoding, and the code that used it behaves as the fixed value says
/// (docs/10-ui-design.md, "5. Settings"). Echo cancellation, pausing "Hey Ivy" while locked, automatic titles,
/// reopening the last conversation, the live transcript, push to talk, masking secrets in images, the idle companion
/// are always on; voice transcripts are saved when history is; text-only vision, keeping image text, the lone-"Ivy"
/// interrupt are off; pause tolerance and speaking pace are normal; the Dock, corner and read-aloud settings are gone.
/// The ⌃⌥⌘K command bar and ⌃⌥⌘S screen-help hotkeys are gone too (UI v2 slice 5): Summon replaced both.
public struct IvySettings: Codable, Equatable, Sendable {
    /// Save conversations to disk so they survive a restart. Voice transcripts follow it.
    public var persistConversationHistory: Bool
    public var pushToTalkShortcut: PushToTalkShortcut
    /// "Hey Ivy" wakes Ivy while idle (like "Hey Siri"). Keeps the mic open with on-device recognition, so opt-in.
    public var wakeWordEnabled: Bool
    /// Spoken-style hint for Live (the voice itself is always Tavi). Applies at launch.
    public var voiceResponseLength: VoiceResponseLength
    /// The model for text: chat, plans, titles, summaries, briefings and desktop steps. Voice stays on Gemini Live.
    public var modelChoice: ModelChoice
    /// The v1.1 daily briefing. Read once, to seed the Morning briefing routine when there is no routine file yet;
    /// the routine's own on/off, time and steps decide after that. The old "Proactive Ivy" master switch and calendar
    /// heads-up fold into it: a briefing that was on behind a master switch that was off seeds switched off.
    public var proactiveBriefing: Bool
    /// Minutes after midnight, local time.
    public var briefingMinutes: Int
    /// The seeded routine starts with "Today's calendar" (v1.1: calendar heads-up was on).
    public var briefingIncludesCalendar: Bool
    /// Calendars "Today's calendar" reads and heads-ups (10 minutes before) watch; only these, and only each event's
    /// title and start time. Heads-ups are on whenever this isn't empty.
    public var headsUpCalendars: [String]
    /// No notifications during quiet hours; they are held for one digest afterwards.
    public var quietHoursEnabled: Bool
    /// Minutes after midnight, local time.
    public var quietStartMinutes: Int
    public var quietEndMinutes: Int
    public var launchAtLogin: Bool
    /// Screen capture refuses while one of these apps is frontmost.
    public var visionExcludedApps: [String]
    /// The on-screen companion: shown while Ivy is listening, speaking, working, needs approval, and when idle.
    public var companionEnabled: Bool
    /// Where the owner last dropped the companion; saved silently. Without one it sits bottom right.
    public var companionPlacement: CompanionPlacement?
    /// The first-run introduction has been finished or skipped (Phase 17c). Existing users are marked done.
    public var onboardingCompleted: Bool
    /// What a v1.1 (`main`) file said about the switches UI v2 removed, read only from such a file and never written
    /// back. The launch that finds it applies it (`IvyAppEnvironment`) and clears it, which saves the settings without
    /// the old keys, so it runs once.
    public var legacyProactive: LegacyProactive?

    /// The v1.1 "Proactive Ivy" master switch and its reminders switch. A missing key counts as on.
    public struct LegacyProactive: Equatable, Sendable {
        public var masterOn: Bool
        public var remindersOn: Bool
    }

    /// Text only and keeping image text are off, and secrets are always masked.
    public var visionPolicy: VisionPolicy {
        VisionPolicy(textOnly: false, maskSecrets: true, keepTextInHistory: false, excludedApps: visionExcludedApps)
    }

    public static let defaults = IvySettings()

    public init(
        persistConversationHistory: Bool = true,
        pushToTalkShortcut: PushToTalkShortcut = .controlOptionSpace,
        wakeWordEnabled: Bool = false,
        voiceResponseLength: VoiceResponseLength = .normal,
        modelChoice: ModelChoice = .gemini,
        proactiveBriefing: Bool = false,
        briefingMinutes: Int = 8 * 60 + 30,
        briefingIncludesCalendar: Bool = false,
        headsUpCalendars: [String] = [],
        quietHoursEnabled: Bool = true,
        quietStartMinutes: Int = 22 * 60,
        quietEndMinutes: Int = 8 * 60,
        launchAtLogin: Bool = false,
        visionExcludedApps: [String] = VisionPolicy.defaultExcludedApps,
        companionEnabled: Bool = true,
        companionPlacement: CompanionPlacement? = nil,
        onboardingCompleted: Bool = false
    ) {
        self.persistConversationHistory = persistConversationHistory
        self.pushToTalkShortcut = pushToTalkShortcut
        self.wakeWordEnabled = wakeWordEnabled
        self.voiceResponseLength = voiceResponseLength
        self.modelChoice = modelChoice
        self.proactiveBriefing = proactiveBriefing
        self.briefingMinutes = briefingMinutes
        self.briefingIncludesCalendar = briefingIncludesCalendar
        self.headsUpCalendars = headsUpCalendars
        self.quietHoursEnabled = quietHoursEnabled
        self.quietStartMinutes = quietStartMinutes
        self.quietEndMinutes = quietEndMinutes
        self.launchAtLogin = launchAtLogin
        self.visionExcludedApps = visionExcludedApps
        self.companionEnabled = companionEnabled
        self.companionPlacement = companionPlacement
        self.onboardingCompleted = onboardingCompleted
    }

    /// Everything that is saved. `legacyProactive` never is.
    private enum CodingKeys: String, CodingKey {
        case persistConversationHistory, pushToTalkShortcut, wakeWordEnabled, voiceResponseLength, modelChoice, proactiveBriefing,
             briefingMinutes, briefingIncludesCalendar, headsUpCalendars, quietHoursEnabled, quietStartMinutes,
             quietEndMinutes, launchAtLogin, visionExcludedApps, companionEnabled, companionPlacement, onboardingCompleted
    }

    /// v1.1 keys that only seed the Morning briefing routine and the one-time upgrade (`legacyProactive`).
    private enum LegacyKeys: String, CodingKey {
        case proactiveEnabled, proactiveReminders, proactiveCalendar
    }

    /// Missing or wrongly-typed fields fall back to their defaults individually, so an older or
    /// partially corrupt blob never throws away the settings that are still valid. Keys of fixed or
    /// removed settings are skipped.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let d = IvySettings.defaults
        func other<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        func minutes(_ key: CodingKeys, _ fallback: Int) -> Int {
            let stored: Int = other(key, fallback)
            return (0..<1440).contains(stored) ? stored : fallback
        }
        persistConversationHistory = other(.persistConversationHistory, d.persistConversationHistory)
        pushToTalkShortcut = other(.pushToTalkShortcut, d.pushToTalkShortcut)
        wakeWordEnabled = other(.wakeWordEnabled, d.wakeWordEnabled)
        voiceResponseLength = other(.voiceResponseLength, d.voiceResponseLength)
        modelChoice = other(.modelChoice, d.modelChoice)
        // Files written since UI v2 have no master switch: only a v1.1 "off" folds the briefing off.
        let proactiveWasOn = (try? legacy.decodeIfPresent(Bool.self, forKey: .proactiveEnabled)) ?? true
        let remindersWereOn = (try? legacy.decodeIfPresent(Bool.self, forKey: .proactiveReminders)) ?? true
        let calendarWasOn = try? legacy.decodeIfPresent(Bool.self, forKey: .proactiveCalendar)
        proactiveBriefing = other(.proactiveBriefing, d.proactiveBriefing) && proactiveWasOn
        briefingMinutes = minutes(.briefingMinutes, d.briefingMinutes)
        briefingIncludesCalendar = (try? c.decodeIfPresent(Bool.self, forKey: .briefingIncludesCalendar))
            ?? calendarWasOn ?? d.briefingIncludesCalendar
        // Heads-ups are on whenever calendars are named. They were off in v1.1 behind either switch, so they stay off.
        headsUpCalendars = proactiveWasOn && calendarWasOn != false ? other(.headsUpCalendars, d.headsUpCalendars) : []
        legacyProactive = legacy.allKeys.isEmpty ? nil : LegacyProactive(masterOn: proactiveWasOn, remindersOn: remindersWereOn)
        quietHoursEnabled = other(.quietHoursEnabled, d.quietHoursEnabled)
        quietStartMinutes = minutes(.quietStartMinutes, d.quietStartMinutes)
        quietEndMinutes = minutes(.quietEndMinutes, d.quietEndMinutes)
        launchAtLogin = other(.launchAtLogin, d.launchAtLogin)
        visionExcludedApps = other(.visionExcludedApps, d.visionExcludedApps)
        companionEnabled = other(.companionEnabled, d.companionEnabled)
        companionPlacement = try? c.decodeIfPresent(CompanionPlacement.self, forKey: .companionPlacement)
        onboardingCompleted = other(.onboardingCompleted, d.onboardingCompleted)
    }
}

public protocol SettingsStore: Sendable {
    /// Never throws: missing or unreadable settings recover to defaults.
    func load() -> IvySettings
    func save(_ settings: IvySettings) throws
}

/// Settings as one JSON blob in UserDefaults.
public final class UserDefaultsSettingsStore: SettingsStore, @unchecked Sendable {
    public static let storageKey = "ivy.settings.v1"
    // UserDefaults is documented thread-safe; it is only read/written through its own API here.
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> IvySettings {
        guard let raw = defaults.object(forKey: Self.storageKey) else { return .defaults }
        guard let data = raw as? Data else {
            print("[SETTINGS] stored settings have an unexpected type; using defaults")
            return .defaults
        }
        do {
            return try JSONDecoder().decode(IvySettings.self, from: data)
        } catch {
            print("[SETTINGS] stored settings are unreadable; using defaults")
            return .defaults
        }
    }

    public func save(_ settings: IvySettings) throws {
        defaults.set(try JSONEncoder().encode(settings), forKey: Self.storageKey)
    }
}

/// Observable settings for the UI; every change is persisted immediately.
@MainActor
public final class SettingsModel: ObservableObject {
    @Published public var settings: IvySettings {
        didSet {
            guard settings != oldValue else { return }
            do {
                try store.save(settings)
            } catch {
                print("[SETTINGS] failed to save settings: \(error.localizedDescription)")
            }
        }
    }

    private let store: SettingsStore

    public init(store: SettingsStore = UserDefaultsSettingsStore()) {
        self.store = store
        self.settings = store.load()
    }
}

/// Used when startup cannot secure a rollback backup; no writes touch the existing preferences.
public final class TemporarySettingsStore: SettingsStore, Sendable {
    private let value: OSAllocatedUnfairLock<IvySettings>
    public init(_ settings: IvySettings = .defaults) { value = OSAllocatedUnfairLock(initialState: settings) }
    public func load() -> IvySettings { value.withLock { $0 } }
    public func save(_ settings: IvySettings) throws { value.withLock { $0 = settings } }
}
