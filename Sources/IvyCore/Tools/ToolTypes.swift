import Foundation

/// The outcome of an Ivy tool execution.
public struct ToolResult: Sendable, Equatable {
    public let output: String
    public let isError: Bool
    /// What the conversation remembers about this call instead of `output` (e.g. "looked up a contact"),
    /// for tools whose results are personal data that must not be stored.
    public let summary: String?

    public init(output: String, isError: Bool = false, summary: String? = nil) {
        self.output = output
        self.isError = isError
        self.summary = summary
    }

    public static func success(_ output: String, summary: String? = nil) -> ToolResult {
        ToolResult(output: output, isError: false, summary: summary)
    }

    public static func failure(_ error: String) -> ToolResult {
        ToolResult(output: error, isError: true)
    }
}

/// Errors occurring during tool resolution, validation, or execution.
public enum ToolError: Error, LocalizedError, Equatable, Sendable {
    case missingArgument(String)
    case invalidArgument(String)
    case toolNotFound(String)
    case executionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingArgument(let arg):
            return "Missing required argument: '\(arg)'"
        case .invalidArgument(let msg):
            return "Invalid argument: \(msg)"
        case .toolNotFound(let name):
            return "Unknown tool: '\(name)'"
        case .executionFailed(let msg):
            return "Execution failed: \(msg)"
        }
    }
}

/// Safety risk level for an Ivy tool.
public enum ToolSafetyClassification: String, Sendable, Codable, Equatable {
    case safe
    case risky
}

/// The outcome of a SafetyGate evaluation before tool dispatch.
public enum SafetyDecision: Sendable, Equatable {
    case approve
    /// Approved with no card because the owner granted this category (D1). The value is the category's display name.
    case approvedByGrant(String)
    /// Approved with no card: a routine action (`DesktopTaskAllowance`) in the app the owner approved for this desktop
    /// task. The value is the app's name.
    case approvedForTask(String)
    case reject(reason: String)
}

/// Interception protocol for inspecting and authorizing tool executions.
public protocol SafetyGateProtocol: Sendable {
    /// Evaluates whether a tool call may proceed.
    func evaluate(tool: IvyTool, call: FunctionCall) async -> SafetyDecision

    /// Optional safety policy governing the gate.
    var policy: SafetyPolicy? { get }
}

public extension SafetyGateProtocol {
    var policy: SafetyPolicy? { nil }
}

/// Default Phase 2A SafetyGate implementation that auto-approves safe tools.
public final class PassThroughSafetyGate: SafetyGateProtocol, Sendable {
    public let policy: SafetyPolicy

    public init(policy: SafetyPolicy = SafetyPolicy()) {
        self.policy = policy
    }

    public func evaluate(tool: IvyTool, call: FunctionCall) async -> SafetyDecision {
        switch policy.classification(for: tool, call: call) {
        case .safe:
            return .approve
        case .risky:
            return .reject(reason: "Execution rejected by safety policy: Tool '\(tool.name)' is classified as risky and requires user confirmation.")
        }
    }
}

/// Validation utilities for tool inputs.
public enum ToolValidation {
    /// Maximum allowed length for an application name.
    public static let maxAppNameLength = 100

    /// Validates and sanitizes a macOS application name.
    /// Rejects empty strings, path traversals, shell metacharacters, control characters,
    /// command-line option injection, and BiDi spoofing sequences.
    public static func validateAppName(_ rawName: String) throws -> String {
        // Reject invisible characters and Unicode bidirectional overrides (BiDi spoofing) on raw scalars
        let invisibleOrBiDiScalars: Set<UInt32> = [
            0x200B, 0x200C, 0x200D, 0x200E, 0x200F,
            0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
            0xFEFF
        ]
        if rawName.unicodeScalars.contains(where: { invisibleOrBiDiScalars.contains($0.value) }) {
            throw ToolError.invalidArgument("Application name cannot contain invisible or bidirectional formatting characters.")
        }

        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ToolError.invalidArgument("Application name cannot be empty.")
        }

        guard trimmed.count <= maxAppNameLength else {
            throw ToolError.invalidArgument("Application name exceeds maximum length of \(maxAppNameLength) characters.")
        }

        // Prevent command-line flag / option injection (e.g. -rf, --version)
        if trimmed.hasPrefix("-") {
            throw ToolError.invalidArgument("Application name cannot begin with a hyphen.")
        }

        // Reject directory path traversals, hidden files, and separators
        if trimmed == "." || trimmed == ".." || trimmed.hasPrefix(".") || trimmed.contains("..") || trimmed.contains("/") || trimmed.contains("\\") {
            throw ToolError.invalidArgument("Application name cannot contain path separators or traversal sequences.")
        }

        // Reject shell metacharacters, injection vectors, colons, and quotes
        let dangerousChars = CharacterSet(charactersIn: ";`$|&><*?~^\0\n\r\t{}[]():\"")
        if trimmed.rangeOfCharacter(from: dangerousChars) != nil {
            throw ToolError.invalidArgument("Application name contains invalid or unsafe characters.")
        }

        // Reject all Unicode and ASCII control characters
        if trimmed.rangeOfCharacter(from: .controlCharacters) != nil {
            throw ToolError.invalidArgument("Application name cannot contain control characters.")
        }

        return trimmed
    }

    /// Maximum allowed length for an AppleScript payload (64 KB).
    public static let maxScriptLength = 65_536

    /// Validates an AppleScript payload before execution.
    /// Rejects empty scripts, scripts exceeding size limits, and embedded null bytes.
    public static func validateAppleScript(_ rawScript: String) throws -> String {
        let trimmed = rawScript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ToolError.invalidArgument("AppleScript cannot be empty.")
        }

        guard rawScript.count <= maxScriptLength else {
            throw ToolError.invalidArgument("AppleScript exceeds maximum allowed length of \(maxScriptLength) characters.")
        }

        if rawScript.contains("\0") {
            throw ToolError.invalidArgument("AppleScript contains invalid null bytes.")
        }

        return trimmed
    }

    /// Maximum allowed length for a calendar event title.
    public static let maxCalendarTitleLength = 500

    /// Validates and sanitizes a calendar event title.
    /// Rejects empty titles, titles exceeding maximum length, and embedded null bytes.
    public static func validateCalendarTitle(_ rawTitle: String) throws -> String {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ToolError.invalidArgument("Calendar event title cannot be empty.")
        }

        guard trimmed.count <= maxCalendarTitleLength else {
            throw ToolError.invalidArgument("Calendar event title exceeds maximum length of \(maxCalendarTitleLength) characters.")
        }

        if rawTitle.contains("\0") {
            throw ToolError.invalidArgument("Calendar event title contains invalid null bytes.")
        }

        return trimmed
    }

    /// Parses a calendar event date string.
    /// Supports standard ISO 8601 formats and common date/time formats without guessing.
    /// Throws ToolError.invalidArgument if the string cannot be parsed into a deterministic Date.
    /// Also reads the owner's own words when they name a clock time ("tomorrow at 10", "Friday 3:30 pm"), in the
    /// Mac's time zone. A date more than 20 years from `now` is refused: small models sometimes slip the year.
    public static func parseCalendarDate(_ rawDate: String, now: Date = Date()) throws -> Date {
        let date = try parseCalendarDateUnchecked(rawDate, now: now)
        let years = abs(Calendar.current.dateComponents([.year], from: now, to: date).year ?? 0)
        guard years <= 20 else {
            let year = Calendar.current.component(.year, from: date)
            throw ToolError.invalidArgument("Date '\(rawDate)' is in \(year), more than 20 years away. Check the year, or pass the owner's own words, like 'tomorrow at 10'.")
        }
        return date
    }

    private static func parseCalendarDateUnchecked(_ rawDate: String, now: Date) throws -> Date {
        let trimmed = rawDate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ToolError.invalidArgument("Calendar date cannot be empty.")
        }

        if trimmed.contains("\0") {
            throw ToolError.invalidArgument("Calendar date contains invalid null bytes.")
        }

        // 1. ISO 8601 with internet date/time (with timezone)
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]
        if let date = isoFormatter.date(from: trimmed) {
            return date
        }

        // 2. ISO 8601 with fractional seconds
        let isoFractionalFormatter = ISO8601DateFormatter()
        isoFractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoFractionalFormatter.date(from: trimmed) {
            return date
        }

        // 3. DateFormatter formats
        let dateFormats = [
            "yyyy-MM-dd'T'HH:mm:ssZZZZZ",
            "yyyy-MM-dd'T'HH:mmZZZZZ",
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm",
            "yyyy-MM-dd HH:mm:ssZZZZZ",
            "yyyy-MM-dd HH:mmZZZZZ",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm"
        ]

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current

        for format in dateFormats {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                return date
            }
        }

        // Explicitly reject date-only strings lacking a time component
        let dateOnlyFormatter = DateFormatter()
        dateOnlyFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateOnlyFormatter.dateFormat = "yyyy-MM-dd"
        if dateOnlyFormatter.date(from: trimmed) != nil {
            throw ToolError.invalidArgument("Date '\(trimmed)' is missing a time component. Ambiguous dates without a specified time are not allowed; please provide both date and time (e.g. '2026-10-01 14:00', local time).")
        }

        // The owner's words with a clock time, resolved here rather than by the model, which may slip the day, year or
        // time zone. ponytail: "has a clock time" is a pattern check; vague times ("at lunch") still fail and get asked.
        if trimmed.range(of: #"\d{1,2}:\d{2}|\b\d{1,2}\s*(am|pm|a\.m\.|p\.m\.)|\bat\s+\d{1,2}\b|\bnoon\b|\bmidnight\b"#,
                         options: [.regularExpression, .caseInsensitive]) != nil,
           let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
           let match = detector.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let date = match.date {
            return date
        }

        throw ToolError.invalidArgument("Cannot parse date '\(trimmed)'. Use a local date and time like '2026-10-01 15:00', or the owner's own words with a clock time, like 'tomorrow at 10'.")
    }

    /// Sensitive user and credential paths prohibited from access.
    public static let prohibitedPathSegments: [String] = [
        ".ssh",
        ".gnupg",
        ".aws",
        ".git",
        "Library/Keychains",
        ".zshrc",
        ".bashrc",
        ".bash_profile",
        ".profile",
        // Credentials other tools keep in the home folder. `file_op read` runs without a card and its result goes
        // to Gemini, so these are refused outright rather than confirmed.
        ".netrc",
        ".git-credentials",
        ".npmrc",
        ".pypirc",
        ".docker",
        ".kube",
        ".config/gh",
        ".config/gcloud",
        ".azure",
        ".env",
        // Shell history routinely holds pasted tokens.
        ".zsh_history",
        ".bash_history",
        // Private app data: browser profiles and cookies, Messages, Mail, Ivy's own conversations.
        "Library/Cookies",
        "Library/Safari",
        "Library/Messages",
        "Library/Mail",
        "Library/Application Support/Google/Chrome",
        "Library/Application Support/Firefox",
        "Library/Application Support/Ivy"
    ]

    /// Prohibited root system directories.
    public static let prohibitedSystemRoots: [String] = [
        "/System",
        "/usr",
        "/bin",
        "/sbin",
        "/etc",
        "/var",
        "/private",
        "/opt",
        "/Library",
        "/dev"
    ]

    /// Maximum allowed path length.
    public static let maxPathLength: Int = 4096

    /// Validates, normalizes, and sanitizes a file path before execution.
    /// Rejects empty paths, null bytes, path traversal sequences ('..'), system directories,
    /// sensitive credential directories, and paths escaping the permitted scope.
    public static func validateFilePath(
        _ rawPath: String,
        allowedRoot: URL? = nil
    ) throws -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ToolError.invalidArgument("File path cannot be empty.")
        }

        // Reject null bytes in raw or URL-percent-decoded strings
        let percentDecoded = rawPath.removingPercentEncoding ?? rawPath
        if rawPath.contains("\0") || percentDecoded.contains("\0") {
            throw ToolError.invalidArgument("File path contains invalid null bytes.")
        }

        // Reject invisible or bidirectional formatting characters that can spoof filenames
        let invisibleOrBiDiScalars: Set<UInt32> = [
            0x200B, 0x200C, 0x200D, 0x200E, 0x200F,
            0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
            0xFEFF
        ]
        if rawPath.unicodeScalars.contains(where: { invisibleOrBiDiScalars.contains($0.value) }) {
            throw ToolError.invalidArgument("File path cannot contain invisible or bidirectional formatting characters.")
        }

        guard trimmed.count <= maxPathLength else {
            throw ToolError.invalidArgument("File path exceeds maximum allowed length of \(maxPathLength) characters.")
        }

        // Prevent path traversal sequences (both direct and percent-encoded)
        if trimmed == ".." || trimmed.contains("..") || percentDecoded.contains("..") {
            throw ToolError.invalidArgument("Path traversal sequence '..' is prohibited.")
        }

        // Reject arbitrary other-user tilde expansion (e.g. ~root, ~daemon, ~otheruser)
        if trimmed.hasPrefix("~") && trimmed != "~" && !trimmed.hasPrefix("~/") {
            throw ToolError.invalidArgument("User directory expansion '~user' is prohibited.")
        }

        // Check prohibited system roots directly
        try refuseSystemRoots(in: trimmed)

        // Expand tilde or resolve relative path
        let baseRoot = (allowedRoot ?? FileManager.default.homeDirectoryForCurrentUser).standardized
        let expandedPath: String
        if trimmed.hasPrefix("~") {
            expandedPath = (trimmed as NSString).expandingTildeInPath
        } else if trimmed.hasPrefix("/") {
            expandedPath = trimmed
        } else {
            expandedPath = baseRoot.appendingPathComponent(trimmed).path
        }

        let cleanedPath = (expandedPath as NSString).standardizingPath
        let standardizedURL = URL(fileURLWithPath: cleanedPath).standardized
        let standardizedPath = standardizedURL.path

        // Check system roots and sensitive segments on the path as written and on where it really leads (a
        // symlink inside the permitted scope can point at ~/.ssh).
        for path in [standardizedPath, resolvedPath(standardizedPath)] {
            try refuseSystemRoots(in: path)
            // APFS is case-insensitive by default: ~/.SSH is ~/.ssh.
            let lower = path.lowercased()
            for prohibited in prohibitedPathSegments where lower.contains("/" + prohibited.lowercased()) {
                throw ToolError.invalidArgument("Access to sensitive path containing '\(prohibited)' is prohibited.")
            }
        }

        // Permitted scope check
        let resolvedRoot = baseRoot.resolvingSymlinksInPath().path
        let resolvedTarget = standardizedURL.resolvingSymlinksInPath().path

        guard resolvedTarget == resolvedRoot || resolvedTarget.hasPrefix(resolvedRoot + "/") else {
            throw ToolError.invalidArgument("Path '\(trimmed)' escapes permitted scope '\(resolvedRoot)'.")
        }

        // Verify that intermediate directories or target symlinks within baseRoot do not escape the permitted root
        let fm = FileManager.default
        let baseComponents = baseRoot.standardized.pathComponents
        let targetComponents = standardizedURL.pathComponents

        if targetComponents.count >= baseComponents.count && Array(targetComponents.prefix(baseComponents.count)) == baseComponents {
            var currentComponent = baseRoot.standardized
            let subComponents = targetComponents.dropFirst(baseComponents.count)
            for comp in subComponents {
                currentComponent = currentComponent.appendingPathComponent(comp)
                if let dest = try? fm.destinationOfSymbolicLink(atPath: currentComponent.path) {
                    let destURL: URL
                    if dest.hasPrefix("/") {
                        destURL = URL(fileURLWithPath: dest).standardized
                    } else {
                        destURL = currentComponent.deletingLastPathComponent().appendingPathComponent(dest).standardized
                    }
                    let resolvedDest = destURL.resolvingSymlinksInPath().path
                    guard resolvedDest == resolvedRoot || resolvedDest.hasPrefix(resolvedRoot + "/") else {
                        throw ToolError.invalidArgument("Path '\(trimmed)' escapes permitted scope via symbolic link.")
                    }
                }
            }
        }

        return standardizedPath
    }

    /// Case-insensitive, like the default APFS volume.
    static func refuseSystemRoots(in path: String) throws {
        let lower = path.lowercased()
        for sysRoot in prohibitedSystemRoots {
            let root = sysRoot.lowercased()
            if lower == root || lower.hasPrefix(root + "/") {
                throw ToolError.invalidArgument("Access to system path '\(sysRoot)' is prohibited.")
            }
        }
    }

    /// Where `path` leads once every symlink is followed, including a dangling link or a parent of a file that
    /// doesn't exist yet (a write creates it at the link's target).
    static func resolvedPath(_ path: String) -> String {
        let fm = FileManager.default
        var current = URL(fileURLWithPath: path).standardized
        for _ in 0..<32 { // ponytail: bounded link-following; a longer chain is left as written, and still scope-checked
            var existing = current
            var tail: [String] = []
            // `attributesOfItem` doesn't follow a final symlink, so a dangling link still counts as present.
            while (try? fm.attributesOfItem(atPath: existing.path)) == nil, existing.path != "/" {
                tail.insert(existing.lastPathComponent, at: 0)
                existing = existing.deletingLastPathComponent()
            }
            if !fm.fileExists(atPath: existing.path), let destination = try? fm.destinationOfSymbolicLink(atPath: existing.path) {
                let base = destination.hasPrefix("/") ? URL(fileURLWithPath: destination)
                    : existing.deletingLastPathComponent().appendingPathComponent(destination)
                current = tail.reduce(base.standardized) { $0.appendingPathComponent($1) }
                continue
            }
            return tail.reduce(existing.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.path
        }
        return current.path
    }

    /// Validates all arguments for a file_op call.
    public static func validateFileOpArguments(
        _ args: [String: AnyCodable],
        allowedRoot: URL? = nil
    ) throws -> (action: FileAction, path: String, content: String?) {
        guard let actionValue = args["action"] else {
            throw ToolError.missingArgument("action")
        }
        guard let actionString = actionValue.stringValue else {
            throw ToolError.invalidArgument("Argument 'action' must be a string (read, write, delete).")
        }
        guard let action = FileAction(rawValue: actionString.lowercased()) else {
            throw ToolError.invalidArgument("Invalid file action '\(actionString)'. Supported actions: read, write, delete.")
        }

        // Check for unexpected arguments
        let allowedKeys: Set<String> = action == .write ? ["action", "path", "content"] : ["action", "path"]
        for key in args.keys {
            if !allowedKeys.contains(key) {
                throw ToolError.invalidArgument("Unexpected argument: '\(key)'.")
            }
        }

        guard let pathValue = args["path"] else {
            throw ToolError.missingArgument("path")
        }
        guard let rawPath = pathValue.stringValue else {
            throw ToolError.invalidArgument("Argument 'path' must be a string.")
        }
        let validatedPath = try validateFilePath(rawPath, allowedRoot: allowedRoot)

        let content: String?
        if action == .write {
            guard let contentValue = args["content"] else {
                throw ToolError.missingArgument("content")
            }
            guard let contentString = contentValue.stringValue else {
                throw ToolError.invalidArgument("Argument 'content' must be a string for write operation.")
            }
            content = contentString
        } else {
            content = nil
        }

        return (action, validatedPath, content)
    }

    /// Maximum allowed length for a shell command string (32 KB).
    public static let maxShellCommandLength: Int = 32_768

    /// Validates a raw shell command string.
    /// Rejects empty commands, commands exceeding maximum length, and null bytes.
    public static func validateShellCommand(_ rawCommand: String) throws -> String {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ToolError.invalidArgument("Shell command cannot be empty.")
        }

        if rawCommand.contains("\0") {
            throw ToolError.invalidArgument("Shell command contains invalid null bytes.")
        }

        guard rawCommand.count <= maxShellCommandLength else {
            throw ToolError.invalidArgument("Shell command exceeds maximum allowed length of \(maxShellCommandLength) characters.")
        }

        // Reject BiDi (bidirectional) override and directional formatting characters that could spoof command display
        let bidiCharacters: [Character] = [
            "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}", // LRE, RLE, PDF, LRO, RLO
            "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}",             // LRI, RLI, FSI, PDI
            "\u{200E}", "\u{200F}", "\u{061C}"                          // LRM, RLM, ALM
        ]
        if rawCommand.contains(where: { bidiCharacters.contains($0) }) {
            throw ToolError.invalidArgument("Shell command contains prohibited bidirectional Unicode control characters.")
        }

        return trimmed
    }

    /// Validates arguments dictionary for a run_shell call.
    /// Rejects missing 'command', invalid types, and unexpected arguments.
    public static func validateShellArguments(_ args: [String: AnyCodable]) throws -> String {
        guard let commandValue = args["command"] else {
            throw ToolError.missingArgument("command")
        }

        guard let commandString = commandValue.stringValue else {
            throw ToolError.invalidArgument("Argument 'command' must be a string.")
        }

        let allowedKeys: Set<String> = ["command", "reason"]
        for key in args.keys {
            if !allowedKeys.contains(key) {
                throw ToolError.invalidArgument("Unexpected argument: '\(key)'.")
            }
        }

        return try validateShellCommand(commandString)
    }
}

