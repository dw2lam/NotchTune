import CoreAudio
import Foundation
import IOBluetooth
import IOKit
import OSLog

/// What one look at Bluetooth found.
struct BluetoothSnapshot: Equatable, Sendable {
    var airPods: AirPodsStatus?
    var connected: [GadgetDevice] = []
}

/// The Gadgets tab's readers, behind a protocol so tests and renders use
/// fakes. IOBluetooth is read on the main actor (its objects and
/// notifications live on the main run loop); the I/O Registry, CoreAudio and
/// the battery cache are read off it.
@MainActor
protocol GadgetsReading: AnyObject, Sendable {
    /// Paired devices and the AirPods' state. Cheap: IOBluetooth caches it.
    func readBluetooth() -> BluetoothSnapshot
    /// HID batteries from the I/O Registry.
    nonisolated func readHIDBatteries() -> [HIDBatteryReading]
    /// Spatial Audio as macOS reports it for the AirPods' audio device.
    nonisolated func readSpatialAudio(address: String) -> SpatialAudioMode?
    /// Charging state from macOS's battery cache.
    nonisolated func readChargingHints(address: String, productID: UInt32?) -> AirPodsChargingHints?
    /// Switches the AirPods' noise control. Returns false if it couldn't.
    func setListeningMode(_ mode: ListeningMode, deviceID: String) -> Bool
    /// Calls `onChange` when a device connects or disconnects, until `stopObserving`.
    func startObserving(onChange: @escaping @MainActor () -> Void)
    func stopObserving()
}

// MARK: - Live

/// Reads IOBluetooth through private selectors looked up at run time
/// (`responds(to:)`), never linked, so a selector Apple removes hides a
/// control instead of crashing.
@MainActor
final class LiveGadgetsReader: NSObject, GadgetsReading {
    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]
    private var onChange: (@MainActor () -> Void)?
    private var hidNotifyPort: IONotificationPortRef?
    private var hidIterators: [io_iterator_t] = []

    /// Without `NSBluetoothAlwaysUsageDescription` in the bundle (a bare
    /// `swift run`), touching IOBluetooth would get the process killed by
    /// TCC, so Bluetooth stays dark and only HID batteries show.
    static var canUseBluetooth: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil
    }

    func readBluetooth() -> BluetoothSnapshot {
        guard Self.canUseBluetooth,
              let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return BluetoothSnapshot()
        }
        var snapshot = BluetoothSnapshot()
        for device in paired {
            let name = device.name ?? device.nameOrAddress ?? "Bluetooth device"
            guard device.isConnected() else { continue }
            let id = HIDBatteryReading.normalizeAddress(device.addressString) ?? (device.addressString ?? name)
            let isAppleAudio = PrivateBT.bool(device, "isAdvancedAppleAudioDevice") ?? false
            let kind = GadgetKind.classify(
                major: device.deviceClassMajor,
                minor: device.deviceClassMinor,
                name: name,
                isAppleAudio: isAppleAudio
            )
            if snapshot.airPods == nil, isAppleAudio || kind == .airpods {
                snapshot.airPods = airPodsStatus(device, id: id, name: name)
                continue
            }
            snapshot.connected.append(GadgetDevice(
                id: id,
                name: name,
                kind: kind,
                battery: GadgetBattery.parse(PrivateBT.byte(device, "batteryPercentSingle").map(Int.init))
                    ?? GadgetBattery.parse(PrivateBT.int64(device, "headsetBattery").map(Int.init))
            ))
        }
        return snapshot
    }

    private func airPodsStatus(_ device: IOBluetoothDevice, id: String, name: String) -> AirPodsStatus {
        func battery(_ selector: String) -> GadgetBattery? {
            GadgetBattery.parse(PrivateBT.byte(device, selector).map(Int.init))
        }
        // IOBluetoothDevice's own listeningMode can stay 0 while the real one
        // lives on its CoreBluetooth `classicPeer` (as Halo found,
        // github.com/melvinprevost/Halo IOBluetoothDevice+Private.swift).
        let peer = PrivateBT.object(device, "classicPeer")
        let deviceMode = PrivateBT.byte(device, "listeningMode").flatMap { ListeningMode(rawValue: UInt32($0)) }
        let peerMode = peer.flatMap { PrivateBT.byte($0, "listeningMode") }.flatMap { ListeningMode(rawValue: UInt32($0)) }
        let configs = PrivateBT.uint32(device, "listeningModeConfigs").flatMap { $0 == 0 ? nil : $0 }
            ?? peer.flatMap { PrivateBT.uint32($0, "listeningModeConfigs") }
        let productID = PrivateBT.uint16(device, "productID").map(UInt32.init)
        let supported = ListeningMode.supported(
            anc: PrivateBT.bool(device, "isANCSupported") ?? false,
            transparency: PrivateBT.bool(device, "isTransparencySupported") ?? false,
            configs: configs,
            productID: productID
        )
        let canSet = (deviceMode != nil && PrivateBT.responds(device, "setListeningMode:"))
            || (peerMode != nil && peer.map { PrivateBT.responds($0, "setListeningMode:") } == true)

        // Primary/secondary in-ear: 0 in ear, 1 out, 2 in the case (LibrePods'
        // AAP ear-detection values). Which bud is primary comes from `primaryBud`
        // (1 left, 2 right; unverified, so an unknown value reads as left).
        let primary = PrivateBT.byte(device, "primaryInEar")
        let secondary = PrivateBT.byte(device, "secondaryInEar")
        let primaryIsRight = PrivateBT.byte(device, "primaryBud") == 2
        let leftRaw = primaryIsRight ? secondary : primary
        let rightRaw = primaryIsRight ? primary : secondary
        let detects = PrivateBT.bool(device, "isInEarDetectionSupported") ?? (primary != nil)
        // When the per-bud bytes don't decode, the device-wide flag stands in for both.
        let anyInEar = PrivateBT.bool(device, "inEar")

        return AirPodsStatus(
            id: id,
            name: name,
            productID: productID,
            left: battery("batteryPercentLeft"),
            right: battery("batteryPercentRight"),
            caseBattery: battery("batteryPercentCase"),
            single: battery("batteryPercentSingle") ?? battery("batteryPercentCombined"),
            leftInEar: detects ? (EarState.inEar(leftRaw) ?? anyInEar) : nil,
            rightInEar: detects ? (EarState.inEar(rightRaw) ?? anyInEar) : nil,
            listeningMode: deviceMode ?? peerMode,
            supportedModes: supported,
            canSetListeningMode: canSet && !supported.isEmpty
        )
    }

    func setListeningMode(_ mode: ListeningMode, deviceID: String) -> Bool {
        guard Self.canUseBluetooth,
              let device = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice])?.first(where: {
                  HIDBatteryReading.normalizeAddress($0.addressString) == deviceID && $0.isConnected()
              }) else { return false }
        // Write where the mode was read from: the device if it reports one,
        // else its classic peer.
        if PrivateBT.byte(device, "listeningMode").flatMap({ ListeningMode(rawValue: UInt32($0)) }) != nil,
           PrivateBT.setByte(device, "setListeningMode:", UInt8(mode.rawValue)) {
            return true
        }
        if let peer = PrivateBT.object(device, "classicPeer"),
           PrivateBT.byte(peer, "listeningMode").flatMap({ ListeningMode(rawValue: UInt32($0)) }) != nil {
            return PrivateBT.setByte(peer, "setListeningMode:", UInt8(mode.rawValue))
        }
        return false
    }

    // MARK: Spatial Audio (read-only)

    nonisolated func readSpatialAudio(address: String) -> SpatialAudioMode? {
        SpatialAudioReader.read(address: address)
    }

    nonisolated func readChargingHints(address: String, productID: UInt32?) -> AirPodsChargingHints? {
        AirPodsChargingHints.read(address: address, productID: productID)
    }

    // MARK: HID batteries

    nonisolated func readHIDBatteries() -> [HIDBatteryReading] {
        HIDBatteryRegistry.read()
    }

    // MARK: Connect / disconnect

    func startObserving(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        if Self.canUseBluetooth, connectNotification == nil {
            connectNotification = IOBluetoothDevice.register(
                forConnectNotifications: self,
                selector: #selector(deviceConnected(_:device:))
            )
            for device in (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? [] where device.isConnected() {
                watchDisconnect(device)
            }
        }
        startHIDNotifications()
    }

    func stopObserving() {
        onChange = nil
        connectNotification?.unregister()
        connectNotification = nil
        disconnectNotifications.values.forEach { $0.unregister() }
        disconnectNotifications.removeAll()
        stopHIDNotifications()
    }

    private func watchDisconnect(_ device: IOBluetoothDevice) {
        let key = device.addressString ?? ""
        guard disconnectNotifications[key] == nil,
              let note = device.register(forDisconnectNotification: self, selector: #selector(deviceDisconnected(_:device:)))
        else { return }
        disconnectNotifications[key] = note
    }

    @objc private func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        watchDisconnect(device)
        onChange?()
    }

    @objc private func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        note.unregister()
        disconnectNotifications[device.addressString ?? ""] = nil
        onChange?()
    }

    /// HID devices coming and going (LE keyboards and mice IOBluetooth may not announce).
    private func startHIDNotifications() {
        guard hidNotifyPort == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        hidNotifyPort = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .commonModes)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
            guard let refcon else { return }
            let reader = Unmanaged<LiveGadgetsReader>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { reader.onChange?() }
        }
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let matching = IOServiceMatching(HIDBatteryRegistry.serviceClass)
            if IOServiceAddMatchingNotification(port, type, matching, callback, context, &iterator) == KERN_SUCCESS {
                // Arm it: drain what's there now.
                while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
                hidIterators.append(iterator)
            }
        }
    }

    private func stopHIDNotifications() {
        hidIterators.forEach { IOObjectRelease($0) }
        hidIterators.removeAll()
        if let port = hidNotifyPort {
            IONotificationPortDestroy(port)
            hidNotifyPort = nil
        }
    }
}

/// Ear-detection bytes: 0 in ear, 1 out of ear, 2 in the case (LibrePods,
/// docs/AAP Definitions.md, "Ear Detection"). Anything else is unknown.
enum EarState {
    static func inEar(_ raw: UInt8?) -> Bool? {
        switch raw {
        case 0: true
        case 1, 2: false
        default: nil
        }
    }
}

// MARK: - Private selector access

/// Calls private Objective-C getters and setters by name, only after
/// `responds(to:)` says they exist, with their real return types (from the
/// runtime's type encodings on macOS 27: `listeningMode` C, `batteryPercent*`
/// C, `listeningModeConfigs` I, `productID` S, `headsetBattery` q, flags B).
enum PrivateBT {
    static func responds(_ object: NSObject, _ name: String) -> Bool {
        object.responds(to: NSSelectorFromString(name))
    }

    private static func imp(_ object: NSObject, _ name: String) -> (Selector, IMP)? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return (selector, object.method(for: selector))
    }

    static func byte(_ object: NSObject, _ name: String) -> UInt8? {
        guard let (selector, imp) = imp(object, name) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt8
        return unsafeBitCast(imp, to: Getter.self)(object, selector)
    }

    static func bool(_ object: NSObject, _ name: String) -> Bool? {
        guard let (selector, imp) = imp(object, name) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> ObjCBool
        return unsafeBitCast(imp, to: Getter.self)(object, selector).boolValue
    }

    static func uint16(_ object: NSObject, _ name: String) -> UInt16? {
        guard let (selector, imp) = imp(object, name) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt16
        return unsafeBitCast(imp, to: Getter.self)(object, selector)
    }

    static func uint32(_ object: NSObject, _ name: String) -> UInt32? {
        guard let (selector, imp) = imp(object, name) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt32
        return unsafeBitCast(imp, to: Getter.self)(object, selector)
    }

    static func int64(_ object: NSObject, _ name: String) -> Int64? {
        guard let (selector, imp) = imp(object, name) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Int64
        return unsafeBitCast(imp, to: Getter.self)(object, selector)
    }

    static func object(_ object: NSObject, _ name: String) -> NSObject? {
        guard object.responds(to: NSSelectorFromString(name)) else { return nil }
        return object.perform(NSSelectorFromString(name))?.takeUnretainedValue() as? NSObject
    }

    @discardableResult
    static func setByte(_ object: NSObject, _ name: String, _ value: UInt8) -> Bool {
        guard let (selector, imp) = imp(object, name) else { return false }
        typealias Setter = @convention(c) (AnyObject, Selector, UInt8) -> Void
        unsafeBitCast(imp, to: Setter.self)(object, selector, value)
        return true
    }
}

// MARK: - HID batteries (I/O Registry)

enum HIDBatteryRegistry {
    /// Apple's battery-reporting HID service; Magic devices and LE HID
    /// keyboards and mice with a Battery Service publish `BatteryPercent` here.
    static let serviceClass = "AppleDeviceManagementHIDEventService"

    static func read() -> [HIDBatteryReading] {
        var readings: [HIDBatteryReading] = []
        for className in [serviceClass, "IOHIDDevice"] {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iterator) }
            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                guard let reading = reading(from: properties(of: service)) else { continue }
                if !readings.contains(where: { $0.address != nil ? $0.address == reading.address : $0.name == reading.name }) {
                    readings.append(reading)
                }
            }
        }
        return readings
    }

    private static func properties(of service: io_registry_entry_t) -> [String: Any] {
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = unmanaged?.takeRetainedValue() as? [String: Any] else { return [:] }
        return dict
    }

    /// One registry entry's battery, if it's a Bluetooth device that reports one.
    static func reading(from props: [String: Any]) -> HIDBatteryReading? {
        guard let percent = (props["BatteryPercent"] as? NSNumber)?.intValue,
              let battery = GadgetBattery.parse(
                  percent,
                  charging: HIDBatteryReading.isCharging(explicit: (props["IsCharging"] as? NSNumber)?.boolValue)
              ) else { return nil }
        let transport = (props["Transport"] as? String ?? "").lowercased()
        let address = HIDBatteryReading.normalizeAddress(props["DeviceAddress"] as? String)
        // Built-in and USB devices stay out; this is the Bluetooth list.
        guard transport.contains("bluetooth") || address != nil else { return nil }
        let name = (props["Product"] as? String) ?? "Bluetooth device"
        let kind = GadgetKind.classify(
            hidUsagePage: (props["PrimaryUsagePage"] as? NSNumber)?.intValue ?? 0,
            usage: (props["PrimaryUsage"] as? NSNumber)?.intValue ?? 0,
            name: name
        )
        return HIDBatteryReading(name: name, address: address, kind: kind, battery: battery)
    }
}

// MARK: - Spatial Audio (CoreAudio, read-only)

/// Reads the Spatial Audio state BTAudioHALPlugin publishes on the AirPods'
/// Bluetooth output device. Undocumented selectors, read one at a time and
/// only if the device has them (reading many private properties at once has
/// made macOS drop and re-add AirPods, per Volumist's notes). Nothing is ever
/// written: Control Center's own switch ('spcs') takes a per-app struct whose
/// layout isn't known, so NotchTune shows the state and links out instead.
enum SpatialAudioReader {
    private static let log = Logger(subsystem: "app.notchtune.dev", category: "spatial")
    /// 'spen' kBluetoothAudioDevicePropertySpatialAudioEnabled (UInt32 0/1).
    static let enabled: AudioObjectPropertySelector = 0x7370_656E
    /// 'htst' kBluetoothAudioDevicePropertyHeadTrackingStatus (UInt32, non-zero when tracking).
    static let headTracking: AudioObjectPropertySelector = 0x6874_7374
    /// 'spav' SpatialCCIsAvailable (UInt32 0/1).
    static let available: AudioObjectPropertySelector = 0x7370_6176
    /// 'spmd' the Spatial Audio mode in effect (UInt32, 0 when off). macOS
    /// sets it to 0 while the AirPods are in Stereo HFP (airband's notes).
    /// On AirPods Pro 2 with Chrome playing it read 1 while 'spen' and
    /// 'spav' read 0, so it, not 'spen', says whether Spatial Audio is on.
    static let mode: AudioObjectPropertySelector = 0x7370_6D64

    static func read(address: String) -> SpatialAudioMode? {
        guard let device = outputDevice(address: address) else { return nil }
        let currentMode = uint32(device, mode)
        let tracking = uint32(device, headTracking)
        log.debug("spatial raw: spmd=\(currentMode.map(String.init) ?? "-", privacy: .public) htst=\(tracking.map(String.init) ?? "-", privacy: .public)")
        if let currentMode {
            return decode(enabled: currentMode, headTracking: tracking)
        }
        // Older systems without 'spmd': the switch, when it's available.
        if let isAvailable = uint32(device, available), isAvailable == 0 { return nil }
        guard let isEnabled = uint32(device, enabled) else { return nil }
        return decode(enabled: isEnabled, headTracking: tracking)
    }

    /// The mapping NotchTune assumes (to verify on hardware): Spatial Audio
    /// off → Off; on and tracking → Head Tracked; on, not tracking → Fixed.
    static func decode(enabled: UInt32, headTracking: UInt32?) -> SpatialAudioMode {
        guard enabled != 0 else { return .off }
        return (headTracking ?? 0) != 0 ? .headTracked : .fixed
    }

    /// The Bluetooth output device whose UID carries the AirPods' address
    /// ("00-C5-85-74-85-52:output").
    private static func outputDevice(address: String) -> AudioObjectID? {
        let wanted = address.lowercased().filter(\.isHexDigit)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            return nil
        }
        // The AirPods publish two devices, "<address>:input" and
        // "<address>:output"; the Spatial Audio properties live only on the
        // output one, and the input one can come first.
        var fallback: AudioObjectID?
        for id in ids {
            guard uint32(id, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBluetooth,
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  uid.lowercased().filter(\.isHexDigit).hasPrefix(wanted) else { continue }
            if uid.lowercased().hasSuffix(":output") { return id }
            if fallback == nil, !uid.lowercased().hasSuffix(":input") { fallback = id }
        }
        return fallback
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
