import Darwin
import Foundation
import Testing
@testable import NotchTuneApp

struct TopProcessesMathTests {
    private static func snapshot(_ at: UInt64, _ samples: [(pid_t, UInt64, UInt64)]) -> ProcessUsageSnapshot {
        ProcessUsageSnapshot(
            samples: samples.map { ProcessUsageSample(pid: $0.0, cpuNanoseconds: $0.1, footprintBytes: $0.2) },
            takenAt: at
        )
    }

    @Test
    func cpuRankingUsesTheCPUTimeEachProcessUsedBetweenSnapshots() {
        let second: UInt64 = 1_000_000_000
        let before = Self.snapshot(0, [(10, 5 * second, 0), (11, 1 * second, 0), (12, 0, 0), (13, 9 * second, 0)])
        let after = Self.snapshot(2 * second, [
            (10, 6 * second, 0),     // 1 s over 2 s: half a core
            (11, 4 * second, 0),     // 3 s over 2 s: one and a half cores
            (12, 0, 0),              // idle: left out
            (13, 2 * second, 0),     // total went backwards (pid reused): skipped
            (14, 50 * second, 0),    // new: no baseline yet
        ])
        let ranked = TopProcessesMath.rankByCPU(previous: before, current: after, limit: 3)
        #expect(ranked == [RankedProcess(pid: 11, value: 1.5), RankedProcess(pid: 10, value: 0.5)])
        #expect(TopProcessesMath.rankByCPU(previous: before, current: after, limit: 1).map(\.pid) == [11])
        // No time passed: nothing to rank.
        #expect(TopProcessesMath.rankByCPU(previous: after, current: after, limit: 3).isEmpty)
    }

    @Test
    func equalFiguresKeepPidOrderSoRowsDoNotSwap() {
        let before = Self.snapshot(0, [(30, 0, 0), (20, 0, 0)])
        let after = Self.snapshot(100, [(30, 50, 0), (20, 50, 0)])
        #expect(TopProcessesMath.rankByCPU(previous: before, current: after, limit: 3).map(\.pid) == [20, 30])
    }

    @Test
    func memoryRankingIsByFootprint() {
        let snap = Self.snapshot(0, [(1, 0, 300), (2, 0, 0), (3, 0, 900), (4, 0, 500), (5, 0, 100)])
        let ranked = TopProcessesMath.rankByMemory(snap, limit: 3)
        #expect(ranked.map(\.pid) == [3, 4, 1])
        #expect(ranked.first?.value == 900)
    }

    @Test
    func helpersTakeTheIconOfTheOutermostAppBundle() {
        let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        #expect(TopProcessesMath.enclosingAppBundle(ofExecutable: helper) == "/Applications/Google Chrome.app")
        #expect(TopProcessesMath.enclosingAppBundle(ofExecutable: "/Applications/Xcode.app/Contents/MacOS/Xcode") == "/Applications/Xcode.app")
        #expect(TopProcessesMath.enclosingAppBundle(ofExecutable: "/usr/bin/swift-frontend") == nil)
    }

    @Test
    func valuesReadLikeActivityMonitor() {
        #expect(TopProcessesMath.cpuText(1.423) == "142%")
        #expect(TopProcessesMath.cpuText(0.381) == "38%")
        #expect(TopProcessesMath.cpuText(0.042) == "4.2%")
        #expect(TopProcessesMath.memoryText(812 * 1_048_576) == "812 MB")
        #expect(TopProcessesMath.memoryText(2.4 * 1_073_741_824) == "2.4 GB")
    }
}

/// Hands out scripted snapshots, one per read.
private final class ScriptedProcessReader: ProcessUsageReading, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [ProcessUsageSnapshot]
    private(set) var reads = 0

    init(_ snapshots: [ProcessUsageSnapshot]) { self.snapshots = snapshots }

    func snapshot() -> ProcessUsageSnapshot {
        lock.withLock {
            reads += 1
            return snapshots.count > 1 ? snapshots.removeFirst() : snapshots[0]
        }
    }

    func executablePath(pid: pid_t) -> String? { "/usr/local/bin/tool\(pid)" }
}

@MainActor
struct TopProcessesMonitorTests {
    @Test
    func cpuRowsArriveAfterTheSecondSnapshotAndSamplingStopsOnCancel() async throws {
        let second: UInt64 = 1_000_000_000
        let reader = ScriptedProcessReader([
            ProcessUsageSnapshot(samples: [ProcessUsageSample(pid: 999_901, cpuNanoseconds: 0, footprintBytes: 0)], takenAt: 0),
            ProcessUsageSnapshot(samples: [ProcessUsageSample(pid: 999_901, cpuNanoseconds: second / 4, footprintBytes: 0)], takenAt: second),
        ])
        let monitor = TopProcessesMonitor(reader: reader, refreshInterval: .milliseconds(20))
        monitor.toggle(.cpu)
        #expect(monitor.focus == .cpu)
        #expect(monitor.rows(for: .cpu) == nil)

        let task = Task { await monitor.run(.cpu) }
        for _ in 0..<200 where monitor.rows(for: .cpu) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let rows = try #require(monitor.rows(for: .cpu))
        #expect(rows.map(\.name) == ["tool999901"])
        #expect(rows.map(\.valueText) == ["25%"])
        // The memory list never shows CPU rows.
        #expect(monitor.rows(for: .memory) == nil)

        task.cancel()
        await task.value
        let readsAfterStop = reader.reads
        try await Task.sleep(for: .milliseconds(80))
        #expect(reader.reads == readsAfterStop)

        monitor.toggle(.cpu)
        #expect(monitor.focus == nil)
    }
}

struct BatteryHealthTests {
    /// Trimmed from a real Apple Silicon `AppleSmartBattery` entry:
    /// capacities live in `BatteryData`, `MaxCapacity` is a percentage.
    private static var appleSilicon: [String: Any] { [
        "CycleCount": 175,
        "MaxCapacity": 100,
        "PermanentFailureStatus": 0,
        "BatteryData": [
            "DesignCapacity": 6249,
            "NominalChargeCapacity": 5844,
            "AppleRawMaxCapacity": 5692,
            "MaxCapacity": 100,
        ] as [String: Any],
    ] }

    @Test
    func appleSiliconHealthUsesTheNominalCapacityOverTheDesignOne() throws {
        let health = try #require(BatteryHealth.parse(
            smartBattery: Self.appleSilicon,
            powerSource: ["Type": "InternalBattery", "Max Capacity": 100],
            adapter: ["Watts": 96, "Description": "pd charger"]
        ))
        #expect(health.capacityPercent == 94)
        #expect(health.fullChargeCapacity == 5844)
        #expect(health.designCapacity == 6249)
        #expect(health.cycleCount == 175)
        #expect(health.condition == .normal)
        #expect(health.adapterWatts == 96)
    }

    @Test
    func healthCarriesChargeRatedCyclesAndTheAdaptersRating() throws {
        var registry = Self.appleSilicon
        registry["DesignCycleCount9C"] = 1000
        var data = registry["BatteryData"] as? [String: Any] ?? [:]
        data["AppleRawCurrentCapacity"] = 3551
        registry["BatteryData"] = data
        registry["CurrentCapacity"] = 65
        let health = try #require(BatteryHealth.parse(
            smartBattery: registry,
            adapter: ["Watts": 100, "Current": 5000, "AdapterVoltage": 20000]
        ))
        #expect(health.currentCapacity == 3551)
        #expect(health.designCycleCount == 1000)
        #expect(health.adapterVolts == 20)
        #expect(health.adapterAmps == 5)
        // Apple Silicon's CurrentCapacity is a percentage, never taken for mAh.
        registry["BatteryData"] = nil
        #expect(BatteryHealth.parse(smartBattery: registry)?.currentCapacity == nil)
    }

    @Test
    func intelControllersReportMaxCapacityInMilliampHours() throws {
        let health = try #require(BatteryHealth.parse(smartBattery: [
            "CycleCount": NSNumber(value: 812),
            "DesignCapacity": NSNumber(value: 8790),
            "MaxCapacity": NSNumber(value: 7032),
        ]))
        #expect(health.capacityPercent == 80)
        #expect(health.cycleCount == 812)
        #expect(health.adapterWatts == nil)
    }

    @Test
    func aFreshBatteryCapsAtOneHundredPercent() throws {
        let health = try #require(BatteryHealth.parse(smartBattery: ["DesignCapacity": 5000, "NominalChargeCapacity": 5150]))
        #expect(health.capacityPercent == 100)
    }

    @Test
    func failuresAndPoorHealthRecommendService() throws {
        var failed = Self.appleSilicon
        failed["PermanentFailureStatus"] = 4
        #expect(BatteryHealth.parse(smartBattery: failed)?.condition == .serviceRecommended)
        #expect(BatteryHealth.parse(smartBattery: Self.appleSilicon, powerSource: ["BatteryHealth": "Poor"])?.condition == .serviceRecommended)
        #expect(BatteryHealth.parse(smartBattery: Self.appleSilicon, powerSource: ["BatteryHealth": "Good"])?.condition == .normal)
        #expect(BatteryHealth.parse(
            smartBattery: Self.appleSilicon,
            powerSource: ["BatteryHealthCondition": "Check Battery"]
        )?.condition == .serviceRecommended)
    }

    @Test
    func nothingReadableMeansNoHealth() {
        #expect(BatteryHealth.parse(smartBattery: [:]) == nil)
        // A design capacity alone can't make a percentage.
        #expect(BatteryHealth.parse(smartBattery: ["DesignCapacity": 6000])?.capacityPercent == nil)
        #expect(BatteryHealth.parse(smartBattery: [:], adapter: ["Watts": 0]) == nil)
    }
}

struct SystemCopyFormatTests {
    @Test
    func copyAllListsOnlyTheFieldsThatHaveValues() {
        let text = SystemCopyFormat.summary([
            ("Interface", SystemCopyFormat.interface(kind: "Wi-Fi", name: "en0")),
            ("IPv4", "192.168.2.21"),
            ("IPv6", nil),
            ("Router", "  "),
            ("DNS", SystemCopyFormat.dnsServers(["192.168.2.1", "207.164.234.193", "1.1.1.1"])),
        ])
        #expect(text == """
        Interface: Wi-Fi (en0)
        IPv4: 192.168.2.21
        DNS: 192.168.2.1, 207.164.234.193, 1.1.1.1
        """)
        #expect(SystemCopyFormat.dnsServers([]) == nil)
        #expect(SystemCopyFormat.interface(kind: "Wi-Fi", name: nil) == nil)
        #expect(SystemCopyFormat.summary([("IPv4", nil)]).isEmpty)
    }
}

struct VolumeEjectEligibilityTests {
    private static func volume(
        path: String,
        startup: Bool = false,
        isInternal: Bool = true,
        ejectable: Bool = false
    ) -> VolumeReading {
        VolumeReading(
            name: "V", path: path, totalBytes: 100, availableBytes: 50,
            isStartupDisk: startup, isInternal: isInternal, isEjectable: ejectable
        )
    }

    @Test
    func onlyExternalOrEjectableVolumesUnderVolumesCanEject() {
        #expect(!Self.volume(path: "/", startup: true).canEject)
        // Even if a startup disk claims to be external (booted from USB).
        #expect(!Self.volume(path: "/", startup: true, isInternal: false).canEject)
        // An internal fixed volume the user mounted (a second APFS volume).
        #expect(!Self.volume(path: "/Volumes/Data2").canEject)
        #expect(Self.volume(path: "/Volumes/512", isInternal: false).canEject)
        // The SD slot and disk images count as internal but are ejectable.
        #expect(Self.volume(path: "/Volumes/SDCARD", ejectable: true).canEject)
        #expect(!Self.volume(path: "/System/Volumes/Data", isInternal: false, ejectable: true).canEject)
    }
}
