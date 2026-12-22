import AppKit
import IOKit.ps

/// Something a feature is listening to, until `cancel()`.
@MainActor
final class SystemSignalToken {
    private var onCancel: (@MainActor () -> Void)?
    init(_ onCancel: @escaping @MainActor () -> Void) { self.onCancel = onCancel }
    func cancel() {
        onCancel?()
        onCancel = nil
    }
}

/// A system event to listen to. A closure, so tests can fire it themselves.
typealias SystemSignal = @MainActor (_ fire: @escaping @MainActor () -> Void) -> SystemSignalToken

/// The events these features react to instead of polling.
@MainActor
enum SystemSignals {
    static let displaysChanged = notification(NSApplication.didChangeScreenParametersNotification) { .default }
    static let willSleep = notification(NSWorkspace.willSleepNotification) { NSWorkspace.shared.notificationCenter }
    static let didWake = notification(NSWorkspace.didWakeNotification) { NSWorkspace.shared.notificationCenter }
    /// An app's permission to control others changed. Said again a few times:
    /// the answer is on record moments to many seconds after it's announced.
    static let accessChanged: SystemSignal = { fire in
        var looks: Task<Void, Never>?
        let token = notification(.accessPermissionChanged) { DistributedNotificationCenter.default() } {
            fire()
            looks?.cancel()
            looks = Task {
                for delay in AccessWatch.delays {
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled else { return }
                    fire()
                }
            }
        }
        return SystemSignalToken {
            token.cancel()
            looks?.cancel()
        }
    }
    /// NotchTune came to the front, this user got the screen back, or a
    /// permission to control apps changed: all are when something macOS
    /// refused may work now.
    static let didReturn: SystemSignal = any([
        notification(NSApplication.didBecomeActiveNotification) { .default },
        notification(NSWorkspace.sessionDidBecomeActiveNotification) { NSWorkspace.shared.notificationCenter },
        accessChanged,
    ])

    static func any(_ signals: [SystemSignal]) -> SystemSignal {
        { fire in
            let tokens = signals.map { $0(fire) }
            return SystemSignalToken { tokens.forEach { $0.cancel() } }
        }
    }

    static let screensDidSleep = notification(NSWorkspace.screensDidSleepNotification) { NSWorkspace.shared.notificationCenter }
    static let screensDidWake = notification(NSWorkspace.screensDidWakeNotification) { NSWorkspace.shared.notificationCenter }
    static let didLock = notification(Notification.Name("com.apple.screenIsLocked")) { DistributedNotificationCenter.default() }
    static let didUnlock = notification(Notification.Name("com.apple.screenIsUnlocked")) { DistributedNotificationCenter.default() }

    static func notification(
        _ name: Notification.Name, in center: @escaping @MainActor () -> NotificationCenter
    ) -> SystemSignal {
        { fire in
            let center = center()
            // On the main queue the poster waits for us, so sleep does too.
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { fire() }
            }
            return SystemSignalToken { center.removeObserver(observer) }
        }
    }

    /// The charge, the charger or the time left changed (I/O Kit tells us).
    static let powerSource: SystemSignal = { fire in
        final class Box {
            let fire: @MainActor () -> Void
            init(_ fire: @escaping @MainActor () -> Void) { self.fire = fire }
        }
        let box = Unmanaged.passRetained(Box(fire))
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let box = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { box.fire() }
        }, box.toOpaque())?.takeRetainedValue() else {
            box.release()
            return SystemSignalToken {}
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return SystemSignalToken {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            box.release()
        }
    }

    /// The kernel's verdict on memory, when it changes.
    static func memoryPressure(_ fire: @escaping @MainActor (MemoryPressure) -> Void) -> SystemSignalToken {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                let event = source.data
                fire(event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal)
            }
        }
        source.activate()
        return SystemSignalToken { source.cancel() }
    }
}

/// A feature's saved options. A value out of range reads as the default.
@MainActor
struct SystemOptions {
    let defaults: UserDefaults
    let prefix: String

    init(_ feature: ToolFeatureID, in defaults: UserDefaults) {
        self.defaults = defaults
        prefix = feature.defaultsPrefix
    }

    func bool(_ key: String, default fallback: Bool) -> Bool {
        defaults.object(forKey: prefix + key) as? Bool ?? fallback
    }

    func int(_ key: String, oneOf allowed: [Int], default fallback: Int) -> Int {
        guard let value = defaults.object(forKey: prefix + key) as? Int, allowed.contains(value) else { return fallback }
        return value
    }

    func strings(_ key: String) -> [String]? { defaults.stringArray(forKey: prefix + key) }

    func string(_ key: String) -> String? { defaults.string(forKey: prefix + key) }

    func set(_ value: Any, _ key: String) { defaults.set(value, forKey: prefix + key) }
}

/// Runs a blocking read away from the main actor.
func systemOffMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await Task.detached(priority: .utility) { work() }.value
}
