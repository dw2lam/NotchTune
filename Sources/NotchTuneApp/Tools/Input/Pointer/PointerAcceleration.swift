// Ported from Vorssaint (Sources/Vorssaint/Services/MouseAcceleration/*.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation
import HIDEventSystem

/// A device property, as macOS stores it.
struct PointerValue: Codable, Equatable, Sendable {
    var raw: Int64
    var isBoolean = false
}

struct Mouse: Equatable, Sendable {
    /// `HIDPointerAccelerationType`: which property holds its curve.
    var curve: String?
    var values: [String: PointerValue]
}

/// The connected mice. Trackpads are left out.
protocol PointerHID: Sendable {
    /// By registry ID; nil if they can't be listed.
    func mice() -> [UInt64: Mouse]?
    func write(_ value: PointerValue, _ key: String, to id: UInt64) -> Bool
}

/// Turns pointer acceleration off on each mouse, and puts back what it had.
///
/// Only the connected device changes, never the user's own setting, so it
/// ends with a restart whatever happens. What a device had is written down
/// before it is changed, for the next start to put back after a crash.
final class PointerAcceleration: @unchecked Sendable {
    struct Entry: Codable, Equatable {
        var mouse: UInt64
        var key: String
        var original: PointerValue
    }

    struct Journal: Codable, Equatable {
        var boot: String
        var entries: [Entry]
    }

    static let linearKey = "HIDUseLinearScalingMouseAcceleration"
    static let curveKeys = ["HIDPointerAcceleration", "HIDMouseAcceleration"]
    static let trackpadCurve = "HIDTrackpadAcceleration"
    static let journalKey = ToolFeatureID.pointerAcceleration.defaultsPrefix + "journal"

    private let hid: any PointerHID
    private let defaults: UserDefaults
    private let boot: String

    init(hid: any PointerHID, defaults: UserDefaults, boot: String = BootSession.id) {
        self.hid = hid
        self.defaults = defaults
        self.boot = boot
    }

    /// Empty after a restart: device settings don't outlast one.
    private var entries: [Entry] {
        get {
            guard let data = defaults.data(forKey: Self.journalKey),
                  let journal = try? JSONDecoder().decode(Journal.self, from: data), journal.boot == boot else { return [] }
            return journal.entries.filter { $0.key == Self.linearKey || Self.curveKeys.contains($0.key) }
        }
        set {
            if !newValue.isEmpty, let data = try? JSONEncoder().encode(Journal(boot: boot, entries: newValue)) {
                defaults.set(data, forKey: Self.journalKey)
            } else if defaults.object(forKey: Self.journalKey) != nil {
                defaults.removeObject(forKey: Self.journalKey)
            }
            defaults.synchronize()
        }
    }

    /// The straight-line mode of macOS 14 and later, or for a device without
    /// it, a curve of -1: no acceleration.
    static func plan(_ mouse: Mouse) -> (key: String, original: PointerValue, target: PointerValue)? {
        if let original = mouse.values[linearKey] { return (linearKey, original, target(linearKey, original)) }
        let keys = curveKeys.filter { $0 == mouse.curve } + curveKeys
        guard let key = keys.first(where: { mouse.values[$0] != nil }), let original = mouse.values[key] else { return nil }
        return (key, original, target(key, original))
    }

    private static func target(_ key: String, _ original: PointerValue) -> PointerValue {
        key == linearKey ? PointerValue(raw: 1, isBoolean: original.isBoolean) : PointerValue(raw: -1)
    }

    /// Safe to repeat: a mouse done before, or with acceleration already off,
    /// is skipped.
    func apply() {
        guard let mice = hid.mice() else { return }
        var entries = entries
        for (id, mouse) in mice {
            guard let plan = Self.plan(mouse), plan.original.raw != plan.target.raw else { continue }
            if !entries.contains(where: { $0.mouse == id && $0.key == plan.key }) {
                entries.append(Entry(mouse: id, key: plan.key, original: plan.original))
                self.entries = entries
            }
            _ = hid.write(plan.target, plan.key, to: id)
        }
    }

    /// False if a mouse kept our value; the next start tries again.
    @discardableResult
    func restore() -> Bool {
        let entries = entries
        guard !entries.isEmpty else { self.entries = []; return true }
        guard let mice = hid.mice() else { return false }
        for entry in entries where isOurs(entry, mice) { _ = hid.write(entry.original, entry.key, to: entry.mouse) }
        guard let after = hid.mice() else { return false }
        let left = entries.filter { isOurs($0, after) }
        self.entries = left
        return left.isEmpty
    }

    /// A value that isn't ours any more was changed by the user since.
    private func isOurs(_ entry: Entry, _ mice: [UInt64: Mouse]) -> Bool {
        guard let current = mice[entry.mouse]?.values[entry.key] else { return false }
        return current.raw == Self.target(entry.key, entry.original).raw && current.raw != entry.original.raw
    }
}

/// `PointerHID` over the HID event system. Needs no permission.
struct SystemPointerHID: PointerHID {
    private func withMice<T>(_ body: ([(id: UInt64, service: IOHIDServiceClient)]) -> T) -> T? {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return nil }
        let mice = services.compactMap { service -> (id: UInt64, service: IOHIDServiceClient)? in
            // Trackpads call themselves mice too.
            guard IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Mouse)) != 0,
                  curve(service) != PointerAcceleration.trackpadCurve,
                  let id = IOHIDServiceClientGetRegistryID(service) as? NSNumber else { return nil }
            return (id.uint64Value, service)
        }
        return withExtendedLifetime(client) { body(mice) }
    }

    private func curve(_ service: IOHIDServiceClient) -> String? {
        IOHIDServiceClientCopyProperty(service, "HIDPointerAccelerationType" as CFString) as? String
    }

    func mice() -> [UInt64: Mouse]? {
        withMice { mice in
            var result: [UInt64: Mouse] = [:]
            for (id, service) in mice {
                var values: [String: PointerValue] = [:]
                for key in [PointerAcceleration.linearKey] + PointerAcceleration.curveKeys {
                    guard let value = IOHIDServiceClientCopyProperty(service, key as CFString),
                          let number = value as? NSNumber else { continue }
                    values[key] = PointerValue(raw: number.int64Value, isBoolean: CFGetTypeID(value) == CFBooleanGetTypeID())
                }
                result[id] = Mouse(curve: curve(service), values: values)
            }
            return result
        }
    }

    func write(_ value: PointerValue, _ key: String, to id: UInt64) -> Bool {
        withMice { mice in
            guard let service = mice.first(where: { $0.id == id })?.service else { return false }
            let property: CFTypeRef = value.isBoolean ? (value.raw == 0 ? kCFBooleanFalse : kCFBooleanTrue) : value.raw as CFNumber
            return IOHIDServiceClientSetProperty(service, key as CFString, property)
        } ?? false
    }
}
