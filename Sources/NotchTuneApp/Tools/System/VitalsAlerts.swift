import SwiftUI

extension SystemAlert.Kind {
    /// Its switch.
    var isOn: WritableKeyPath<SystemAlertSettings, Bool> {
        switch self {
        case .charging: \.charger
        case .charged: \.fullBattery
        case .lowBattery: \.lowBattery
        case .disk: \.disk
        case .memory: \.memory
        case .cpu: \.cpu
        case .heat: \.heat
        }
    }

    /// The figure it speaks up at, and the ones to choose from.
    var limit: (value: WritableKeyPath<SystemAlertSettings, Int>, choices: [Int], unit: String)? {
        typealias S = SystemAlertSettings
        return switch self {
        case .charging, .memory: nil
        case .charged: (\.fullBatteryPercent, S.fullBatteryChoices, "%")
        case .lowBattery: (\.lowBatteryPercent, S.lowBatteryChoices, "%")
        case .disk: (\.diskFreePercent, S.diskChoices, "%")
        case .cpu: (\.cpuPercent, S.cpuChoices, "%")
        case .heat: (\.heatCelsius, S.heatChoices, "°C")
        }
    }

    var settingsTitle: String {
        switch self {
        case .charging: "Charger connected"
        case .charged: "Battery charged"
        case .lowBattery: "Battery low"
        case .disk: "Disk nearly full"
        case .memory: "Memory running out"
        case .cpu: "High CPU"
        case .heat: "Hot CPU"
        }
    }

    /// When it speaks up; ends in the limit where there is one.
    var settingsDetail: String {
        switch self {
        case .charging: "Its wattage, and the time to full. Pick its look in Appearance."
        case .charged: "While plugged in, at"
        case .lowBattery: "At or below"
        case .disk: "When there's less free than"
        case .memory: "When macOS says memory pressure is critical."
        case .cpu: "For a whole minute, above"
        case .heat: "At or above"
        }
    }
}

extension VitalsWidget {
    /// The alerts about what it shows.
    var alerts: [SystemAlert.Kind] {
        switch self {
        case .cpu: [.cpu, .heat]
        case .memory: [.memory]
        case .battery: [.lowBattery, .charged, .charging]
        case .storage: [.disk]
        case .gpu, .fans, .network: []
        }
    }
}

/// The system alerts, as the widgets offer them: one that's on is one that
/// will come out of the notch, so with the feature off they all read off.
@MainActor
struct VitalsAlerts {
    let store: ToolFeatureStore
    let module: SystemAlertsModule

    init?(_ tools: ToolHost) {
        guard let module = tools.module(.systemAlerts) as? SystemAlertsModule else { return nil }
        (store, self.module) = (tools.store, module)
    }

    init(store: ToolFeatureStore, module: SystemAlertsModule) { (self.store, self.module) = (store, module) }

    func isOn(_ kind: SystemAlert.Kind) -> Bool {
        store.isEnabled(.systemAlerts) && module.settings[keyPath: kind.isOn]
    }

    /// The first one turned on turns the feature on, and brings none of the
    /// others with it: they read off too.
    func set(_ kind: SystemAlert.Kind, _ isOn: Bool) {
        var settings = module.settings
        if isOn, !store.isEnabled(.systemAlerts) {
            for other in SystemAlert.Kind.allCases { settings[keyPath: other.isOn] = false }
        }
        settings[keyPath: kind.isOn] = isOn
        module.settings = settings
        if isOn { store.setEnabled(.systemAlerts, true) }
    }

    func binding(_ kind: SystemAlert.Kind) -> Binding<Bool> {
        Binding(get: { isOn(kind) }, set: { set(kind, $0) })
    }

    func limit(_ kind: SystemAlert.Kind) -> Binding<Int>? {
        guard let limit = kind.limit else { return nil }
        return Binding(get: { module.settings[keyPath: limit.value] }, set: { module.settings[keyPath: limit.value] = $0 })
    }
}

/// One widget's alerts in Settings: a switch each, and its limit once on.
struct VitalsAlertRows: View {
    let alerts: VitalsAlerts
    let kinds: [SystemAlert.Kind]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(kinds, id: \.self) { kind in
                if kind != kinds.first { SettingsRowDivider() }
                row(kind)
            }
        }
    }

    private func row(_ kind: SystemAlert.Kind) -> some View {
        let isOn = alerts.isOn(kind), limit = alerts.limit(kind)
        let detail = limit.map { "\(kind.settingsDetail) \($0.wrappedValue)\(kind.limit?.unit ?? "")." } ?? kind.settingsDetail
        return SettingsRow(kind.settingsTitle, subtitle: isOn || limit == nil ? detail : nil) {
            HStack(spacing: 12) {
                if isOn, let limit, let choices = kind.limit {
                    SettingsMenuPicker("\(kind.settingsTitle) limit", selection: limit, segments: choices.choices.map { .init($0, "\($0)\(choices.unit)") })
                }
                Toggle(kind.settingsTitle, isOn: alerts.binding(kind))
                    .labelsHidden()
                    .toggleStyle(SettingsSwitchToggleStyle())
            }
        }
    }
}
