// Ported from Vorssaint (Sources/Vorssaint/Services/SuperKey/SuperKeySupport.swift,
// SuperKeyMappingGuard.swift, SuperKeyService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation
import HIDEventSystem

/// One entry of a keyboard's own key table: one key arrives as another.
struct KeyMapping: Equatable, Sendable {
    var source: UInt64
    var destination: UInt64

    static func superKey(_ source: SuperKey.Source) -> KeyMapping {
        KeyMapping(source: source.usage, destination: SuperKey.triggerUsage)
    }

    private static let sourceKey = "HIDKeyboardModifierMappingSrc"
    private static let destinationKey = "HIDKeyboardModifierMappingDst"

    /// Nil if the table can't be understood, so that it's never replaced.
    static func table(_ property: Any?) -> [KeyMapping]? {
        guard let property else { return [] }
        guard let entries = property as? [[String: Any]] else { return nil }
        var table: [KeyMapping] = []
        for entry in entries {
            guard let source = entry[sourceKey] as? NSNumber, let destination = entry[destinationKey] as? NSNumber
            else { return nil }
            table.append(KeyMapping(source: source.uint64Value, destination: destination.uint64Value))
        }
        return table
    }

    static func property(_ table: [KeyMapping]) -> [[String: NSNumber]] {
        table.map { [sourceKey: NSNumber(value: $0.source), destinationKey: NSNumber(value: $0.destination)] }
    }
}

/// The connected keyboards' key tables, and the Caps Lock light.
protocol KeyboardHID: Sendable {
    /// By registry ID, which no other device gets until the Mac restarts. A
    /// nil table couldn't be read. Nil if the keyboards can't be listed.
    func tables() -> [UInt64: [KeyMapping]?]?
    func write(_ table: [KeyMapping], to id: UInt64) -> Bool
    func isCapsLockOn() -> Bool?
    @discardableResult func setCapsLock(_ isOn: Bool) -> Bool
}

/// Puts the super key's entry into every keyboard's table and takes it out
/// again, leaving entries the user or another app made alone.
///
/// The tables live in macOS, not in the app, and outlast a crash (though not
/// a restart). So what is about to be changed is written down first, and the
/// next start undoes it.
final class KeyMapper: @unchecked Sendable {
    enum Result: Equatable, Sendable {
        case mapped
        case noKeyboard
        /// Something else has already mapped this key.
        case conflict
        /// macOS wouldn't read or change a table.
        case refused
    }

    /// Which entries are ours.
    struct Journal: Codable, Equatable {
        var boot: String
        var source: String
        var keyboards: Set<UInt64>
    }

    private let hid: any KeyboardHID
    private let defaults: UserDefaults
    private let boot: String

    static let journalKey = ToolFeatureID.superKey.defaultsPrefix + "journal"

    init(hid: any KeyboardHID, defaults: UserDefaults, boot: String = BootSession.id) {
        self.hid = hid
        self.defaults = defaults
        self.boot = boot
    }

    private var journal: Journal? {
        get { defaults.data(forKey: Self.journalKey).flatMap { try? JSONDecoder().decode(Journal.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Self.journalKey)
            } else {
                defaults.removeObject(forKey: Self.journalKey)
            }
            // On disk before the keyboard changes, not some time after.
            defaults.synchronize()
        }
    }

    func apply(_ source: SuperKey.Source) -> Result {
        if let journal, journal.boot != boot || journal.source != source.rawValue, !clear() { return .refused }
        guard let tables = hid.tables() else { return .refused }
        guard !tables.isEmpty else { return .noKeyboard }
        let entry = KeyMapping.superKey(source)
        var journal = self.journal ?? Journal(boot: boot, source: source.rawValue, keyboards: [])

        // With one keyboard's key taken by another mapping, F18 could mean
        // either, so it's all keyboards or none.
        for (id, table) in tables {
            guard let table else { return undo(.refused) }
            if table.contains(where: { $0.source == entry.source && ($0 != entry || !journal.keyboards.contains(id)) }) {
                return undo(.conflict)
            }
        }
        var didWrite = false
        for (id, table) in tables {
            guard let table, !table.contains(entry) else { continue }
            journal.keyboards.insert(id)
            self.journal = journal
            guard hid.write([entry] + table, to: id) else { return undo(.refused) }
            didWrite = true
        }
        guard let after = hid.tables() else { return undo(.refused) }
        // One that was unplugged meanwhile took its table with it.
        for id in tables.keys { if let table = after[id], table?.contains(entry) != true { return undo(.refused) } }
        // Left on, it would have no key to turn it off again.
        if didWrite, source == .capsLock { hid.setCapsLock(false) }
        return .mapped
    }

    private func undo(_ result: Result) -> Result {
        _ = clear()
        return result
    }

    /// Takes out what the journal says is ours, and nothing else. False if
    /// some of it couldn't be, which the next start tries again.
    @discardableResult
    func clear() -> Bool {
        guard var journal else {
            // Unreadable: there's nothing to go by.
            if defaults.object(forKey: Self.journalKey) != nil { self.journal = nil }
            return true
        }
        guard journal.boot == boot, let source = SuperKey.Source(rawValue: journal.source) else {
            self.journal = nil
            return true
        }
        guard let tables = hid.tables() else { return false }
        let entry = KeyMapping.superKey(source)
        for id in journal.keyboards {
            guard let table = tables[id] else { continue }
            if let table, table.contains(entry) { _ = hid.write(table.filter { $0 != entry }, to: id) }
        }
        guard let after = hid.tables() else { return false }
        journal.keyboards = journal.keyboards.filter { id in
            guard let table = after[id] else { return false }
            return table?.contains(entry) != false
        }
        self.journal = journal.keyboards.isEmpty ? nil : journal
        return journal.keyboards.isEmpty
    }
}

/// Tells one start of the Mac from the next.
enum BootSession {
    static let id: String = {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }()
}

/// `KeyboardHID` over the HID event system, the same way `hidutil` does it.
/// Needs no permission.
struct SystemKeyboardHID: KeyboardHID {
    private static let property = "UserKeyMapping"

    /// The services only work while their client is alive.
    private func withKeyboards<T>(_ body: ([(id: UInt64, service: IOHIDServiceClient)]) -> T) -> T? {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return nil }
        let keyboards = services.compactMap { service -> (id: UInt64, service: IOHIDServiceClient)? in
            // Some mice also call themselves keyboards; the primary usage
            // says what a device really is.
            guard IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Keyboard)) != 0,
                  number(service, kIOHIDPrimaryUsagePageKey) == kHIDPage_GenericDesktop,
                  number(service, kIOHIDPrimaryUsageKey) == kHIDUsage_GD_Keyboard,
                  let id = IOHIDServiceClientGetRegistryID(service) as? NSNumber else { return nil }
            return (id.uint64Value, service)
        }
        return withExtendedLifetime(client) { body(keyboards) }
    }

    private func number(_ service: IOHIDServiceClient, _ key: String) -> Int? {
        (IOHIDServiceClientCopyProperty(service, key as CFString) as? NSNumber)?.intValue
    }

    func tables() -> [UInt64: [KeyMapping]?]? {
        withKeyboards { keyboards in
            var tables: [UInt64: [KeyMapping]?] = [:]
            for (id, service) in keyboards {
                tables.updateValue(KeyMapping.table(IOHIDServiceClientCopyProperty(service, Self.property as CFString)), forKey: id)
            }
            return tables
        }
    }

    func write(_ table: [KeyMapping], to id: UInt64) -> Bool {
        withKeyboards { keyboards in
            guard let service = keyboards.first(where: { $0.id == id })?.service else { return false }
            return IOHIDServiceClientSetProperty(service, Self.property as CFString, KeyMapping.property(table) as CFArray)
        } ?? false
    }

    private func withLock<T>(_ body: (io_connect_t) -> T?) -> T? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection) == KERN_SUCCESS
        else { return nil }
        defer { IOServiceClose(connection) }
        return body(connection)
    }

    func isCapsLockOn() -> Bool? {
        withLock { connection in
            var isOn = false
            return IOHIDGetModifierLockState(connection, Int32(kIOHIDCapsLockState), &isOn) == KERN_SUCCESS ? isOn : nil
        }
    }

    func setCapsLock(_ isOn: Bool) -> Bool {
        withLock { IOHIDSetModifierLockState($0, Int32(kIOHIDCapsLockState), isOn) == KERN_SUCCESS } ?? false
    }
}
