import AppKit
import Testing
@testable import Ivy

@Suite("Target highlight on more than one display")
struct HighlightPlacementTests {
    // Primary 1440×900 at the origin; a 1920×1080 display to its right, its top 180 pt above the primary's top.
    private let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1440, y: -180, width: 1920, height: 1080)]

    @Test("a target on the primary display draws where it is")
    func primary() {
        let placement = HighlightPlacement(target: CGPoint(x: 100, y: 100), screenFrames: screens)
        #expect(placement?.screenIndex == 0 && placement?.origin == .zero)
    }

    @Test("a target on the second display draws on that display, shifted to its own corner")
    func second() throws {
        let placement = try #require(HighlightPlacement(target: CGPoint(x: 2000, y: 50), screenFrames: screens))
        #expect(placement.screenIndex == 1)
        #expect(placement.origin == CGPoint(x: 1440, y: 0))
        let above = try #require(HighlightPlacement(target: CGPoint(x: 1500, y: 950), screenFrames: screens))
        #expect(above.screenIndex == 1, "below the primary's bottom edge but still on the taller display")
    }

    @Test("off every display falls back to the primary; no displays, no highlight")
    func fallback() {
        #expect(HighlightPlacement(target: CGPoint(x: -500, y: -500), screenFrames: screens)?.screenIndex == 0)
        #expect(HighlightPlacement(target: .zero, screenFrames: []) == nil)
    }
}
