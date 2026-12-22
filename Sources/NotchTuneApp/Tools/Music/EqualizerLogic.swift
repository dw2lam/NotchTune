// Ported from Vorssaint (Services/Notch/NotchAudioLevelSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit

enum EqualizerSensitivity: String, CaseIterable, Sendable {
    case low, normal, high

    var title: String {
        switch self {
        case .low: "Low"
        case .normal: "Normal"
        case .high: "High"
        }
    }

    var gain: Float {
        switch self {
        case .low: 0.7
        case .normal: 1
        case .high: 1.35
        }
    }
}

enum EqualizerTint: String, CaseIterable, Sendable {
    case artwork, accent

    var title: String {
        switch self {
        case .artwork: "Artwork"
        case .accent: "Accent"
        }
    }

    /// Bars are read on black: a dark or grey cover is lifted until they are.
    static func readable(_ color: NSColor) -> NSColor {
        guard let rgb = color.usingColorSpace(.sRGB) else { return paper }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        rgb.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        guard saturation > 0.08 else { return paper }
        return NSColor(hue: hue, saturation: min(0.72, saturation * 1.15), brightness: max(0.88, brightness), alpha: 1)
    }

    /// `V6Palette.paper`, for a cover without a colour of its own.
    static let paper = NSColor(srgbRed: 0xf1 / 255.0, green: 0xea / 255.0, blue: 0xd9 / 255.0, alpha: 1)

    func color(artwork: NSColor?) -> NSColor {
        switch self {
        case .artwork: artwork.map(Self.readable) ?? Self.paper
        case .accent: Self.readable(.controlAccentColor)
        }
    }
}

struct EqualizerOptions: Equatable, Sendable {
    static let barCounts = [16, 24, 32, 48]

    var barCount = 24
    var sensitivity = EqualizerSensitivity.normal
    var tint = EqualizerTint.artwork
    var savesBattery = true
    var usesClosedNotch = true

    init() {}

    @MainActor
    init(_ defaults: UserDefaults) {
        let count = defaults.integer(forKey: Self.key("bars"))
        if Self.barCounts.contains(count) { barCount = count }
        sensitivity = defaults.string(forKey: Self.key("sensitivity")).flatMap(EqualizerSensitivity.init) ?? sensitivity
        tint = defaults.string(forKey: Self.key("color")).flatMap(EqualizerTint.init) ?? tint
        savesBattery = defaults.object(forKey: Self.key("battery")) as? Bool ?? savesBattery
        usesClosedNotch = defaults.object(forKey: Self.key("closedNotch")) as? Bool ?? usesClosedNotch
    }

    @MainActor
    func save(to defaults: UserDefaults) {
        defaults.set(barCount, forKey: Self.key("bars"))
        defaults.set(sensitivity.rawValue, forKey: Self.key("sensitivity"))
        defaults.set(tint.rawValue, forKey: Self.key("color"))
        defaults.set(savesBattery, forKey: Self.key("battery"))
        defaults.set(usesClosedNotch, forKey: Self.key("closedNotch"))
    }

    static func key(_ name: String) -> String { ToolFeatureID.equalizer.defaultsPrefix + name }

    static let framesPerSecond = 30
    static let batteryFramesPerSecond = 15
}

/// How the bars move from one reading to the next: up fast, down slowly, and
/// always against the loudest band of the last while, so a quiet album fills
/// them too. Allocates only when the number of bars changes.
struct EqualizerMotion {
    static let attack: Float = 0.55
    static let release: Float = 0.14
    static let ceilingRelease: Float = 0.995
    static let quietest: Float = 0.18
    static let target: Float = 0.96
    /// Pulls the middle down, so peaks stand out.
    static let contrast: Float = 2.1

    private(set) var levels: [Float]
    private var ceiling = Self.quietest

    init(count: Int) { levels = [Float](repeating: 0, count: max(1, count)) }

    var isAtRest: Bool { levels.allSatisfy { $0 == 0 } }

    /// `frames` is how many thirtieths of a second passed, so the bars move
    /// at one speed whatever the frame rate. An empty reading lets them fall.
    mutating func advance(_ reading: UnsafeBufferPointer<Float>, sensitivity: Float, frames: Float) {
        let frames = min(8, max(0.1, frames))
        var loudest: Float = 0
        for level in reading { loudest = max(loudest, level) }
        ceiling = max(loudest, ceiling * powf(Self.ceilingRelease, frames), Self.quietest)
        let attack = 1 - powf(1 - Self.attack, frames), release = 1 - powf(1 - Self.release, frames)
        for bar in levels.indices {
            var level: Float = 0
            // Fewer bars than bands: each shows its share of them.
            let lower = bar * reading.count / levels.count
            let upper = max(lower + 1, (bar + 1) * reading.count / levels.count)
            for band in lower..<min(upper, reading.count) { level = max(level, reading[band]) }
            let wanted = min(1, powf(level / ceiling, Self.contrast) * Self.target * sensitivity)
            levels[bar] += (wanted - levels[bar]) * (wanted > levels[bar] ? attack : release)
            // Less than a quarter of a point tall: there.
            if levels[bar] < 0.004 { levels[bar] = 0 }
        }
    }
}

enum EqualizerAccess: Equatable, Sendable {
    case granted, denied, notAsked
    /// This macOS gives no answer without asking.
    case unknown
}

/// Which of the audio system's processes belong to a player.
enum EqualizerProcesses {
    /// Players can make their sound in a helper: `com.spotify.client.helper`.
    static func belongs(_ bundleID: String?, to player: String) -> Bool {
        guard let bundleID = bundleID?.lowercased() else { return false }
        let player = player.lowercased()
        return bundleID == player || bundleID.hasPrefix(player + ".")
    }
}
