import Foundation
import NotchTuneFanKit

/// Reads keys from the System Management Controller through the AppleSMC
/// user client (no entitlement or permission needed to read). Used for fan
/// speeds everywhere and for the CPU temperature on Intel Macs. The raw
/// SMC calls live in `NotchTuneFanKit.IOKitSMC`, shared with the fan helper.
final class SMCReader: @unchecked Sendable {
    private let smc: IOKitSMC

    /// Nil when there's no AppleSMC service or it can't be opened.
    init?() {
        guard let smc = IOKitSMC() else { return nil }
        self.smc = smc
    }

    /// The key's value as a number, or nil when the key doesn't exist or
    /// its type isn't one `SystemMetricsMath.decodeSMC` understands.
    func value(_ key: String) -> Double? {
        guard let raw = read(key) else { return nil }
        return SystemMetricsMath.decodeSMC(type: raw.type, bytes: raw.bytes)
    }

    /// The key's raw bytes and four-character data type.
    func read(_ key: String) -> (type: String, bytes: [UInt8])? {
        guard let raw = try? smc.read(key) else { return nil }
        return (raw.info.type, raw.bytes)
    }

    // MARK: Fans

    /// Every fan's current, minimum and maximum speed. Fanless Macs (and
    /// Macs whose SMC hides the keys) give an empty list.
    func fans() -> [FanReading] {
        guard let count = value("FNum"), count >= 1 else { return [] }
        return (0..<min(Int(count), 8)).compactMap { index in
            guard let rpm = value("F\(index)Ac") else { return nil }
            return FanReading(
                index: index,
                rpm: max(0, rpm),
                minRPM: value("F\(index)Mn") ?? 0,
                maxRPM: value("F\(index)Mx") ?? 0
            )
        }
    }

    /// Intel's CPU proximity / die sensors; Apple Silicon reads its
    /// temperature from HID sensors instead.
    func intelCPUCelsius() -> Double? {
        for key in ["TC0P", "TC0D", "TC0E", "TC0F"] {
            if let value = value(key), SystemMetricsMath.isPlausibleCelsius(value) {
                return value
            }
        }
        return nil
    }
}
