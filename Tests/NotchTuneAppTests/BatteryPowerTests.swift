import Foundation
import Testing
@testable import NotchTuneApp

struct BatteryPowerTests {
    /// This M5 Pro's registry, charging on a 100 W adapter.
    @Test
    func appleSiliconReportsInputLoadAndTheBatterysShare() throws {
        let power = try #require(BatteryPower.parse(
            smartBattery: [
                "PowerTelemetryData": ["SystemPowerIn": 83_730, "SystemLoad": 78_674] as [String: Any],
                "Voltage": 12_701,
                "Amperage": 326,
            ],
            batterySensors: [31.4, 31.0, 31.4, 30.0, 31.4, 30.3]
        ))
        #expect(abs((power.inputWatts ?? 0) - 83.73) < 0.01)
        #expect(abs((power.systemWatts ?? 0) - 78.674) < 0.01)
        #expect(abs((power.batteryWatts ?? 0) - 4.14) < 0.01)
        #expect(abs((power.celsius ?? 0) - 30.92) < 0.01)
    }

    @Test
    func onBatteryTheLoadIsWhatTheBatteryGives() throws {
        // A negative current stored in an unsigned 64-bit field (Intel).
        let amperage = NSNumber(value: UInt64(bitPattern: -1_500))
        let power = try #require(BatteryPower.parse(smartBattery: [
            "Voltage": 12_000,
            "Amperage": amperage,
            "Temperature": 3_050,
        ]))
        #expect(power.inputWatts == nil)
        #expect(abs((power.batteryWatts ?? 0) + 18) < 0.01)
        #expect(abs((power.systemWatts ?? 0) - 18) < 0.01)
        #expect(power.celsius == 30.5)
    }

    /// Stats-style figures: the battery's voltage and signed current, and
    /// what the adapter is delivering (live, from the telemetry).
    @Test
    func currentVoltageAndAdapterFiguresAreRead() throws {
        let charging = try #require(BatteryPower.parse(smartBattery: [
            "PowerTelemetryData": ["SystemPowerIn": 73_334, "SystemLoad": 23_195,
                                   "SystemVoltageIn": 19_339, "SystemCurrentIn": 3_792] as [String: Any],
            "Voltage": 12_511,
            "Amperage": 3_986,
        ]))
        #expect(charging.milliamps == 3_986)
        #expect(abs((charging.volts ?? 0) - 12.511) < 0.001)
        #expect(abs((charging.inputVolts ?? 0) - 19.339) < 0.001)
        #expect(abs((charging.inputAmps ?? 0) - 3.792) < 0.001)

        let draining = try #require(BatteryPower.parse(smartBattery: [
            "Voltage": 12_000,
            "Amperage": NSNumber(value: UInt64(bitPattern: -973)),
        ]))
        #expect(draining.milliamps == -973)
        #expect(draining.inputVolts == nil && draining.inputAmps == nil)
        #expect(SystemBatteryDetails.milliamps(-973) == "−973 mA")
        #expect(SystemBatteryDetails.milliamps(3_986) == "+3,986 mA")
        #expect(SystemBatteryDetails.volts(12.511) == "12.51 V")
        #expect(SystemBatteryDetails.adapterVolts(19.339) + " · " + SystemBatteryDetails.amps(3.792) == "19 V · 3.8 A")
    }

    @Test
    func nothingToReadIsNil() {
        #expect(BatteryPower.parse(smartBattery: [:]) == nil)
        #expect(BatteryPower.parse(smartBattery: ["Voltage": 0], batterySensors: [-40]) == nil)
    }

    @Test
    func wattsReadLikeTheMenuBar() {
        #expect(SystemMetricsFormat.watts(4.14) == "4.1 W")
        #expect(SystemMetricsFormat.watts(83.73) == "84 W")
        #expect(SystemMetricsFormat.watts(-2) == "0.0 W")
    }

    @Test
    func theBatteryTileAsksForPower() {
        #expect(VitalsWidget.battery.demand.contains(.batteryPower))
        #expect(BatteryPower.isBatterySensor("gas gauge battery"))
        #expect(!BatteryPower.isBatterySensor("PMU tdie1"))
    }

    /// The real reader on this Mac, read-only. Skipped where there's no battery.
    @Test
    func theLiveReadingIsPlausible() throws {
        guard let power = SystemMetricsReader().readBatteryPower() else { return }
        if let celsius = power.celsius { #expect(celsius > 5 && celsius < 70) }
        if let system = power.systemWatts { #expect(system > 0 && system < 400) }
        print("battery power:", power)
    }
}
