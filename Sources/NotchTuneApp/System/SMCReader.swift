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

    // MARK: Apple silicon temperatures

    /// Temperature keys by their first two letters, read once. On Apple
    /// silicon `Tp`/`Te` are the CPU cores (performance / efficiency) and
    /// `Tg` the GPU: checked on an M5 Pro by loading each in turn, where
    /// `Tg` rose ~20 °C under GPU load and `Tp` led under CPU load.
    private lazy var temperatureKeys: [String: [String]] = {
        var groups: [String: [String]] = [:]
        for key in smc.allKeys() where key.hasPrefix("T") && key.count == 4 {
            groups[String(key.prefix(2)), default: []].append(key)
        }
        return groups
    }()
    private let keysLock = NSLock()

    /// Mean of the plausible readings among the keys starting with any of
    /// `prefixes`, with how many sensors it averaged.
    func averageCelsius(prefixes: [String]) -> (celsius: Double, count: Int)? {
        keysLock.lock()
        let keys = prefixes.flatMap { temperatureKeys[$0] ?? [] }
        keysLock.unlock()
        let values = keys.compactMap { value($0) }.filter(SystemMetricsMath.isPlausibleCelsius)
        guard !values.isEmpty else { return nil }
        return (values.reduce(0, +) / Double(values.count), values.count)
    }

    /// The CPU cores' average on Apple silicon.
    func appleCPUCelsius() -> (celsius: Double, count: Int)? {
        averageCelsius(prefixes: ["Tp", "Te"])
    }

    /// The GPU's average on Apple silicon; on Intel the GPU proximity /
    /// die keys (integrated or discrete).
    func gpuCelsius() -> Double? {
        #if arch(arm64)
        return averageCelsius(prefixes: ["Tg"])?.celsius
        #else
        for key in ["TG0D", "TG0P", "TGDD", "TCGC"] {
            if let value = value(key), SystemMetricsMath.isPlausibleCelsius(value) { return value }
        }
        return nil
        #endif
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
