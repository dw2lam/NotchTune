import Foundation

/// Which AirPods parts are charging, from what macOS last saw.
///
/// IOBluetooth reports plain percentages with no charging bit. The only
/// charging state a third-party app can read is the battery cache
/// audioaccessoryd keeps in `~/Library/Preferences/com.apple.AudioAccessory.plist`
/// under `lastSeenBatteryInfosV2`: a keyed archive of `AADeviceBatteryInfo`
/// (UUID → info) whose `bale` / `bari` / `baca` entries are `AABattery`
/// objects with a level (`btyl`, 0…1), a state (`aabs`: 1 discharging,
/// 2 charging, 3 charging paused by Optimised Charging, per
/// `-[AABattery charging]` = `state > 1`), a product ID (`pid`) and a
/// last-seen time (`lstS`, seconds since 2001). Info objects carry the
/// address as `bta`. It's undocumented and only as fresh as audioaccessoryd
/// keeps it, so it's used for the charging bolt alone, and only while recent.
struct AirPodsChargingHints: Equatable, Sendable {
    var left: Bool?
    var right: Bool?
    var caseCharging: Bool?

    static let defaultsDomain = "com.apple.AudioAccessory"
    static let archiveKey = "lastSeenBatteryInfosV2"
    /// Older than this, a hint says nothing about now.
    static let maxAge: TimeInterval = 20 * 60

    /// Reads the cache (a cfprefsd round trip; call off the main thread, rarely).
    static func read(address: String?, productID: UInt32?, now: Date = Date()) -> AirPodsChargingHints? {
        guard let data = CFPreferencesCopyAppValue(archiveKey as CFString, defaultsDomain as CFString) as? Data else { return nil }
        return parse(data, address: address, productID: productID, now: now)
    }

    static func parse(_ data: Data, address: String?, productID: UInt32?, now: Date) -> AirPodsChargingHints? {
        guard let infos = decode(data) else { return nil }
        let wantedAddress = HIDBatteryReading.normalizeAddress(address)
        let match = infos.first { info in
            if let wantedAddress, let infoAddress = HIDBatteryReading.normalizeAddress(info.address) {
                return infoAddress == wantedAddress
            }
            guard let productID else { return false }
            return info.batteries.contains { $0.productID == Int(productID) }
        }
        guard let match else { return nil }
        func charging(_ battery: ArchivedBattery?) -> Bool? {
            guard let battery, let state = battery.state else { return nil }
            if let seen = battery.lastSeen, now.timeIntervalSinceReferenceDate - seen > maxAge { return nil }
            return state > 1
        }
        let hints = AirPodsChargingHints(
            left: charging(match.left),
            right: charging(match.right),
            caseCharging: charging(match.caseBattery)
        )
        return hints.left == nil && hints.right == nil && hints.caseCharging == nil ? nil : hints
    }

    // MARK: Archive

    struct ArchivedInfo {
        var address: String?
        var left: ArchivedBattery?
        var right: ArchivedBattery?
        var caseBattery: ArchivedBattery?
        var batteries: [ArchivedBattery] { [left, right, caseBattery].compactMap { $0 } }
    }

    struct ArchivedBattery {
        var level: Double?
        var state: Int?
        var productID: Int?
        var lastSeen: Double?
    }

    /// Decodes with stand-in classes for Apple's private ones, so nothing
    /// from AudioAccessoryServices is loaded.
    static func decode(_ data: Data) -> [ArchivedInfo]? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = true
        unarchiver.decodingFailurePolicy = .setErrorAndReturn
        unarchiver.setClass(ArchivedDeviceBatteryInfo.self, forClassName: "AADeviceBatteryInfo")
        unarchiver.setClass(ArchivedAABattery.self, forClassName: "AABattery")
        defer { unarchiver.finishDecoding() }
        let classes: [AnyClass] = [
            NSDictionary.self, NSMutableDictionary.self, NSString.self, NSNumber.self,
            ArchivedDeviceBatteryInfo.self, ArchivedAABattery.self,
        ]
        guard let root = unarchiver.decodeObject(of: classes, forKey: NSKeyedArchiveRootObjectKey) as? NSDictionary else {
            return nil
        }
        return root.allValues.compactMap { ($0 as? ArchivedDeviceBatteryInfo)?.value }
    }
}

/// Stand-in for `AADeviceBatteryInfo` while unarchiving.
final class ArchivedDeviceBatteryInfo: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let value: AirPodsChargingHints.ArchivedInfo

    init(value: AirPodsChargingHints.ArchivedInfo) {
        self.value = value
    }

    required init?(coder: NSCoder) {
        func battery(_ key: String) -> AirPodsChargingHints.ArchivedBattery? {
            (coder.decodeObject(of: ArchivedAABattery.self, forKey: key))?.value
        }
        value = AirPodsChargingHints.ArchivedInfo(
            address: coder.decodeObject(of: NSString.self, forKey: "bta") as String?,
            left: battery("bale"),
            right: battery("bari"),
            caseBattery: battery("baca")
        )
    }

    func encode(with coder: NSCoder) {
        coder.encode(value.address as NSString?, forKey: "bta")
        if let left = value.left { coder.encode(ArchivedAABattery(value: left), forKey: "bale") }
        if let right = value.right { coder.encode(ArchivedAABattery(value: right), forKey: "bari") }
        if let caseBattery = value.caseBattery { coder.encode(ArchivedAABattery(value: caseBattery), forKey: "baca") }
    }
}

/// Stand-in for `AABattery` while unarchiving.
final class ArchivedAABattery: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let value: AirPodsChargingHints.ArchivedBattery

    init(value: AirPodsChargingHints.ArchivedBattery) {
        self.value = value
    }

    required init?(coder: NSCoder) {
        // Inline numbers: decodeDouble / decodeInteger read them whether
        // they were archived as integers or reals.
        func double(_ key: String) -> Double? {
            coder.containsValue(forKey: key) ? coder.decodeDouble(forKey: key) : nil
        }
        func integer(_ key: String) -> Int? {
            coder.containsValue(forKey: key) ? coder.decodeInteger(forKey: key) : nil
        }
        value = AirPodsChargingHints.ArchivedBattery(
            level: double("btyl"),
            state: integer("aabs"),
            productID: integer("pid"),
            lastSeen: double("lstS")
        )
    }

    func encode(with coder: NSCoder) {
        if let level = value.level { coder.encode(level, forKey: "btyl") }
        if let state = value.state { coder.encode(state, forKey: "aabs") }
        if let productID = value.productID { coder.encode(productID, forKey: "pid") }
        if let lastSeen = value.lastSeen { coder.encode(lastSeen, forKey: "lstS") }
    }
}
