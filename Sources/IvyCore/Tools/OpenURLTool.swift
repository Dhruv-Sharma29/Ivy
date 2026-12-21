import Foundation
import AppKit

/// Opens a web page in the owner's default browser. Safe, so it never shows a card, like opening an app: only http and
/// https addresses with a host and no user name or password, so it can't open local files, scripts or other apps'
/// URL schemes. Without it the model reached for an AppleScript just to open YouTube, and scripts always ask.
public final class OpenURLTool: IvyTool, Sendable {
    public let name = "open_url"
    public let description = "Opens any web page, site, search or video (YouTube included) in the owner's browser, with "
        + "no approval needed; use it instead of run_applescript. Example: https://www.youtube.com/results?search_query=lofi+music"
    public let declaration: FunctionDeclaration
    public var safetyClassification: ToolSafetyClassification { .safe }

    static let maxLength = 2048
    private let open: @Sendable (URL) async -> Bool

    public init(open: @escaping @Sendable (URL) async -> Bool = { url in await MainActor.run { NSWorkspace.shared.open(url) } }) {
        self.open = open
        declaration = FunctionDeclaration(
            name: name, description: description,
            parameters: ToolParameters(properties: [
                "url": ToolProperty(type: "STRING", description: "The full web address, starting with https:// or http://."),
            ], required: ["url"]))
    }

    public func validate(arguments: [String: AnyCodable]) throws { _ = try Self.webURL(arguments) }

    public func execute(arguments: [String: AnyCodable]) async throws -> ToolResult {
        let url = try Self.webURL(arguments)
        guard await open(url) else { return .failure("The browser didn't open \(url.absoluteString).") }
        return .success("Opened \(url.absoluteString) in the browser.")
    }

    static func webURL(_ arguments: [String: AnyCodable]) throws -> URL {
        if let extra = arguments.keys.first(where: { $0 != "url" }) {
            throw ToolError.invalidArgument("Unexpected argument: '\(extra)'.")
        }
        guard let raw = arguments["url"] else { throw ToolError.missingArgument("url") }
        guard let text = raw.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw ToolError.invalidArgument("Argument 'url' must be a web address.")
        }
        guard text.count <= maxLength else { throw ToolError.invalidArgument("That address is longer than \(maxLength) characters.") }
        guard text.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) }),
              let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host(), !host.isEmpty else {
            throw ToolError.invalidArgument("open_url opens only web pages: an address starting with https:// or http://.")
        }
        guard url.user() == nil, url.password() == nil else {
            throw ToolError.invalidArgument("Addresses with a user name or password aren't opened.")
        }
        return url
    }
}
