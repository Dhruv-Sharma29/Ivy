import AppKit
import SwiftUI
import QuartzCore
import Testing
@testable import Ivy
@testable import IvyCore

@MainActor
@Suite("Task scroll containment", .serialized)
struct TaskScrollContainmentTests {
    @Test("Oversized task reports cannot paint across or displace the follow-up editor")
    func longReportKeepsComposerClear() async throws {
        let directory = URL(fileURLWithPath: "/private/tmp/ivy-task-scroll-review")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            for width in [CGFloat(380), 840] {
                for opaque in [true, false] {
                    let baseline = try await render(long: false, width: width, scheme: scheme, opaque: opaque,
                        url: directory.appendingPathComponent("short-\(scheme)-\(Int(width))-\(opaque).png"))
                    let oversized = try await render(long: true, width: width, scheme: scheme, opaque: opaque,
                        url: directory.appendingPathComponent("long-\(scheme)-\(Int(width))-\(opaque).png"))
                    #expect(abs(baseline.editor.minY - oversized.editor.minY) < 1)
                    #expect(abs(baseline.editor.height - oversized.editor.height) < 1)
                    let changed = difference(baseline.footer, oversized.footer)
                    #expect(changed < 0.01,
                            "Task content must not paint in the composer region (\(scheme), \(width), opaque=\(opaque), changed=\(changed))")
                }
            }
        }
    }

    private func render(long: Bool, width: CGFloat, scheme: ColorScheme, opaque: Bool, url: URL) async throws
        -> (footer: NSBitmapImageRep, editor: CGRect) {
        let store = InMemoryTaskStore()
        var step = TaskStep(id: "1", title: "Open TextEdit", tool: "open_app", arguments: ["name": "TextEdit"])
        step.status = .succeeded
        step.output = "Opened TextEdit successfully."
        var run = TaskRun(plan: TaskPlan(goal: "Open Calculator, then TextEdit.", steps: [step]),
                          phase: .finished(.succeeded), createdAt: Date(timeIntervalSince1970: 1_791_543_000), origin: .taskWorkspace)
        run.report = long ? Array(repeating: "Task result — detailed output must stay inside the scrolling conversation.", count: 80).joined(separator: "\n") : "Task done."
        try store.save(run)
        let engine = TaskEngine(planner: ContainmentPlanner(), dispatcher: ToolDispatcher(registry: ToolRegistry(tools: [])),
                                denyPendingConfirmation: {}, store: store)
        let session = TaskWorkspaceSession(engine: engine)
        session.select(run.id)
        session.draft = "My follow-up draft"
        let size = NSSize(width: width, height: 620)
        let view = TasksWorkspaceView(tasks: engine, session: session, blocked: false)
            .environment(\.ivyOpaqueSurfaces, opaque)
            .background(IvyTheme.canvas).frame(width: size.width, height: size.height).preferredColorScheme(scheme)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setFrameOrigin(CGPoint(x: -10000, y: 0))
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        let editor = try #require(findEditor(host))
        let scroll = try #require(editor.enclosingScrollView)
        let editorFrame = scroll.convert(scroll.bounds, to: host)
        #expect(host.bounds.contains(editorFrame), "The typing area must remain inside the window")
        #expect(editor.isEditable && editor.string == "My follow-up draft")
        let footerFrame = host.isFlipped
            ? CGRect(x: 0, y: editorFrame.minY - 12, width: width, height: host.bounds.maxY - editorFrame.minY + 12)
            : CGRect(x: 0, y: 0, width: width, height: editorFrame.maxY + 12)
        let footer = try #require(host.bitmapImageRepForCachingDisplay(in: footerFrame))
        host.cacheDisplay(in: footerFrame, to: footer)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
        return (footer, editorFrame)
    }

    private func findEditor(_ view: NSView) -> ComposerTextView? {
        if let editor = view as? ComposerTextView, !editor.visibleRect.isEmpty { return editor }
        return view.subviews.lazy.compactMap(findEditor).first
    }

    private func difference(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep) -> Double {
        guard lhs.pixelsWide == rhs.pixelsWide, lhs.pixelsHigh == rhs.pixelsHigh,
              lhs.bitsPerSample == 8, rhs.bitsPerSample == 8, !lhs.isPlanar, !rhs.isPlanar,
              lhs.samplesPerPixel == rhs.samplesPerPixel, lhs.samplesPerPixel >= 3,
              let a = lhs.bitmapData, let b = rhs.bitmapData else { return 1 }
        var changed = 0
        for y in 0..<lhs.pixelsHigh {
            for x in 0..<lhs.pixelsWide {
                let left = y * lhs.bytesPerRow + x * lhs.samplesPerPixel
                let right = y * rhs.bytesPerRow + x * rhs.samplesPerPixel
                if (0..<3).contains(where: { abs(Int(a[left + $0]) - Int(b[right + $0])) > 20 }) { changed += 1 }
            }
        }
        return Double(changed) / Double(lhs.pixelsWide * lhs.pixelsHigh)
    }
}

private struct ContainmentPlanner: TaskPlanning {
    func plan(goal: String, context: String, tools: [FunctionDeclaration]) async throws -> String {
        "{\"steps\":[]}"
    }
}
