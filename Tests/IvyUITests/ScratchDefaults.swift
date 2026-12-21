import Foundation
import os

/// A throwaway UserDefaults suite for a test. Every suite made here is removed when the test process exits, plist
/// included: removing a domain empties it, but the preferences daemon leaves the empty file in ~/Library/Preferences.
func scratchDefaults(suiteName name: String) -> UserDefaults? {
    ScratchDefaults.names.withLock { names in
        if names.isEmpty { atexit { ScratchDefaults.discardAll() } }
        names.insert(name)
    }
    return UserDefaults(suiteName: name)
}

enum ScratchDefaults {
    static let names = OSAllocatedUnfairLock(initialState: Set<String>())

    static func discardAll() {
        let preferences = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        for name in names.withLock({ $0 }) {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: preferences.appendingPathComponent(name + ".plist"))
        }
    }
}
