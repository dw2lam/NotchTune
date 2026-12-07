import Foundation

// The Gadgets tab's plain values: what a connected device is, its battery,
// and an AirPods' state. No IOBluetooth here, so all of it is testable.

/// What a Bluetooth device is, for its glyph and its place in the list.
enum GadgetKind: String, Equatable, Sendable, CaseIterable {
    case airpods
    case headphones
    case speaker
    case mouse
    case trackpad
    case keyboard
    case gamepad
    case phone
    case tablet
    case watch
    case computer
    case other

    /// SF Symbols that exist on macOS 14 (SF Symbols 5) and later.
    var systemImage: String {
        switch self {
        case .airpods: "airpodspro"
        case .headphones: "headphones"
        case .speaker: "hifispeaker.fill"
        case .mouse: "computermouse.fill"
        // `trackpad` isn't a symbol; Magic Trackpad shares the mouse's glyph family.
        case .trackpad: "rectangle.and.hand.point.up.left.fill"
        case .keyboard: "keyboard.fill"
        case .gamepad: "gamecontroller.fill"
        case .phone: "iphone"
        case .tablet: "ipad"
        case .watch: "applewatch"
        case .computer: "laptopcomputer"
        case .other: "dot.radiowaves.left.and.right"
        }
    }

    /// Order in the device list: what you hold first, then what you hear.
    /// Something you listen through. The tab lists only these: a phone or a
    /// mouse being connected says nothing about your audio.
    var isAudio: Bool {
        switch self {
        case .airpods, .headphones, .speaker: true
        default: false
        }
    }

    var sortRank: Int {
        switch self {
        case .mouse: 0
        case .trackpad: 1
        case .keyboard: 2
        case .gamepad: 3
        case .headphones: 4
        case .speaker: 5
        case .airpods: 6
        case .watch: 7
        case .phone: 8
        case .tablet: 9
        case .computer: 10
        case .other: 11
        }
    }

    /// From the Bluetooth Class of Device's major and minor fields (Bluetooth
    /// Assigned Numbers, "Class of Device"), falling back to the name for
    /// LE devices, which have no class.
    static func classify(major: UInt32, minor: UInt32, name: String, isAppleAudio: Bool = false) -> GadgetKind {
        if isAppleAudio || name.localizedCaseInsensitiveContains("airpods") {
            return name.localizedCaseInsensitiveContains("max") ? .headphones : .airpods
        }
        switch major {
        case 0x01: // Computer
            return .computer
        case 0x02: // Phone
            return .phone
        case 0x04: // Audio/Video
            switch minor {
            case 0x05, 0x07, 0x0A: return .speaker // loudspeaker, portable audio, HiFi
            default: return .headphones // headset, hands-free, headphones, …
            }
        case 0x05: // Peripheral
            let lower = minor & 0x0F
            if lower == 0x01 || lower == 0x02 { return .gamepad } // joystick, gamepad
            switch minor & 0x30 {
            case 0x10: return .keyboard
            case 0x20: return name.localizedCaseInsensitiveContains("trackpad") ? .trackpad : .mouse
            case 0x30: return .keyboard // keyboard + pointing combo
            default: break
            }
        case 0x07: // Wearable
            return .watch
        default:
            break
        }
        return classify(name: name)
    }

    /// Name-only guess, for LE devices and HID entries in the I/O Registry.
    static func classify(name: String) -> GadgetKind {
        let lowered = name.lowercased()
        let rules: [(GadgetKind, [String])] = [
            (.airpods, ["airpods"]),
            (.trackpad, ["trackpad"]),
            (.mouse, ["mouse", "mx master", "mx anywhere", "mx vertical", "pebble", "aula sc", "lift"]),
            (.keyboard, ["keyboard", "keychron", "flow84", "mx keys", "k380", "k17", "nuphy", "hhkb"]),
            (.gamepad, ["controller", "gamepad", "dualsense", "dualshock", "joy-con", "8bitdo"]),
            (.headphones, ["headphone", "buds", "beats", "wh-", "wf-", "qc", "bose"]),
            (.speaker, ["speaker", "srs-", "soundlink", "boom", "flip", "charge", "homepod"]),
            (.watch, ["watch"]),
            (.tablet, ["ipad"]),
            (.phone, ["iphone", "phone"]),
        ]
        for (kind, needles) in rules where needles.contains(where: lowered.contains) {
            return kind
        }
        return .other
    }

    /// From a HID device's primary usage (Generic Desktop page 0x01).
    static func classify(hidUsagePage page: Int, usage: Int, name: String) -> GadgetKind {
        if page == 0x01 {
            switch usage {
            case 0x02: return name.localizedCaseInsensitiveContains("trackpad") ? .trackpad : .mouse
            case 0x06, 0x07: return .keyboard
            case 0x04, 0x05: return .gamepad
            default: break
            }
        }
        return classify(name: name)
    }
}

/// One battery reading. Percent is 0…100.
struct GadgetBattery: Equatable, Sendable {
    var percent: Int
    var isCharging: Bool = false

    /// ≤ 20 % reads as low, the way iOS's Batteries widget turns red.
    var isLow: Bool { percent <= 20 && !isCharging }

    /// A raw battery figure from IOBluetooth or the I/O Registry: 1…100 is a
    /// reading; 0 or anything out of range means "not reported" (a bud in a
    /// closed case, a device that never sends one).
    static func parse(_ raw: Int?, charging: Bool = false) -> GadgetBattery? {
        guard let raw, (1...100).contains(raw) else { return nil }
        return GadgetBattery(percent: raw, isCharging: charging)
    }
}

/// A connected Bluetooth device in the Gadgets list.
struct GadgetDevice: Identifiable, Equatable, Sendable {
    /// The Bluetooth address, lower-case with dashes ("aa-bb-cc-dd-ee-ff"),
    /// or the registry's entry ID for HID-only devices.
    var id: String
    var name: String
    var kind: GadgetKind
    var battery: GadgetBattery?
}

/// AirPods' noise control, as IOBluetooth's private `listeningMode` reports it.
///
/// `-[IOBluetoothDevice listeningMode]` returns an unsigned char (type
/// encoding `C`), set with `setListeningMode:` (`v20@0:8C16`), both found by
/// runtime introspection on macOS 27. Values: 1 Off, 2 Noise Cancellation,
/// 3 Transparency, 4 Adaptive. Sources:
/// - NoiseBuddy (github.com/insidegui/NoiseBuddy),
///   `NoiseCore/Source/Support/IOBluetooth-Private.h` and
///   `NoiseCore/Source/NCBTListeningModeController.swift`: 1 normal,
///   2 noise cancellation, 3 transparency, via these same selectors.
/// - LibrePods (github.com/kavishdevar/librepods), `docs/control_commands.md`,
///   AAP control command 0x0D: 0x01 Off, 0x02 ANC, 0x03 Transparency,
///   0x04 Adaptive, which is what the AirPods themselves speak.
/// - BTAudioHALPlugin's `'lstm'` property setter, whose log labels name the
///   same four values in the same order.
/// - Halo (github.com/melvinprevost/Halo),
///   `Halo/Services/Bluetooth/IOBluetoothDevice+Private.swift`: on recent
///   macOS the live value can sit on the device's `classicPeer` instead,
///   so the reader falls back to it.
/// `listeningModeConfigs` (which modes the press-and-hold cycles through) is
/// read as a bit mask per LibrePods' 0x1A command (Off 0x01, ANC 0x02,
/// Transparency 0x04, Adaptive 0x08); Volumist documents a different order
/// for CoreAudio's `'lsms'`, so it's only used to add Adaptive, never to
/// hide a mode the model has.
enum ListeningMode: UInt32, CaseIterable, Identifiable, Sendable {
    case off = 1
    case noiseCancellation = 2
    case transparency = 3
    case adaptive = 4

    var id: UInt32 { rawValue }

    /// Control Center's order: Off, Transparency, Adaptive, Noise Cancellation.
    static let displayOrder: [ListeningMode] = [.off, .transparency, .adaptive, .noiseCancellation]

    var systemImage: String {
        switch self {
        case .off: "person.fill"
        case .noiseCancellation: "person.and.background.striped.horizontal"
        case .transparency: "person.wave.2.fill"
        case .adaptive: "person.and.background.dotted"
        }
    }

    var titleKey: String {
        switch self {
        case .off: "gadgets.noise.off"
        case .noiseCancellation: "gadgets.noise.anc"
        case .transparency: "gadgets.noise.transparency"
        case .adaptive: "gadgets.noise.adaptive"
        }
    }

    /// The modes to offer, from what the device says it supports.
    ///
    /// `listeningModeConfigs` is the "Press and Hold" cycle bitmask from the
    /// AirPods settings (bit `1 << (mode - 1)`: 0x1 Off, 0x2 Noise
    /// Cancellation, 0x4 Transparency, 0x8 Adaptive). It says which modes
    /// the stem cycles through, so it widens the list (Adaptive has no
    /// separate support flag) but never hides a mode the device has.
    static func supported(anc: Bool, transparency: Bool, configs: UInt32?, productID: UInt32?) -> [ListeningMode] {
        guard anc || transparency else { return [] }
        var modes: Set<ListeningMode> = [.off]
        if anc { modes.insert(.noiseCancellation) }
        if transparency { modes.insert(.transparency) }
        let adaptiveByConfig = (configs ?? 0) & 0x8 != 0
        let adaptiveByModel = productID.map(Self.adaptiveCapableProducts.contains) ?? false
        if anc && transparency && (adaptiveByConfig || adaptiveByModel) {
            modes.insert(.adaptive)
        }
        return displayOrder.filter(modes.contains)
    }

    /// AirPods with Adaptive Audio: AirPods Pro 2 (Lightning 0x2014, USB-C
    /// 0x2024), AirPods 4 with ANC (0x201B), AirPods Pro 3 (0x2027).
    static let adaptiveCapableProducts: Set<UInt32> = [0x2014, 0x2024, 0x201B, 0x2027]
}

/// Spatial Audio, as Control Center offers it for AirPods.
enum SpatialAudioMode: String, CaseIterable, Identifiable, Sendable {
    case off
    case fixed
    case headTracked

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .off: "speaker.wave.2.fill"
        case .fixed: "dot.radiowaves.left.and.right"
        case .headTracked: "rotate.3d"
        }
    }

    var titleKey: String {
        switch self {
        case .off: "gadgets.spatial.off"
        case .fixed: "gadgets.spatial.fixed"
        case .headTracked: "gadgets.spatial.headTracked"
        }
    }
}

/// Everything the AirPods card shows.
struct AirPodsStatus: Equatable, Sendable {
    var id: String
    var name: String
    var productID: UInt32?
    var left: GadgetBattery?
    var right: GadgetBattery?
    var caseBattery: GadgetBattery?
    /// For single-battery Apple headphones (AirPods Max, Beats).
    var single: GadgetBattery?
    /// nil when the device doesn't say.
    var leftInEar: Bool?
    var rightInEar: Bool?
    var listeningMode: ListeningMode?
    var supportedModes: [ListeningMode] = []
    var canSetListeningMode = false
    var spatialMode: SpatialAudioMode?

    /// Pro-style buds with stems, which the 3D model draws.
    var isMultiBattery: Bool { left != nil || right != nil || caseBattery != nil }
}

/// Builds the list of other devices: connected ones only, AirPods (shown on
/// their own card) out, merged with HID battery readings by address or name,
/// sorted by kind then name.
enum GadgetsDeviceList {
    static func build(
        connected: [GadgetDevice],
        hidBatteries: [HIDBatteryReading],
        excluding airPodsID: String?
    ) -> [GadgetDevice] {
        var devices = connected.filter { $0.id != airPodsID && $0.kind.isAudio }
        var usedHID = Set<Int>()
        for index in devices.indices where devices[index].battery == nil {
            if let match = hidBatteries.indices.first(where: { !usedHID.contains($0) && hidBatteries[$0].matches(devices[index]) }) {
                usedHID.insert(match)
                devices[index].battery = hidBatteries[match].battery
            }
        }
        // HID devices with a battery that IOBluetooth didn't list (some LE
        // keyboards and mice) still count as connected.
        for (index, reading) in hidBatteries.enumerated() where !usedHID.contains(index) && reading.kind.isAudio {
            guard !devices.contains(where: { reading.matches($0) }) else { continue }
            devices.append(GadgetDevice(
                id: reading.address ?? "hid-\(reading.name)",
                name: reading.name,
                kind: reading.kind,
                battery: reading.battery
            ))
        }
        return devices.sorted { lhs, rhs in
            if lhs.kind.sortRank != rhs.kind.sortRank { return lhs.kind.sortRank < rhs.kind.sortRank }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}

/// A HID device's battery from the I/O Registry (`BatteryPercent` on
/// `AppleDeviceManagementHIDEventService` and friends).
struct HIDBatteryReading: Equatable, Sendable {
    var name: String
    /// Normalised like `GadgetDevice.id` ("aa-bb-cc-dd-ee-ff"), when the registry has one.
    var address: String?
    var kind: GadgetKind
    var battery: GadgetBattery

    func matches(_ device: GadgetDevice) -> Bool {
        if let address { return address == device.id }
        return name.caseInsensitiveCompare(device.name) == .orderedSame
    }

    /// Bluetooth addresses come as "AA:BB:…", "aa-bb-…" or bare hex.
    static func normalizeAddress(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let hex = raw.lowercased().filter(\.isHexDigit)
        guard hex.count == 12 else { return nil }
        var pairs: [String] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            pairs.append(String(hex[index..<next]))
            index = next
        }
        return pairs.joined(separator: "-")
    }

    /// Only a plain `IsCharging` flag counts; `BatteryStatusFlags` isn't
    /// documented, so it isn't guessed at.
    static func isCharging(explicit: Bool?) -> Bool {
        explicit ?? false
    }
}
