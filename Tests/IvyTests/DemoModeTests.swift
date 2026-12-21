import Testing
import Foundation
@testable import IvyCore

/// Demo mode keeps screenshots and demos away from the owner's data: its own folder, invented content.
@Suite("Demo mode")
struct DemoModeTests {
    @Test("the demo folder comes from IVY_DEMO_DATA; empty or missing means a normal launch")
    func folder() {
        #expect(DemoMode.folder(in: [:]) == nil)
        #expect(DemoMode.folder(in: ["IVY_DEMO_DATA": "  "]) == nil)
        #expect(DemoMode.folder(in: ["IVY_DEMO_DATA": "/tmp/ivy-demo"])?.path == "/tmp/ivy-demo")
        #expect(DemoMode.folder(in: ["IVY_DEMO_DATA": "~/Ivy Demo"])?.path == NSHomeDirectory() + "/Ivy Demo")
        #expect(!DemoMode.isOn && DemoMode.defaults == .standard, "the test process is not a demo")
    }

    @Test("an empty folder gets invented conversations, a finished task and memory; an arranged one is kept")
    func seed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ivy-demo-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try DemoMode.seedIfEmpty(folder))
        let conversations = FileConversationStore(directory: folder.appendingPathComponent("Conversations")).list()
        #expect(conversations.count == 3)
        #expect(conversations.contains { $0.title == "Plan a focus hour" && $0.isPinned })
        let tasks = FileTaskStore(directory: folder.appendingPathComponent("Tasks")).recent()
        #expect(tasks.count == 1 && tasks.first?.phase == .finished(.succeeded))
        let memory = FileMemoryStore(directory: folder.appendingPathComponent("Memory")).load()
        #expect(memory.contents.facts.count == 3)

        #expect(try DemoMode.seedIfEmpty(folder) == false, "a second launch keeps what is there")
        #expect(FileConversationStore(directory: folder.appendingPathComponent("Conversations")).list().count == 3)
    }
}
