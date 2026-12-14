import Foundation
import IOKit

/// Where the power is going right now: in from the charger, into the Mac,
/// and in or out of the battery, plus the battery's temperature. Read every
/// two seconds while the Battery tile is on screen.
struct BatteryPower: Sendable, Equatable {
    /// From the wall into the Mac; nil on battery power.
    var inputWatts: Double?
    /// What the whole Mac is drawing.
    var systemWatts: Double?
    /// Into the battery (positive, charging) or out of it (negative).
    var batteryWatts: Double?
    var celsius: Double?
    /// The battery's terminal voltage.
    var volts: Double? = nil
    /// Current into (positive) or out of (negative) the battery, in mA.
    var milliamps: Int? = nil
    /// What the adapter is delivering right now (Apple Silicon telemetry).
    var inputVolts: Double? = nil
    var inputAmps: Double? = nil

    /// From the `AppleSmartBattery` registry entry's properties and the
    /// battery's HID temperature sensors (`gas gauge battery`, Apple
    /// Silicon). Nil when none of it is there.
    ///
    /// Apple Silicon reports the adapter's input and the system's load in
    /// `PowerTelemetryData` (mW). Elsewhere the load is worked out from the
    /// battery's own voltage and current while it discharges. The registry's
    /// `Temperature` (0.01 °C) covers Macs without the HID sensors.
    static func parse(smartBattery: [String: Any], batterySensors: [Double] = []) -> BatteryPower? {
        func number(_ raw: Any?) -> Int64? {
            (raw as? NSNumber)?.int64Value ?? (raw as? Int).map(Int64.init)
        }
        let telemetry = smartBattery["PowerTelemetryData"] as? [String: Any] ?? [:]
        let input = number(telemetry["SystemPowerIn"]).flatMap { $0 > 0 ? Double($0) / 1000 : nil }
        var system = number(telemetry["SystemLoad"]).flatMap { $0 > 0 ? Double($0) / 1000 : nil }

        // Amperage is signed (negative while discharging), stored in an
        // unsigned field on some Macs: the 64-bit view brings the sign back.
        var battery: Double?
        let millivolts = number(smartBattery["Voltage"]).flatMap { $0 > 0 ? $0 : nil }
        let milliamps = number(smartBattery["Amperage"])
        if let millivolts = number(smartBattery["Voltage"]), millivolts > 0,
           let milliamps = number(smartBattery["Amperage"]) {
            battery = Double(millivolts) * Double(milliamps) / 1_000_000
        }
        if system == nil, input == nil, let battery, battery < 0 {
            system = -battery
        }

        let sensors = batterySensors.filter(SystemMetricsMath.isPlausibleCelsius)
        var celsius: Double? = sensors.isEmpty ? nil : sensors.reduce(0, +) / Double(sensors.count)
        if celsius == nil {
            for key in ["Temperature", "VirtualTemperature"] {
                if let centi = number(smartBattery[key]), centi > 0 {
                    let value = Double(centi) / 100
                    if SystemMetricsMath.isPlausibleCelsius(value) { celsius = value; break }
                }
            }
        }

        let inputVolts = number(telemetry["SystemVoltageIn"]).flatMap { $0 > 0 ? Double($0) / 1000 : nil }
        let inputAmps = number(telemetry["SystemCurrentIn"]).flatMap { $0 > 0 ? Double($0) / 1000 : nil }

        guard input != nil || system != nil || battery != nil || celsius != nil || millivolts != nil else { return nil }
        return BatteryPower(
            inputWatts: input,
            systemWatts: system,
            batteryWatts: battery,
            celsius: celsius,
            volts: millivolts.map { Double($0) / 1000 },
            milliamps: milliamps.map { Int(clamping: $0) },
            inputVolts: input == nil ? nil : inputVolts,
            inputAmps: input == nil ? nil : inputAmps
        )
    }

    /// Just the properties `parse` uses, one by one (the entry's charge
    /// tables are never copied).
    static func readSmartBatteryProperties() -> [String: Any] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return [:] }
        defer { IOObjectRelease(service) }
        var properties: [String: Any] = [:]
        for key in ["PowerTelemetryData", "Voltage", "Amperage", "Temperature", "VirtualTemperature"] {
            if let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() {
                properties[key] = value
            }
        }
        return properties
    }

    /// The battery's own HID temperature sensors' product name.
    static func isBatterySensor(_ name: String) -> Bool {
        name.lowercased().hasPrefix("gas gauge battery")
    }
}
