import Foundation

/// Polls `condition` on the caller's actor (it inherits the caller's isolation, so main-actor state is safe to read) until it holds or `timeout` elapses, then returns its final value.
/// Use this instead of a fixed `Task.sleep` before an assertion: fixed sleeps race the main actor under full-suite
/// load, while polling returns as soon as the state is reached and only waits the full timeout on real failures.
/// The 10 s default is for a loaded full run; a passing test never waits it out.
/// When a later step awaits something only this state releases (a card answered, a gate opened), check the result
/// with `try #require`, not `#expect`: carrying on after a timeout leaves that await, and the whole run, hanging.
@discardableResult
func waitUntil(
    timeout: Duration = .seconds(10),
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline { return condition() }
        do {
            try await Task.sleep(for: .milliseconds(5))
        } catch {
            return condition() // test was cancelled
        }
    }
    return true
}
