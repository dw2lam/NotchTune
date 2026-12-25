import CoreGraphics
import Foundation

/// How the Vitals tab lays its widgets out. The widgets, their order and
/// their options are the same in every one.
enum VitalsLook: String, CaseIterable, Codable, Sendable {
    /// Every widget's own card, all open at once.
    case detailed
    /// How the Mac is doing, the main figures in a row, then the disks and
    /// the network. A click puts a widget's details where the first line was.
    case overview
    /// One column, with the details of one beside it.
    case list
    /// How the Mac is doing, over small figures.
    case summary

    var title: String {
        switch self {
        case .detailed: "Detailed"
        case .overview: "Overview"
        case .list: "List"
        case .summary: "Summary"
        }
    }
}

/// Where the widgets go in the looks that draw each as a figure. Pure, like
/// `VitalsGridPacking`.
enum VitalsFigurePacking {
    static let spacing: CGFloat = 7
    /// The list's column; its details take the rest.
    static let listWidth: CGFloat = 262
    static let listRow: CGFloat = 30
    /// The details beside the list, as tall as all seven rows.
    static let listHeight: CGFloat = 7 * listRow + 6
    /// The card over the overview's figures.
    static let cardHeight: CGFloat = 118

    /// A frame for each of `widgets`, in their order, and the height of all.
    /// The overview keeps the disks and the network under the figures.
    static func frames(_ look: VitalsLook, _ widgets: [VitalsWidget], width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        var frames = [CGRect](repeating: .zero, count: widgets.count)
        var y: CGFloat = 0
        func place(_ indices: [Int], perRow: Int, height: CGFloat, gap: CGFloat) {
            for row in balanced(indices, perRow: perRow) {
                if y > 0 { y += gap }
                let each = (width - gap * CGFloat(row.count - 1)) / CGFloat(row.count)
                for (column, index) in row.enumerated() {
                    frames[index] = CGRect(x: CGFloat(column) * (each + gap), y: y, width: each, height: height)
                }
                y += height
            }
        }
        let all = Array(widgets.indices)
        switch look {
        case .detailed: break
        case .overview:
            place(all.filter { !widgets[$0].isFullWidth }, perRow: 5, height: 68, gap: spacing)
            place(all.filter { widgets[$0].isFullWidth }, perRow: 2, height: 36, gap: spacing)
        case .list:
            place(all, perRow: 1, height: listRow, gap: 1)
        case .summary:
            place(all, perRow: 4, height: 50, gap: spacing)
        }
        return (frames, y)
    }

    /// Rows of at most `perRow`, as even as they go, the fuller ones first.
    static func balanced(_ indices: [Int], perRow: Int) -> [[Int]] {
        guard !indices.isEmpty else { return [] }
        let rows = (indices.count + perRow - 1) / perRow
        var left = indices[...]
        return (0..<rows).map { row in
            let count = (left.count + (rows - row) - 1) / (rows - row)
            defer { left = left.dropFirst(count) }
            return Array(left.prefix(count))
        }
    }

    /// Where `dragged` goes with the pointer at `point`, as an index among
    /// the shown widgets: the place of the one it's over. Goes by where they
    /// belong, not where they are, so one still sliding aside doesn't swap back.
    static func dropIndex(
        dragged: VitalsWidget, at point: CGPoint, look: VitalsLook, shown: [VitalsWidget], width: CGFloat
    ) -> Int? {
        zip(shown, frames(look, shown, width: width).frames).enumerated().first { _, place in
            place.0 != dragged && place.1.contains(point)
                && (look != .overview || place.0.isFullWidth == dragged.isFullWidth)
        }?.offset
    }
}

/// Whether a figure needs looking at. Only then does it take a colour.
enum VitalsConcern: Int, Comparable, Sendable {
    case none, watch, act

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    static func cpu(_ load: Double?, celsius: Double?, state: ThermalPressure?) -> Self {
        max((load ?? 0) >= 0.9 ? .act : .none, heat(celsius, state: state))
    }

    static func heat(_ celsius: Double?, state: ThermalPressure?) -> Self {
        if (celsius ?? 0) >= 95 || state == .critical { return .act }
        return state == .serious ? .watch : .none
    }

    static func memory(_ pressure: MemoryPressure?) -> Self {
        switch pressure {
        case .critical: .act
        case .warning: .watch
        case .normal, nil: .none
        }
    }

    static func battery(_ battery: BatteryReading?) -> Self {
        guard let battery else { return .none }
        if !battery.isPluggedIn, battery.percent <= 20 { return battery.percent <= 10 ? .act : .watch }
        return battery.health?.condition == .serviceRecommended ? .watch : .none
    }

    /// Installers and memory cards are often full; that's no worry.
    static func volume(_ volume: VolumeReading) -> Self {
        guard volume.totalBytes >= SystemAlertRules.smallestVolume else { return .none }
        return volume.usedFraction >= 0.97 ? .act : volume.usedFraction >= 0.9 ? .watch : .none
    }
}

/// How the Mac is doing, in a sentence: what `Overview` and `Summary` say
/// first. Only about the widgets on the tab.
struct VitalsSummary: Equatable, Sendable {
    var title: String
    var line: String
    var concern: VitalsConcern = .none

    struct Readings {
        var cpuLoad: Double?
        /// The last few seconds, so one busy moment doesn't change the words.
        var cpuHistory: [Double] = []
        var thermal: ThermalReading?
        var memory: MemoryReading?
        var battery: BatteryReading?
        var volumes: [VolumeReading] = []
        var unit = VitalsTemperatureUnit.system
    }

    init(title: String, line: String, concern: VitalsConcern = .none) {
        (self.title, self.line, self.concern) = (title, line, concern)
    }

    init(_ r: Readings, shown: [VitalsWidget]) {
        struct Worry { var title: String, line: String, concern: VitalsConcern, isWork = false }
        var worries: [Worry] = []
        let recent = r.cpuHistory.suffix(8)
        let load = recent.isEmpty ? r.cpuLoad : recent.reduce(0, +) / Double(recent.count)

        // Without fans, that widget is how hot the Mac is.
        if shown.contains(.cpu) || (shown.contains(.fans) && r.thermal?.fans.isEmpty == true) {
            let celsius = shown.contains(.cpu) ? r.thermal?.cpuCelsius : nil
            let heat = VitalsConcern.heat(celsius, state: r.thermal?.thermalState)
            if heat > .none {
                worries.append(Worry(
                    title: "Your Mac is hot", line: celsius.map { "CPU at \(r.unit.format($0))" } ?? "macOS is slowing it down",
                    concern: heat, isWork: true
                ))
            }
        }
        if shown.contains(.cpu), let load, load >= 0.9 {
            worries.append(Worry(title: "The CPU is busy", line: "CPU at \(SystemMetricsFormat.percent(load))", concern: .act, isWork: true))
        }
        if shown.contains(.memory), let memory = r.memory, VitalsConcern.memory(memory.pressure) > .none {
            worries.append(Worry(
                title: "Memory is tight", line: "\(SystemMetricsFormat.memory(memory, style: .value)) of memory in use",
                concern: .memory(memory.pressure), isWork: true
            ))
        }
        if shown.contains(.battery), let battery = r.battery, VitalsConcern.battery(battery) > .none {
            let isLow = !battery.isPluggedIn && battery.percent <= 20
            worries.append(Worry(
                title: isLow ? "Battery is low" : "The battery needs service",
                line: isLow ? "Battery at \(battery.percent)%" + (battery.minutesRemaining.map { ", \(SystemMetricsFormat.duration($0)) left" } ?? "")
                    : "macOS recommends a service",
                concern: .battery(battery)
            ))
        }
        if shown.contains(.storage), let disk = r.volumes.filter({ VitalsConcern.volume($0) > .none }).max(by: { $0.usedFraction < $1.usedFraction }) {
            worries.append(Worry(
                title: "\(disk.name) is nearly full", line: "\(SystemMetricsFormat.bytes(disk.availableBytes)) free on \(disk.name)",
                concern: .volume(disk)
            ))
        }

        if let first = worries.first {
            title = worries.count > 1 ? (first.isWork ? "Your Mac is working hard" : "A few things need you") : first.title
            line = worries.prefix(2).map(\.line).joined(separator: ". ") + "."
            concern = worries.map(\.concern).max() ?? .none
            return
        }
        if let battery = r.battery, shown.contains(.battery) {
            title = "All good"
            let time = battery.minutesRemaining.map(SystemMetricsFormat.duration)
            line = battery.isCharging ? time.map { "Charging, full in \($0)." } ?? "Charging."
                : battery.isPluggedIn ? "Plugged in, battery at \(battery.percent)%."
                : time.map { "\($0) of battery left." } ?? "Battery at \(battery.percent)%."
        } else if let load, shown.contains(.cpu) {
            title = "All good"
            line = "CPU at \(SystemMetricsFormat.percent(load))" + (r.thermal?.cpuCelsius.map { ", \(r.unit.format($0))." } ?? ".")
        } else if r.memory != nil || r.thermal != nil || !r.volumes.isEmpty {
            (title, line) = ("All good", "Nothing needs you.")
        } else {
            (title, line) = ("Having a look", "The first figures are on their way.")
        }
    }
}
