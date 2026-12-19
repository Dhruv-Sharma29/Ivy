import Testing
import Foundation
@testable import IvyCore

@Suite("Tool Validation & Types Tests")
struct ToolValidationTests {

    @Test("Valid application names pass validation")
    func testValidAppNames() throws {
        let validNames = [
            "Safari",
            "Notes",
            "Calculator",
            "Calculator.app",
            "Google Chrome",
            "Visual Studio Code",
            "Slack",
            "Final Cut Pro",
            "Music"
        ]

        for name in validNames {
            let sanitized = try ToolValidation.validateAppName(name)
            #expect(!sanitized.isEmpty)
        }
    }

    @Test("Whitespace surrounding valid names is trimmed")
    func testWhitespaceTrimming() throws {
        let input = "   Safari   \n"
        let sanitized = try ToolValidation.validateAppName(input)
        #expect(sanitized == "Safari")
    }

    @Test("Empty and whitespace-only application names throw invalidArgument")
    func testEmptyAppNames() {
        #expect(throws: ToolError.self) {
            _ = try ToolValidation.validateAppName("")
        }

        #expect(throws: ToolError.self) {
            _ = try ToolValidation.validateAppName("   \t\n  ")
        }
    }

    @Test("Names with path separators and traversals throw invalidArgument")
    func testPathTraversals() {
        let malicious = [
            "../../Applications/Safari.app",
            "/Applications/Safari.app",
            "Safari/../../bin/sh",
            "app\\path",
            "..",
            "."
        ]

        for bad in malicious {
            #expect(throws: ToolError.self) {
                _ = try ToolValidation.validateAppName(bad)
            }
        }
    }

    @Test("Names with shell metacharacters and control characters throw invalidArgument")
    func testShellMetacharacters() {
        let injections = [
            "Safari; rm -rf ~",
            "Safari && echo hacked",
            "Safari | cat",
            "Safari`whoami`",
            "Safari$(whoami)",
            "Safari>out.txt",
            "Safari<input.txt",
            "Safari\0hidden",
            "Safari*",
            "Safari?",
            "Safari{a,b}"
        ]

        for injection in injections {
            #expect(throws: ToolError.self) {
                _ = try ToolValidation.validateAppName(injection)
            }
        }
    }

    @Test("Names exceeding maximum length throw invalidArgument")
    func testExcessiveLength() {
        let oversized = String(repeating: "A", count: ToolValidation.maxAppNameLength + 1)
        #expect(throws: ToolError.self) {
            _ = try ToolValidation.validateAppName(oversized)
        }
    }

    @Test("ToolResult initializers and factory methods")
    func testToolResult() {
        let success = ToolResult.success("Done")
        #expect(success.output == "Done")
        #expect(success.isError == false)

        let failure = ToolResult.failure("Failed")
        #expect(failure.output == "Failed")
        #expect(failure.isError == true)
    }

    @Test("ToolError localized descriptions are informative")
    func testToolErrorDescriptions() {
        let missing = ToolError.missingArgument("name")
        #expect(missing.errorDescription?.contains("name") == true)

        let invalid = ToolError.invalidArgument("Bad path")
        #expect(invalid.errorDescription?.contains("Bad path") == true)

        let notFound = ToolError.toolNotFound("foo_tool")
        #expect(notFound.errorDescription?.contains("foo_tool") == true)

        let exec = ToolError.executionFailed("Crash")
        #expect(exec.errorDescription?.contains("Crash") == true)
    }

    @Test("Valid Unicode and international application names pass validation")
    func testUnicodeAppNames() throws {
        let names = ["微信", "LINE", "カカオトーク", "CaféPlayer", "Übersicht"]
        for name in names {
            let sanitized = try ToolValidation.validateAppName(name)
            #expect(sanitized == name)
        }
    }

    @Test("Exact boundary length of 100 characters succeeds")
    func testBoundaryLength() throws {
        let exactly100 = String(repeating: "A", count: ToolValidation.maxAppNameLength)
        let validated = try ToolValidation.validateAppName(exactly100)
        #expect(validated.count == 100)

        let exactly101 = String(repeating: "A", count: ToolValidation.maxAppNameLength + 1)
        #expect(throws: ToolError.self) {
            _ = try ToolValidation.validateAppName(exactly101)
        }
    }

    @Test("Hidden application names prefixed with dot are rejected")
    func testHiddenDotPrefixNames() {
        let hidden = [".hiddenApp", ".DS_Store", "..privateApp"]
        for bad in hidden {
            #expect(throws: ToolError.self) {
                _ = try ToolValidation.validateAppName(bad)
            }
        }
    }

    @Test("Application names beginning with hyphen are rejected to prevent option injection")
    func testLeadingHyphenOptionInjection() {
        let flags = ["-rf", "--version", "-a", "--help", "-v"]
        for flag in flags {
            #expect(throws: ToolError.self) {
                _ = try ToolValidation.validateAppName(flag)
            }
        }
    }

    @Test("Application names with colons and double quotes are rejected")
    func testColonsAndQuotes() {
        let invalid = ["Safari:evil", "Notes\"app", "App:Sub:Name"]
        for bad in invalid {
            #expect(throws: ToolError.self) {
                _ = try ToolValidation.validateAppName(bad)
            }
        }
    }

    @Test("Application names with arbitrary control characters are rejected")
    func testArbitraryControlCharacters() {
        let controlStrings = ["Safari\u{0007}", "App\u{001B}[31m", "Test\u{007F}"]
        for bad in controlStrings {
            #expect(throws: ToolError.self) {
                _ = try ToolValidation.validateAppName(bad)
            }
        }
    }

    @Test("Application names with invisible or BiDi override characters are rejected")
    func testInvisibleAndBiDiCharacters() {
        let sneaky = [
            "Safari\u{202E}app",   // Right-to-Left Override
            "\u{200B}Safari",     // Zero-Width Space
            "Notes\u{FEFF}",      // Byte Order Mark / Zero-Width No-Break Space
            "App\u{200D}Name"     // Zero-Width Joiner
        ]
        for bad in sneaky {
            #expect(throws: ToolError.self) {
                _ = try ToolValidation.validateAppName(bad)
            }
        }
    }
}


/// A scratch folder under ~/Library/Caches: outside the prohibited system roots (unlike the temp dir in /var),
/// so the symlink checks are actually reached. Nothing outside it is touched.
private struct HomeScratch {
    let root: URL

    init() throws {
        let caches = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        root = caches.appendingPathComponent("ivy-path-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func directory(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func link(_ name: String, to destination: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
        return url
    }

    func remove() {
        do { try FileManager.default.removeItem(at: root) } catch { Issue.record("Could not remove \(root.path): \(error)") }
    }
}

@Suite("Path checks: case and symlinks")
struct PathCaseAndSymlinkTests {
    @Test("prohibited folders and system roots are refused in any letter case (APFS is case-insensitive)",
          arguments: ["~/.SSH/id_rsa", "~/.Ssh", "~/library/application support/ivy/Trust/grants.json",
                      "~/LIBRARY/Keychains/login.keychain-db", "~/.AWS/credentials", "/ETC/passwd", "/Private/etc/hosts",
                      "/SYSTEM/Library", "/uSr/bin/env",
                      // Paths that don't exist, so only the case-insensitive comparison (not symlink resolution) can catch them.
                      "~/ivy-no-such-folder/.SSH/id_rsa", "~/ivy-no-such-folder/.Git-Credentials", "/VAR/ivy-no-such-folder/x"])
    func caseVariants(path: String) {
        #expect(throws: ToolError.self) { try ToolValidation.validateFilePath(path) }
    }

    @Test("the system-root comparison itself ignores case (symlink resolution would usually also catch these)")
    func systemRootCase() throws {
        for path in ["/ETC/passwd", "/System", "/uSr/bin", "/PRIVATE/var/db"] {
            #expect(throws: ToolError.self, "\(path)") { try ToolValidation.refuseSystemRoots(in: path) }
        }
        try ToolValidation.refuseSystemRoots(in: "/Users/someone/Developer")
    }

    @Test("ordinary paths are unaffected")
    func ordinary() throws {
        _ = try ToolValidation.validateFilePath("~/Documents/notes.txt")
        _ = try ToolValidation.validateFilePath("~/Developer/sshd-notes.txt")
    }

    @Test("a symlink inside the permitted folder can't lead to a prohibited one, even for a file that doesn't exist yet")
    func symlinks() throws {
        let scratch = try HomeScratch()
        defer { scratch.remove() }
        let ssh = try scratch.directory(".ssh")
        try Data("fake key".utf8).write(to: ssh.appendingPathComponent("id_rsa"))
        let ivy = try scratch.directory("Library/Application Support/Ivy/Trust")
        let docs = try scratch.directory("docs")
        try Data("hello".utf8).write(to: docs.appendingPathComponent("a.txt"))

        let keys = try scratch.link("keys", to: ssh.path)
        let trust = try scratch.link("settings", to: ivy.path)
        let dangling = try scratch.link("dangling", to: ssh.appendingPathComponent("new_key").path)
        let relative = try scratch.link("relative", to: ".ssh")
        let chained = try scratch.link("chained", to: keys.path)
        for path in [keys.appendingPathComponent("id_rsa"), keys.appendingPathComponent("new_file"), trust.appendingPathComponent("grants.json"),
                     dangling, relative.appendingPathComponent("id_rsa"), chained.appendingPathComponent("id_rsa")] {
            #expect(throws: ToolError.self, "\(path.path)") { try ToolValidation.validateFilePath(path.path, allowedRoot: scratch.root) }
        }

        let docsLink = try scratch.link("shortcut", to: docs.path)
        #expect(try ToolValidation.validateFilePath(docsLink.appendingPathComponent("a.txt").path, allowedRoot: scratch.root)
                == docsLink.appendingPathComponent("a.txt").path, "a harmless link still works and the path is returned as written")
        _ = try ToolValidation.validateFilePath(docsLink.appendingPathComponent("new.txt").path, allowedRoot: scratch.root)
    }

    @Test("resolution follows dangling and relative links and stops on a loop")
    func resolution() throws {
        let scratch = try HomeScratch()
        defer { scratch.remove() }
        let target = try scratch.directory("real")
        let link = try scratch.link("hop", to: "real")
        #expect(ToolValidation.resolvedPath(link.appendingPathComponent("x/y").path) == target.resolvingSymlinksInPath().appendingPathComponent("x/y").path)
        let loopA = scratch.root.appendingPathComponent("loopA").path
        _ = try scratch.link("loopB", to: loopA)
        _ = try scratch.link("loopA", to: scratch.root.appendingPathComponent("loopB").path)
        #expect(!ToolValidation.resolvedPath(loopA).isEmpty)
    }
}
