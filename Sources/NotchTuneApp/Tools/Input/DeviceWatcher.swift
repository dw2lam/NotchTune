import Foundation
import IOKit

/// Calls back on the main thread when a kind of input device is connected or
/// disconnected.
@MainActor
final class DeviceWatcher {
    private let onChange: @MainActor () -> Void
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []

    /// `kind` is a class in the I/O Registry.
    init?(_ kind: String, _ onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        for notification in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let status = IOServiceAddMatchingNotification(
                port, notification, IOServiceMatching(kind),
                { context, iterator in
                    DeviceWatcher.drain(iterator)
                    guard let context else { return }
                    let watcher = Unmanaged<DeviceWatcher>.fromOpaque(context).takeUnretainedValue()
                    MainActor.assumeIsolated { watcher.onChange() }
                },
                Unmanaged.passUnretained(self).toOpaque(), &iterator
            )
            guard status == KERN_SUCCESS else { stop(); return nil }
            // Reading what's already there arms the notification.
            Self.drain(iterator)
            iterators.append(iterator)
        }
    }

    /// Must be called before the last reference goes.
    func stop() {
        for iterator in iterators { IOObjectRelease(iterator) }
        iterators = []
        if let port { IONotificationPortDestroy(port) }
        port = nil
    }

    nonisolated private static func drain(_ iterator: io_iterator_t) {
        while case let entry = IOIteratorNext(iterator), entry != 0 { IOObjectRelease(entry) }
    }
}
