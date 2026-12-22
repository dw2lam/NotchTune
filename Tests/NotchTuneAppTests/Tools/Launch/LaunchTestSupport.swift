import AppKit
import SwiftUI
@testable import NotchTuneApp

/// Everything the launchers asked the Mac to do, written down instead.
@MainActor
final class LaunchRecorder {
    var log: [String] = []
    var canOpen = true
    var time = 1_000_000.0
    var scriptResult = LaunchScriptResult(output: "Deployed", succeeded: true)
    /// Set, a script runs until the test ends it.
    var runningScript: AsyncStream<LaunchScriptResult>?

    var system: LaunchSystem {
        LaunchSystem(
            open: { self.log.append("open \($0)"); return self.canOpen },
            openURL: { self.log.append("url \($0.absoluteString)") },
            reveal: { self.log.append("reveal \($0)") },
            copy: { self.log.append("copy \($0)") },
            type: { self.log.append("type \($0)") },
            press: { self.log.append("press \($0.label)") },
            mediaKey: { self.log.append("media \($0.rawValue)") },
            raiseWindow: { self.log.append("raise \($0) \($1) \($2)") },
            runScript: {
                self.log.append("script \($0) [\($1)]")
                guard let running = self.runningScript else { return self.scriptResult }
                for await result in running { return result }
                self.log.append("script stopped")
                return LaunchScriptResult(output: "", succeeded: false)
            },
            now: { self.time }
        )
    }
}

/// Shortcuts nobody else on this Mac can feel.
@MainActor
final class FakeShortcuts {
    private(set) var held: [UInt32: ToolShortcut] = [:]
    lazy var center = ToolShortcutCenter(registrar: .init(
        register: { shortcut, number in
            self.held[number] = shortcut
            return OpaquePointer(bitPattern: Int(number))
        },
        unregister: { self.held[UInt32(Int(bitPattern: $0))] = nil }
    ))

    func press(_ shortcut: ToolShortcut) {
        if let number = held.first(where: { $0.value == shortcut })?.key { center.fire(number: number) }
    }
}

/// How often something a view read has changed since.
final class Redraws: @unchecked Sendable {
    private let lock = NSLock()
    private var changes = 0
    var count: Int { lock.withLock { changes } }

    @MainActor
    func watch(_ read: () -> Void) {
        withObservationTracking(read) { [weak self] in
            guard let self else { return }
            lock.withLock { changes += 1 }
        }
    }
}

@MainActor
func withLaunchDefaults(_ body: @MainActor (UserDefaults) async throws -> Void) async rethrows {
    let name = "notchtune.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: scratchSuite(name))!
    defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
    try await body(defaults)
}

@MainActor
func launchContext(_ defaults: UserDefaults, control: PermissionStatus = .denied) -> ToolContext {
    ToolContext(
        store: ToolFeatureStore(defaults: defaults),
        permissions: PermissionCenter(probe: PermissionProbe(status: { _ in control }, notifications: { .allowed }))
    )
}

@MainActor
func turns(_ count: Int = 3) async {
    for _ in 0..<count {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }
}
