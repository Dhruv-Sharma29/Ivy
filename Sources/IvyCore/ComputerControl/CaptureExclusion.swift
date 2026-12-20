import CoreGraphics
import os

/// Ivy's own windows that no screen capture may include: the overlays it draws over other apps while it controls
/// them (its leaf cursor). In a capture they would look like part of the app underneath, so they could mislead the
/// model or pass for a target that isn't there.
public enum CaptureExclusion {
    private static let windowIDs = OSAllocatedUnfairLock<Set<CGWindowID>>(initialState: [])

    public static func exclude(_ windowID: CGWindowID) {
        windowIDs.withLock { _ = $0.insert(windowID) }
    }

    public static func contains(_ windowID: CGWindowID) -> Bool {
        windowIDs.withLock { $0.contains(windowID) }
    }
}
