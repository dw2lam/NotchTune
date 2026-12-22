// Ported from Vorssaint (Sources/Vorssaint/Services/SystemMonitor/MonitorAlertService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// Speaks once when a reading goes over its limit, and again only after it
/// has clearly come back (and `quiet` seconds have passed).
struct AlertGate: Equatable {
    private(set) var isOver = false
    private var firedAt: Date?

    init(isOver: Bool = false) { self.isOver = isOver }

    mutating func crossed(over: Bool, cleared: Bool, quiet: TimeInterval = 0, now: Date) -> Bool {
        guard over else {
            if cleared { isOver = false }
            return false
        }
        guard !isOver else { return false }
        isOver = true
        if let firedAt, now.timeIntervalSince(firedAt) < quiet { return false }
        firedAt = now
        return true
    }
}

struct SystemAlertSettings: Equatable {
    var lowBattery = true
    var lowBatteryPercent = 20
    var fullBattery = false
    var fullBatteryPercent = 100
    var charger = false
    var disk = true
    var diskFreePercent = 10
    var memory = true
    var cpu = false
    var cpuPercent = 90
    var heat = false
    var heatCelsius = 95

    static let lowBatteryChoices = [5, 10, 15, 20, 30, 40]
    static let fullBatteryChoices = [80, 85, 90, 95, 100]
    static let diskChoices = [3, 5, 10, 15, 20]
    static let cpuChoices = [70, 80, 90, 95]
    static let heatChoices = [80, 85, 90, 95, 100]

    /// The timer's interval: a minute for processor load and heat, five for
    /// disks alone, none when nothing needs one.
    var interval: TimeInterval? { cpu || heat ? 60 : disk ? 300 : nil }
}

/// Decides what to say. No clocks or system calls of its own.
struct SystemAlertRules {
    static let quiet: TimeInterval = 30 * 60
    /// Discs smaller than this (installers, SD cards) are never "nearly full".
    static let smallestVolume: Int64 = 10_000_000_000

    var settings = SystemAlertSettings() {
        // Turned on again, it speaks up about a battery that's already low.
        didSet { if !settings.lowBattery { low = AlertGate() } }
    }
    /// Volumes already warned about, kept across launches.
    private(set) var warnedVolumes: Set<String> = []

    private var lastBattery: BatteryReading?
    private var low = AlertGate()
    private var full = AlertGate()
    private var pressure = AlertGate()
    private var cpu = AlertGate()
    private var heat = AlertGate()

    init(settings: SystemAlertSettings = SystemAlertSettings(), warnedVolumes: Set<String> = []) {
        self.settings = settings
        self.warnedVolumes = warnedVolumes
    }

    mutating func battery(_ reading: BatteryReading?, now: Date) -> [String] {
        guard let reading else { return [] }
        defer { lastBattery = reading }
        var messages: [String] = []
        if settings.charger, let last = lastBattery, !last.isPluggedIn, reading.isPluggedIn {
            messages.append("Charger connected · \(reading.percent)%")
        }
        let isFull = reading.isPluggedIn && reading.percent >= settings.fullBatteryPercent
        // Already full when we started watching: nothing happened.
        if lastBattery == nil, isFull { full = AlertGate(isOver: true) }
        if full.crossed(
            over: isFull, cleared: !reading.isPluggedIn || reading.percent < settings.fullBatteryPercent - 5, now: now
        ), settings.fullBattery {
            messages.append(reading.percent >= 100 ? "Battery full. You can unplug." : "Battery charged to \(reading.percent)%.")
        }
        if settings.lowBattery, low.crossed(
            over: !reading.isPluggedIn && reading.percent <= settings.lowBatteryPercent,
            cleared: reading.isPluggedIn || reading.percent > settings.lowBatteryPercent + 3, now: now
        ) {
            let left = reading.minutesRemaining.map { ", about \(SystemMetricsFormat.duration($0))" } ?? ""
            messages.append("Battery low: \(reading.percent)% left\(left).")
        }
        return messages
    }

    mutating func memory(_ level: MemoryPressure, now: Date) -> [String] {
        let crossed = pressure.crossed(over: level == .critical, cleared: level == .normal, quiet: Self.quiet, now: now)
        return crossed && settings.memory ? ["Memory is running out. Quit an app you're not using."] : []
    }

    mutating func disks(_ volumes: [VolumeReading]) -> [String] {
        guard settings.disk else { return [] }
        var messages: [String] = []
        for volume in volumes where volume.totalBytes >= Self.smallestVolume {
            let free = Double(volume.availableBytes) / Double(volume.totalBytes) * 100
            if free < Double(settings.diskFreePercent) {
                if warnedVolumes.insert(volume.path).inserted {
                    messages.append("\(volume.name) is nearly full: \(SystemMetricsFormat.bytes(volume.availableBytes)) left.")
                }
            } else if free > Double(settings.diskFreePercent) + 2 {
                warnedVolumes.remove(volume.path)
            }
        }
        // An unplugged drive isn't forgotten; the list just can't grow for ever.
        if warnedVolumes.count > 32 { warnedVolumes.formIntersection(volumes.map(\.path)) }
        return messages
    }

    /// `load` is the average since the last look, so a burst never counts.
    mutating func processor(_ load: Double, now: Date) -> [String] {
        let percent = load * 100, limit = Double(settings.cpuPercent)
        let crossed = cpu.crossed(over: percent >= limit, cleared: percent < limit - 10, quiet: Self.quiet, now: now)
        return crossed && settings.cpu ? ["Your Mac is working hard: CPU at \(SystemMetricsFormat.percent(load)) for a minute."] : []
    }

    mutating func heat(_ reading: ThermalReading, now: Date) -> [String] {
        let isThrottled = reading.thermalState.rawValue >= ThermalPressure.serious.rawValue
        let limit = Double(settings.heatCelsius)
        // Without a temperature, macOS's own verdict will do.
        let isHot = reading.cpuCelsius.map { $0 >= limit } ?? isThrottled
        let isCool = reading.cpuCelsius.map { $0 < limit - 8 } ?? !isThrottled
        guard heat.crossed(over: isHot, cleared: isCool, quiet: Self.quiet, now: now), settings.heat else { return [] }
        return [reading.cpuCelsius.map { "Your Mac is hot: CPU at \(SystemMetricsFormat.celsius($0))." } ?? "Your Mac is hot and slowing down."]
    }
}
