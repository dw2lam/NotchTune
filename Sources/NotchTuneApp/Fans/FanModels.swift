import Foundation
import NotchTuneFanKit

// The fan settings the user picks, and the pure rules that turn them into
// speeds. Speeds are kept as a LEVEL, 0 (the fan's own minimum) to 1 (its
// maximum), so a preset means the same on every Mac and on every fan of a
// Mac whose fans differ; the UI shows them in rpm.

struct FanCurvePoint: Codable, Equatable, Sendable {
    var celsius: Double
    var level: Double

    init(_ celsius: Double, _ level: Double) {
        self.celsius = celsius
        self.level = level
    }
}

/// Temperature → level, straight lines between the points, flat beyond
/// the first and last.
struct FanCurve: Codable, Equatable, Sendable {
    var points: [FanCurvePoint]

    static let minPoints = 2
    static let maxPoints = 6
    /// The editor's temperature axis.
    static let temperatureRange: ClosedRange<Double> = 30...100
    /// Points stay at least this far apart, so the curve stays a function.
    static let minimumSpacing: Double = 1

    init(_ points: [FanCurvePoint]) {
        self.points = points
    }

    func level(at celsius: Double) -> Double {
        let sorted = points.sorted { $0.celsius < $1.celsius }
        guard let first = sorted.first, let last = sorted.last else { return 1 }
        if celsius <= first.celsius { return Self.clampLevel(first.level) }
        if celsius >= last.celsius { return Self.clampLevel(last.level) }
        for (lower, upper) in zip(sorted, sorted.dropFirst()) where celsius <= upper.celsius {
            let span = upper.celsius - lower.celsius
            guard span > 0 else { return Self.clampLevel(upper.level) }
            let t = (celsius - lower.celsius) / span
            return Self.clampLevel(lower.level + (upper.level - lower.level) * t)
        }
        return Self.clampLevel(last.level)
    }

    /// Sorted, inside the axes, at least `minimumSpacing` apart, between
    /// `minPoints` and `maxPoints` points.
    func normalized() -> FanCurve {
        var sorted = points
            .map { FanCurvePoint(Self.clampCelsius($0.celsius), Self.clampLevel($0.level)) }
            .sorted { $0.celsius < $1.celsius }
        if sorted.count > Self.maxPoints { sorted = Array(sorted.prefix(Self.maxPoints)) }
        var result: [FanCurvePoint] = []
        for point in sorted {
            if let previous = result.last, point.celsius - previous.celsius < Self.minimumSpacing {
                let nudged = previous.celsius + Self.minimumSpacing
                guard nudged <= Self.temperatureRange.upperBound else { continue }
                result.append(FanCurvePoint(nudged, point.level))
            } else {
                result.append(point)
            }
        }
        if result.count < Self.minPoints { return Self.balanced }
        return FanCurve(result)
    }

    static func clampLevel(_ level: Double) -> Double {
        level.isFinite ? min(1, max(0, level)) : 1
    }

    static func clampCelsius(_ celsius: Double) -> Double {
        min(temperatureRange.upperBound, max(temperatureRange.lowerBound, celsius.isFinite ? celsius : temperatureRange.upperBound))
    }

    /// Tuned to the CPU cores' own sensors (which run ~10 °C above the die
    /// average the first version used). Below the first point macOS runs
    /// the fans, so a cool Mac stays silent with its fans stopped.
    static let quiet = FanCurve([FanCurvePoint(65, 0), FanCurvePoint(80, 0.15), FanCurvePoint(90, 0.55), FanCurvePoint(97, 1)])
    static let balanced = FanCurve([FanCurvePoint(55, 0), FanCurvePoint(70, 0.25), FanCurvePoint(82, 0.6), FanCurvePoint(92, 1)])
    /// The first version's defaults, to update copies nobody edited.
    static let legacyQuiet = FanCurve([FanCurvePoint(55, 0), FanCurvePoint(72, 0.12), FanCurvePoint(85, 0.55), FanCurvePoint(95, 1)])
    static let legacyBalanced = FanCurve([FanCurvePoint(45, 0), FanCurvePoint(62, 0.25), FanCurvePoint(78, 0.6), FanCurvePoint(90, 1)])

    /// Below the first point, when it asks for the slowest speed: leave the
    /// fans to macOS (which can stop them) rather than hold them at minimum.
    func handsBackToSystem(at celsius: Double) -> Bool {
        guard let first = points.min(by: { $0.celsius < $1.celsius }) else { return false }
        return first.level <= 0 && celsius < first.celsius
    }
}

enum FanPresetKind: Codable, Equatable, Sendable {
    case fixed(level: Double)
    case curve(FanCurve)
}

struct FanPreset: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var kind: FanPresetKind
    /// The fans it drives (0-based); nil drives them all. Fans left out
    /// stay automatic.
    var fans: [Int]?

    init(id: UUID = UUID(), name: String, kind: FanPresetKind, fans: [Int]? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.fans = fans
    }

    func drives(fan: Int) -> Bool {
        fans.map { $0.contains(fan) } ?? true
    }
}

/// What the fans should do.
enum FanSelection: Codable, Equatable, Hashable, Sendable {
    /// Apple's own control. NotchTune does nothing.
    case automatic
    case fullSpeed
    case preset(UUID)
}

/// Everything saved, versioned so a later format can migrate.
struct FanSettings: Codable, Equatable {
    static let currentVersion = 1

    var version: Int = FanSettings.currentVersion
    var presets: [FanPreset]
    var selection: FanSelection

    static let defaultPresets = [
        FanPreset(id: UUID(uuidString: "6B1F2C1E-0A51-4F57-9C3B-6E9C1D7A0001")!, name: "Quiet", kind: .curve(.quiet)),
        FanPreset(id: UUID(uuidString: "6B1F2C1E-0A51-4F57-9C3B-6E9C1D7A0002")!, name: "Balanced", kind: .curve(.balanced)),
        FanPreset(id: UUID(uuidString: "6B1F2C1E-0A51-4F57-9C3B-6E9C1D7A0003")!, name: "Steady", kind: .fixed(level: 0.45)),
    ]

    static let `default` = FanSettings(presets: defaultPresets, selection: .automatic)

    func preset(_ id: UUID) -> FanPreset? {
        presets.first { $0.id == id }
    }
}

/// Saves `FanSettings` as JSON in the app's own defaults.
final class FanSettingsStore {
    static let key = "fans.settings"

    private let defaults: UserDefaults
    /// Set when the saved settings come from a newer NotchTune: they're left
    /// alone (defaults are used) rather than overwritten by an older build.
    private(set) var isReadOnly = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private struct VersionProbe: Decodable {
        var version: Int
    }

    func load() -> FanSettings {
        guard let data = defaults.data(forKey: Self.key) else { return .default }
        guard let probe = try? JSONDecoder().decode(VersionProbe.self, from: data) else { return .default }
        if probe.version > FanSettings.currentVersion {
            isReadOnly = true
            return .default
        }
        // Version 1 is the first; later versions migrate from here.
        guard var settings = try? JSONDecoder().decode(FanSettings.self, from: data) else { return .default }
        settings.version = FanSettings.currentVersion
        if case .preset(let id) = settings.selection, settings.preset(id) == nil {
            settings.selection = .automatic
        }
        // Built-in curves the user never edited follow the retuned defaults.
        for index in settings.presets.indices {
            switch settings.presets[index].kind {
            case .curve(FanCurve.legacyQuiet): settings.presets[index].kind = .curve(.quiet)
            case .curve(FanCurve.legacyBalanced): settings.presets[index].kind = .curve(.balanced)
            default: break
            }
        }
        return settings
    }

    func save(_ settings: FanSettings) {
        guard !isReadOnly, let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

/// Level ↔ rpm for one fan.
enum FanLevel {
    static func rpm(_ level: Double, minRPM: Double, maxRPM: Double) -> Double {
        minRPM + (maxRPM - minRPM) * FanCurve.clampLevel(level)
    }

    static func level(rpm: Double, minRPM: Double, maxRPM: Double) -> Double {
        guard maxRPM > minRPM else { return 1 }
        return FanCurve.clampLevel((rpm - minRPM) / (maxRPM - minRPM))
    }
}

/// Damps a curve on the way down: rises are followed at once, falls only
/// once the temperature has dropped `hysteresis` °C below the last
/// temperature used, so a CPU hovering at a curve point doesn't make the
/// fans hunt.
struct FanCurveFollower: Equatable {
    var hysteresis: Double = 3
    private(set) var anchor: Double?

    mutating func temperature(for celsius: Double) -> Double {
        if let anchor, celsius < anchor, anchor - celsius < hysteresis {
            return anchor
        }
        anchor = celsius
        return celsius
    }

    mutating func reset() {
        anchor = nil
    }
}

/// Forces full speed while the Mac is running hot, whatever the preset:
/// on at `engageCelsius` or macOS's serious/critical thermal state, off
/// again only once below `releaseCelsius` and back to nominal/fair.
///
/// Apple silicon is meant to work hot: an M5 Pro building code averages
/// 86 to 92 °C across its cores with macOS reporting no strain, whether the
/// fans run at 5,000 or 7,800 rpm. Limits inside that range would take the
/// fans from their owner for as long as the work lasts.
enum FanThermalSafety {
    #if arch(arm64)
    static let engageCelsius: Double = 100
    static let releaseCelsius: Double = 93
    #else
    static let engageCelsius: Double = 95
    static let releaseCelsius: Double = 85
    #endif

    static func isEngaged(previously: Bool, celsius: Double?, state: ThermalPressure) -> Bool {
        let stressed = state.rawValue >= ThermalPressure.serious.rawValue
        if stressed { return true }
        if let celsius, celsius >= engageCelsius { return true }
        guard previously else { return false }
        guard let celsius else { return false }
        return celsius > releaseCelsius
    }
}

/// Full speed for a while, then back to whatever was selected.
struct FanBoost: Equatable, Sendable {
    static let durations = [5, 15, 30]

    var endsAt: Date
    var minutes: Int

    init(minutes: Int, from now: Date) {
        self.minutes = minutes
        self.endsAt = now.addingTimeInterval(TimeInterval(minutes * 60))
    }

    func remaining(at now: Date) -> TimeInterval {
        max(0, endsAt.timeIntervalSince(now))
    }

    func isExpired(at now: Date) -> Bool {
        remaining(at: now) <= 0
    }

    /// "14:32" for the countdown.
    static func countdown(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// What to tell one fan.
enum FanCommand: Equatable, Sendable {
    case automatic
    case target(Double)

    /// Close enough not to bother the SMC again.
    func isClose(to other: FanCommand?) -> Bool {
        switch (self, other) {
        case (.automatic, .automatic?): true
        case (.target(let a), .target(let b)?): abs(a - b) < FanPlanner.resendThreshold
        default: false
        }
    }
}

/// A fan's range, from the app's own (unprivileged) SMC reading.
struct FanRange: Equatable, Sendable {
    var index: Int
    var minRPM: Double
    var maxRPM: Double
}

enum FanPlanner {
    /// Smaller changes than this aren't written (the fans can't tell).
    static let resendThreshold: Double = 25

    /// The command for every fan. Safety and Boost beat the selection; a
    /// curve with no temperature to go on runs at full speed.
    static func plan(
        selection: FanSelection,
        presets: [FanPreset],
        isBoosting: Bool,
        isSafetyEngaged: Bool,
        curveCelsius: Double?,
        fans: [FanRange]
    ) -> [Int: FanCommand] {
        var plan: [Int: FanCommand] = [:]
        for fan in fans {
            plan[fan.index] = command(
                for: fan,
                selection: selection,
                presets: presets,
                full: isBoosting || isSafetyEngaged,
                curveCelsius: curveCelsius
            )
        }
        return plan
    }

    private static func command(
        for fan: FanRange,
        selection: FanSelection,
        presets: [FanPreset],
        full: Bool,
        curveCelsius: Double?
    ) -> FanCommand {
        func at(_ level: Double) -> FanCommand {
            .target(FanLevel.rpm(level, minRPM: fan.minRPM, maxRPM: fan.maxRPM).rounded())
        }
        if full { return at(1) }
        switch selection {
        case .automatic:
            return .automatic
        case .fullSpeed:
            return at(1)
        case .preset(let id):
            guard let preset = presets.first(where: { $0.id == id }) else { return .automatic }
            guard preset.drives(fan: fan.index) else { return .automatic }
            switch preset.kind {
            case .fixed(let level):
                return at(level)
            case .curve(let curve):
                guard let curveCelsius else { return at(1) }
                if curve.handsBackToSystem(at: curveCelsius) { return .automatic }
                return at(curve.level(at: curveCelsius))
            }
        }
    }
}
