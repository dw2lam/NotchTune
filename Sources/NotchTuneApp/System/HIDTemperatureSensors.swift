import Foundation
import IOKit

// Private IOKit HID event-system calls (SPI, exported by IOKit and stable
// since macOS 10.12). Apple Silicon publishes its temperature sensors only
// here; no entitlement or permission is needed to read them. Declared like
// `CGSSpacePrivate.swift` does. The opaque client/service/event refs are
// kept as raw pointers and released by hand.

@_silgen_name("IOHIDEventSystemClientCreate")
private func IOHIDEventSystemClientCreate(_ allocator: CFAllocator?) -> UnsafeMutableRawPointer?

@_silgen_name("IOHIDEventSystemClientSetMatching")
private func IOHIDEventSystemClientSetMatching(_ client: UnsafeMutableRawPointer, _ matching: CFDictionary)

@_silgen_name("IOHIDEventSystemClientCopyServices")
private func IOHIDEventSystemClientCopyServices(_ client: UnsafeMutableRawPointer) -> Unmanaged<CFArray>?

@_silgen_name("IOHIDServiceClientCopyProperty")
private func IOHIDServiceClientCopyProperty(_ service: UnsafeMutableRawPointer, _ key: CFString) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOHIDServiceClientCopyEvent")
private func IOHIDServiceClientCopyEvent(
    _ service: UnsafeMutableRawPointer,
    _ type: Int64,
    _ options: Int32,
    _ timestamp: Int64
) -> UnsafeMutableRawPointer?

@_silgen_name("IOHIDEventGetFloatValue")
private func IOHIDEventGetFloatValue(_ event: UnsafeMutableRawPointer, _ field: Int32) -> Double

/// The Mac's HID temperature sensors (Apple Silicon). One client is kept for
/// the reader's lifetime; each `readings()` asks every sensor for a fresh
/// temperature event.
final class HIDTemperatureSensors: @unchecked Sendable {
    /// Apple's vendor page and its temperature-sensor usage.
    private static let usagePage = 0xff00
    private static let usageTemperature = 5
    /// `kIOHIDEventTypeTemperature`, and its level field (type << 16).
    private static let eventTypeTemperature: Int64 = 15
    private static let temperatureLevelField: Int32 = 15 << 16

    private let client: UnsafeMutableRawPointer
    private let lock = NSLock()

    /// Nil when the event system can't be reached (or on Intel, where the
    /// sensors aren't published; the SMC covers those).
    init?() {
        guard let client = IOHIDEventSystemClientCreate(kCFAllocatorDefault) else { return nil }
        let matching = [
            "PrimaryUsagePage": Self.usagePage,
            "PrimaryUsage": Self.usageTemperature,
        ] as CFDictionary
        IOHIDEventSystemClientSetMatching(client, matching)
        self.client = client
    }

    deinit {
        Unmanaged<AnyObject>.fromOpaque(client).release()
    }

    /// Every sensor's product name and current temperature in °C.
    func readings() -> [(name: String, celsius: Double)] {
        lock.lock()
        defer { lock.unlock() }
        guard let services = IOHIDEventSystemClientCopyServices(client)?.takeRetainedValue() else { return [] }
        var result: [(name: String, celsius: Double)] = []
        for index in 0..<CFArrayGetCount(services) {
            guard let raw = CFArrayGetValueAtIndex(services, index) else { continue }
            let service = UnsafeMutableRawPointer(mutating: raw)
            let name = (IOHIDServiceClientCopyProperty(service, "Product" as CFString)?
                .takeRetainedValue() as? String) ?? "Sensor \(index)"
            guard let event = IOHIDServiceClientCopyEvent(service, Self.eventTypeTemperature, 0, 0) else { continue }
            let celsius = IOHIDEventGetFloatValue(event, Self.temperatureLevelField)
            Unmanaged<AnyObject>.fromOpaque(event).release()
            result.append((name, celsius))
        }
        return result
    }
}
