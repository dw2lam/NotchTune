import Foundation

/// The offscreen gesture suites (`IslandTabBarInteractionTests`,
/// `VitalsWidgetGridInteractionTests`) press synthetic mouse buttons in
/// their own windows. AppKit tracks one mouse for the whole app, so two
/// presses at once (the suites run in parallel) confuse each other: each
/// hosted test takes its turn here.
actor OffscreenGestureLock {
    static let shared = OffscreenGestureLock()

    private var isHeld = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ body: @MainActor () async throws -> T) async rethrows -> T {
        await acquire()
        do {
            let result = try await body()
            release()
            return result
        } catch {
            release()
            throw error
        }
    }

    private func acquire() async {
        guard isHeld else {
            isHeld = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            isHeld = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Waits `seconds`, then until the interface has caught up.
///
/// With the whole suite running, the main queue can stay busy past the time
/// asked for, and a run loop with a busy main queue never gets round to
/// drawing: the next click would land on the previous layout. Running the
/// loop from inside a main-queue block drains nothing else, so it draws.
/// Short waits (between a press and its release) only do that, or a press
/// could turn into a hold while other tests run.
@MainActor
func settle(seconds: TimeInterval) async {
    guard seconds > 0.05 else { return letInterfaceDraw(for: seconds) }
    try? await Task.sleep(for: .seconds(seconds))
    for _ in 0..<4 {
        letInterfaceDraw(for: 0.02)
        try? await Task.sleep(for: .milliseconds(1))
    }
}

/// Lets the interface run until it's so: an animation needs a number of
/// frames, however long a slow machine takes over each.
@MainActor
func settles(until condition: () -> Bool) async -> Bool {
    for _ in 0..<200 where !condition() { await settle(seconds: 0.1) }
    return condition()
}

@MainActor
private func letInterfaceDraw(for seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(max(seconds, 0.01)))
}
