import Foundation

/// How fast a charger fills this battery, and how long it takes, in the first
/// minutes, when macOS has "no estimate" yet.
enum ChargeEstimate {
    enum Pace: Equatable { case slow, normal, fast }

    /// Three cells in a row, as in every MacBook macOS 14 runs on.
    private static let volts = 11.55

    static func wattHours(_ milliampHours: Int) -> Double { Double(milliampHours) * volts / 1000 }

    /// Fast from the wattage Apple calls that for each MacBook: 67 W for an
    /// Air, 96 W for a 14-inch Pro, 140 W for a 16-inch one.
    static func pace(watts: Double, designCapacity: Int?) -> Pace {
        guard let designCapacity, designCapacity > 0 else { return .normal }
        let share = watts / wattHours(designCapacity)
        return share >= 1.2 ? .fast : share < 0.4 ? .slow : .normal
    }

    /// Minutes until it's full: steady up to 80%, then slower and slower,
    /// whatever the charger. Nil when too little is left over to say.
    static func minutes(percent: Int, fullCapacity: Int?, adapterWatts: Double?, power: BatteryPower?) -> Int? {
        guard let fullCapacity, fullCapacity > 0, percent < 100 else { return nil }
        let whole = wattHours(fullCapacity)
        // What goes in now, once it has got going; what the charger has left
        // over until then.
        let measured = power?.batteryWatts.flatMap { $0 >= 8 ? $0 : nil }
        let spare = adapterWatts.map { $0 * 0.9 - (power?.systemWatts ?? 10) }
        guard let into = (percent < 80 ? measured : nil) ?? spare, into >= 5 else { return nil }
        let watts = min(into, whole * 0.8), share = Double(percent) / 100
        let steady = max(0, 0.8 - share) * whole / watts
        let last = min(0.2, 1 - share)
        let minutes = (steady + max(last * whole / watts, last / 0.2 * 0.7)) * 60
        return minutes < 600 ? Int(minutes.rounded()) : nil
    }

    /// As exact as a guess can be: to 5 minutes, to 10 past the hour.
    static func rounded(_ minutes: Int) -> Int {
        let step = minutes > 60 ? 10 : 5
        return max(5, Int((Double(minutes) / Double(step)).rounded()) * step)
    }
}

extension SystemAlert {
    /// The charger went in. `isSettled` once macOS has had a few seconds to
    /// start charging.
    static func charging(_ battery: BatteryReading, power: BatteryPower?, isSettled: Bool = false) -> SystemAlert {
        let rated = battery.health?.adapterWatts.map(Double.init), watts = rated ?? power?.inputWatts
        let isFull = battery.percent >= 100
        let title = if isFull || !battery.isCharging {
            "Charger connected"
        } else {
            switch ChargeEstimate.pace(watts: watts ?? 0, designCapacity: watts == nil ? nil : battery.health?.designCapacity) {
            case .fast: "Fast charging"
            case .normal: "Charging"
            case .slow: "Slow charging"
            }
        }
        let detail: String? = if isFull {
            "The battery is full"
        } else if battery.isCharging, let minutes = battery.minutesRemaining, minutes > 0 {
            "Full in \(SystemMetricsFormat.duration(minutes))"
        } else if isSettled, !battery.isCharging {
            "The battery isn't charging right now"
        } else {
            ChargeEstimate.minutes(
                percent: battery.percent, fullCapacity: battery.health?.fullChargeCapacity, adapterWatts: rated, power: power
            ).map { "Full in about \(SystemMetricsFormat.duration(ChargeEstimate.rounded($0)))" }
        }
        let percent = Figure(value: battery.percent, unit: "%")
        return SystemAlert(
            kind: .charging, title: title, detail: detail,
            figure: watts.map { Figure(value: Int($0.rounded()), unit: " W") } ?? percent,
            note: watts == nil ? nil : percent.text, level: Double(battery.percent) / 100, watts: watts,
            isFlowing: !isFull && (battery.isCharging || !isSettled)
        )
    }

    static func charged(_ percent: Int) -> SystemAlert {
        SystemAlert(
            kind: .charged, title: percent >= 100 ? "Battery full" : "Battery charged", detail: "You can unplug",
            figure: Figure(value: percent, unit: "%"), level: Double(percent) / 100, seconds: 6
        )
    }

    static func lowBattery(_ percent: Int, minutesLeft: Int?) -> SystemAlert {
        SystemAlert(
            kind: .lowBattery, title: "Battery low", detail: minutesLeft.map { "About \(SystemMetricsFormat.duration($0)) left" },
            figure: Figure(value: percent, unit: "%"), level: Double(percent) / 100
        )
    }

    static func disk(_ volume: VolumeReading) -> SystemAlert {
        let used = 1 - Double(max(0, volume.availableBytes)) / Double(max(1, volume.totalBytes))
        return SystemAlert(
            kind: .disk, title: "\(volume.name) is nearly full",
            detail: "\(SystemMetricsFormat.bytes(volume.availableBytes)) left of \(SystemMetricsFormat.bytes(volume.totalBytes))",
            // 99.6% is nearly full, not full.
            figure: Figure(value: min(99, Int((used * 100).rounded())), unit: "%"), note: "used", level: used, subject: volume.path
        )
    }

    static func memory(_ reading: MemoryReading?) -> SystemAlert {
        let used = reading.flatMap { $0.totalBytes > 0 ? min(1, Double($0.usedBytes) / Double($0.totalBytes)) : nil }
        return SystemAlert(
            kind: .memory, title: "Memory is running out", detail: "Quit an app you're not using",
            figure: used.map { Figure(value: Int(($0 * 100).rounded()), unit: "%") }, note: used == nil ? nil : "used", level: used
        )
    }

    static func cpu(_ load: Double) -> SystemAlert {
        SystemAlert(
            kind: .cpu, title: "Your Mac is working hard", detail: "For a whole minute now",
            figure: Figure(value: Int((min(1, load) * 100).rounded()), unit: "%"), note: "CPU", level: min(1, load)
        )
    }

    static func heat(_ celsius: Double?, isThrottled: Bool) -> SystemAlert {
        SystemAlert(
            kind: .heat, title: "Your Mac is hot", detail: isThrottled ? "It's slowing down to cool off" : nil,
            figure: celsius.map { Figure(value: Int($0.rounded()), unit: "°C") }, note: celsius == nil ? nil : "CPU",
            level: celsius.map { min(1, max(0, ($0 - 30) / 80)) }
        )
    }

    /// One of each, to see what they look like.
    static func sample(_ kind: Kind) -> SystemAlert {
        var alert: SystemAlert = switch kind {
        case .charging:
            .charging(
                BatteryReading(
                    percent: 62, isCharging: true, isPluggedIn: true, minutesRemaining: 48,
                    health: BatteryHealth(designCapacity: 6249, condition: .normal, adapterWatts: 100)
                ), power: nil
            )
        case .charged: .charged(100)
        case .lowBattery: .lowBattery(12, minutesLeft: 35)
        case .disk:
            .disk(VolumeReading(name: "Macintosh HD", path: "/", totalBytes: 994_000_000_000, availableBytes: 41_000_000_000, isStartupDisk: true))
        case .memory: .memory(MemoryReading(totalBytes: 100, usedBytes: 94, pressure: .critical))
        case .cpu: .cpu(0.96)
        case .heat: .heat(98, isThrottled: false)
        }
        alert.seconds = 3.6
        return alert
    }
}
