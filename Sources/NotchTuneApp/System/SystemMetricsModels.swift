import Foundation

// Plain values the System tab shows. The reader fills them from syscalls; the
// sampler keeps the latest of each (and short histories for the sparklines).

/// CPU time summed over every core, in scheduler ticks since boot. Load is
/// the busy share of the ticks between two readings.
struct CPUTicks: Sendable, Equatable {
    var user: UInt64
    var system: UInt64
    var idle: UInt64
    var nice: UInt64

    var busy: UInt64 { user &+ system &+ nice }
    var total: UInt64 { busy &+ idle }
}

/// How hard macOS is working to find memory (the kernel's own verdict,
/// `kern.memorystatus_vm_pressure_level`).
enum MemoryPressure: Int, Sendable, Equatable {
    case normal = 1
    case warning = 2
    case critical = 4

    /// The sysctl reports 1, 2 or 4; anything else (an older or odd kernel)
    /// reads as normal rather than alarming the user.
    init(sysctlLevel: Int) {
        self = MemoryPressure(rawValue: sysctlLevel) ?? .normal
    }
}

struct MemoryReading: Sendable, Equatable {
    var totalBytes: UInt64
    var usedBytes: UInt64
    var pressure: MemoryPressure
    /// Activity Monitor's split of `usedBytes`: app memory, wired (kernel,
    /// can't be paged out) and what the compressor holds.
    var appBytes: UInt64 = 0
    var wiredBytes: UInt64 = 0
    var compressedBytes: UInt64 = 0
    /// Swap on disk in use and allocated (`vm.swapusage`); nil if unreadable.
    var swapUsedBytes: UInt64?
    var swapTotalBytes: UInt64 = 0

    /// Each part's share of the whole RAM, for the stacked bar.
    var appFraction: Double { share(appBytes) }
    var wiredFraction: Double { share(wiredBytes) }
    var compressedFraction: Double { share(compressedBytes) }

    private func share(_ bytes: UInt64) -> Double {
        totalBytes == 0 ? 0 : min(1, Double(bytes) / Double(totalBytes))
    }

    var usedFraction: Double {
        totalBytes == 0 ? 0 : min(1, Double(usedBytes) / Double(totalBytes))
    }
}

/// Raw VM page counts from `host_statistics64`, kept separate so the "used"
/// sum (Activity Monitor's definition) can be tested with fixed numbers.
struct VMPageCounts: Sendable, Equatable {
    var pageSize: UInt64
    /// Anonymous memory apps own (`internal_page_count`).
    var `internal`: UInt64
    var purgeable: UInt64
    var wired: UInt64
    /// Pages held by the compressor (`compressor_page_count`).
    var compressed: UInt64
}

/// Bytes moved since boot over the counted interfaces (64-bit counters).
struct NetworkCounters: Sendable, Equatable {
    var bytesIn: UInt64
    var bytesOut: UInt64
}

/// Bytes per second each way, worked out between two `NetworkCounters`.
struct NetworkRates: Sendable, Equatable {
    var bytesInPerSecond: Double
    var bytesOutPerSecond: Double

    static let zero = NetworkRates(bytesInPerSecond: 0, bytesOutPerSecond: 0)
}

struct FanReading: Sendable, Equatable, Identifiable {
    var index: Int
    var rpm: Double
    var minRPM: Double
    var maxRPM: Double

    var id: Int { index }

    /// Where the fan sits between its own floor and ceiling, for the bar.
    var fraction: Double {
        guard maxRPM > minRPM else { return rpm > 0 ? 1 : 0 }
        return min(1, max(0, (rpm - minRPM) / (maxRPM - minRPM)))
    }
}

/// `ProcessInfo.ThermalState` as a plain Sendable value, shown when the
/// temperature itself can't be read.
enum ThermalPressure: Int, Sendable, Equatable {
    case nominal, fair, serious, critical

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }
}

struct ThermalReading: Sendable, Equatable {
    /// Average of the CPU core sensors; nil when none could be read.
    var cpuCelsius: Double?
    /// Which sensors the average came from (for the probe and tooltips).
    var sensorNames: [String]
    var fans: [FanReading]
    var thermalState: ThermalPressure
    /// Average of the GPU sensors; nil when the Mac doesn't expose any.
    var gpuCelsius: Double? = nil
}

/// The GPU's own counters from the IORegistry (`IOAccelerator`), readable
/// without privileges on Apple silicon and Intel alike.
struct GPUReading: Sendable, Equatable {
    /// 0...1, the busiest GPU's "Device Utilization %".
    var utilization: Double
    /// "Apple M5 Pro", "AMD Radeon Pro 5500M"…
    var name: String?
    var coreCount: Int?
    /// Memory the GPU has in use (unified memory on Apple silicon).
    var memoryInUseBytes: UInt64?
}

struct VolumeReading: Sendable, Equatable, Identifiable {
    var name: String
    var path: String
    var totalBytes: Int64
    var availableBytes: Int64
    var isStartupDisk: Bool
    /// Built into the Mac (the SD slot counts as internal too).
    var isInternal: Bool = true
    /// macOS reports it as ejectable or removable media.
    var isEjectable: Bool = false

    var id: String { path }
    var usedBytes: Int64 { max(0, totalBytes - availableBytes) }
    var usedFraction: Double {
        totalBytes <= 0 ? 0 : min(1, Double(usedBytes) / Double(totalBytes))
    }
}

struct BatteryReading: Sendable, Equatable {
    /// 0...100.
    var percent: Int
    var isCharging: Bool
    var isPluggedIn: Bool
    /// Minutes to empty (on battery) or to full (charging); nil while macOS
    /// is still estimating, or when there's nothing to count down.
    var minutesRemaining: Int?
    /// Wear and charger details, when the battery controller reports them.
    var health: BatteryHealth? = nil
}

enum NetworkInterfaceKind: String, Sendable, Equatable {
    case wifi
    case ethernet
    /// A VPN tunnel (`utun`, `ipsec`, `ppp`) routes the traffic.
    case vpn
    case other
}

struct NetworkDetails: Sendable, Equatable {
    /// BSD name of the primary interface ("en0"), nil when offline.
    var interfaceName: String?
    var kind: NetworkInterfaceKind
    var ipv4: String?
    var ipv6: String?
    var router: String?
    var dnsServers: [String]
    /// Wi-Fi signal in dBm, and the current transmit rate in Mbps; nil when
    /// not on Wi-Fi or macOS won't say.
    var rssi: Int?
    var transmitRateMbps: Double?

    static let offline = NetworkDetails(
        interfaceName: nil,
        kind: .other,
        ipv4: nil,
        ipv6: nil,
        router: nil,
        dnsServers: [],
        rssi: nil,
        transmitRateMbps: nil
    )

    /// What the public IP depends on: a change here means any address the
    /// user looked up may no longer be theirs.
    var publicIPIdentity: String {
        "\(interfaceName ?? "-")|\(ipv4 ?? "-")|\(ipv6 ?? "-")"
    }
}
