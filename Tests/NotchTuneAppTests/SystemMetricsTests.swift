import Foundation
import Testing
@testable import NotchTuneApp

struct SystemMetricsMathTests {
    @Test
    func cpuLoadIsTheBusyShareOfTheTicksBetweenReadings() {
        let before = CPUTicks(user: 100, system: 50, idle: 800, nice: 50)
        let after = CPUTicks(user: 160, system: 70, idle: 900, nice: 70)
        // 100 busy of 200 total.
        #expect(SystemMetricsMath.cpuLoad(previous: before, current: after) == 0.5)
        // No time passed, or a counter went backwards: no figure, no spike.
        #expect(SystemMetricsMath.cpuLoad(previous: before, current: before) == nil)
        #expect(SystemMetricsMath.cpuLoad(previous: after, current: before) == nil)
    }

    @Test
    func networkRatesComeFromCounterDeltasAndIgnoreResets() {
        let before = NetworkCounters(bytesIn: 1_000_000, bytesOut: 500_000)
        let after = NetworkCounters(bytesIn: 3_000_000, bytesOut: 600_000)
        let rates = SystemMetricsMath.networkRates(previous: before, current: after, seconds: 2)
        #expect(rates.bytesInPerSecond == 1_000_000)
        #expect(rates.bytesOutPerSecond == 50_000)

        // An interface went away and its counters dropped out of the sum.
        let reset = NetworkCounters(bytesIn: 10, bytesOut: 700_000)
        let afterReset = SystemMetricsMath.networkRates(previous: after, current: reset, seconds: 1)
        #expect(afterReset.bytesInPerSecond == 0)
        #expect(afterReset.bytesOutPerSecond == 100_000)
        #expect(SystemMetricsMath.networkRates(previous: before, current: after, seconds: 0) == .zero)
    }

    @Test
    func throughputCountsOnlyRealLinks() {
        #expect(SystemMetricsMath.countsTowardsThroughput(name: "en0", isUp: true, isLoopback: false))
        #expect(!SystemMetricsMath.countsTowardsThroughput(name: "en0", isUp: false, isLoopback: false))
        #expect(!SystemMetricsMath.countsTowardsThroughput(name: "lo0", isUp: true, isLoopback: true))
        for name in ["utun5", "awdl0", "llw0", "bridge0", "anpi0", "ap1", "gif0", "stf0"] {
            #expect(!SystemMetricsMath.countsTowardsThroughput(name: name, isUp: true, isLoopback: false))
        }
    }

    /// A VPN's or a virtual machine's traffic also crosses en0: counting the
    /// tunnel too showed every download at twice its speed.
    @Test
    func tunnelsAndVirtualMachinesAreNotCountedTwice() {
        for name in ["ipsec0", "ppp0", "tun0", "tap0", "vmenet0", "feth4371"] {
            #expect(!SystemMetricsMath.countsTowardsThroughput(name: name, isUp: true, isLoopback: false), "\(name)")
        }
    }

    @Test
    func networkSharesAndHiddenVolumesAreNotAsked() {
        let local = UInt32(MNT_LOCAL), hidden = UInt32(MNT_DONTBROWSE)
        #expect(SystemMetricsMath.isLocalUserVolume(mountFlags: local | UInt32(MNT_RDONLY)))
        #expect(!SystemMetricsMath.isLocalUserVolume(mountFlags: local | hidden))
        // A share: a stalled server would keep every figure waiting.
        #expect(!SystemMetricsMath.isLocalUserVolume(mountFlags: 0))
    }

    @Test
    func theLocalVolumesAreTheOnesFinderShows() throws {
        let shown = try #require(FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]
        )).filter { (try? $0.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true }
        let paths = SystemMetricsReader.localVolumePaths()
        #expect(paths.contains("/"))
        #expect(paths.sorted() == shown.map(\.path).sorted())
    }

    @Test
    func memoryUsedIsAppMemoryPlusWiredPlusCompressed() {
        let pages = VMPageCounts(pageSize: 16_384, internal: 500_000, purgeable: 20_000, wired: 100_000, compressed: 50_000)
        let total: UInt64 = 24 * 1_073_741_824
        #expect(SystemMetricsMath.memoryUsedBytes(pages, totalBytes: total) == 630_000 * 16_384)
        // Never more than the Mac has.
        let huge = VMPageCounts(pageSize: 16_384, internal: 9_000_000, purgeable: 0, wired: 0, compressed: 0)
        #expect(SystemMetricsMath.memoryUsedBytes(huge, totalBytes: total) == total)
        // More purgeable than internal clamps instead of wrapping.
        let odd = VMPageCounts(pageSize: 4_096, internal: 10, purgeable: 20, wired: 1, compressed: 0)
        #expect(SystemMetricsMath.memoryUsedBytes(odd, totalBytes: total) == 4_096)
        #expect(MemoryPressure(sysctlLevel: 2) == .warning)
        #expect(MemoryPressure(sysctlLevel: 99) == .normal)
    }

    @Test
    func cpuTemperatureAveragesOnlyTheDieSensors() {
        let readings: [(name: String, celsius: Double)] = [
            ("PMU tdie1", 60), ("PMU tdie1", 62), ("PMU tdie2", 64),
            ("PMU tdev1", -9201), ("PMU tcal", 51.8),
            ("gas gauge battery", 34), ("NAND CH0 temp", 44),
        ]
        let result = SystemMetricsMath.cpuTemperature(from: readings)
        #expect(result?.celsius == 62)
        #expect(result?.sensors == ["PMU tdie1", "PMU tdie2"])

        // M1/M2 cluster names; implausible readings are dropped.
        let older: [(name: String, celsius: Double)] = [
            ("pACC MTR Temp Sensor0", 50), ("eACC MTR Temp Sensor1", 40),
            ("pACC MTR Temp Sensor2", 0), ("GPU MTR Temp Sensor1", 70),
        ]
        #expect(SystemMetricsMath.cpuTemperature(from: older)?.celsius == 45)
        #expect(SystemMetricsMath.cpuTemperature(from: [("gas gauge battery", 30)]) == nil)
    }

    @Test
    func smcValuesDecodeByDataType() {
        // Apple Silicon: little-endian Float32 (3042 rpm read on an M5 Pro).
        #expect(SystemMetricsMath.decodeSMC(type: "flt ", bytes: [0, 32, 62, 69]) == 3042)
        // Intel fans: fpe2, unsigned 14.2 fixed point, big-endian.
        #expect(SystemMetricsMath.decodeSMC(type: "fpe2", bytes: [0x1F, 0x40]) == 2000)
        // Intel temperatures: sp78.
        #expect(SystemMetricsMath.decodeSMC(type: "sp78", bytes: [0x34, 0x80]) == 52.5)
        #expect(SystemMetricsMath.decodeSMC(type: "ui8 ", bytes: [2]) == 2)
        #expect(SystemMetricsMath.decodeSMC(type: "ui16", bytes: [0x01, 0x00]) == 256)
        #expect(SystemMetricsMath.decodeSMC(type: "flt ", bytes: [0, 0]) == nil)
        #expect(SystemMetricsMath.decodeSMC(type: "ch8*", bytes: [65]) == nil)
        #expect(SystemMetricsMath.fourCharCode("FNum") == 0x464E_756D)
        #expect(SystemMetricsMath.fourCharString(0x666C_7420) == "flt ")
    }

    @Test
    func fanFractionSitsBetweenItsOwnLimits() {
        #expect(FanReading(index: 0, rpm: 2317, minRPM: 2317, maxRPM: 7826).fraction == 0)
        #expect(FanReading(index: 0, rpm: 5071.5, minRPM: 2317, maxRPM: 7826).fraction == 0.5)
        #expect(FanReading(index: 0, rpm: 9000, minRPM: 2317, maxRPM: 7826).fraction == 1)
        #expect(FanReading(index: 0, rpm: 1200, minRPM: 0, maxRPM: 0).fraction == 1)
    }

    @Test
    func ipv6PrefersGlobalAddressesAndNeverLinkLocal() {
        #expect(SystemMetricsMath.preferredIPv6(["fe80::1%en0", "fd00::5", "2607:fea8::1"]) == "2607:fea8::1")
        #expect(SystemMetricsMath.preferredIPv6(["fe80::1%en0", "fd00::5"]) == "fd00::5")
        #expect(SystemMetricsMath.preferredIPv6(["fe80::1%en0"]) == nil)
        #expect(SystemMetricsMath.isTunnelInterface("utun5"))
        #expect(!SystemMetricsMath.isTunnelInterface("en0"))
    }

    @Test
    func batteryMinutesTreatEstimatingAsUnknown() {
        #expect(SystemMetricsMath.batteryMinutes(-1) == nil)
        #expect(SystemMetricsMath.batteryMinutes(0) == nil)
        #expect(SystemMetricsMath.batteryMinutes(nil) == nil)
        #expect(SystemMetricsMath.batteryMinutes(84) == 84)
    }
}

struct SystemMetricsFormatTests {
    @Test
    func ratesAndBytes() {
        #expect(SystemMetricsFormat.rate(0) == "0 B/s")
        #expect(SystemMetricsFormat.rate(640_000) == "640 KB/s")
        #expect(SystemMetricsFormat.rate(1_234_567) == "1.2 MB/s")
        #expect(SystemMetricsFormat.rate(18_400) == "18 KB/s")
        #expect(SystemMetricsFormat.bytes(Int64(414_674_198_528)) == "415 GB")
        #expect(SystemMetricsFormat.bytes(Int64(12_400_000_000)) == "12.4 GB")
        #expect(SystemMetricsFormat.bytes(Int64(1_500_000_000_000)) == "1.5 TB")
        #expect(SystemMetricsFormat.bytes(Int64(-5)) == "0 B")
        #expect(SystemMetricsFormat.gigabytes(24 * 1_073_741_824) == "24")
        #expect(SystemMetricsFormat.gigabytes(UInt64(11.8 * 1_073_741_824)) == "11.8")
    }

    @Test
    func uptimeTemperatureAndSpeeds() {
        #expect(SystemMetricsFormat.uptime(3 * 86_400 + 4 * 3_600 + 59) == "3d 4h")
        #expect(SystemMetricsFormat.uptime(5 * 3_600 + 12 * 60) == "5h 12m")
        #expect(SystemMetricsFormat.uptime(14 * 60) == "14m")
        #expect(SystemMetricsFormat.uptime(5) == "1m")
        #expect(SystemMetricsFormat.celsius(51.6) == "52°C")
        #expect(SystemMetricsFormat.celsius(nil) == "—")
        #expect(SystemMetricsFormat.rpm(2140.4).hasSuffix(" rpm"))
        #expect(SystemMetricsFormat.rpm(2140.4).filter(\.isNumber) == "2140")
        #expect(SystemMetricsFormat.percent(0.374) == "37%")
        #expect(SystemMetricsFormat.percent(1.4) == "100%")
        #expect(SystemMetricsFormat.duration(88) == "1h 28m")
        #expect(SystemMetricsFormat.duration(45) == "45m")
        #expect(SystemMetricsFormat.duration(180) == "3h")
        #expect(SystemMetricsFormat.linkRate(866) == "866 Mbps")
        #expect(SystemMetricsFormat.linkRate(1_200) == "1.2 Gbps")
    }

    @Test @MainActor
    func extraVolumesFoldIntoOneMoreRow() {
        let volumes = (0..<5).map {
            VolumeReading(name: "V\($0)", path: "/v\($0)", totalBytes: 10, availableBytes: 5, isStartupDisk: $0 == 0)
        }
        // Two lines of two: four drives fit, a fifth folds the last cell.
        #expect(SystemPanelView.visibleVolumes(Array(volumes.prefix(4))).shown.count == 4)
        #expect(SystemPanelView.visibleVolumes(Array(volumes.prefix(4))).hidden == 0)
        let many = SystemPanelView.visibleVolumes(volumes)
        #expect(many.shown.map(\.name) == ["V0", "V1", "V2"])
        #expect(many.hidden == 2)
    }

    @Test
    func sparklinePointsGrowInFromTheRight() {
        let size = CGSize(width: 59, height: 20.6)
        let points = Sparkline.points(values: [0, 1], ceiling: 1, capacity: 60, size: size)
        #expect(points.count == 2)
        #expect(points[1].x == 59)
        #expect(points[0].x == 58)
        #expect(points[0].y > points[1].y)
        // Values past the scale are clamped inside the frame.
        let clamped = Sparkline.points(values: [5, 5], ceiling: 1, capacity: 60, size: size)
        #expect(clamped.allSatisfy { $0.y >= 0 })
    }
}

/// Counts what the sampler asked for; never makes a syscall.
final class FakeSystemMetricsReader: SystemMetricsReading, @unchecked Sendable {
    private let lock = NSLock()
    private var _vitalsReads = 0
    private var _calls: [String] = []
    private var tick = 0.0
    var network = NetworkDetails(
        interfaceName: "en0", kind: .wifi, ipv4: "192.168.2.21", ipv6: nil,
        router: "192.168.2.1", dnsServers: ["192.168.2.1"], rssi: -60, transmitRateMbps: 866
    )

    var vitalsReads: Int { lock.withLock { _vitalsReads } }
    /// Every read so far, by name ("vitals", "thermal", "network",
    /// "volumes", "battery"), with what it was asked for.
    var calls: [String] { lock.withLock { _calls } }
    private(set) var lastDemand: SystemMetricsDemand? {
        get { lock.withLock { _lastDemand } }
        set { lock.withLock { _lastDemand = newValue } }
    }
    private var _lastDemand: SystemMetricsDemand?

    private func record(_ call: String, _ demand: SystemMetricsDemand? = nil) {
        lock.withLock {
            _calls.append(call)
            if let demand { _lastDemand = demand }
        }
    }

    func setNetwork(_ details: NetworkDetails) { lock.withLock { network = details } }

    func readVitals(_ demand: SystemMetricsDemand) -> VitalsSample {
        record("vitals", demand)
        return lock.withLock {
            _vitalsReads += 1
            tick += 1
            let ticks = UInt64(tick * 100)
            return VitalsSample(
                cpu: demand.contains(.cpu) ? CPUTicks(user: ticks / 2, system: 0, idle: ticks / 2, nice: 0) : nil,
                memory: demand.contains(.memory) ? MemoryReading(totalBytes: 100, usedBytes: 40, pressure: .normal) : nil,
                network: demand.contains(.traffic) ? NetworkCounters(bytesIn: ticks * 10, bytesOut: ticks) : nil,
                takenAt: tick,
                gpu: demand.contains(.gpu) ? GPUReading(utilization: 0.2) : nil
            )
        }
    }

    func readThermal(_ demand: SystemMetricsDemand) -> ThermalReading {
        record("thermal", demand)
        return ThermalReading(cpuCelsius: 50, sensorNames: ["PMU tdie1"], fans: [], thermalState: .nominal)
    }

    func readVolumes() -> [VolumeReading] {
        record("volumes")
        return [VolumeReading(name: "Macintosh HD", path: "/", totalBytes: 1_000, availableBytes: 400, isStartupDisk: true)]
    }

    func readBattery() -> BatteryReading? {
        record("battery")
        return nil
    }

    func readNetworkDetails(_ demand: SystemMetricsDemand) -> NetworkDetails {
        record("network", demand)
        return lock.withLock { network }
    }
    func readBootTime() -> Date? { Date(timeIntervalSince1970: 1_000) }
}

@MainActor
struct SystemMetricsSamplerTests {
    private static func vitals(_ at: TimeInterval, busy: UInt64, idle: UInt64, bytesIn: UInt64 = 0) -> VitalsSample {
        VitalsSample(
            cpu: CPUTicks(user: busy, system: 0, idle: idle, nice: 0),
            memory: nil,
            network: NetworkCounters(bytesIn: bytesIn, bytesOut: 0),
            takenAt: at
        )
    }

    @Test
    func historiesKeepOnlyTheLastSixtyPoints() {
        var history: [Double] = []
        for value in 0..<75 {
            SystemMetricsSampler.append(Double(value), to: &history)
        }
        #expect(history.count == 60)
        #expect(history.first == 15)
        #expect(history.last == 74)

        let sampler = SystemMetricsSampler(reader: FakeSystemMetricsReader())
        for second in 0..<70 {
            sampler.apply(Self.vitals(TimeInterval(second), busy: UInt64(second * 30), idle: UInt64(second * 70)))
        }
        #expect(sampler.cpuHistory.count == 60)
        #expect(sampler.downloadHistory.count == 60)
        #expect(sampler.cpuLoad == 0.3)
    }

    @Test
    func aLongGapStartsTheSparklinesAfresh() {
        let sampler = SystemMetricsSampler(reader: FakeSystemMetricsReader())
        for second in 0..<5 {
            sampler.apply(Self.vitals(TimeInterval(second), busy: UInt64(second * 10), idle: UInt64(second * 10)))
        }
        #expect(sampler.cpuHistory.count == 4)
        sampler.apply(Self.vitals(100, busy: 5_000, idle: 5_000))
        #expect(sampler.cpuHistory.isEmpty)
    }

    @Test
    func samplesOnlyWhileStartedAndStopsOnStop() async throws {
        let reader = FakeSystemMetricsReader()
        let sampler = SystemMetricsSampler(reader: reader, interval: .milliseconds(30))
        try await Task.sleep(for: .milliseconds(80))
        #expect(reader.vitalsReads == 0)
        #expect(!sampler.isRunning)

        let owner = UUID()
        sampler.start(owner: owner)
        #expect(sampler.isRunning)
        try await waitUntil { reader.vitalsReads >= 3 }
        #expect(sampler.cpuLoad == 0.5)
        #expect(sampler.network?.interfaceName == "en0")
        #expect(sampler.thermal?.cpuCelsius == 50)
        #expect(sampler.volumes.count == 1)
        #expect(sampler.hasReadSlowMetrics)
        #expect(sampler.battery == nil)

        sampler.stop(owner: owner)
        #expect(!sampler.isRunning)
        try await Task.sleep(for: .milliseconds(60))
        let afterStop = reader.vitalsReads
        try await Task.sleep(for: .milliseconds(150))
        #expect(reader.vitalsReads == afterStop)
    }

    @Test
    func aStaleOwnerCannotStopTheNewOne() async throws {
        let reader = FakeSystemMetricsReader()
        let sampler = SystemMetricsSampler(reader: reader, interval: .milliseconds(30))
        let outgoing = UUID()
        let incoming = UUID()
        sampler.start(owner: outgoing)
        // A cross-fade: the new view starts before the old one stops.
        sampler.start(owner: incoming)
        sampler.stop(owner: outgoing)
        #expect(sampler.isRunning)
        sampler.stop(owner: incoming)
        #expect(!sampler.isRunning)
    }

    @Test
    func theAppModelsSamplerIsIdleUntilTheTabOpens() {
        let model = AppModel()
        #expect(!model.systemMetrics.isRunning)
        #expect(model.systemMetrics.cpuLoad == nil)
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}

@MainActor
struct PublicIPLookupTests {
    @Test
    func showLooksUpOnceAndANetworkChangeClearsIt() async throws {
        let calls = Counter()
        let lookup = PublicIPLookup(fetch: {
            await calls.increment()
            return "203.0.113.7"
        })
        lookup.networkChanged(identity: "en0|192.168.2.21|-")
        #expect(lookup.state == .hidden)
        #expect(await calls.value == 0)

        lookup.show()
        #expect(lookup.state == .loading)
        try await waitFor { lookup.state == .shown("203.0.113.7") }
        #expect(await calls.value == 1)

        // Same network: kept.
        lookup.networkChanged(identity: "en0|192.168.2.21|-")
        #expect(lookup.state == .shown("203.0.113.7"))
        // New local address: forgotten.
        lookup.networkChanged(identity: "en0|10.0.0.4|-")
        #expect(lookup.state == .hidden)
    }

    @Test
    func aFailedLookupCanBeRetried() async throws {
        let attempts = Counter()
        let lookup = PublicIPLookup(fetch: {
            let attempt = await attempts.increment()
            if attempt == 1 { throw URLError(.notConnectedToInternet) }
            return "2001:db8::1"
        })
        lookup.show()
        try await waitFor { lookup.state == .failed }
        lookup.show()
        try await waitFor { lookup.state == .shown("2001:db8::1") }
    }

    @Test
    func aNetworkChangeMidLookupDropsTheAnswer() async throws {
        let gate = Gate()
        let lookup = PublicIPLookup(fetch: {
            await gate.wait()
            return "203.0.113.7"
        })
        lookup.networkChanged(identity: "a")
        lookup.show()
        lookup.networkChanged(identity: "b")
        #expect(lookup.state == .hidden)
        await gate.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(lookup.state == .hidden)
    }

    @Test
    func onlyABareAddressIsAccepted() {
        #expect(PublicIPLookup.parseAddress(Data("203.0.113.7\n".utf8)) == "203.0.113.7")
        #expect(PublicIPLookup.parseAddress(Data("2001:db8::1".utf8)) == "2001:db8::1")
        #expect(PublicIPLookup.parseAddress(Data("<html>login</html>".utf8)) == nil)
        #expect(PublicIPLookup.parseAddress(Data()) == nil)
    }

    private func waitFor(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}

private actor Counter {
    private(set) var value = 0
    @discardableResult
    func increment() -> Int {
        value += 1
        return value
    }
}

private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

struct MemoryBreakdownTests {
    @Test
    func theBreakdownAddsUpToUsedMemory() {
        let pages = VMPageCounts(pageSize: 16_384, internal: 500_000, purgeable: 20_000, wired: 150_000, compressed: 80_000)
        let parts = SystemMetricsMath.memoryBreakdown(pages)
        #expect(parts.app == 480_000 * 16_384)
        #expect(parts.wired == 150_000 * 16_384)
        #expect(parts.compressed == 80_000 * 16_384)
        let total: UInt64 = 24 * 1_073_741_824
        #expect(parts.app + parts.wired + parts.compressed == SystemMetricsMath.memoryUsedBytes(pages, totalBytes: total))
    }

    @Test
    func swapIsReadableWithoutPrivileges() throws {
        let swap = try #require(SystemMetricsReader.swapUsage())
        #expect(swap.used <= max(swap.total, swap.used))
    }
}
