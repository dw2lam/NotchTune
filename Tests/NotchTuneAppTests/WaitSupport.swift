import Foundation

/// Waits for something that happens in its own time, and says whether it did.
///
/// Only a failure waits to the end, and that takes both the seconds and the
/// looks: with the whole suite running on a slow machine, each look can wait
/// seconds for its turn on the main thread, and so does what it looks for.
@MainActor
func becomesTrue(_ condition: @MainActor () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(30)
    var looks = 0
    while looks < 200 || .now < end {
        if condition() { return true }
        looks += 1
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}
