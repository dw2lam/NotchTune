import Foundation
import Testing
@testable import NotchTuneApp

/// A system event the test fires itself, and whether anyone still listens.
@MainActor
final class FakeSignal {
    private var listeners: [Int: @MainActor () -> Void] = [:]
    private var next = 0
    var count: Int { listeners.count }
    var signal: SystemSignal {
        { [self] fire in
            next += 1
            let key = next
            listeners[key] = fire
            return SystemSignalToken { self.listeners[key] = nil }
        }
    }
    func fire() { listeners.values.forEach { $0() } }
}

/// Fixed readings; counts what's asked for.
final class FakeMetricsReader: SystemMetricsReading, @unchecked Sendable {
    private let lock = NSLock()
    private var _battery: BatteryReading?
    private var _vitals: [VitalsSample] = []
    private var _thermal = ThermalReading(cpuCelsius: 50, sensorNames: [], fans: [], thermalState: .nominal)
    private var _volumes: [VolumeReading] = []
    private var _asked: [SystemMetricsDemand] = []

    var battery: BatteryReading? { get { lock.withLock { _battery } } set { lock.withLock { _battery = newValue } } }
    var vitals: [VitalsSample] { get { lock.withLock { _vitals } } set { lock.withLock { _vitals = newValue } } }
    var thermal: ThermalReading { get { lock.withLock { _thermal } } set { lock.withLock { _thermal = newValue } } }
    var volumes: [VolumeReading] { get { lock.withLock { _volumes } } set { lock.withLock { _volumes = newValue } } }
    var asked: [SystemMetricsDemand] { lock.withLock { _asked } }

    /// The next sample; the last one stays.
    func readVitals(_ demand: SystemMetricsDemand) -> VitalsSample {
        lock.withLock {
            _asked.append(demand)
            guard let first = _vitals.first else { return VitalsSample(cpu: nil, memory: nil, network: nil, takenAt: 0) }
            if _vitals.count > 1 { _vitals.removeFirst() }
            return first
        }
    }
    func readThermal(_ demand: SystemMetricsDemand) -> ThermalReading { lock.withLock { _asked.append(demand); return _thermal } }
    func readVolumes() -> [VolumeReading] { lock.withLock { _asked.append(.volumes); return _volumes } }
    func readBattery() -> BatteryReading? { lock.withLock { _asked.append(.battery); return _battery } }
    func readNetworkDetails(_ demand: SystemMetricsDemand) -> NetworkDetails { .offline }
    func readBootTime() -> Date? { nil }
}

/// Scratch defaults and a context that never asks macOS anything.
@MainActor
func withSystemContext(
    control: PermissionStatus = .denied, _ body: @MainActor (ToolContext) async throws -> Void
) async rethrows {
    let name = "notchtune.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: scratchSuite(name))!
    defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
    let probe = PermissionProbe(status: { $0 == .accessibility ? control : .denied }, notifications: { .denied })
    try await body(ToolContext(store: ToolFeatureStore(defaults: defaults), permissions: PermissionCenter(probe: probe)))
}

/// Waits for work on another queue; generous, as the machine may be busy.
@MainActor
func waitUntilTrue(_ condition: @MainActor () -> Bool, _ location: SourceLocation = #_sourceLocation) async {
    // Long enough for a Mac busy with other builds.
    let end = ContinuousClock.now + .seconds(30)
    while .now < end {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("never happened", sourceLocation: location)
}
