import SwiftUI

/// Notices in the notch for the battery, disks, memory, load and heat. The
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
        var notice: (@MainActor (String) -> Void)?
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
    @ObservationIgnored private var lastVitals: VitalsSample?
    @ObservationIgnored private var lastDisks: Date?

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
                guard let self else { return }
                self.say(self.rules.memory(level, now: self.system.now()))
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

    private func readBattery() {
        guard !isReadingBattery else { return }
        isReadingBattery = true
        Task { await lookAtBattery() }
    }

    func lookAtBattery() async {
        let reader = system.reader
        let battery = await systemOffMain { reader.readBattery() }
        isReadingBattery = false
        guard isRunning else { return }
        say(rules.battery(battery, now: system.now()))
    }

    /// One round of the slow timer.
    func look() async {
        guard isRunning, !isAsleep else { return }
        let reader = system.reader, now = system.now()
        var messages: [String] = []
        if settings.cpu {
            let vitals = await systemOffMain { reader.readVitals(.cpu) }
            guard isRunning else { return }
            // Two readings far apart span a sleep, or a pause: start again.
            if let last = lastVitals, let old = last.cpu, let new = vitals.cpu,
               (30...180).contains(vitals.takenAt - last.takenAt),
               let load = SystemMetricsMath.cpuLoad(previous: old, current: new) {
                messages += rules.processor(load, now: now)
            }
            // A second look right after the first would leave no time between.
            if lastVitals.map({ vitals.takenAt - $0.takenAt >= 30 }) ?? true { lastVitals = vitals }
        }
        if settings.heat {
            let thermal = await systemOffMain { reader.readThermal(.cpuTemperature) }
            guard isRunning else { return }
            messages += rules.heat(thermal, now: now)
        }
        if settings.disk, lastDisks.map({ now.timeIntervalSince($0) >= 240 }) ?? true {
            lastDisks = now
            let volumes = await systemOffMain { reader.readVolumes() }
            guard isRunning else { return }
            let before = rules.warnedVolumes
            messages += rules.disks(volumes)
            if rules.warnedVolumes != before { options.set(rules.warnedVolumes.sorted(), "warnedVolumes") }
        }
        say(messages)
    }

    /// The notch holds one notice at a time, so things found together are
    /// said together.
    private func say(_ messages: [String]) {
        guard !messages.isEmpty else { return }
        let text = messages.joined(separator: " ")
        if let notice = system.notice { notice(text) } else { context.notice(text) }
    }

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
            SettingsToggleRow("Charger connected", isOn: $module.settings.charger)
            SettingsRowDivider()
            row("Disk nearly full", "When there's less free than", $module.settings.disk, $module.settings.diskFreePercent, S.diskChoices) { "\($0)%" }
            SettingsRowDivider()
            SettingsToggleRow("Memory running out", subtitle: "When macOS says memory pressure is critical.", isOn: $module.settings.memory)
            SettingsRowDivider()
            row("High CPU", "For a whole minute, above", $module.settings.cpu, $module.settings.cpuPercent, S.cpuChoices) { "\($0)%" }
            SettingsRowDivider()
            row("Hot CPU", "At or above", $module.settings.heat, $module.settings.heatCelsius, S.heatChoices) { "\($0)°C" }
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
