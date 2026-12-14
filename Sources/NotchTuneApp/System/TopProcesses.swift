import AppKit
import Darwin

/// Which Vitals tile is showing its detail face instead of its graph.
enum VitalsFocus: Sendable, Equatable {
    case cpu
    case memory
    case battery

    /// The process ranking this face lists, if any.
    var processKind: TopProcessKind? {
        switch self {
        case .cpu: .cpu
        case .memory: .memory
        case .battery: nil
        }
    }
}

enum BatteryDetailPage: Sendable, Equatable {
    /// Health, cycles, charge and temperature.
    case battery
    /// Current, voltage, power and the adapter.
    case power
}

enum TopProcessKind: Sendable, Equatable {
    case cpu
    case memory
}

/// One process's running totals, from `proc_pid_rusage`.
struct ProcessUsageSample: Sendable, Equatable {
    var pid: pid_t
    /// User plus system CPU time since launch.
    var cpuNanoseconds: UInt64
    /// What Activity Monitor calls the process's "Memory".
    var footprintBytes: UInt64
}

/// Every readable process at one moment.
struct ProcessUsageSnapshot: Sendable, Equatable {
    var samples: [ProcessUsageSample]
    /// Monotonic nanoseconds when the snapshot was taken.
    var takenAt: UInt64
}

/// A process and the number it ranked by: share of one core for CPU (1 is
/// one full core, as Activity Monitor counts), bytes for memory.
struct RankedProcess: Sendable, Equatable {
    var pid: pid_t
    var value: Double
}

/// The ranking, kept pure so it can be tested with fixed numbers.
enum TopProcessesMath {
    /// The busiest processes between two snapshots, by CPU time used over
    /// the wall time between them. A process needs a figure in both (a new
    /// one has no baseline yet); a total that went backwards means the pid
    /// was reused, and is skipped rather than shown as a spike. Idle
    /// processes are left out.
    static func rankByCPU(previous: ProcessUsageSnapshot, current: ProcessUsageSnapshot, limit: Int) -> [RankedProcess] {
        guard current.takenAt > previous.takenAt, limit > 0 else { return [] }
        let elapsed = Double(current.takenAt - previous.takenAt)
        var before: [pid_t: UInt64] = [:]
        for sample in previous.samples { before[sample.pid] = sample.cpuNanoseconds }
        let ranked = current.samples.compactMap { sample -> RankedProcess? in
            guard let old = before[sample.pid], sample.cpuNanoseconds > old else { return nil }
            return RankedProcess(pid: sample.pid, value: Double(sample.cpuNanoseconds - old) / elapsed)
        }
        return top(ranked, limit: limit)
    }

    /// The largest processes by memory footprint.
    static func rankByMemory(_ snapshot: ProcessUsageSnapshot, limit: Int) -> [RankedProcess] {
        guard limit > 0 else { return [] }
        let ranked = snapshot.samples
            .filter { $0.footprintBytes > 0 }
            .map { RankedProcess(pid: $0.pid, value: Double($0.footprintBytes)) }
        return top(ranked, limit: limit)
    }

    /// Highest first; equal values in pid order, so rows don't swap places
    /// between refreshes.
    private static func top(_ ranked: [RankedProcess], limit: Int) -> [RankedProcess] {
        Array(ranked.sorted { $0.value == $1.value ? $0.pid < $1.pid : $0.value > $1.value }.prefix(limit))
    }

    /// The outermost `.app` bundle an executable lives in ("Google Chrome
    /// Helper" lives inside Google Chrome.app), for its icon. Nil for a bare
    /// command-line tool.
    static func enclosingAppBundle(ofExecutable path: String) -> String? {
        var components: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: false) {
            components.append(component)
            if component.hasSuffix(".app") {
                return components.joined(separator: "/")
            }
        }
        return nil
    }

    /// "38%" past ten percent, "4.2%" below; Activity Monitor's scale
    /// (one full core is 100%, so a busy app can pass it).
    static func cpuText(_ coreShare: Double) -> String {
        let percent = max(0, coreShare * 100)
        return percent >= 10 ? "\(Int(percent.rounded()))%" : String(format: "%.1f%%", percent)
    }

    /// Footprint in binary units, as Activity Monitor shows it: "812 MB",
    /// "1.4 GB".
    static func memoryText(_ bytes: Double) -> String {
        let megabytes = max(0, bytes) / 1_048_576
        if megabytes < 1_000 { return "\(Int(megabytes.rounded())) MB" }
        return String(format: "%.1f GB", megabytes / 1_024)
    }
}

/// Where process figures come from; tests swap in a fake.
protocol ProcessUsageReading: Sendable {
    func snapshot() -> ProcessUsageSnapshot
    func executablePath(pid: pid_t) -> String?
}

/// Reads with libproc. Without privileges only the user's own processes
/// can be read (system daemons are skipped), which is what the list is for:
/// finding the app that's eating the Mac.
struct LibprocUsageReader: ProcessUsageReading {
    /// `ri_user_time`/`ri_system_time` are in Mach ticks (24 MHz on Apple
    /// Silicon, nanoseconds on Intel).
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(max(1, info.numer)), UInt64(max(1, info.denom)))
    }()

    func snapshot() -> ProcessUsageSnapshot {
        let takenAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return ProcessUsageSnapshot(samples: [], takenAt: takenAt) }
        // Room for processes started between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        var samples: [ProcessUsageSample] = []
        samples.reserveCapacity(Int(max(0, filled)))
        let timebase = Self.timebase
        for pid in pids.prefix(Int(max(0, filled))) where pid > 0 {
            var info = rusage_info_v2()
            let status = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            guard status == 0 else { continue }
            let ticks = info.ri_user_time &+ info.ri_system_time
            samples.append(ProcessUsageSample(
                pid: pid,
                cpuNanoseconds: ticks.multipliedReportingOverflow(by: timebase.numer).partialValue / timebase.denom,
                footprintBytes: info.ri_phys_footprint
            ))
        }
        return ProcessUsageSnapshot(samples: samples, takenAt: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
    }

    func executablePath(pid: pid_t) -> String? {
        NativeProcessInspector.executablePath(pid: pid)
    }
}

/// Backs the Vitals tiles' detail faces: which tile is flipped, and while a
/// process list shows (and the notch is open on the tab), the top three
/// processes, refreshed every 2 s. Nothing runs while no list is shown.
@MainActor
@Observable
final class TopProcessesMonitor {
    struct Row: Identifiable {
        var pid: pid_t
        var name: String
        var valueText: String
        var icon: NSImage?

        var id: pid_t { pid }
    }

    static let rowLimit = 3

    /// The flipped tile, if any.
    var focus: VitalsFocus?
    /// The battery tile's back has two pages (battery, then power): a
    /// click moves on to the next, and the last one flips the tile back.
    var batteryPage: BatteryDetailPage = .battery
    /// A wide battery tile lays both pages side by side, so a click on
    /// its back flips straight to the face. Set by the view.
    var batteryShowsBothPages = false
    private(set) var rows: [Row] = []
    /// What `rows` were ranked by (rows from the other list never show).
    private(set) var rowsKind: TopProcessKind?

    @ObservationIgnored private let reader: any ProcessUsageReading
    @ObservationIgnored private let refreshInterval: Duration
    @ObservationIgnored private var iconCache: [String: NSImage] = [:]

    init(reader: any ProcessUsageReading = LibprocUsageReader(), refreshInterval: Duration = .seconds(2)) {
        self.reader = reader
        self.refreshInterval = refreshInterval
    }

    func toggle(_ focus: VitalsFocus) {
        if focus == .battery, self.focus == .battery, batteryPage == .battery, !batteryShowsBothPages {
            batteryPage = .power
            return
        }
        batteryPage = .battery
        self.focus = self.focus == focus ? nil : focus
    }

    /// Flips any tile back to its face.
    func hide() {
        focus = nil
        batteryPage = .battery
    }

    /// Rows for `kind`, or nil while the first figures are being measured.
    func rows(for kind: TopProcessKind) -> [Row]? {
        rowsKind == kind ? rows : nil
    }

    /// Samples until cancelled (the view runs this in a task tied to the
    /// focus and the notch being open). CPU needs two snapshots, so the
    /// first figures come after half a second.
    func run(_ kind: TopProcessKind) async {
        // Rows from an earlier showing could be minutes old.
        rows = []
        rowsKind = nil
        let reader = reader
        var previous: ProcessUsageSnapshot?
        while !Task.isCancelled {
            let snapshot = await Task.detached(priority: .utility) { reader.snapshot() }.value
            guard !Task.isCancelled else { break }
            let ranked: [RankedProcess]? = switch kind {
            case .cpu: previous.map { TopProcessesMath.rankByCPU(previous: $0, current: snapshot, limit: Self.rowLimit) }
            case .memory: TopProcessesMath.rankByMemory(snapshot, limit: Self.rowLimit)
            }
            previous = snapshot
            if let ranked { publish(ranked, kind: kind) }
            try? await Task.sleep(for: ranked == nil ? .milliseconds(500) : refreshInterval)
        }
        iconCache.removeAll()
    }

    private func publish(_ ranked: [RankedProcess], kind: TopProcessKind) {
        rows = ranked.map { process in
            let identity = describe(process.pid)
            return Row(
                pid: process.pid,
                name: identity.name,
                valueText: kind == .cpu
                    ? TopProcessesMath.cpuText(process.value)
                    : TopProcessesMath.memoryText(process.value),
                icon: identity.icon
            )
        }
        rowsKind = kind
    }

    /// An app's own name and icon; for a helper or tool, its executable's
    /// name with the icon of the app bundle it ships in (if any).
    private func describe(_ pid: pid_t) -> (name: String, icon: NSImage?) {
        let path = reader.executablePath(pid: pid)
        if let app = NSRunningApplication(processIdentifier: pid), app.bundleURL != nil || app.icon != nil {
            let name = app.localizedName ?? path.map { ($0 as NSString).lastPathComponent } ?? "\(pid)"
            return (name, app.icon)
        }
        let name = path.map { ($0 as NSString).lastPathComponent } ?? "pid \(pid)"
        guard let bundle = path.flatMap(TopProcessesMath.enclosingAppBundle(ofExecutable:)) else { return (name, nil) }
        if let cached = iconCache[bundle] { return (name, cached) }
        let icon = NSWorkspace.shared.icon(forFile: bundle)
        iconCache[bundle] = icon
        return (name, icon)
    }

    // MARK: Previews and tests

    /// Shows fixed rows without reading anything.
    func load(focus: VitalsFocus?, kind: TopProcessKind?, rows: [Row], batteryPage: BatteryDetailPage = .battery) {
        self.focus = focus
        self.batteryPage = batteryPage
        self.rows = rows
        rowsKind = kind
    }
}
