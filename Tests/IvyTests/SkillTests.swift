import Testing
import Foundation
@testable import IvyCore

/// Skills: shortcuts with a description and an optional tool list, shared as `.ivyskill` files.
@Suite("Skills")
struct SkillTests {
    private let known: Set<String> = ["open_app", "calendar_event", "run_shell"]

    @Test("a skill survives export and import unchanged")
    func roundTrip() throws {
        let skill = UserShortcut(trigger: "/standup", prompt: "Summarise today's calendar.", summary: "Morning summary",
                                 tools: ["calendar_event"])
        let imported = try SkillFile.read(try SkillFile.export(skill), knownTools: known)
        #expect(imported.notes.isEmpty)
        #expect(imported.skill.trigger == "/standup" && imported.skill.prompt == skill.prompt)
        #expect(imported.skill.summary == "Morning summary" && imported.skill.tools == ["calendar_event"])
    }

    @Test("import drops tools this Ivy lacks or never lets a skill use, and says so")
    func dropsTools() throws {
        let json = #"{"format":"ivy-skill","version":1,"trigger":"Focus","instructions":"Open my editor.","tools":["open_app","ui_click","launch_rockets"]}"#
        let imported = try SkillFile.read(Data(json.utf8), knownTools: known)
        #expect(imported.skill.trigger == "/focus")
        #expect(imported.skill.tools == ["open_app"])
        #expect(imported.notes.first?.contains("launch_rockets, ui_click") == true)
        #expect(imported.skill.summary == nil)
    }

    @Test("import refuses what isn't a usable skill", arguments: [
        (#"{"hello":"world"}"#, SkillFile.ImportError.notASkill),
        (#"{"format":"ivy-skill","version":9,"trigger":"/a","instructions":"x"}"#, .newerVersion(9)),
    ])
    func refusals(json: String, error: SkillFile.ImportError) {
        #expect(throws: error) { try SkillFile.read(Data(json.utf8), knownTools: known) }
    }

    @Test("each refusal says what's wrong in words")
    func messages() {
        let errors: [SkillFile.ImportError] = [.tooLarge, .notASkill, .newerVersion(2), .invalid("Bad name.")]
        let texts = errors.compactMap(\.errorDescription)
        #expect(texts.count == 4 && Set(texts).count == 4 && texts[3] == "Bad name.")
    }

    @Test("import refuses a bad name, empty or secret-looking instructions, tools that can't run, and huge files")
    func invalid() {
        func read(_ json: String) throws { _ = try SkillFile.read(Data(json.utf8), knownTools: known) }
        #expect(throws: SkillFile.ImportError.self) { try read(#"{"format":"ivy-skill","version":1,"trigger":"/no spaces","instructions":"x"}"#) }
        #expect(throws: SkillFile.ImportError.self) { try read(#"{"format":"ivy-skill","version":1,"trigger":"/a","instructions":"  "}"#) }
        #expect(throws: SkillFile.ImportError.self) { try read(#"{"format":"ivy-skill","version":1,"trigger":"/a","instructions":"my password is hunter2"}"#) }
        #expect(throws: SkillFile.ImportError.self) { try read(#"{"format":"ivy-skill","version":1,"trigger":"/a","instructions":"x","tools":["ui_click"]}"#) }
        #expect(throws: SkillFile.ImportError.tooLarge) {
            try SkillFile.read(Data(count: SkillFile.maxBytes + 1), knownTools: known)
        }
    }

    @Test("old shortcuts load as skills that may use any tool; cleaning keeps tool names only")
    func compatibility() throws {
        let old = try JSONDecoder().decode(UserShortcut.self, from: Data(#"{"id":"6D0B1E5A-0000-4000-8000-000000000001","trigger":"/standup","prompt":"Plan my day"}"#.utf8))
        #expect(old.summary == nil && old.tools == nil)
        #expect(UserShortcut.cleanTools(["open_app", "open_app", "Bad Name", "ui_type", " calendar_event "]) == ["open_app", "calendar_event"])
        let messy = UserShortcut(trigger: "/a", prompt: "Do it", summary: "line one\nline two", tools: ["ui_drag"]).sanitized()
        #expect(messy?.summary == "line one line two" && messy?.tools == [])
    }

    @Test("a skill with a tool list declares only those tools and refuses any other call in code")
    @MainActor func brainEnforcesTools() async throws {
        let workspace = MockWorkspace()
        workspace.knownApps["calculator.app"] = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let shell = FunctionCall(name: "run_shell", args: ["command": AnyCodable("ls"), "reason": AnyCodable("List files")])
        let provider = Phase21Provider([ModelTurnResponse(functionCalls: [shell]), ModelTurnResponse(text: "Couldn't do that.")])
        let brain = IvyBrain(modelProvider: provider, toolRegistry: ToolRegistry(tools: [OpenAppTool(workspace: workspace), RunShellTool()]),
                             credentials: FixedCredentialProvider([:]))
        var profile = PersonalizationProfile()
        profile.shortcuts = [UserShortcut(trigger: "/calc", prompt: "Open Calculator.", tools: ["open_app"])]
        brain.personalization = profile

        // A refused call never reaches a card; if one appears (the refusal is broken), deny it so the test ends.
        let sending = Task { await brain.send("/calc") }
        for _ in 0..<400 where brain.pendingConfirmation == nil && !brain.messages.contains(where: { $0.text == "Couldn't do that." }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        if brain.pendingConfirmation != nil {
            Issue.record("run_shell reached an approval card")
            brain.respondToPendingConfirmation(approved: false)
        }
        await sending.value
        let first = try #require(await provider.requests.first { $0.purpose == .chat })
        let declared = (first.tools ?? []).flatMap(\.functionDeclarations).map(\.name)
        #expect(declared == ["open_app"])
        #expect(brain.messages.last?.text == "Couldn't do that.")
        let sent = try #require(await provider.requests.last)
        #expect(sent.history.contains { $0.functionResponse?.response["error"]?.stringValue?.hasPrefix("This skill may use only: open_app") == true })
    }
}

/// Skills by voice: names and descriptions only until one is used; its tool list holds for the rest of that turn.
@Suite("Skills by voice")
struct VoiceSkillTests {
    private func relay() -> SkillRelay {
        let skills = SkillRelay()
        skills.update([UserShortcut(trigger: "/calc", prompt: "Open Calculator.", summary: "Quick sums", tools: ["open_app"]),
                       UserShortcut(trigger: "/hello", prompt: "Say hello.")])
        return skills
    }

    @Test("the tool shows names and descriptions, returns instructions only when used, and knows each tool list")
    func tool() async throws {
        let tool = UseSkillTool(skills: relay())
        #expect(tool.description.contains("/calc (Quick sums)") && tool.description.contains("/hello"))
        #expect(!tool.description.contains("Open Calculator."), "instructions stay out of the declaration")
        let used = try await tool.execute(arguments: ["name": AnyCodable("calc")])
        #expect(!used.isError && used.output.contains("Open Calculator.") && used.output.contains("only these tools: open_app"))
        #expect(tool.allowedTools(for: ["name": AnyCodable("/calc")]) == ["open_app"])
        #expect(tool.allowedTools(for: ["name": AnyCodable("hello")]) == nil)
        let missing = try await tool.execute(arguments: ["name": AnyCodable("nope")])
        #expect(missing.isError && missing.output.contains("/calc, /hello"))
        #expect(throws: ToolError.self) { try tool.validate(arguments: [:]) }
        #expect(UseSkillTool(skills: SkillRelay()).description.contains("no skills saved"))
    }

    @Test("voice gets use_skill; chat doesn't, because a typed /name is how chat uses skills")
    @MainActor func registration() {
        #expect(IvyAppEnvironment.toolRegistry(relay: ProactiveRelay(), byVoice: true, skills: SkillRelay()).tool(named: "use_skill") != nil)
        #expect(IvyAppEnvironment.toolRegistry(relay: ProactiveRelay(), byVoice: false, skills: SkillRelay()).tool(named: "use_skill") == nil)
    }

    @Test("the skill list follows the owner's profile")
    @MainActor func relayFollowsProfile() throws {
        let skills = SkillRelay()
        let env = IvyAppEnvironment(settingsStore: InMemorySettingsStore(), credentials: FixedCredentialProvider([:]),
                                    conversationStore: InMemoryConversationStore(), skillRelay: skills) { _, _ in
            GeminiLiveVoiceCoordinator(session: MockGeminiLiveSession(), audioCapture: MockAudioCapture(),
                                       audioPlayer: MockLiveAudioPlayer(), wakeWordDetector: MockWakeWordDetector())
        }
        try env.personalization.addShortcut(trigger: "/standup", prompt: "Summarise today.")
        #expect(skills.all.map(\.trigger) == ["/standup"])
    }

    @Test("after a skill with a tool list, other tools are refused until the turn ends")
    @MainActor func voiceEnforcesToolList() async throws {
        let session = MockGeminiLiveSession()
        let coordinator = GeminiLiveVoiceCoordinator(session: session, audioCapture: MockAudioCapture(),
                                                     audioPlayer: MockLiveAudioPlayer(autoDrain: true), wakeWordDetector: MockWakeWordDetector(),
                                                     toolDispatcher: ToolDispatcher(registry: ToolRegistry(tools: [UseSkillTool(skills: relay())])))
        await coordinator.startSession()
        func errors() -> [String] { session.sentToolResponses.map { $0.response["error"]?.stringValue ?? "ok" } }
        session.simulateEvent(.toolCall(FunctionCall(name: "use_skill", args: ["name": AnyCodable("calc")], id: "1")))
        session.simulateEvent(.toolCall(FunctionCall(name: "run_shell", args: ["command": AnyCodable("ls")], id: "2")))
        #expect(await waitUntil { session.sentToolResponses.count == 2 })
        #expect(errors()[0] == "ok")
        #expect(errors()[1] == "This skill may use only: open_app. Nothing was done.")
        session.simulateEvent(.turnComplete)
        session.simulateEvent(.toolCall(FunctionCall(name: "run_shell", args: ["command": AnyCodable("ls")], id: "3")))
        #expect(await waitUntil { session.sentToolResponses.count == 3 })
        #expect(errors()[2].contains("not recognized"), "the limit ended with the turn; the call reached the dispatcher")
        await coordinator.stopSession()
    }
}
