import SwiftUI

/// Alerts in the notch for the battery, disks, memory, load and heat. The
/// battery and memory arrive as system events; one slow timer covers the
/// rest, and only when one of those is on.
@MainActor
@Observable
final class SystemAlertsModule: ToolModule {
    @MainActor
    struct System {
        var reader: any SystemMetricsReading = SystemMetricsReader()
        var powerSource: SystemSignal = SystemSignals.powerSource
        var memoryPressure: @MainActor (@escaping @MainActor (MemoryPressure) -> Void) -> SystemSignalToken = SystemSignals.memoryPressure
        var screensDidSleep: SystemSignal = SystemSignals.screensDidSleep
        var screensDidWake: SystemSignal = SystemSignals.screensDidWake
        var now: @MainActor () -> Date = { Date() }
        /// The seconds after plugging in at which the charger is looked at
        /// again: it takes macOS a moment to start charging.
        var chargerLooks: [TimeInterval] = [1, 2.2, 3.6, 5]
    }

    let id = ToolFeatureID.systemAlerts
    var settings: SystemAlertSettings { didSet { if settings != oldValue { settingsChanged(oldValue) } } }

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let system: System
    @ObservationIgnored private let options: SystemOptions
    @ObservationIgnored private var rules = SystemAlertRules()
    @ObservationIgnored private var tokens: [SystemSignalToken] = []
    @ObservationIgnored private var powerToken: SystemSignalToken?
    @ObservationIgnored private var memoryToken: SystemSignalToken?
    @ObservationIgnored private(set) var timer: Timer?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var isReadingBattery = false
    @ObservationIgnored private var readsBatteryAgain = false
    @ObservationIgnored private var lastVitals: VitalsSample?
    @ObservationIgnored private var lastDisks: Date?
    @ObservationIgnored private var chargerLooks: Task<Void, Never>?
    @ObservationIgnored private var isChargerSettled = false

    private var alerts: NotchAlerts { context.alerts }

    init(_ context: ToolContext, system: System? = nil) {
        self.context = context
        self.system = system ?? System()
        let options = SystemOptions(.systemAlerts, in: context.defaults)
        self.options = options
        settings = Self.load(options)
    }

    private static func load(_ options: SystemOptions) -> SystemAlertSettings {
        typealias S = SystemAlertSettings
        let d = S()
        return S(
            lowBattery: options.bool("lowBattery", default: d.lowBattery),
            lowBatteryPercent: options.int("lowBatteryPercent", oneOf: S.lowBatteryChoices, default: d.lowBatteryPercent),
            fullBattery: options.bool("fullBattery", default: d.fullBattery),
            fullBatteryPercent: options.int("fullBatteryPercent", oneOf: S.fullBatteryChoices, default: d.fullBatteryPercent),
            charger: options.bool("charger", default: d.charger),
            disk: options.bool("disk", default: d.disk),
            diskFreePercent: options.int("diskFreePercent", oneOf: S.diskChoices, default: d.diskFreePercent),
            memory: options.bool("memory", default: d.memory),
            cpu: options.bool("cpu", default: d.cpu),
            cpuPercent: options.int("cpuPercent", oneOf: S.cpuChoices, default: d.cpuPercent),
            heat: options.bool("heat", default: d.heat),
            heatCelsius: options.int("heatCelsius", oneOf: S.heatChoices, default: d.heatCelsius)
        )
    }

    private func settingsChanged(_ old: SystemAlertSettings) {
        let s = settings
        let values: [(String, Any)] = [
            ("lowBattery", s.lowBattery), ("lowBatteryPercent", s.lowBatteryPercent),
            ("fullBattery", s.fullBattery), ("fullBatteryPercent", s.fullBatteryPercent), ("charger", s.charger),
            ("disk", s.disk), ("diskFreePercent", s.diskFreePercent), ("memory", s.memory),
            ("cpu", s.cpu), ("cpuPercent", s.cpuPercent), ("heat", s.heat), ("heatCelsius", s.heatCelsius),
        ]
        for (key, value) in values { options.set(value, key) }
        rules.settings = s
        if old.diskFreePercent != s.diskFreePercent { lastDisks = nil }
        listen()
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        rules = SystemAlertRules(settings: settings, warnedVolumes: Set(options.strings("warnedVolumes") ?? []))
        tokens = [
            system.screensDidSleep { [weak self] in self?.setAsleep(true) },
            system.screensDidWake { [weak self] in self?.setAsleep(false) },
        ]
        listen()
    }

    func stop() {
        isRunning = false
        isAsleep = false
        tokens.forEach { $0.cancel() }
        tokens = []
        lastVitals = nil
        lastDisks = nil
        chargerLooks?.cancel()
        alerts.clear()
        listen()
    }

    private func setAsleep(_ asleep: Bool) {
        isAsleep = asleep
        lastVitals = nil
        listen()
    }

    /// Keeps only the listeners and the timer the chosen alerts need.
    private func listen() {
        let wantsPower = isRunning && (settings.lowBattery || settings.fullBattery || settings.charger)
        if wantsPower, powerToken == nil {
            powerToken = system.powerSource { [weak self] in self?.readBattery() }
            readBattery()
        } else if !wantsPower {
            powerToken?.cancel()
            powerToken = nil
        }

        if isRunning, settings.memory, memoryToken == nil {
            memoryToken = system.memoryPressure { [weak self] level in
                guard let self, self.rules.memory(level, now: self.system.now()) else { return }
                Task { await self.sayMemory() }
            }
        } else if !isRunning || !settings.memory {
            memoryToken?.cancel()
            memoryToken = nil
        }

        let interval = isRunning && !isAsleep ? settings.interval : nil
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        timer = nil
        guard let interval else { return }
        let next = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.look() }
            }
        }
        next.tolerance = interval / 5
        RunLoop.main.add(next, forMode: .default)
        timer = next
        Task { await look() }
    }

    // MARK: Reading

    /// One at a time: two readings that crossed would look like the charger
    /// going in again.
    private func readBattery() {
        guard !isReadingBattery else { return readsBatteryAgain = true }
        isReadingBattery = true
        Task {
            repeat {
                readsBatteryAgain = false
                await lookAtBattery()
            } while readsBatteryAgain
            isReadingBattery = false
        }
    }

    private func lookAtBattery() async {
        let reader = system.reader
        // Wattage is only of interest with a charger in.
        let (battery, power) = await systemOffMain {
            let battery = reader.readBattery()
            return (battery, battery?.isPluggedIn == true ? reader.readChargingPower() : nil)
        }
        guard isRunning else { return }
        let found = rules.battery(battery, power: power, now: system.now())
        say(found)
        if found.contains(where: { $0.kind == .charging }) {
            followCharger()
        } else if let battery {
            guard battery.isPluggedIn else { return alerts.withdraw(.charging) }
            alerts.update(.charging(battery, power: power, isSettled: isChargerSettled))
        }
    }

    /// Its wattage, and whether it charges at all, come a little after it.
    private func followCharger() {
        chargerLooks?.cancel()
        isChargerSettled = false
        chargerLooks = Task { [weak self, looks = system.chargerLooks] in
            var waited: TimeInterval = 0
            for (index, look) in looks.enumerated() {
                try? await Task.sleep(for: .seconds(look - waited))
                guard !Task.isCancelled, let self else { return }
                waited = look
                isChargerSettled = index >= looks.count - 2
                readBattery()
            }
        }
    }

    private func sayMemory() async {
        let reader = system.reader
        let vitals = await systemOffMain { reader.readVitals(.memory) }
        if isRunning { say([.memory(vitals.memory)]) }
    }

    /// One round of the slow timer.
    func look() async {
        guard isRunning, !isAsleep else { return }
        let reader = system.reader, now = system.now()
        var found: [SystemAlert] = []
        if settings.cpu {
            let vitals = await systemOffMain { reader.readVitals(.cpu) }
            guard isRunning else { return }
            // Two readings far apart span a sleep, or a pause: start again.
            if let last = lastVitals, let old = last.cpu, let new = vitals.cpu,
               (30...180).contains(vitals.takenAt - last.takenAt),
               let load = SystemMetricsMath.cpuLoad(previous: old, current: new) {
                found += rules.processor(load, now: now)
            }
            // A second look right after the first would leave no time between.
            if lastVitals.map({ vitals.takenAt - $0.takenAt >= 30 }) ?? true { lastVitals = vitals }
        }
        if settings.heat {
            let thermal = await systemOffMain { reader.readThermal(.cpuTemperature) }
            guard isRunning else { return }
            found += rules.heat(thermal, now: now)
        }
        if settings.disk, lastDisks.map({ now.timeIntervalSince($0) >= 240 }) ?? true {
            lastDisks = now
            let volumes = await systemOffMain { reader.readVolumes() }
            guard isRunning else { return }
            let before = rules.warnedVolumes
            found += rules.disks(volumes)
            if rules.warnedVolumes != before { options.set(rules.warnedVolumes.sorted(), "warnedVolumes") }
        }
        say(found)
    }

    /// The notch shows them one after the other.
    private func say(_ found: [SystemAlert]) { found.forEach(alerts.show) }

    /// The kinds that are on, for the preview.
    var chosen: [SystemAlert.Kind] {
        SystemAlert.Kind.allCases.filter {
            switch $0 {
            case .charging: settings.charger
            case .charged: settings.fullBattery
            case .lowBattery: settings.lowBattery
            case .disk: settings.disk
            case .memory: settings.memory
            case .cpu: settings.cpu
            case .heat: settings.heat
            }
        }
    }

    /// Shows what they look like, with made-up figures.
    func preview() { say(chosen.map(SystemAlert.sample)) }

    var settingsView: AnyView? { AnyView(SystemAlertsSettings(module: self)) }
}

private struct SystemAlertsSettings: View {
    @Bindable var module: SystemAlertsModule

    var body: some View {
        typealias S = SystemAlertSettings
        return Group {
            row("Battery low", "At or below", $module.settings.lowBattery, $module.settings.lowBatteryPercent, S.lowBatteryChoices) { "\($0)%" }
            SettingsRowDivider()
            row("Battery charged", "While plugged in, at", $module.settings.fullBattery, $module.settings.fullBatteryPercent, S.fullBatteryChoices) { "\($0)%" }
            SettingsRowDivider()
            SettingsToggleRow("Charger connected", subtitle: "Its wattage, and the time to full. Pick its look in Appearance.", isOn: $module.settings.charger)
            SettingsRowDivider()
            row("Disk nearly full", "When there's less free than", $module.settings.disk, $module.settings.diskFreePercent, S.diskChoices) { "\($0)%" }
            SettingsRowDivider()
            SettingsToggleRow("Memory running out", subtitle: "When macOS says memory pressure is critical.", isOn: $module.settings.memory)
            SettingsRowDivider()
            row("High CPU", "For a whole minute, above", $module.settings.cpu, $module.settings.cpuPercent, S.cpuChoices) { "\($0)%" }
            SettingsRowDivider()
            row("Hot CPU", "At or above", $module.settings.heat, $module.settings.heatCelsius, S.heatChoices) { "\($0)°C" }
            SettingsRowDivider()
            SettingsRow("See them in the notch", subtitle: "Plays the ones that are on, with made-up figures.") {
                Button("Play") { module.preview() }
                    .buttonStyle(SettingsCapsuleButtonStyle())
                    .disabled(module.chosen.isEmpty)
            }
        }
    }

    private func row(
        _ title: String, _ subtitle: String, _ isOn: Binding<Bool>, _ value: Binding<Int>, _ choices: [Int],
        _ text: @escaping (Int) -> String
    ) -> some View {
        SettingsRow(title, subtitle: isOn.wrappedValue ? "\(subtitle) \(text(value.wrappedValue))." : nil) {
            HStack(spacing: 12) {
                if isOn.wrappedValue {
                    SettingsMenuPicker("\(title) limit", selection: value, segments: choices.map { .init($0, text($0)) })
                }
                Toggle(title, isOn: isOn)
                    .labelsHidden()
                    .toggleStyle(SettingsSwitchToggleStyle())
            }
        }
    }
}
