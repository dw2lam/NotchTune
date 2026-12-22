import Foundation
import Observation

/// The Gadgets tab's live state. Like the Vitals sampler, it runs only while
/// the tab is on screen in the open notch (the view starts and stops it), so
/// a closed notch costs nothing.
///
/// Connects and disconnects arrive as IOBluetooth / I/O Kit notifications.
/// On top of that, the AirPods' own state (in-ear, noise control, battery:
/// cheap reads from IOBluetooth's cached device) refreshes every
/// `airPodsInterval`, and other devices' batteries every `batteryInterval`.
@MainActor
@Observable
final class GadgetsMonitor {
    private(set) var airPods: AirPodsStatus?
    private(set) var devices: [GadgetDevice] = []
    /// True after the first look, so "nothing connected" isn't shown before it.
    private(set) var hasLoaded = false
    private(set) var isRunning = false

    @ObservationIgnored private let reader: any GadgetsReading
    @ObservationIgnored private let airPodsInterval: Duration
    @ObservationIgnored private let batteryInterval: Duration
    @ObservationIgnored private var owner: UUID?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var hidBatteries: [HIDBatteryReading] = []
    @ObservationIgnored private var chargingHints: AirPodsChargingHints?
    @ObservationIgnored private var spatial: SpatialAudioMode?
    /// The AirPods `chargingHints` and `spatial` were read for.
    @ObservationIgnored private var detailsID: String?
    /// A mode just picked, shown until those AirPods report it (or give up).
    @ObservationIgnored private var pendingMode: (deviceID: String, mode: ListeningMode, until: Date)?

    init(
        reader: any GadgetsReading = LiveGadgetsReader(),
        airPodsInterval: Duration = .seconds(2),
        batteryInterval: Duration = .seconds(30)
    ) {
        self.reader = reader
        self.airPodsInterval = airPodsInterval
        self.batteryInterval = batteryInterval
    }

    // MARK: Lifecycle

    /// Starts for `owner` (a view). The latest owner wins.
    func start(owner: UUID) {
        self.owner = owner
        guard loop == nil else { return }
        isRunning = true
        reader.startObserving { [weak self] in
            self?.scheduleRefresh(full: true)
        }
        let fast = airPodsInterval
        let slowEvery = max(1, Int(batteryInterval / airPodsInterval))
        loop = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh(full: tick % slowEvery == 0)
                tick += 1
                try? await Task.sleep(for: fast, tolerance: fast / 4)
            }
        }
    }

    /// Stops, unless another owner has taken over since.
    func stop(owner: UUID) {
        guard owner == self.owner else { return }
        self.owner = nil
        loop?.cancel()
        loop = nil
        refreshTask?.cancel()
        refreshTask = nil
        reader.stopObserving()
        isRunning = false
    }

    /// A connect or disconnect: look again shortly (they come in bursts).
    private func scheduleRefresh(full: Bool) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await self?.refresh(full: full)
        }
    }

    // MARK: Reading

    /// One look. `full` also reads HID batteries, Spatial Audio and the
    /// charging cache (off the main actor); so does the first look at another
    /// pair of AirPods.
    func refresh(full: Bool) async {
        var snapshot = reader.readBluetooth()
        if full || snapshot.airPods?.id != detailsID {
            let reader = reader
            let address = snapshot.airPods?.id
            let productID = snapshot.airPods?.productID
            let (hid, hints, spatial) = await Task.detached(priority: .utility) {
                (
                    reader.readHIDBatteries(),
                    address.flatMap { reader.readChargingHints(address: $0, productID: productID) },
                    address.flatMap { reader.readSpatialAudio(address: $0) }
                )
            }.value
            guard !Task.isCancelled else { return }
            hidBatteries = hid
            chargingHints = hints
            self.spatial = spatial
            detailsID = address
            // Bluetooth may have changed while we were away.
            snapshot = reader.readBluetooth()
        }
        apply(snapshot)
    }

    func apply(_ snapshot: BluetoothSnapshot) {
        var status = snapshot.airPods
        if var current = status {
            let hasDetails = current.id == detailsID
            if hasDetails, let hints = chargingHints {
                current.left = current.left.map { GadgetBattery(percent: $0.percent, isCharging: hints.left ?? false) }
                current.right = current.right.map { GadgetBattery(percent: $0.percent, isCharging: hints.right ?? false) }
                current.caseBattery = current.caseBattery.map {
                    GadgetBattery(percent: $0.percent, isCharging: hints.caseCharging ?? false)
                }
            }
            current.spatialMode = hasDetails ? spatial : nil
            if let pending = pendingMode, pending.deviceID == current.id {
                if current.listeningMode == pending.mode || Date() > pending.until {
                    pendingMode = nil
                } else {
                    current.listeningMode = pending.mode
                }
            }
            status = current
        }
        if status != airPods { airPods = status }
        let list = GadgetsDeviceList.build(connected: snapshot.connected, hidBatteries: hidBatteries, excluding: status?.id)
        if list != devices { devices = list }
        hasLoaded = true
    }

    // MARK: Controls

    /// Switches noise control; the segment moves at once and holds until the
    /// AirPods confirm (or 3 s pass).
    func setListeningMode(_ mode: ListeningMode) {
        guard var status = airPods, status.canSetListeningMode, status.supportedModes.contains(mode) else { return }
        guard reader.setListeningMode(mode, deviceID: status.id) else { return }
        pendingMode = (status.id, mode, Date().addingTimeInterval(3))
        status.listeningMode = mode
        airPods = status
        scheduleRefresh(full: false)
    }

    // MARK: Previews and tests

    /// Puts fixed state in place (renders and tests).
    func load(airPods: AirPodsStatus?, devices: [GadgetDevice]) {
        self.airPods = airPods
        self.devices = devices
        hasLoaded = true
    }
}
