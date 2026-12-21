import Testing
import Foundation
import os
@testable import IvyCore

// MARK: - Fixtures

/// A risky tool that counts how often it really ran.
private final class TrustFakeTool: IvyTool, Sendable {
    let name: String
    let description = "Trust fixture"
    let safetyClassification = ToolSafetyClassification.risky
    var declaration: FunctionDeclaration { FunctionDeclaration(name: name, description: description) }
    private let runs = OSAllocatedUnfairLock(initialState: 0)
    init(_ name: String) { self.name = name }
    var runCount: Int { runs.withLock { $0 } }
    func execute(arguments: [String: AnyCodable]) async throws -> ToolResult {
        runs.withLock { $0 += 1 }
        return .success("done")
    }
}

/// Answers cards from a script (then a fallback) and records every card it was shown.
private final class DecisionScript: ConfirmationProvider, Sendable {
    private let state: OSAllocatedUnfairLock<(answers: [ConfirmationDecision], fallback: ConfirmationDecision, requests: [ConfirmationRequest])>
    init(_ answers: [ConfirmationDecision] = [], then fallback: ConfirmationDecision = .allowOnce) {
        state = OSAllocatedUnfairLock(initialState: (answers, fallback, []))
    }
    var requests: [ConfirmationRequest] { state.withLock { $0.requests } }
    func requestConfirmation(for request: ConfirmationRequest) async -> Bool {
        await requestDecision(for: request).approves
    }
    func requestDecision(for request: ConfirmationRequest) async -> ConfirmationDecision {
        state.withLock { s in
            s.requests.append(request)
            return s.answers.isEmpty ? s.fallback : s.answers.removeFirst()
        }
    }
}

private let fixtureToolNames = ["reminders", "notes", "calendar_event", "run_shell", "run_applescript", "project_run",
                                "control_app", "ui_click", "ui_type", "file_op", "github", "git_remote", "remember",
                                "network_bluetooth", "mail", "brand_new_tool"]

private struct Rig {
    let trust: TrustStore
    let decisions: DecisionScript
    let dispatcher: ToolDispatcher
    let tools: [String: TrustFakeTool]

    init(trust: TrustStore = TrustStore(), decisions: DecisionScript = DecisionScript()) {
        self.trust = trust
        self.decisions = decisions
        let tools = Dictionary(uniqueKeysWithValues: fixtureToolNames.map { ($0, TrustFakeTool($0)) })
        self.tools = tools
        dispatcher = ToolDispatcher(registry: ToolRegistry(tools: Array(tools.values)),
                                    safetyGate: InteractiveSafetyGate(confirmationProvider: decisions, trust: trust),
                                    permissions: MockPermissionManager())
    }

    @discardableResult
    func call(_ tool: String, _ action: String? = nil, _ extra: [String: AnyCodable] = [:]) async -> Bool {
        var args = extra
        if let action { args["action"] = AnyCodable(action) }
        let response = await dispatcher.dispatch(FunctionCall(name: tool, args: args, id: UUID().uuidString))
        return response.response["success"]?.boolValue == true
    }

    var cards: Int { decisions.requests.count }
}

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("ivy-trust-\(UUID().uuidString)", isDirectory: true)
}

private func restorePermissions(_ mode: Int, _ url: URL) {
    do { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
    catch { Issue.record("Could not restore permissions on \(url.path): \(error)") }
}

private func removeDirectory(_ url: URL) {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    do { try FileManager.default.removeItem(at: url) } catch { Issue.record("Could not remove \(url.path): \(error)") }
}

/// A clock the test moves by hand.
private final class ManualClock: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
    func advance(by seconds: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(seconds) } }
    var now: @Sendable () -> Date { { [value] in value.withLock { $0 } } }
}

/// Fixed, advancing clock so stored dates are exact.
private final class TrustClock: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
    var now: @Sendable () -> Date {
        { [value] in value.withLock { $0 = $0.addingTimeInterval(60); return $0 } }
    }
}

// MARK: - Policy

@Suite("D1 - Trust categories")
struct TrustCategoryTests {
    @Test("a category is the tool plus its action; grantable ones carry a display name for the card")
    func categories() {
        #expect(TrustPolicy.categoryID(tool: "reminders", arguments: ["action": AnyCodable("Create")]) == "reminders:create")
        #expect(TrustPolicy.categoryID(tool: "calendar_event", arguments: ["title": AnyCodable("x")]) == "calendar_event")
        #expect(TrustPolicy.categoryID(tool: "file_op", arguments: ["action": AnyCodable(3)]) == "file_op")
        let reminders = TrustPolicy.grantableCategory(tool: "reminders", arguments: ["action": AnyCodable("create")])
        #expect(reminders?.id == "reminders:create" && reminders?.displayName == "create reminders")
        #expect(TrustPolicy.displayName(for: "reminders:create") == "create reminders")
        #expect(TrustPolicy.displayName(for: "run_shell") == "run_shell")
    }

    @Test("shell, scripts, deletes, sends, desktop control and unknown tools are locked, whatever the action",
          arguments: [("run_shell", nil), ("run_shell", "read"), ("run_applescript", nil), ("project_run", nil),
                      ("file_op", "delete"), ("file_op", "write"), ("github", "comment"), ("github", "create_draft_pr"),
                      ("git_remote", "push"), ("mail", "send"), ("control_app", nil), ("ui_click", nil), ("ui_type", nil),
                      ("network_bluetooth", "wifi_off"), ("brand_new_tool", nil),
                      ("reminders", "delete"), ("notes", "delete"),
                      // Hook-running git and quiet tampering (owner decisions, review round 1). Private reads, memory
                      // and follow-ups became grantable on 2026-12-21 ("ask only before harmful things").
                      ("git_write", "commit"), ("git_write", "create_branch"), ("git_write", "switch_branch"),
                      ("git_write", "stash"), ("git_write", "stash_pop"), ("git_remote", "fetch"), ("git_remote", "pull"),
                      ("mail", "search"), ("clipboard", "write")] as [(String, String?)])
    func locked(tool: String, action: String?) {
        let args = action.map { ["action": AnyCodable($0)] } ?? [:]
        #expect(TrustPolicy.grantableCategory(tool: tool, arguments: args) == nil)
    }

    @Test("exactly these categories can be granted")
    func grantableSet() {
        #expect(Set(TrustPolicy.grantable.keys) == ["calendar_event", "reminders:create", "reminders:complete", "notes:create",
                                                     "mail:draft", "window:move", "window:tile", "network_bluetooth:wifi_on",
                                                     "git_write:stage", "git_write:unstage",
                                                     "notes:read", "contacts", "clipboard:read", "screenshot", "mail_inbox",
                                                     "remember", "schedule_followup"])
    }

    @Test("every desktop-control tool is locked, and every grantable category names a real production tool")
    @MainActor
    func productionRegistry() {
        let registry = IvyAppEnvironment.toolRegistry(relay: ProactiveRelay(), mailReader: Phase21Provider([]))
            .registering(contentsOf: ComputerControlTools.all(session: ComputerControlSession(), driver: SystemComputerInputDriver(),
                                                              observationProvider: DesktopObservationProvider(traverser: SystemAccessibilityTreeTraverser(),
                                                                                                              apps: SystemRunningApplications()),
                                                              apps: SystemRunningApplications()))
        let names = Set(registry.allTools.map(\.name))
        // `control_app` is registered only with a desktop task relay (production); it stays locked either way.
        for desktop in ToolRegistry.desktopPrimitives.union(["control_app"]) {
            #expect(names.contains(desktop) || desktop == "control_app")
            for action in [nil, "click", "type", "open"] as [String?] {
                let args = action.map { ["action": AnyCodable($0)] } ?? [:]
                #expect(TrustPolicy.grantableCategory(tool: desktop, arguments: args) == nil, "\(desktop) must be locked")
            }
        }
        for category in TrustPolicy.grantable.keys {
            let tool = String(category.split(separator: ":").first ?? "")
            #expect(names.contains(tool), "\(category) refers to a tool that doesn't exist")
            #expect(!["run_shell", "run_applescript", "project_run", "control_app"].contains(tool))
            #expect(!category.contains("delete") && !category.contains("push") && !category.contains("comment"))
        }
    }
}

// MARK: - Gate

@Suite("D1 - Graduated trust gate")
struct TrustGateTests {
    @Test("Always allow: the next same-category call runs with no card; another action or tool still asks")
    func allowAlwaysSkipsTheCard() async throws {
        let rig = Rig(decisions: DecisionScript([.allowAlways]))
        #expect(await rig.call("reminders", "create", ["title": AnyCodable("Milk")]))
        #expect(rig.cards == 1)
        let offered = try #require(rig.decisions.requests.first?.trustCategory)
        #expect(offered.id == "reminders:create" && offered.displayName == "create reminders")
        #expect(rig.trust.grants.map(\.category) == ["reminders:create"])
        #expect(rig.trust.grants.first?.level == .always)
        #expect(rig.trust.grants.first?.source == rig.decisions.requests.first?.id)

        #expect(await rig.call("reminders", "CREATE", ["title": AnyCodable("Eggs")]))
        #expect(rig.cards == 1, "a granted category must not show a card")
        #expect(rig.tools["reminders"]?.runCount == 2)
        #expect(rig.trust.grants.first?.useCount == 1)
        #expect(rig.trust.grants.first?.lastUsedAt != nil)

        #expect(await rig.call("reminders", "complete"))
        #expect(await rig.call("notes", "create"))
        #expect(rig.cards == 3, "a different action or tool must still ask")
        let records = await MainActor.run { rig.dispatcher.activity.records }
        #expect(records.map(\.allowedByGrant) == [nil, "create reminders", nil, nil], "the feed shows which calls ran under a grant")
    }

    @Test("allow for this session grants until the store is gone; deny runs nothing and grants nothing")
    func sessionAndDeny() async {
        let rig = Rig(decisions: DecisionScript([.deny, .allowForSession]))
        #expect(await rig.call("calendar_event") == false)
        #expect(rig.tools["calendar_event"]?.runCount == 0 && rig.trust.grants.isEmpty)
        #expect(await rig.call("calendar_event"))
        #expect(rig.trust.grants.first?.level == .session)
        #expect(await rig.call("calendar_event"))
        #expect(rig.cards == 2 && rig.tools["calendar_event"]?.runCount == 2)
    }

    @Test("locked categories are never grantable, even when the answer is Always allow")
    func lockedCannotBeGranted() async {
        let rig = Rig(decisions: DecisionScript(then: .allowAlways))
        let locked: [(String, String?)] = [("run_shell", nil), ("run_applescript", nil), ("project_run", nil), ("control_app", nil),
                                           ("ui_click", nil), ("file_op", "delete"), ("file_op", "write"), ("github", "comment"),
                                           ("git_remote", "push"), ("mail", "send"), ("network_bluetooth", "wifi_off"),
                                           ("brand_new_tool", nil)]
        for (tool, action) in locked {
            #expect(await rig.call(tool, action), "allowAlways still counts as allow once")
            #expect(await rig.call(tool, action))
        }
        #expect(rig.trust.grants.isEmpty)
        #expect(rig.cards == locked.count * 2, "every locked call must ask, every time")
        #expect(rig.decisions.requests.allSatisfy { $0.trustCategory == nil }, "locked cards offer no grant buttons")
    }

    @Test("yes/no providers (the model's tool loop, voice, tests) can never create a grant")
    func boolProvidersNeverGrant() async {
        let trust = TrustStore()
        let offered = OSAllocatedUnfairLock(initialState: [TrustCategory?]())
        let provider = ClosureConfirmationProvider { request in
            offered.withLock { $0.append(request.trustCategory) }
            return true
        }
        let dispatcher = ToolDispatcher(registry: ToolRegistry(tools: [TrustFakeTool("reminders")]),
                                        safetyGate: InteractiveSafetyGate(confirmationProvider: provider, trust: trust),
                                        permissions: MockPermissionManager())
        for _ in 0..<3 {
            _ = await dispatcher.dispatch(FunctionCall(name: "reminders", args: ["action": AnyCodable("create")]))
        }
        #expect(trust.grants.isEmpty)
        #expect(offered.withLock { $0.count } == 3 && offered.withLock { $0.allSatisfy { $0?.id == "reminders:create" } })
        #expect(await provider.requestDecision(for: ConfirmationRequest(toolName: "x", title: "", prompt: "", detail: "")) == .allowOnce)
        let no = ClosureConfirmationProvider { _ in false }
        #expect(await no.requestDecision(for: ConfirmationRequest(toolName: "x", title: "", prompt: "", detail: "")) == .deny)
    }

    @Test("a gate without a store (voice) never offers or uses grants")
    func noStoreMeansAlwaysAsk() async {
        let decisions = DecisionScript(then: .allowAlways)
        let dispatcher = ToolDispatcher(registry: ToolRegistry(tools: [TrustFakeTool("reminders")]),
                                        safetyGate: InteractiveSafetyGate(confirmationProvider: decisions),
                                        permissions: MockPermissionManager())
        for _ in 0..<2 {
            _ = await dispatcher.dispatch(FunctionCall(name: "reminders", args: ["action": AnyCodable("create")]))
        }
        #expect(decisions.requests.count == 2 && decisions.requests.allSatisfy { $0.trustCategory == nil })
    }

    @Test("voice confirmations answer yes or no only: the bridge maps them to allow once")
    @MainActor
    func voiceBridgeIsAllowOnceAtMost() async {
        let coordinator = GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(),
                                                     audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
        let gate = coordinator.toolDispatcher.safetyGate as? InteractiveSafetyGate
        #expect(gate != nil && gate?.trust == nil, "voice must not use or create grants")
        // The initializer production uses (owner decision: voice always asks).
        let production = GeminiLiveVoiceCoordinator(credentials: FixedCredentialProvider([:]), toolRegistry: ToolRegistry(tools: []))
        let productionGate = production.toolDispatcher.safetyGate as? InteractiveSafetyGate
        #expect(productionGate != nil && productionGate?.trust == nil)
        let bridge = ConfirmationBridge(handler: coordinator)
        // No live session: the voice handler refuses, and the bridge reports deny.
        #expect(await bridge.requestDecision(for: ConfirmationRequest(toolName: "reminders", title: "", prompt: "", detail: "")) == .deny)
        #expect(await ConfirmationBridge().requestDecision(for: ConfirmationRequest(toolName: "x", title: "", prompt: "", detail: "")) == .deny)
        let yes = YesHandler()
        #expect(await ConfirmationBridge(handler: yes).requestDecision(for: ConfirmationRequest(toolName: "x", title: "", prompt: "", detail: "")) == .allowOnce)
    }

    @Test("revoking applies to the very next request; so does revoke all")
    func revocation() async {
        let rig = Rig(decisions: DecisionScript([.allowAlways, .allowForSession]))
        await rig.call("reminders", "create")
        await rig.call("notes", "create")
        #expect(rig.trust.grants.count == 2 && rig.cards == 2)
        let reminders = rig.trust.grants.first { $0.category == "reminders:create" }!
        rig.trust.revoke(reminders.id)
        await rig.call("reminders", "create")
        #expect(rig.cards == 3, "a revoked grant must ask on the very next call")
        await rig.call("notes", "create")
        #expect(rig.cards == 3, "other grants are untouched")
        rig.trust.revoke(UUID()) // unknown id: nothing happens
        rig.trust.revokeAll()
        #expect(rig.trust.grants.isEmpty)
        await rig.call("notes", "create")
        #expect(rig.cards == 4)
    }

    @Test("a second grant answer for the same category replaces the first")
    func replaces() {
        let trust = TrustStore()
        let category = TrustPolicy.grantableCategory(tool: "notes", arguments: ["action": AnyCodable("create")])!
        let first = trust.grant(category, level: .session, source: UUID())
        let second = trust.grant(category, level: .always, source: UUID())
        #expect(trust.grants == [second!] && first?.id != second?.id)
        #expect(trust.grant(TrustCategory(id: "run_shell", displayName: "run shell"), level: .always, source: UUID()) == nil)
        #expect(trust.use("run_shell") == nil && trust.grants.count == 1)
    }
}

@MainActor
private final class YesHandler: ConfirmationHandler {
    func handleConfirmation(_ request: ConfirmationRequest) async -> Bool { true }
}

// MARK: - Store

@Suite("D1 - Trust store persistence and audit")
struct TrustStoreTests {
    @Test("session grants vanish with a new store; always grants survive a reload from disk")
    func persistence() async {
        let directory = temporaryDirectory()
        defer { removeDirectory(directory) }
        let clock = TrustClock()
        let rig = Rig(trust: TrustStore(directory: directory, now: clock.now), decisions: DecisionScript([.allowForSession, .allowAlways]))
        await rig.call("reminders", "create")
        await rig.call("notes", "create")
        await rig.call("notes", "create")
        let saved = rig.trust.grants.first { $0.category == "notes:create" }

        let reloaded = TrustStore(directory: directory, now: clock.now)
        #expect(reloaded.notice == nil)
        #expect(saved?.useCount == 1, "uses are counted in memory")
        #expect(reloaded.grants.map(\.id) == [saved!.id], "only the always grant is restored")
        #expect(reloaded.grants.first?.useCount == 0, "uses live in memory and the audit log, not in grants.json")
        let permissions = try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("grants.json").path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)

        let next = Rig(trust: reloaded)
        await next.call("notes", "create")
        await next.call("reminders", "create")
        #expect(next.cards == 1, "the restored grant applies; the session grant is gone")

        reloaded.revokeAll()
        #expect(TrustStore(directory: directory).grants.isEmpty)
    }

    @Test("grants live in Ivy's Application Support folder, which file_op refuses to touch")
    func outOfReach() {
        let file = TrustStore.defaultDirectory.appendingPathComponent("grants.json")
        #expect(file.path.hasSuffix("Library/Application Support/Ivy/Trust/grants.json"))
        #expect(throws: (any Error).self) { try ToolValidation.validateFilePath(file.path, allowedRoot: nil) }
        #expect(TrustStore().grantsURL == nil && TrustStore().auditURL == nil)
    }

    @Test("an unreadable store gives no grants (fails closed), is set aside, and says so")
    func corrupt() async throws {
        let directory = temporaryDirectory()
        defer { removeDirectory(directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("grants.json")
        try Data("{ not json".utf8).write(to: file)
        let store = TrustStore(directory: directory)
        #expect(store.grants.isEmpty)
        #expect(store.notice?.contains("set aside") == true)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let quarantined = FileManager.default.enumerator(atPath: directory.appendingPathComponent("Quarantine").path)?
            .compactMap { $0 as? String }.filter { $0.hasSuffix(".json") } ?? []
        #expect(quarantined.count == 1)
        let rig = Rig(trust: store)
        await rig.call("reminders", "create")
        #expect(rig.cards == 1)
    }

    @Test("a tampered file can't smuggle in a locked category or a session grant")
    func tampered() throws {
        let directory = temporaryDirectory()
        defer { removeDirectory(directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let grants = [("run_shell", "always"), ("reminders:create", "session"), ("notes:create", "always")].map { category, level in
            "{\"id\":\"\(UUID().uuidString)\",\"category\":\"\(category)\",\"level\":\"\(level)\",\"createdAt\":\"2026-12-01T10:00:00Z\",\"source\":\"\(UUID().uuidString)\",\"useCount\":0}"
        }
        try Data("[\(grants.joined(separator: ","))]".utf8).write(to: directory.appendingPathComponent("grants.json"))
        let store = TrustStore(directory: directory)
        #expect(store.grants.map(\.category) == ["notes:create"])
        #expect(store.notice == nil)
    }

    @Test("the audit log records created, used and revoked, never the call's arguments")
    func audit() async throws {
        let directory = temporaryDirectory()
        defer { removeDirectory(directory) }
        let rig = Rig(trust: TrustStore(directory: directory), decisions: DecisionScript([.allowAlways]))
        let secret = "TOPSECRET-4242 buy milk"
        await rig.call("reminders", "create", ["title": AnyCodable(secret)])
        await rig.call("reminders", "create", ["title": AnyCodable(secret)])
        let grant = try #require(rig.trust.grants.first)
        rig.trust.revoke(grant.id)

        let text = try String(contentsOf: directory.appendingPathComponent("audit.jsonl"), encoding: .utf8)
        #expect(!text.contains("TOPSECRET") && !text.contains("milk") && !text.contains("title"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let events = try text.split(separator: "\n").map { try decoder.decode(TrustStore.AuditEvent.self, from: Data($0.utf8)) }
        #expect(events.map(\.event) == [.created, .used, .revoked])
        #expect(events.allSatisfy { $0.grant == grant.id && $0.category == "reminders:create" && $0.level == .always })
        #expect(events.first?.source == rig.decisions.requests.first?.id)
    }

    @Test("an unwritable folder: the grant is kept for this launch with a notice, but its uses fail closed")
    func unwritable() throws {
        let directory = temporaryDirectory()
        defer { removeDirectory(directory) }
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a file where the folder should be".utf8).write(to: directory)
        let store = TrustStore(directory: directory)
        let category = TrustPolicy.grantableCategory(tool: "notes", arguments: ["action": AnyCodable("create")])!
        #expect(store.grant(category, level: .always, source: UUID()) != nil)
        #expect(store.notice?.contains("lasts until Ivy quits") == true)
        #expect(store.use("notes:create") == nil, "a use that can't be audited must show the card")
        #expect(store.grants.first?.useCount == 0)
    }

    @Test("using a grant never rewrites grants.json; an unauditable use shows the card")
    func usesDontRewrite() async throws {
        let directory = temporaryDirectory()
        defer { removeDirectory(directory) }
        let rig = Rig(trust: TrustStore(directory: directory), decisions: DecisionScript([.allowAlways]))
        await rig.call("notes", "create")
        let file = directory.appendingPathComponent("grants.json")
        let before = try Data(contentsOf: file)
        let modified = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        await rig.call("notes", "create")
        await rig.call("notes", "create")
        #expect(rig.cards == 1 && rig.trust.grants.first?.useCount == 2)
        #expect(try Data(contentsOf: file) == before)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date == modified)

        let audit = directory.appendingPathComponent("audit.jsonl")
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: audit.path)
        defer { restorePermissions(0o600, audit) }
        #expect(await rig.call("notes", "create"))
        #expect(rig.cards == 2, "with the audit log unwritable the grant is not used")
    }

    @Test("a failed save of a revoke keeps the grant revoked now and says it may return")
    func revokeSaveFails() async throws {
        let directory = temporaryDirectory()
        defer {
            restorePermissions(0o700, directory)
            removeDirectory(directory)
        }
        let rig = Rig(trust: TrustStore(directory: directory), decisions: DecisionScript([.allowAlways]))
        await rig.call("notes", "create")
        let grant = try #require(rig.trust.grants.first)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        rig.trust.revoke(grant.id)
        #expect(rig.trust.grants.isEmpty)
        #expect(rig.trust.notice?.contains("may return") == true)
        await rig.call("notes", "create")
        #expect(rig.cards == 2)
        rig.trust.revokeAll()
        #expect(rig.trust.notice?.contains("may return") == true)
    }

    @Test("session grants expire 8 hours after they were created; always grants don't")
    func sessionExpiry() async throws {
        let directory = temporaryDirectory()
        defer { removeDirectory(directory) }
        let clock = ManualClock()
        let rig = Rig(trust: TrustStore(directory: directory, now: clock.now), decisions: DecisionScript([.allowForSession, .allowAlways]))
        await rig.call("reminders", "create")
        await rig.call("notes", "create")
        let session = try #require(rig.trust.grants.first { $0.level == .session })
        #expect(session.expiresAt == session.createdAt.addingTimeInterval(8 * 60 * 60))
        #expect(rig.trust.grants.first { $0.level == .always }?.expiresAt == nil)
        clock.advance(by: 8 * 60 * 60 - 1)
        await rig.call("reminders", "create")
        #expect(rig.cards == 2, "still valid one second before expiry")
        clock.advance(by: 1)
        #expect(rig.trust.grants.map(\.category) == ["notes:create"], "the list drops it too")
        await rig.call("reminders", "create")
        #expect(rig.cards == 3)
        clock.advance(by: 1_000 * 60 * 60)
        await rig.call("notes", "create")
        #expect(rig.cards == 3, "an always grant doesn't expire")
        let text = try String(contentsOf: directory.appendingPathComponent("audit.jsonl"), encoding: .utf8)
        #expect(text.contains("\"event\":\"expired\""))
    }

    @Test("on load only the newest saved grant per category is kept")
    func duplicates() throws {
        let directory = temporaryDirectory()
        defer { removeDirectory(directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let newer = UUID(), older = UUID()
        let grants = [(older, "2026-12-01T10:00:00Z"), (newer, "2026-12-02T10:00:00Z"), (UUID(), "2026-11-30T10:00:00Z")].map { id, date in
            "{\"id\":\"\(id.uuidString)\",\"category\":\"notes:create\",\"level\":\"always\",\"createdAt\":\"\(date)\",\"source\":\"\(UUID().uuidString)\",\"useCount\":0}"
        }
        try Data("[\(grants.joined(separator: ","))]".utf8).write(to: directory.appendingPathComponent("grants.json"))
        #expect(TrustStore(directory: directory).grants.map(\.id) == [newer])
    }

    @Test("every change is announced so Settings can refresh while open")
    func announcesChanges() async throws {
        let trust = TrustStore()
        let count = OSAllocatedUnfairLock(initialState: 0)
        let token = NotificationCenter.default.addObserver(forName: TrustStore.didChange, object: trust, queue: nil) { _ in
            count.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let category = try #require(TrustPolicy.grantableCategory(tool: "notes", arguments: ["action": AnyCodable("create")]))
        let grant = try #require(trust.grant(category, level: .always, source: UUID()))
        _ = trust.use("notes:create")
        _ = trust.use("reminders:create") // no grant: nothing changes
        trust.revoke(grant.id)
        trust.revoke(grant.id) // already gone
        trust.revokeAll()
        #expect(count.withLock { $0 } == 4)
    }
}

// MARK: - Grantable git runs no repository code

private final class RecordingRunner: CommandRunning, Sendable {
    private let calls = OSAllocatedUnfairLock(initialState: [[String]]())
    var argvs: [[String]] { calls.withLock { $0 } }
    func run(_ executable: String, _ arguments: [String], in directory: URL, timeout: TimeInterval) async throws -> CommandOutput {
        calls.withLock { $0.append(arguments) }
        return CommandOutput(stdout: "")
    }
}

@Suite("D1 - Grantable git actions run no hooks", .serialized)
struct TrustGitTests {
    @Test("stage and unstage run with hooks and fsmonitor off; other git actions are unchanged")
    func argv() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let runner = RecordingRunner()
        let tool = GitWriteTool(scope: WorkspaceScope(Workspace(name: "P", root: home + "/ivy-test-project")), runner: runner)
        _ = try await tool.execute(arguments: ["action": AnyCodable("stage"), "paths": AnyCodable("a.swift")])
        _ = try await tool.execute(arguments: ["action": AnyCodable("unstage"), "paths": AnyCodable("a.swift")])
        _ = try await tool.execute(arguments: ["action": AnyCodable("stash")])
        #expect(runner.argvs == [
            ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "add", "--", "a.swift"],
            ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "restore", "--staged", "--", "a.swift"],
            ["stash", "push"],
        ])
    }

    @Test("with real git, a post-index-change hook fires for a plain git add but not for the tool's stage or unstage")
    func realHook() async throws {
        let caches = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        let repo = caches.appendingPathComponent("ivy-git-hook-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: repo) } catch { Issue.record("Could not remove \(repo.path): \(error)") }
        }
        let git = SystemCommandRunner()
        #expect(try await git.run(GitTools.gitPath, ["init", "-q"], in: repo, timeout: 20).exitCode == 0)
        // A first commit (before the hook exists) so `restore --staged` has a HEAD.
        try Data("base".utf8).write(to: repo.appendingPathComponent("base.txt"))
        _ = try await git.run(GitTools.gitPath, ["add", "base.txt"], in: repo, timeout: 20)
        let commit = try await git.run(GitTools.gitPath, ["-c", "user.name=Ivy Test", "-c", "user.email=test@example.invalid",
                                                          "commit", "-q", "-m", "base"], in: repo, timeout: 20)
        #expect(commit.exitCode == 0, "\(commit.combined)")
        let marker = repo.appendingPathComponent("hook-ran")
        let hook = repo.appendingPathComponent(".git/hooks/post-index-change")
        try Data("#!/bin/sh\ntouch \"\(marker.path)\"\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try Data("x".utf8).write(to: repo.appendingPathComponent("a.txt"))

        let tool = GitWriteTool(scope: WorkspaceScope(Workspace(name: "R", root: repo.path)))
        let staged = try await tool.execute(arguments: ["action": AnyCodable("stage"), "paths": AnyCodable("a.txt")])
        #expect(!staged.isError, "\(staged.output)")
        let unstaged = try await tool.execute(arguments: ["action": AnyCodable("unstage"), "paths": AnyCodable("a.txt")])
        #expect(!unstaged.isError, "\(unstaged.output)")
        #expect(!FileManager.default.fileExists(atPath: marker.path), "the tool must not run repository hooks")

        // Control: the same hook does fire for an ordinary git add, so the check above is meaningful.
        _ = try await git.run(GitTools.gitPath, ["add", "--", "a.txt"], in: repo, timeout: 20)
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }
}

// MARK: - Brain, plans

@Suite("D1 - Trust wiring", .serialized)
@MainActor
struct TrustWiringTests {
    private func brain(_ trust: TrustStore, tools: [TrustFakeTool]) -> IvyBrain {
        IvyBrain(client: MockGeminiClient(), toolRegistry: ToolRegistry(tools: tools), credentials: FixedCredentialProvider([:]), trust: trust)
    }

    @Test("chat cards: only the owner's grant answer on a grantable card creates trust")
    func chatCards() async throws {
        let trust = TrustStore()
        let reminders = TrustFakeTool("reminders"), shell = TrustFakeTool("run_shell")
        let brain = brain(trust, tools: [reminders, shell])
        let create = FunctionCall(name: "reminders", args: ["action": AnyCodable("create")])

        // Yes/no answers from the chat card never grant.
        var turn = Task { await brain.toolDispatcher.dispatch(create) }
        try #require(await waitUntil { brain.pendingConfirmation != nil })
        #expect(brain.pendingConfirmation?.trustCategory?.displayName == "create reminders")
        brain.respondToPendingConfirmation(approved: true)
        _ = await turn.value
        #expect(trust.grants.isEmpty && reminders.runCount == 1)

        // A grant answer on a locked card is allow once.
        turn = Task { await brain.toolDispatcher.dispatch(FunctionCall(name: "run_shell", args: ["command": AnyCodable("ls")])) }
        try #require(await waitUntil { brain.pendingConfirmation != nil })
        #expect(brain.pendingConfirmation?.trustCategory == nil)
        brain.respondToPendingConfirmation(id: brain.pendingConfirmation?.id, decision: .allowAlways)
        _ = await turn.value
        #expect(trust.grants.isEmpty && shell.runCount == 1)

        // A stale id is ignored; the owner's Always allow on a grantable card grants.
        turn = Task { await brain.toolDispatcher.dispatch(create) }
        try #require(await waitUntil { brain.pendingConfirmation != nil })
        brain.respondToPendingConfirmation(id: UUID(), decision: .allowAlways)
        #expect(brain.pendingConfirmation != nil)
        brain.respondToPendingConfirmation(id: brain.pendingConfirmation?.id, decision: .allowAlways)
        _ = await turn.value
        #expect(trust.grants.map(\.category) == ["reminders:create"])

        let response = await brain.toolDispatcher.dispatch(create)
        #expect(response.response["success"]?.boolValue == true && brain.pendingConfirmation == nil && reminders.runCount == 3)

        // A newer card replaces a waiting one, which is denied.
        let first = Task { await brain.handleDecision(ConfirmationRequest(toolName: "x", title: "", prompt: "", detail: "")) }
        try #require(await waitUntil { brain.pendingConfirmation != nil })
        let second = Task { await brain.handleConfirmation(ConfirmationRequest(toolName: "y", title: "", prompt: "", detail: "")) }
        #expect(await first.value == .deny)
        brain.respondToPendingConfirmation(decision: .allowForSession)
        #expect(await second.value == true)
    }

    @Test("approving a plan creates no grant; each step still asks")
    func plansDoNotGrant() async {
        let trust = TrustStore()
        let decisions = DecisionScript()
        let tool = TrustFakeTool("reminders")
        let dispatcher = ToolDispatcher(registry: ToolRegistry(tools: [tool]),
                                        safetyGate: InteractiveSafetyGate(confirmationProvider: decisions, trust: trust),
                                        permissions: MockPermissionManager())
        let plan = """
        {"steps":[{"id":"1","title":"One","tool":"reminders","onFailure":"ask","arguments":{"action":"create"},"dependsOn":[]},
                  {"id":"2","title":"Two","tool":"reminders","onFailure":"ask","arguments":{"action":"create"},"dependsOn":["1"]}]}
        """
        let engine = TaskEngine(planner: FixedPlanner(reply: plan), dispatcher: dispatcher, denyPendingConfirmation: {})
        _ = await engine.start(goal: "add two reminders")
        #expect(engine.run?.phase == .awaitingApproval)
        engine.approvePlan()
        #expect(await waitUntil {
            if case .finished? = engine.run?.phase { return true }
            return false
        })
        #expect(tool.runCount == 2 && decisions.requests.count == 2)
        #expect(trust.grants.isEmpty)
    }
}

private struct FixedPlanner: TaskPlanning {
    let reply: String
    func plan(goal: String, context: String, tools: [FunctionDeclaration]) async throws -> String { reply }
}
