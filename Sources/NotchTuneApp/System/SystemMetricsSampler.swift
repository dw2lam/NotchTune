import Foundation

/// The System tab's live numbers. Samples only while the tab is on screen in
/// the open notch (the view starts and stops it), so a closed notch costs
/// nothing. Readings happen off the main actor; results land here.
///
/// Cadence, in ticks of `interval` (1 s): vitals every tick, temperature and
/// fans and battery power every 2, network details every 5 (a cheap read, published only when
/// something changed), storage and battery every 30. Only what `demand`
/// asks for is read: the tab sets it from the widgets it shows.
@MainActor
@Observable
final class SystemMetricsSampler {
    static let historyLength = 60
    /// A gap this long between samples (the tab was away) starts the
    /// sparklines afresh instead of joining old and new across it.
    static let historyResetGap: TimeInterval = 10

    private(set) var cpuLoad: Double?
    private(set) var cpuHistory: [Double] = []
    private(set) var gpu: GPUReading?
    private(set) var gpuHistory: [Double] = []
    private(set) var memory: MemoryReading?
    private(set) var networkRates: NetworkRates?
    private(set) var downloadHistory: [Double] = []
    private(set) var uploadHistory: [Double] = []
    private(set) var thermal: ThermalReading?
    private(set) var volumes: [VolumeReading] = []
    private(set) var battery: BatteryReading?
    private(set) var batteryPower: BatteryPower?
    /// True once storage and battery have been read, so "no battery" or
    /// "no disks" can be told apart from "not read yet".
    private(set) var hasReadSlowMetrics = false
    private(set) var network: NetworkDetails?
    private(set) var bootTime: Date?
    private(set) var isRunning = false

    /// What the shown widgets need (`VitalsLayout.demand`); parts left out
    /// are never read. A part asked for again is read on the next round
    /// instead of waiting for its slot in the cadence, and a part dropped
    /// forgets its figures, so its graph doesn't join across the gap.
    var demand: SystemMetricsDemand = .all {
        didSet {
            guard demand != oldValue else { return }
            freshlyDemanded.formUnion(demand.subtracting(oldValue))
            forget(oldValue.subtracting(demand))
        }
    }

    let publicIP: PublicIPLookup
    /// The Network card's on-demand speed test (`networkQuality`).
    let speedTest: NetworkSpeedTest
    /// The Network card is turned over to IPv6, DNS and uptime (its
    /// detail face, like `vitalsDetail.focus` for the tiles).
    var networkShowsBack = false
    /// The Vitals tiles' detail faces (top processes, battery details).
    let vitalsDetail = TopProcessesMonitor()

    @ObservationIgnored private let reader: any SystemMetricsReading
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private var owner: UUID?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var previousVitals: VitalsSample?
    @ObservationIgnored private var lastSampleAt: TimeInterval?
    @ObservationIgnored private var freshlyDemanded: SystemMetricsDemand = []

    init(
        reader: any SystemMetricsReading = SystemMetricsReader(),
        publicIP: PublicIPLookup = PublicIPLookup(),
        speedTest: NetworkSpeedTest = NetworkSpeedTest(),
        interval: Duration = .seconds(1)
    ) {
        self.reader = reader
        self.publicIP = publicIP
        self.speedTest = speedTest
        self.interval = interval
    }

    // MARK: Lifecycle

    /// Starts sampling for `owner` (a view). The latest owner wins, so a
    /// view cross-fading in takes over before the outgoing one stops.
    func start(owner: UUID) {
        self.owner = owner
        guard loop == nil else { return }
        isRunning = true
        let interval = interval
        loop = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                await self.sample(tick: tick)
                // The first load figure needs two readings: take the second
                // one soon, then settle into the cadence.
                let wait = tick == 0 ? interval / 3 : interval
                tick += 1
                try? await Task.sleep(for: wait, tolerance: wait / 4)
            }
        }
    }

    /// Stops sampling, unless another owner has taken over since.
    func stop(owner: UUID) {
        guard owner == self.owner else { return }
        self.owner = nil
        loop?.cancel()
        loop = nil
        isRunning = false
        // Rates need two readings close together; a stale one would average
        // over the whole time the tab was away.
        previousVitals = nil
    }

    // MARK: Sampling

    /// One round of the cadence above. Internal so tests can drive it.
    func sample(tick: Int) async {
        let reader = reader
        let demand = demand
        let fresh = freshlyDemanded
        freshlyDemanded = []
        func due(_ part: SystemMetricsDemand, every ticks: Int) -> Bool {
            !demand.isDisjoint(with: part) && (tick % ticks == 0 || !fresh.isDisjoint(with: part))
        }

        if due(.vitals, every: 1) {
            let vitals = await Self.offMain { reader.readVitals(demand) }
            guard isCurrent else { return }
            apply(vitals)
        }
        if due(.thermal, every: 2) {
            let thermal = await Self.offMain { reader.readThermal(demand) }
            guard isCurrent else { return }
            self.thermal = thermal
        }
        if due(.networkDetails, every: 5) {
            let details = await Self.offMain { reader.readNetworkDetails(demand) }
            guard isCurrent else { return }
            applyNetwork(details)
        }
        if due(.volumes, every: 30) {
            let volumes = await Self.offMain { reader.readVolumes() }
            guard isCurrent else { return }
            if volumes != self.volumes { self.volumes = volumes }
        }
        if due(.batteryPower, every: 2) {
            let power = await Self.offMain { reader.readBatteryPower() }
            guard isCurrent else { return }
            if power != batteryPower { batteryPower = power }
        }
        if due(.battery, every: 30) {
            let battery = await Self.offMain { reader.readBattery() }
            guard isCurrent else { return }
            if battery != self.battery { self.battery = battery }
        }
        if tick % 30 == 0 {
            hasReadSlowMetrics = true
        }
        if bootTime == nil {
            bootTime = await Self.offMain { reader.readBootTime() }
        }
    }

    /// Drops the figures of parts no longer shown.
    private func forget(_ parts: SystemMetricsDemand) {
        if parts.contains(.cpu) {
            cpuLoad = nil
            cpuHistory = []
        }
        if parts.contains(.gpu) {
            gpu = nil
            gpuHistory = []
        }
        if parts.contains(.memory) {
            memory = nil
        }
        if parts.contains(.batteryPower) {
            batteryPower = nil
        }
        if parts.contains(.traffic) {
            networkRates = nil
            downloadHistory = []
            uploadHistory = []
        }
        // Rates need two readings close together on both sides.
        if !parts.isDisjoint(with: [.cpu, .traffic]) {
            previousVitals = nil
        }
    }

    /// False once stopped (or for a round left over from an earlier run):
    /// late readings are dropped instead of landing after the stop.
    private var isCurrent: Bool { isRunning && !Task.isCancelled }

    /// Re-reads the volume list now (after an eject), instead of waiting up
    /// to 30 s for the next slow round.
    func refreshVolumes() async {
        let reader = reader
        let volumes = await Self.offMain { reader.readVolumes() }
        if volumes != self.volumes { self.volumes = volumes }
    }

    func apply(_ vitals: VitalsSample) {
        if let previous = previousVitals,
           vitals.takenAt - previous.takenAt > Self.historyResetGap {
            previousVitals = nil
        }
        if previousVitals == nil, let last = lastSampleAt,
           vitals.takenAt - last > Self.historyResetGap {
            cpuHistory = []
            gpuHistory = []
            downloadHistory = []
            uploadHistory = []
        }
        lastSampleAt = vitals.takenAt
        memory = vitals.memory
        if let gpu = vitals.gpu {
            self.gpu = gpu
            Self.append(gpu.utilization, to: &gpuHistory)
        }

        defer { previousVitals = vitals }
        guard let previous = previousVitals else { return }
        if let old = previous.cpu, let new = vitals.cpu,
           let load = SystemMetricsMath.cpuLoad(previous: old, current: new) {
            cpuLoad = load
            Self.append(load, to: &cpuHistory)
        }
        if let old = previous.network, let new = vitals.network {
            let rates = SystemMetricsMath.networkRates(
                previous: old,
                current: new,
                seconds: vitals.takenAt - previous.takenAt
            )
            networkRates = rates
            Self.append(rates.bytesInPerSecond, to: &downloadHistory)
            Self.append(rates.bytesOutPerSecond, to: &uploadHistory)
        }
    }

    func applyNetwork(_ details: NetworkDetails) {
        publicIP.networkChanged(identity: details.publicIPIdentity)
        if details != network { network = details }
    }

    /// Keeps the newest `historyLength` values.
    static func append(_ value: Double, to history: inout [Double]) {
        history.append(value)
        if history.count > historyLength {
            history.removeFirst(history.count - historyLength)
        }
    }

    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .utility) { work() }.value
    }

    // MARK: Previews and tests

    /// Fills every field at once (fixed sample data for previews, the
    /// offscreen render test and the harness), without reading anything.
    func load(
        cpuLoad: Double?,
        cpuHistory: [Double],
        memory: MemoryReading?,
        networkRates: NetworkRates?,
        downloadHistory: [Double],
        uploadHistory: [Double],
        thermal: ThermalReading?,
        volumes: [VolumeReading],
        battery: BatteryReading?,
        network: NetworkDetails?,
        bootTime: Date?,
        gpu: GPUReading? = nil,
        gpuHistory: [Double] = [],
        batteryPower: BatteryPower? = nil
    ) {
        self.batteryPower = batteryPower
        self.gpu = gpu
        self.gpuHistory = Array(gpuHistory.suffix(Self.historyLength))
        self.cpuLoad = cpuLoad
        self.cpuHistory = Array(cpuHistory.suffix(Self.historyLength))
        self.memory = memory
        self.networkRates = networkRates
        self.downloadHistory = Array(downloadHistory.suffix(Self.historyLength))
        self.uploadHistory = Array(uploadHistory.suffix(Self.historyLength))
        self.thermal = thermal
        self.volumes = volumes
        self.battery = battery
        hasReadSlowMetrics = true
        self.network = network
        self.bootTime = bootTime
    }
}
