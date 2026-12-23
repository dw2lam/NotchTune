import AppKit
import Foundation
import SwiftUI
@testable import NotchTuneApp

/// A clock that moves only when told, and runs what's due as it goes.
@MainActor
final class EverydayTestClock {
    private(set) var now: Date
    private var calls: [Int: (date: Date, action: @MainActor () -> Void)] = [:]
    private var next = 0

    init(_ now: Date = Date(timeIntervalSince1970: 1_800_000_000)) { self.now = now }

    var pending: Int { calls.count }

    func schedule(_ date: Date, _ action: @escaping @MainActor () -> Void) -> EverydayCancel {
        next += 1
        let id = next
        calls[id] = (date, action)
        return { [weak self] in self?.calls[id] = nil }
    }

    func advance(_ seconds: TimeInterval) {
        let end = now + seconds
        while let due = calls.filter({ $0.value.date <= end }).min(by: { $0.value.date < $1.value.date }) {
            calls[due.key] = nil
            now = max(now, due.value.date)
            due.value.action()
        }
        now = end
    }

    /// The Mac slept through this: what came due meanwhile runs on waking.
    func sleep(_ seconds: TimeInterval) {
        now += seconds
        while let due = calls.filter({ $0.value.date <= now }).min(by: { $0.value.date < $1.value.date }) {
            calls[due.key] = nil
            due.value.action()
        }
    }
}

/// A value fakes write to from any thread.
final class EverydayBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Shortcuts that never reach the system.
@MainActor
func quietShortcuts(taken: EverydayBox<Int>) -> ToolShortcutCenter {
    ToolShortcutCenter(registrar: .init(
        register: { _, number in
            taken.value += 1
            return OpaquePointer(bitPattern: Int(number) + 1)
        },
        unregister: { _ in taken.value -= 1 }
    ))
}

@MainActor
func everydayContext(_ defaults: UserDefaults, permission: PermissionStatus = .allowed) -> ToolContext {
    ToolContext(
        store: ToolFeatureStore(defaults: defaults),
        permissions: PermissionCenter(probe: PermissionProbe(status: { _ in permission }, notifications: { permission }))
    )
}

/// Pictures only for looking at are drawn when a folder is given for them
/// (NOTCHTUNE_TOOLS_RENDER_DIR): drawing holds the main thread, which tests
/// with real timeouts share.
let isReviewingRenders = ProcessInfo.processInfo.environment["NOTCHTUNE_TOOLS_RENDER_DIR"] != nil

@MainActor
func renderForReview(_ view: @autoclosure () -> some View, name: String, width: CGFloat = 588) throws {
    if isReviewingRenders { _ = try renderToolView(view(), name: name, width: width) }
}

/// Lets tasks the code under test started finish.
@MainActor
func settleTasks() async {
    for _ in 0..<200 { try? await Task.sleep(for: .milliseconds(5)) }
}

@MainActor
func settleTasks(until isDone: @MainActor () -> Bool) async { _ = await becomesTrue(isDone) }
