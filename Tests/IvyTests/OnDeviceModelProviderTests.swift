import Foundation
import Testing
@testable import IvyCore

/// Answers with a fixed reply, or throws; records what it was asked.
private actor FixedProvider: ModelProvider {
    nonisolated let descriptor: ModelProviderDescriptor
    private let reply: Result<ModelTurnResponse, GeminiClientError>
    private(set) var purposes: [ModelRequestPurpose] = []

    init(id: String, gemini: Bool, reply: Result<ModelTurnResponse, GeminiClientError>) {
        descriptor = ModelProviderDescriptor(providerID: id, supportsTools: true, requiresGeminiCredential: gemini)
        self.reply = reply
    }

    func generate(_ request: ModelRequest) throws -> ModelTurnResponse {
        purposes.append(request.purpose)
        return try reply.get()
    }
}

@Suite("On-device model")
struct OnDeviceModelProviderTests {
    @Test("the request opens with the time; a single message follows as itself, a longer history as labelled lines")
    func prompt() {
        let now = Date(timeIntervalSince1970: 1797842700)
        #expect(OnDevicePrompt.render([ChatMessage(role: .user, text: "  What's 2 + 2?  ")], now: now)
                == "It is now \(IvyBrain.nowLine(now)).\n\nWhat's 2 + 2?")
        let call = FunctionCall(name: "create_reminder", args: ["title": AnyCodable("Buy milk")])
        let rendered = OnDevicePrompt.render([
            ChatMessage(role: .user, text: "Remind me to buy milk",
                        attachments: [ImageAttachment(source: .screenshot(app: "Notes"), jpeg: [Data([1])], text: nil)]),
            ChatMessage(role: .model, text: "", functionCall: call),
            ChatMessage(role: .function, text: "",
                        functionResponse: FunctionResponse(name: "create_reminder", response: ["success": AnyCodable(true)])),
            ChatMessage(role: .model, text: "   "),
            ChatMessage(role: .model, text: "Done."),
        ], now: now)
        let lines = rendered.components(separatedBy: "\n")
        #expect(lines[0] == "It is now \(IvyBrain.nowLine(now)).")
        #expect(lines[2] == "The conversation so far, oldest first:")
        #expect(lines[3] == "Owner: Remind me to buy milk [1 image(s), not shown to you]")
        #expect(lines[4] == #"Ivy called create_reminder with {"title":"Buy milk"}."#)
        #expect(lines[5] == #"Result of create_reminder, already done: {"success":true}"#)
        #expect(lines[6] == "Ivy: Done.", "an empty reply is left out")
        #expect(rendered.hasSuffix("don't call that tool again for it."))
    }

    @Test("Ivy's parameter types map to plain kinds, and arrays keep their item type")
    func kinds() {
        #expect(OnDevicePrompt.kind(ToolProperty(type: "STRING", description: "")) == .string)
        #expect(OnDevicePrompt.kind(ToolProperty(type: "number", description: "")) == .number)
        #expect(OnDevicePrompt.kind(ToolProperty(type: "INTEGER", description: "")) == .integer)
        #expect(OnDevicePrompt.kind(ToolProperty(type: "BOOLEAN", description: "")) == .boolean)
        #expect(OnDevicePrompt.kind(ToolProperty(type: "ARRAY", description: "", items: .init(type: "INTEGER"))) == .array(.integer))
        #expect(OnDevicePrompt.kind(ToolProperty(type: "OBJECT", description: "")) == .string, "anything else is a string")
    }

    @Test("generated arguments become Ivy's dictionary; anything unreadable becomes no arguments")
    func arguments() {
        let parsed = OnDevicePrompt.arguments(fromJSON: #"{"title":"Buy milk","count":2,"urgent":true}"#)
        #expect(parsed["title"]?.stringValue == "Buy milk")
        #expect(parsed["count"]?.intValue == 2)
        #expect(parsed["urgent"]?.boolValue == true)
        #expect(OnDevicePrompt.arguments(fromJSON: "not json").isEmpty)
        #expect(OnDevicePrompt.arguments(fromJSON: "[1, 2]").isEmpty)
    }

    @Test("every tool Ivy can declare converts to Apple's schema")
    @MainActor func everyToolConverts() throws {
        guard #available(macOS 26, *) else { return }
        let declarations = IvyAppEnvironment.toolRegistry(relay: ProactiveRelay(), memory: MemoryRelay())
            .toolDeclarations(for: Set(ToolGroup.allCases)).flatMap(\.functionDeclarations)
        #expect(declarations.count > 10)
        for declaration in declarations {
            _ = try ProposedCallTool(declaration)
        }
    }

    @Test("the chosen model answers, and switching applies to the next request")
    func switching() async throws {
        let gemini = FixedProvider(id: "gemini", gemini: true, reply: .success(ModelTurnResponse(text: "from Gemini")))
        let local = FixedProvider(id: "local", gemini: false, reply: .success(ModelTurnResponse(text: "from this Mac")))
        let provider = SelectableModelProvider(gemini: gemini, onDevice: local, choice: .gemini)
        #expect(provider.descriptor.providerID == "gemini")
        #expect(try await provider.text(for: ModelRequest(history: [], systemPrompt: "")) == "from Gemini")
        provider.choice = .onDevice
        #expect(provider.descriptor.providerID == "local")
        #expect(!provider.descriptor.requiresGeminiCredential)
        #expect(try await provider.text(for: ModelRequest(history: [], systemPrompt: "", purpose: .summary)) == "from this Mac")
        #expect(await gemini.purposes == [.chat])
        #expect(await local.purposes == [.summary])
    }

    @Test("the model choice saves, defaults to Gemini, and an unknown value falls back to Gemini")
    func setting() throws {
        #expect(IvySettings.defaults.modelChoice == .gemini)
        var settings = IvySettings.defaults
        settings.modelChoice = .onDevice
        let decoded = try JSONDecoder().decode(IvySettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.modelChoice == .onDevice)
        let unknown = try JSONDecoder().decode(IvySettings.self, from: Data(#"{"modelChoice": "cloud-9", "wakeWordEnabled": true}"#.utf8))
        #expect(unknown.modelChoice == .gemini)
        #expect(unknown.wakeWordEnabled)
    }

    @Test("Gemini's daily limit blocks Gemini only: on this Mac, chat answers with no key")
    @MainActor func quotaIsGeminiOnly() async {
        let gemini = FixedProvider(id: "gemini", gemini: true, reply: .failure(.dailyQuotaExhausted))
        let local = FixedProvider(id: "local", gemini: false, reply: .success(ModelTurnResponse(text: "Four.")))
        let provider = SelectableModelProvider(gemini: gemini, onDevice: local, choice: .gemini)
        let brain = IvyBrain(modelProvider: provider, credentials: FixedCredentialProvider([.geminiAPIKey: "fixture"]))
        await brain.send("What's 2 + 2?")
        #expect(brain.quotaStatus?.isActive(now: Date()) == true)
        await brain.send("Still there?")
        #expect(await gemini.purposes == [.chat], "the limit stops a second Gemini request")

        provider.choice = .onDevice
        let keyless = IvyBrain(modelProvider: provider, credentials: FixedCredentialProvider([:]))
        await keyless.send("What's 2 + 2?")
        #expect(keyless.messages.last?.text == "Four.")
        await brain.send("And now?")
        #expect(brain.messages.last?.text == "Four.", "Gemini's limit no longer applies")
    }

    @Test("the prompt ends with the local date, time and time zone, so \"tomorrow\" means the owner's tomorrow")
    @MainActor func nowLine() throws {
        let kolkata = try #require(TimeZone(identifier: "Asia/Kolkata"))
        let date = Date(timeIntervalSince1970: 1797842700) // 2026-12-21 08:45 UTC
        #expect(IvyBrain.nowLine(date, timeZone: kolkata) == "Monday 21 December 2026, 14:15 UTC+05:30 (Asia/Kolkata)")
        let gemini = FixedProvider(id: "gemini", gemini: true, reply: .success(ModelTurnResponse(text: "")))
        let brain = IvyBrain(modelProvider: gemini, credentials: FixedCredentialProvider([:]), now: { date })
        #expect(brain.requestContext().systemPrompt.hasSuffix("It is now \(IvyBrain.nowLine(date))."))
    }

    @Test("on this Mac, chat sends the compact persona with the owner's settings, and no date or screen guidance")
    @MainActor func compactPrompt() {
        let brain = IvyBrain(modelProvider: OnDeviceModelProvider(), credentials: FixedCredentialProvider([:]))
        var profile = PersonalizationProfile()
        profile.sass = PersonalizationProfile.conciergeSass
        brain.personalization = profile
        let prompt = brain.requestContext().systemPrompt
        #expect(prompt.hasPrefix(IvyPersona.compactSystemPrompt))
        #expect(prompt.contains("concierge"), "the owner's chosen tone still applies")
        #expect(!prompt.contains("It is now"), "the date goes in the request, so this prompt can be preloaded")
        #expect(!prompt.contains("SCREEN GUIDANCE"))
        #expect(prompt.count < IvyPersona.systemPrompt.count)
    }

    @Test("tool descriptions shrink to their first sentence, at most 200 characters")
    func brief() {
        #expect(OnDevicePrompt.brief("Opens an app. It never quits one. Use exact names.") == "Opens an app.")
        #expect(OnDevicePrompt.brief("Shows the time e.g. in UTC.") == "Shows the time e.g. in UTC.", "lowercase after a dot is not a new sentence")
        let long = OnDevicePrompt.brief(String(repeating: "word ", count: 80))
        #expect(long.count == 200 && long.hasSuffix("…"))
    }

    @Test("without Apple's model, requests fail with a reason that names the way out")
    func unavailableMessage() {
        let message = OnDeviceModelError.unavailable("Apple Intelligence is off. Turn it on in System Settings.")
            .localizedDescription
        #expect(message.contains("Apple Intelligence is off"))
        #expect(message.contains("Choose Gemini in Settings"))
        #expect(OnDeviceModelError.conversationTooLong.localizedDescription.contains("new conversation"))
    }

    /// Runs Apple's real model, so only on request: IVY_ON_DEVICE_LIVE=1 swift test --filter OnDeviceModelProviderTests
    @Test("live: Apple's model answers, and proposes a tool call without running it",
          .enabled(if: ProcessInfo.processInfo.environment["IVY_ON_DEVICE_LIVE"] == "1"))
    func live() async throws {
        try #require(OnDeviceModelProvider.unavailableReason == nil)
        let provider = OnDeviceModelProvider()
        let answer = try await provider.text(for: ModelRequest(history: [ChatMessage(role: .user, text: "What is 2 + 2? Answer with the number only.")],
                                                               systemPrompt: "You are Ivy, a Mac assistant."))
        #expect(answer.contains("4"))

        let reminder = FunctionDeclaration(name: "create_reminder", description: "Adds a reminder to the Reminders app.",
                                           parameters: ToolParameters(properties: ["title": ToolProperty(type: "STRING", description: "What to be reminded of")],
                                                                      required: ["title"]))
        let response = try await provider.response(to: ModelRequest(
            history: [ChatMessage(role: .user, text: "Remind me to buy milk.")],
            systemPrompt: "You are Ivy, a Mac assistant. Use a tool when the owner asks for an action.",
            tools: [ToolDeclarationWrapper(functionDeclarations: [reminder])]))
        let call = try #require(response.functionCalls.first)
        #expect(call.name == "create_reminder")
        #expect(call.args["title"]?.stringValue?.localizedCaseInsensitiveContains("milk") == true)
    }
}
