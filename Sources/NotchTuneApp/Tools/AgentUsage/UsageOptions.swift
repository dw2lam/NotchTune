import Foundation

/// What the user chose for Usage & Limits. Unknown or damaged values read
/// as the default.
struct UsageOptions: Equatable, Sendable {
    enum Content: String, CaseIterable, Sendable {
        case both, limits, totals

        var title: String {
            switch self {
            case .both: "Limits and today's use"
            case .limits: "Limits only"
            case .totals: "Today's use only"
            }
        }
    }

    static let warningChoices = [0, 50, 75, 80, 90, 95]
    static let valueAlertChoices = [0, 5, 10, 25, 50, 100, 250]
    static let maximumCodexHomes = 8

    var agents = Set(UsageAgent.allCases)
    var period = UsagePeriod.today
    var content = Content.both
    var showsValue = true
    var showsRemaining = false
    var showsModelLimits = true
    /// Percent used from which a limit is marked; 0 never marks.
    var warnAt = 80
    var notifiesLimits = false
    /// Dollars of a day's value worth a notice; 0 for none.
    var valueAlert = 0
    var codexHomes: [String] = []

    var showsLimits: Bool { content != .totals }
    var showsTotals: Bool { content != .limits }

    private static let prefix = ToolFeatureID.agentUsage.defaultsPrefix

    init() {}

    init(defaults: UserDefaults) {
        self.init()
        func value(_ key: String) -> Any? { defaults.object(forKey: Self.prefix + key) }
        func flag(_ key: String, _ fallback: Bool) -> Bool { value(key) as? Bool ?? fallback }
        if let names = value("agents") as? [String] { agents = Set(names.compactMap(UsageAgent.init(rawValue:))) }
        period = (value("period") as? String).flatMap(UsagePeriod.init(rawValue:)) ?? period
        content = (value("content") as? String).flatMap(Content.init(rawValue:)) ?? content
        showsValue = flag("showsValue", showsValue)
        showsRemaining = flag("showsRemaining", showsRemaining)
        showsModelLimits = flag("showsModelLimits", showsModelLimits)
        notifiesLimits = flag("notifiesLimits", notifiesLimits)
        if let percent = value("warnAt") as? Int, Self.warningChoices.contains(percent) { warnAt = percent }
        if let dollars = value("valueAlert") as? Int, Self.valueAlertChoices.contains(dollars) { valueAlert = dollars }
        if let homes = value("codexHomes") as? [String] {
            var known = Set<String>()
            codexHomes = Array(homes.filter { $0.hasPrefix("/") && known.insert($0).inserted }.prefix(Self.maximumCodexHomes))
        }
    }

    func save(_ defaults: UserDefaults) {
        func set(_ value: Any, _ key: String) { defaults.set(value, forKey: Self.prefix + key) }
        set(UsageAgent.allCases.filter(agents.contains).map(\.rawValue), "agents")
        set(period.rawValue, "period")
        set(content.rawValue, "content")
        set(showsValue, "showsValue")
        set(showsRemaining, "showsRemaining")
        set(showsModelLimits, "showsModelLimits")
        set(warnAt, "warnAt")
        set(notifiesLimits, "notifiesLimits")
        set(valueAlert, "valueAlert")
        set(codexHomes, "codexHomes")
    }
}
