import Foundation

/// Every calculation behind the System tab, as pure functions so each can be
/// tested with fixed numbers (the reader only gathers raw values).
enum SystemMetricsMath {
    // MARK: CPU

    /// Busy share (0...1) of the ticks between two readings. Nil when no
    /// time passed or a counter went backwards (a wrapped or reset counter
    /// must not show as a spike).
    static func cpuLoad(previous: CPUTicks, current: CPUTicks) -> Double? {
        guard current.total >= previous.total, current.busy >= previous.busy,
              current.idle >= previous.idle else { return nil }
        let total = current.total - previous.total
        guard total > 0 else { return nil }
        let busy = current.busy - previous.busy
        return min(1, max(0, Double(busy) / Double(total)))
    }

    // MARK: Memory

    /// "Used" the way Activity Monitor counts it: app memory (anonymous
    /// pages minus purgeable) plus wired plus compressed. File cache isn't
    /// counted: macOS hands it back the moment anything needs it.
    static func memoryUsedBytes(_ pages: VMPageCounts, totalBytes: UInt64) -> UInt64 {
        let appPages = pages.internal.subtractingClamped(pages.purgeable)
        let usedPages = appPages + pages.wired + pages.compressed
        return min(totalBytes, usedPages * pages.pageSize)
    }

    /// App, wired and compressed bytes, which add up to `memoryUsedBytes`.
    static func memoryBreakdown(_ pages: VMPageCounts) -> (app: UInt64, wired: UInt64, compressed: UInt64) {
        (
            pages.internal.subtractingClamped(pages.purgeable) * pages.pageSize,
            pages.wired * pages.pageSize,
            pages.compressed * pages.pageSize
        )
    }

    // MARK: Network

    /// Bytes per second each way between two counter readings `seconds`
    /// apart. A counter that went backwards (an interface reset or went
    /// away) counts as zero for that direction instead of a huge spike.
    static func networkRates(previous: NetworkCounters, current: NetworkCounters, seconds: Double) -> NetworkRates {
        guard seconds > 0 else { return .zero }
        func rate(_ old: UInt64, _ new: UInt64) -> Double {
            new >= old ? Double(new - old) / seconds : 0
        }
        return NetworkRates(
            bytesInPerSecond: rate(previous.bytesIn, current.bytesIn),
            bytesOutPerSecond: rate(previous.bytesOut, current.bytesOut)
        )
    }

    /// Interfaces whose traffic counts towards throughput: real links only.
    /// VPN tunnels and virtual machines (`vmenet`, `feth`) would count it
    /// twice, and AirDrop/Wi-Fi Aware (`awdl`, `llw`) and bridges carry
    /// nothing the user means by "my network".
    static func countsTowardsThroughput(name: String, isUp: Bool, isLoopback: Bool) -> Bool {
        guard isUp, !isLoopback, !isTunnelInterface(name) else { return false }
        let excluded = ["lo", "awdl", "llw", "bridge", "gif", "stf", "anpi", "ap", "vmenet", "feth"]
        return !excluded.contains { name.hasPrefix($0) }
    }

    /// VPN tunnels by BSD name: their traffic also crosses a physical link.
    static func isTunnelInterface(_ name: String) -> Bool {
        ["utun", "ipsec", "ppp", "tun", "tap"].contains { name.hasPrefix($0) }
    }

    /// A mounted volume on this Mac that Finder shows, by its `statfs` flags.
    static func isLocalUserVolume(mountFlags: UInt32) -> Bool {
        mountFlags & UInt32(MNT_LOCAL) != 0 && mountFlags & UInt32(MNT_DONTBROWSE) == 0
    }

    /// The IPv6 address worth showing: a global one, else a unique-local
    /// one; link-local (`fe80::`, only valid on the wire) never.
    static func preferredIPv6(_ candidates: [String]) -> String? {
        let usable = candidates
            .map { $0.split(separator: "%").first.map(String.init) ?? $0 }
            .filter { !$0.lowercased().hasPrefix("fe80") && $0 != "::1" }
        let isUniqueLocal: (String) -> Bool = { address in
            let lower = address.lowercased()
            return lower.hasPrefix("fc") || lower.hasPrefix("fd")
        }
        return usable.first { !isUniqueLocal($0) } ?? usable.first
    }

    // MARK: Temperature

    /// Which HID temperature sensors measure the CPU die, by product name.
    /// M1/M2 name them "pACC MTR Temp Sensor…" / "eACC MTR Temp Sensor…"
    /// (performance / efficiency clusters); M3 and later "PMU tdie…".
    /// Battery, NAND, GPU and skin sensors are left out.
    static func isCPUDieSensor(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.hasPrefix("pacc mtr temp") || lower.hasPrefix("eacc mtr temp") { return true }
        if lower.hasPrefix("pmu tdie") { return true }
        return false
    }

    /// Average of the CPU die sensors among `readings`, ignoring values a
    /// working sensor can't produce (unplugged sensors read 0 or -127).
    static func cpuTemperature(from readings: [(name: String, celsius: Double)]) -> (celsius: Double, sensors: [String])? {
        let picked = readings.filter { isCPUDieSensor($0.name) && isPlausibleCelsius($0.celsius) }
        guard !picked.isEmpty else { return nil }
        let mean = picked.map(\.celsius).reduce(0, +) / Double(picked.count)
        // Each die sensor is listed once per PMU, so names repeat.
        return (mean, Set(picked.map(\.name)).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    static func isPlausibleCelsius(_ value: Double) -> Bool {
        value.isFinite && value > 1 && value < 150
    }

    // MARK: SMC

    /// Decodes an SMC value by its four-character data type. Intel Macs
    /// report fans as `fpe2` (unsigned 14.2 fixed point) and temperatures as
    /// `sp78` (signed 7.8); Apple Silicon uses little-endian `flt ` floats.
    static func decodeSMC(type: String, bytes: [UInt8]) -> Double? {
        func bigEndian16() -> UInt16? {
            guard bytes.count >= 2 else { return nil }
            return UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        }
        switch type {
        case "fpe2":
            return bigEndian16().map { Double($0) / 4 }
        case "sp78":
            return bigEndian16().map { Double(Int16(bitPattern: $0)) / 256 }
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil
        case "ui8 ":
            return bytes.first.map { Double($0) }
        case "ui16":
            return bigEndian16().map { Double($0) }
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            return Double(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        default:
            return nil
        }
    }

    /// A four-character SMC key ("F0Ac") as the 32-bit code the SMC expects.
    static func fourCharCode(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// The reverse, for data types the SMC hands back.
    static func fourCharString(_ code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> UInt32($0)) }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Battery

    /// Minutes from IOPowerSources' time field: -1 means "still
    /// estimating", 0 means nothing to count down.
    static func batteryMinutes(_ raw: Int?) -> Int? {
        guard let raw, raw > 0 else { return nil }
        return raw
    }
}

/// Short, fixed-width-friendly strings for the System tab.
enum SystemMetricsFormat {
    /// "1.2 MB/s", "640 KB/s", "0 B/s" (decimal units, like Activity Monitor).
    static func rate(_ bytesPerSecond: Double) -> String {
        bytes(bytesPerSecond, fractionAboveKilo: true) + "/s"
    }

    /// "512 GB", "1.5 TB", "980 MB".
    static func bytes(_ value: Double, fractionAboveKilo: Bool = true) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var amount = max(0, value)
        var unit = 0
        while amount >= 1000, unit < units.count - 1 {
            amount /= 1000
            unit += 1
        }
        if unit == 0 { return "\(Int(amount.rounded())) B" }
        // One decimal below 10 (1.2 MB) or for MB and up (12.4 GB); whole
        // numbers otherwise (640 KB).
        let showsFraction = fractionAboveKilo && (amount < 10 || unit >= 3) && amount < 100
        if showsFraction {
            return String(format: "%.1f %@", amount, units[unit])
        }
        return "\(Int(amount.rounded())) \(units[unit])"
    }

    static func bytes(_ value: UInt64) -> String { bytes(Double(value)) }
    static func bytes(_ value: Int64) -> String { bytes(Double(max(0, value))) }

    /// Memory in binary GB, the way macOS sells it ("12.4 / 24 GB").
    static func gigabytes(_ value: UInt64) -> String {
        let gb = Double(value) / 1_073_741_824
        return gb >= 100 || gb == gb.rounded() ? "\(Int(gb.rounded()))" : String(format: "%.1f", gb)
    }

    /// "3d 4h", "5h 12m", "14m" (at least "1m").
    static func uptime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(max(1, minutes))m"
    }

    /// "52°C", or an em dash when unknown.
    static func celsius(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(Int(value.rounded()))°C"
    }

    /// "4.1 W" under 10 W, "84 W" from there.
    static func watts(_ value: Double) -> String {
        let watts = max(0, value)
        return watts < 9.95 ? String(format: "%.1f W", watts) : "\(Int(watts.rounded())) W"
    }

    /// "2,140 rpm" (grouped, whole).
    static func rpm(_ value: Double) -> String {
        "\(Int(max(0, value).rounded()).formatted(.number.grouping(.automatic))) rpm"
    }

    /// "37%".
    static func percent(_ fraction: Double) -> String {
        "\(Int((min(1, max(0, fraction)) * 100).rounded()))%"
    }

    /// "1:28" (hours:minutes) for time left on the battery.
    /// "1h 16m", "45m", "3h": a span of time that can't be read as a clock.
    static func duration(_ minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    /// "866 Mbps", "1.2 Gbps".
    static func linkRate(_ mbps: Double) -> String {
        mbps >= 1000 ? String(format: "%.1f Gbps", mbps / 1000) : "\(Int(mbps.rounded())) Mbps"
    }
}

// MARK: - Value or percentage

/// Each widget's figures in the style the user picked
/// (`VitalsFigureStyle`). A value only shows when there is a real one to
/// show; otherwise the figure falls back to the percentage it always was.
extension SystemMetricsFormat {
    /// CPU: "37%", or the cores busy out of the cores there are
    /// ("5.2 / 14 cores"): the load is busy ticks over every core's ticks,
    /// so load × cores is the cores' worth of work being done.
    static func cpu(load: Double, cores: Int, style: VitalsFigureStyle) -> String {
        guard style == .value, cores > 0 else { return percent(load) }
        let busy = min(1, max(0, load)) * Double(cores)
        return String(format: "%.1f / %d cores", busy, cores)
    }

    /// Memory: "11.8 / 24 GB", or "49%" of the RAM.
    static func memory(_ memory: MemoryReading, style: VitalsFigureStyle) -> String {
        switch style {
        case .value: "\(gigabytes(memory.usedBytes)) / \(gigabytes(memory.totalBytes)) GB"
        case .percent: percent(memory.usedFraction)
        }
    }

    /// One part of the memory (App, Wired, Compressed): "7.9" (GB, the
    /// unit is the headline's), or "33%" of the RAM.
    static func memoryPart(_ bytes: UInt64, of memory: MemoryReading, style: VitalsFigureStyle) -> String {
        switch style {
        case .value: gigabytes(bytes)
        case .percent: percent(memory.totalBytes == 0 ? 0 : Double(bytes) / Double(memory.totalBytes))
        }
    }

    /// A fan: "2,894 rpm", or its share of its own top speed ("37%"). A fan
    /// that doesn't report a top speed keeps its rpm.
    static func fan(_ fan: FanReading, style: VitalsFigureStyle) -> String {
        guard style == .percent, fan.maxRPM > 0 else { return rpm(fan.rpm) }
        return percent(fan.rpm / fan.maxRPM)
    }

    /// The battery: "61%", or the charge left out of a full charge as the
    /// battery itself counts it ("3,565 / 5,844 mAh"). Batteries that don't
    /// report both figures keep the percentage.
    static func battery(_ battery: BatteryReading, style: VitalsFigureStyle) -> String {
        guard style == .value, let mAh = batteryCharge(battery) else { return "\(battery.percent)%" }
        return "\(grouped(mAh.current)) / \(grouped(mAh.full)) mAh"
    }

    /// Charge left and full charge in mAh, when the battery reports both.
    static func batteryCharge(_ battery: BatteryReading) -> (current: Int, full: Int)? {
        guard let current = battery.health?.currentCapacity, let full = battery.health?.fullChargeCapacity,
              full > 0, current >= 0 else { return nil }
        return (min(current, full), full)
    }

    /// A volume's figure, without its word: free space ("415 GB", said
    /// as free) or the share used ("58%", said as used).
    static func volume(_ volume: VolumeReading, style: VitalsFigureStyle) -> String {
        switch style {
        case .value: bytes(volume.availableBytes)
        case .percent: percent(volume.usedFraction)
        }
    }

    private static func grouped(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic))
    }
}

private extension UInt64 {
    func subtractingClamped(_ other: UInt64) -> UInt64 {
        self >= other ? self - other : 0
    }
}
