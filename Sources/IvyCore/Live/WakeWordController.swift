import Foundation
import Combine

/// What the idle "Hey Ivy" wake-up is doing, for the UI.
public enum WakeWordStatus: Equatable, Sendable {
    case off
    case listening
    /// Paused while a Live session owns the microphone.
    case paused
    case unavailable(String)
}

/// Runs the idle wake-word listener only while Ivy is idle and enabled; on "Hey Ivy" it hands the microphone
/// to a Live wake session, and resumes listening when that session ends.
@MainActor
public final class WakeWordController: ObservableObject {
    @Published public private(set) var status: WakeWordStatus = .off
    /// Called on the main actor when the wake word fires (e.g. to play a chime).
    public var onWake: (() -> Void)?

    private let listener: WakeWordListening
    private let coordinator: GeminiLiveVoiceCoordinator
    /// When on, a wake whose voice isn't the owner's is ignored.
    private let voiceID: VoiceID?
    /// Wakes Voice ID ignored this launch. Local only.
    public private(set) var ignoredWakeCount = 0
    private var enabled = false
    /// Why listening is held off even though it is enabled ("sleep", "lock"). Empty = not suspended.
    private var suspensions: Set<String> = []
    /// How many times the wake word fired this launch, and how many of those heard no request afterwards
    /// (likely false triggers). Local only.
    public private(set) var wakeCount = 0
    public var unansweredWakeCount: Int { coordinator.unansweredWakeCount }
    private var isListening = false
    /// Set when starting failed (e.g. permission denied): no retry until re-enabled, so the user isn't re-prompted.
    private var failed = false
    private var syncing = false
    private var needsSync = false
    private var syncWaiters: [CheckedContinuation<Void, Never>] = []
    private var stateSubscription: AnyCancellable?

    public init(listener: WakeWordListening, coordinator: GeminiLiveVoiceCoordinator, voiceID: VoiceID? = nil) {
        self.listener = listener
        self.coordinator = coordinator
        self.voiceID = voiceID
        stateSubscription = coordinator.$state
            .removeDuplicates { $0.isLive == $1.isLive }
            .sink { [weak self] _ in
                // @Published emits before the value changes; reconcile on the next main-actor turn.
                Task { @MainActor [weak self] in self?.requestSync() }
            }
    }

    public func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        failed = false
        requestSync()
    }

    /// Holds listening off (the Mac is going to sleep, the screen is locked) without changing the setting.
    public func setSuspended(_ suspended: Bool, reason: String) {
        let changed = suspended ? suspensions.insert(reason).inserted : suspensions.remove(reason) != nil
        if changed { requestSync() }
    }

    /// Returns once any start/stop in flight has settled.
    public func waitUntilSettled() async {
        while syncing {
            await withCheckedContinuation { syncWaiters.append($0) }
        }
    }

    /// Quit path: releases the microphone, including one a start still in flight was about to open.
    public func shutdown() async {
        enabled = false
        requestSync()
        while syncing {
            await withCheckedContinuation { syncWaiters.append($0) }
        }
        if isListening {
            isListening = false
            await listener.stop()
        }
        status = .off
    }

    /// Reconciles serially so rapid state changes can never start two taps or leave one running.
    func requestSync() {
        needsSync = true
        guard !syncing else { return }
        syncing = true
        Task { @MainActor in
            while needsSync {
                needsSync = false
                await reconcile()
            }
            syncing = false
            let waiters = syncWaiters
            syncWaiters = []
            waiters.forEach { $0.resume() }
        }
    }

    private func reconcile() async {
        let live = coordinator.state.isLive
        let want = enabled && !live && !failed && suspensions.isEmpty
        if want && !isListening {
            do {
                try await listener.start { [weak self] in
                    Task { @MainActor [weak self] in await self?.handleWake() }
                }
                isListening = true
                status = .listening
                // Disabled, shut down, or a session began while the start was in flight: release the mic now.
                if !(enabled && !coordinator.state.isLive && suspensions.isEmpty) {
                    needsSync = true
                }
            } catch {
                failed = true
                status = .unavailable(error.localizedDescription)
            }
        } else if !want && isListening {
            isListening = false
            await listener.stop()
        }
        if !failed {
            status = !enabled ? .off : (isListening ? .listening : .paused)
        }
    }

    private func handleWake() async {
        // The listener already stopped itself to free the microphone.
        isListening = false
        guard enabled, suspensions.isEmpty, !coordinator.state.isLive else {
            _ = listener.takePreRoll()
            requestSync()
            return
        }
        let preRoll = listener.takePreRoll()
        if let voiceID {
            switch await voiceID.check(preRoll: preRoll) {
            case .other(let score):
                // Scores and counts only: never audio or words.
                ignoredWakeCount += 1
                print("[WAKE] ignored: not the owner's voice (score \(String(format: "%.2f", score)))")
                requestSync()
                return
            case .owner(let score):
                print("[WAKE] owner's voice (score \(String(format: "%.2f", score)))")
            case .notChecked(let why):
                if voiceID.isOn { print("[WAKE] Voice ID couldn't check this wake: \(why)") }
            }
            // The check took a moment: the setting or a session may have changed meanwhile.
            guard enabled, suspensions.isEmpty, !coordinator.state.isLive else {
                requestSync()
                return
            }
        }
        wakeCount += 1
        status = .paused
        print("[WAKE] \"Hey Ivy\" heard while idle; starting a wake session")
        onWake?()
        await coordinator.startWakeSession(preRoll: preRoll)
        requestSync() // if the session failed to start, resume listening
    }
}
