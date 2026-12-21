import Foundation
import os
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Which model answers text requests: chat, plans, titles, summaries, briefings and desktop steps. Voice is always
/// Gemini Live, whichever is chosen.
public enum ModelChoice: String, Codable, Sendable, CaseIterable {
    /// Google's Gemini: needs a key, reads images, sends requests to Google.
    case gemini
    /// Apple's model on this Mac: no key and no quota, text only, nothing leaves the Mac.
    case onDevice
}

/// Sends each request to the model chosen in Settings. The choice is read per request, so a change applies to the
/// next one without a relaunch.
public final class SelectableModelProvider: ModelProvider {
    private let gemini: any ModelProvider
    private let onDevice: any ModelProvider
    private let selected: OSAllocatedUnfairLock<ModelChoice>

    public init(gemini: any ModelProvider, onDevice: any ModelProvider, choice: ModelChoice) {
        self.gemini = gemini
        self.onDevice = onDevice
        selected = OSAllocatedUnfairLock(initialState: choice)
    }

    public var choice: ModelChoice {
        get { selected.withLock { $0 } }
        set { selected.withLock { $0 = newValue } }
    }

    private var current: any ModelProvider { choice == .onDevice ? onDevice : gemini }

    public var descriptor: ModelProviderDescriptor { current.descriptor }

    public func generate(_ request: ModelRequest) async throws -> ModelTurnResponse {
        try await current.generate(request)
    }
}

public enum OnDeviceModelError: Error, LocalizedError, Sendable, Equatable {
    case unavailable(String)
    case conversationTooLong

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason): "The on-device model can't run: \(reason) Choose Gemini in Settings to keep going."
        case .conversationTooLong: "This is too long for the on-device model. Start a new conversation, or choose Gemini in Settings."
        }
    }
}

/// Apple's on-device language model (macOS 26 or later, with Apple Intelligence on). Tool calls come back as proposals,
/// exactly like Gemini's, so Ivy's own dispatcher, SafetyGate and approval cards still decide what runs.
public struct OnDeviceModelProvider: ModelProvider {
    public let descriptor = ModelProviderDescriptor(providerID: "apple-on-device", modelID: "apple-system-language-model",
                                                    supportsTools: true, supportsImages: false)

    public init() {}

    /// Why the model can't run on this Mac, in words for Settings; nil when it can.
    public static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            guard case .unavailable(let reason) = SystemLanguageModel.default.availability else { return nil }
            switch reason {
            case .deviceNotEligible: return "This Mac can't run Apple's on-device model."
            case .appleIntelligenceNotEnabled: return "Apple Intelligence is off. Turn it on in System Settings."
            case .modelNotReady: return "Apple's model is still downloading. Try again later."
            @unknown default: return "Apple's on-device model isn't available right now."
            }
        }
        #endif
        return "It needs macOS 26 or later with Apple Intelligence."
    }

    public func generate(_ request: ModelRequest) async throws -> ModelTurnResponse {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            if let reason = Self.unavailableReason { throw OnDeviceModelError.unavailable(reason) }
            return try await OnDeviceSession.respond(to: request)
        }
        #endif
        throw OnDeviceModelError.unavailable(Self.unavailableReason ?? "")
    }
}

/// The model keeps no history of its own: each request starts a fresh session, and earlier turns go in as plain text.
enum OnDevicePrompt {
    static func render(_ history: [ChatMessage]) -> String {
        let lines = history.compactMap { message -> String? in
            if let call = message.functionCall { return "Ivy called \(call.name) with \(json(call.args))." }
            if let result = message.functionResponse {
                return "Result of \(result.name), already done: \(json(result.response))"
            }
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let images = message.attachments.isEmpty ? "" : " [\(message.attachments.count) image(s), not shown to you]"
            guard !text.isEmpty || !images.isEmpty else { return nil }
            switch message.role {
            case .user: return "Owner: \(text)\(images)"
            case .model: return "Ivy: \(text)"
            case .system, .function: return "Note: \(text)"
            }
        }
        guard lines.count > 1 else { return lines.first.map { $0.hasPrefix("Owner: ") ? String($0.dropFirst(7)) : $0 } ?? "" }
        return "The conversation so far, oldest first:\n" + lines.joined(separator: "\n")
            + "\n\nReply as Ivy to the last line. A result marked \"already done\" happened: use it, don't call that tool again for it."
    }

    private static func json(_ value: [String: AnyCodable]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// Ivy's tool parameters as plain types; the schema helpers below turn them into Apple's.
    indirect enum Kind: Equatable { case string, number, integer, boolean, array(Kind) }

    static func kind(_ property: ToolProperty) -> Kind { kind(property.type, items: property.items?.type) }

    private static func kind(_ type: String, items: String?) -> Kind {
        switch type.uppercased() {
        case "NUMBER": .number
        case "INTEGER": .integer
        case "BOOLEAN": .boolean
        case "ARRAY": .array(kind(items ?? "STRING", items: nil))
        default: .string
        }
    }

    /// Arguments the model generated, as the dictionary Ivy's tools take.
    static func arguments(fromJSON json: String) -> [String: AnyCodable] {
        (try? JSONDecoder().decode([String: AnyCodable].self, from: Data(json.utf8))) ?? [:]
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
enum OnDeviceSession {
    static func respond(to request: ModelRequest) async throws -> ModelTurnResponse {
        let tools = try (request.tools ?? []).flatMap(\.functionDeclarations).map(ProposedCallTool.init)
        var history = request.history
        while true {
            let session = LanguageModelSession(tools: tools, instructions: request.systemPrompt)
            do {
                let response = try await session.respond(to: OnDevicePrompt.render(history))
                return ModelTurnResponse(text: response.content)
            } catch let error as LanguageModelSession.ToolCallError {
                guard let proposal = error.underlyingError as? ProposedCall else { throw error }
                return ModelTurnResponse(functionCalls: [proposal.call])
            } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
                // ponytail: drops the older half and retries; a token count first would need macOS 26.4.
                guard history.count > 1 else { throw OnDeviceModelError.conversationTooLong }
                history.removeFirst(history.count / 2)
            }
        }
    }

    static func schema(for declaration: FunctionDeclaration) throws -> GenerationSchema {
        let required = Set(declaration.parameters?.required ?? [])
        let properties = (declaration.parameters?.properties ?? [:]).sorted { $0.key < $1.key }.map { name, property in
            DynamicGenerationSchema.Property(name: name, description: property.description,
                                             schema: leaf(OnDevicePrompt.kind(property)), isOptional: !required.contains(name))
        }
        return try GenerationSchema(root: DynamicGenerationSchema(name: declaration.name, description: declaration.description,
                                                                  properties: properties),
                                    dependencies: [])
    }

    private static func leaf(_ kind: OnDevicePrompt.Kind) -> DynamicGenerationSchema {
        switch kind {
        case .string: DynamicGenerationSchema(type: String.self)
        case .number: DynamicGenerationSchema(type: Double.self)
        case .integer: DynamicGenerationSchema(type: Int.self)
        case .boolean: DynamicGenerationSchema(type: Bool.self)
        case .array(let item): DynamicGenerationSchema(arrayOf: leaf(item))
        }
    }
}

/// Thrown from a tool to stop the session and hand the call back to Ivy unrun.
struct ProposedCall: Error {
    let call: FunctionCall
}

/// Declares one of Ivy's tools to the model. It never runs anything: Ivy's dispatcher does, after its own checks.
@available(macOS 26, *)
struct ProposedCallTool: Tool {
    let name: String
    let description: String
    let parameters: GenerationSchema

    init(_ declaration: FunctionDeclaration) throws {
        name = declaration.name
        description = declaration.description
        parameters = try OnDeviceSession.schema(for: declaration)
    }

    func call(arguments: GeneratedContent) async throws -> String {
        throw ProposedCall(call: FunctionCall(name: name, args: OnDevicePrompt.arguments(fromJSON: arguments.jsonString),
                                              id: "on-device-\(UUID().uuidString.prefix(8))"))
    }
}
#endif
