import Foundation
import IOKit
import IOKit.ps

/// How worn the battery is and what's charging it. Read with the rest of the
/// battery every 30 s, from registry properties any user may read.
struct BatteryHealth: Sendable, Equatable {
    enum Condition: Sendable, Equatable {
        case normal
        /// macOS (or the battery controller) flags the battery for service.
        case serviceRecommended
    }

    /// Full-charge capacity as a share of the design capacity (0...100);
    /// nil when either figure is missing.
    var capacityPercent: Int?
    /// The two figures behind `capacityPercent`, in mAh.
    var fullChargeCapacity: Int?
    var designCapacity: Int?
    var cycleCount: Int?
    var condition: Condition
    /// The connected power adapter's rating, when it reports one.
    var adapterWatts: Int?
    /// Charge left right now, in mAh (the battery's own figure).
    var currentCapacity: Int? = nil
    /// The cycles the battery is rated for (1000 on recent MacBooks).
    var designCycleCount: Int? = nil
    /// The adapter's rated voltage and current (V, A).
    var adapterVolts: Double? = nil
    var adapterAmps: Double? = nil

    /// Builds the reading from the `AppleSmartBattery` registry entry's
    /// properties, the battery's IOPowerSources description and the power
    /// adapter's details (each may be empty). Nil when there's nothing to
    /// show at all.
    ///
    /// Capacity uses the nominal full-charge capacity when the controller
    /// reports it (Apple Silicon, closest to System Settings' figure), else
    /// the raw maximum; Intel controllers report `MaxCapacity` in mAh too,
    /// while Apple Silicon reports it as a percentage (100), so a value of
    /// 100 or less there is never taken for mAh.
    static func parse(
        smartBattery: [String: Any],
        powerSource: [String: Any] = [:],
        adapter: [String: Any] = [:]
    ) -> BatteryHealth? {
        let batteryData = smartBattery["BatteryData"] as? [String: Any] ?? [:]
        func integer(_ key: String) -> Int? {
            let raw = smartBattery[key] ?? batteryData[key]
            if let number = raw as? NSNumber { return number.intValue }
            return raw as? Int
        }
        let design = integer("DesignCapacity").flatMap { $0 > 0 ? $0 : nil }
        let legacyMax = integer("MaxCapacity").flatMap { $0 > 100 ? $0 : nil }
        let full = [integer("NominalChargeCapacity"), integer("AppleRawMaxCapacity"), legacyMax]
            .compactMap { $0 }
            .first { $0 > 0 }
        var percent: Int?
        if let design, let full {
            percent = min(100, max(0, Int((Double(full) / Double(design) * 100).rounded())))
        }
        let cycles = integer("CycleCount").flatMap { $0 >= 0 ? $0 : nil }

        var condition = Condition.normal
        if let failure = integer("PermanentFailureStatus"), failure != 0 { condition = .serviceRecommended }
        if let health = powerSource[kIOPSBatteryHealthKey] as? String, health == kIOPSPoorValue {
            condition = .serviceRecommended
        }
        if let flagged = powerSource[kIOPSBatteryHealthConditionKey] as? String, !flagged.isEmpty {
            condition = .serviceRecommended
        }

        let wattsRaw = adapter[kIOPSPowerAdapterWattsKey]
        let watts = ((wattsRaw as? NSNumber)?.intValue ?? wattsRaw as? Int).flatMap { $0 > 0 ? $0 : nil }
        func adapterNumber(_ key: String) -> Double? {
            let raw = adapter[key]
            return ((raw as? NSNumber)?.doubleValue ?? (raw as? Int).map(Double.init)).flatMap { $0 > 0 ? $0 / 1000 : nil }
        }
        // Apple Silicon's `CurrentCapacity` is a percentage; Intel's is mAh.
        let current = (integer("AppleRawCurrentCapacity") ?? (legacyMax == nil ? nil : integer("CurrentCapacity")))
            .flatMap { $0 > 0 ? $0 : nil }
        let ratedCycles = integer("DesignCycleCount9C").flatMap { $0 > 0 ? $0 : nil }

        guard percent != nil || cycles != nil || watts != nil || condition != .normal else { return nil }
        return BatteryHealth(
            capacityPercent: percent,
            fullChargeCapacity: full,
            designCapacity: design,
            cycleCount: cycles,
            condition: condition,
            adapterWatts: watts,
            currentCapacity: current,
            designCycleCount: ratedCycles,
            adapterVolts: adapterNumber("AdapterVoltage"),
            adapterAmps: adapterNumber(kIOPSPowerAdapterCurrentKey)
        )
    }

    /// The registry properties `parse` uses, fetched one by one so the
    /// entry's large blobs (charge tables, telemetry) are never copied.
    static func readSmartBatteryProperties() -> [String: Any] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return [:] }
        defer { IOObjectRelease(service) }
        let keys = [
            "CycleCount", "DesignCapacity", "NominalChargeCapacity", "AppleRawMaxCapacity",
            "MaxCapacity", "PermanentFailureStatus", "AppleRawCurrentCapacity", "CurrentCapacity",
            "DesignCycleCount9C",
        ]
        var properties: [String: Any] = [:]
        for key in keys {
            if let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() {
                properties[key] = value
            }
        }
        // Apple Silicon keeps the capacities in this sub-dictionary only.
        if properties["DesignCapacity"] == nil || properties["NominalChargeCapacity"] == nil
            || properties["AppleRawCurrentCapacity"] == nil,
           let data = IORegistryEntryCreateCFProperty(service, "BatteryData" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any] {
            properties["BatteryData"] = data.filter { [
                "DesignCapacity", "NominalChargeCapacity", "AppleRawMaxCapacity", "AppleRawCurrentCapacity",
            ].contains($0.key) }
        }
        return properties
    }

    /// The external adapter's details (empty on battery power).
    static func readAdapterDetails() -> [String: Any] {
        IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] ?? [:]
    }
}
