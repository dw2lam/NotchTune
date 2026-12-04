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
