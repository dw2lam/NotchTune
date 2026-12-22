// Ported from Vorssaint (Sources/Vorssaint/Services/RadialMenu/RadialMenuSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Observation
import SwiftUI

enum RadialTint: String, Codable, CaseIterable, Sendable {
    case paper, blue, green, orange, rose, violet

    var title: String { rawValue.capitalized }

    var color: Color {
        switch self {
        case .paper: V6Palette.paper
        case .blue: IslandDesignPalette.Status.running
        case .green: IslandDesignPalette.Status.completed
        case .orange: IslandDesignPalette.Status.waitingAggregate
        case .rose: IslandDesignPalette.Status.waitingForApproval
        case .violet: Color(red: 0.70, green: 0.60, blue: 1.0)
        }
    }
}

struct RadialItem: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    /// The user's name for it; empty shows the target's own.
    var name = ""
    var target: LaunchTarget
}

struct RadialRing: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name = ""
    var tint = RadialTint.paper
    var shortcut: ToolShortcut?
    /// CoreGraphics numbers: 2 is the middle button, 3 back, 4 forward.
    var mouseButton: Int?
    var items: [RadialItem] = []

    init(
        id: UUID = UUID(), name: String = "", tint: RadialTint = .paper, shortcut: ToolShortcut? = nil,
        mouseButton: Int? = nil, items: [RadialItem] = []
    ) {
        self.id = id
        self.name = name
        self.tint = tint
        self.shortcut = shortcut
        self.mouseButton = mouseButton
        self.items = items
    }

    private struct Failable: Decodable {
        let item: RadialItem?
        init(from decoder: Decoder) { item = try? RadialItem(from: decoder) }
    }

    /// A slice a newer version saved is dropped, not the whole ring.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? values.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? values.decode(String.self, forKey: .name)) ?? ""
        tint = (try? values.decode(RadialTint.self, forKey: .tint)) ?? .paper
        shortcut = try? values.decode(ToolShortcut.self, forKey: .shortcut)
        mouseButton = try? values.decode(Int.self, forKey: .mouseButton)
        items = ((try? values.decode([Failable].self, forKey: .items)) ?? []).compactMap(\.item)
    }
}

/// How the shortcut or button that opened the ring owns it.
enum RadialActivation: String, CaseIterable, Sendable {
    /// Release over a slice to run it, or near the middle to leave the ring
    /// open for a click.
    case pressOrHold
    /// A press opens it, and it stays.
    case press
    /// It's there only while held.
    case hold

    var title: String {
        switch self {
        case .pressOrHold: "Either"
        case .press: "Press"
        case .hold: "Hold"
        }
    }

    enum Release: Equatable { case stayOpen, dismiss, select }

    func release(hasSelection: Bool) -> Release {
        hasSelection ? .select : self == .hold ? .dismiss : .stayOpen
    }
}

enum RadialSupport {
    static let maxItems = 12
    static let maxRings = 8
    static let buttons = 2...7

    static func buttonTitle(_ button: Int?) -> String {
        switch button {
        case nil: "None"
        case 2: "Middle"
        case 3: "Back"
        case 4: "Forward"
        case let button?: "Button \(button + 1)"
        }
    }

    static func starter() -> [RadialRing] {
        [RadialRing(
            name: "Main", shortcut: ToolShortcut(keyCode: 49, modifiers: [.control, .option, .command]),
            items: [
                LaunchTarget(kind: .media, value: LaunchMediaKey.playPause.rawValue),
                LaunchTarget(kind: .media, value: LaunchMediaKey.next.rawValue),
                LaunchTarget(kind: .file, value: "~/Downloads"),
                LaunchTarget(kind: .app, value: "/System/Applications/System Settings.app"),
                LaunchTarget(kind: .file, value: "/Applications"),
                LaunchTarget(kind: .media, value: LaunchMediaKey.previous.rawValue),
            ].map { RadialItem(target: $0) }
        )]
    }

    /// Drops what can't run and keeps each shortcut and button with the first
    /// ring that has it, so the ring never has a dead slice or trigger.
    static func sanitized(_ rings: [RadialRing]) -> [RadialRing] {
        var ids = Set<UUID>(), buttonsTaken = Set<Int>(), shortcuts = Set<ToolShortcut>()
        var result: [RadialRing] = []
        for var ring in rings.prefix(maxRings) where ids.insert(ring.id).inserted {
            ring.name = String(ring.name.prefix(40))
            if let button = ring.mouseButton, !buttons.contains(button) || !buttonsTaken.insert(button).inserted {
                ring.mouseButton = nil
            }
            if let shortcut = ring.shortcut, !shortcut.isUsable || !shortcuts.insert(shortcut).inserted {
                ring.shortcut = nil
            }
            var items = Set<UUID>()
            ring.items = Array(ring.items.filter { $0.target.isValid && items.insert($0.id).inserted }.prefix(maxItems))
            result.append(ring)
        }
        return result
    }

    static func decode(_ data: Data?) -> [RadialRing] {
        guard let data else { return starter() }
        let rings = sanitized((try? JSONDecoder().decode([RadialRing].self, from: data)) ?? [])
        return rings.isEmpty ? starter() : rings
    }

    /// Gives `ring` its new values, taking its button away from any other
    /// ring: a button opens one ring.
    static func replacing(_ ring: RadialRing, in rings: [RadialRing]) -> [RadialRing] {
        rings.map { other in
            guard other.id != ring.id else { return ring }
            var other = other
            if let button = ring.mouseButton, other.mouseButton == button { other.mouseButton = nil }
            return other
        }
    }
}

/// The ring's sizes, in points. The window is wider than the ring so its
/// shadow fades out instead of being cut square.
enum RadialLayout {
    static let panelSize: CGFloat = 400
    static let diameter: CGFloat = 300
    static let chipRadius: CGFloat = 112
    static let chipSize: CGFloat = 52
    static let hubDiameter: CGFloat = 78
    static let deadZone: CGFloat = 40
    /// The pointer must travel this far before it points at anything, so a
    /// ring in the middle of the screen never runs whatever direction the
    /// pointer happened to be in.
    static let activationDistance: CGFloat = 8

    /// The ring stays whole near an edge.
    static func center(_ wanted: CGPoint, in screen: CGRect) -> CGPoint {
        let half = diameter / 2 + 8
        guard screen.width > half * 2, screen.height > half * 2 else { return CGPoint(x: screen.midX, y: screen.midY) }
        return CGPoint(
            x: min(max(wanted.x, screen.minX + half), screen.maxX - half),
            y: min(max(wanted.y, screen.minY + half), screen.maxY - half)
        )
    }
}

/// Slice 0 is at the top and they go clockwise; angles are radians clockwise
/// from the top, with y growing up as on screen.
enum RadialGeometry {
    static func angle(dx: CGFloat, dy: CGFloat) -> CGFloat {
        let raw = atan2(dx, dy)
        return raw < 0 ? raw + 2 * .pi : raw
    }

    static func slice(dx: CGFloat, dy: CGFloat, count: Int, deadZone: CGFloat = RadialLayout.deadZone) -> Int? {
        guard count > 0, hypot(dx, dy) >= deadZone else { return nil }
        let step = 2 * .pi / CGFloat(count)
        let shifted = (angle(dx: dx, dy: dy) + step / 2).truncatingRemainder(dividingBy: 2 * .pi)
        return min(max(Int(shifted / step), 0), count - 1)
    }

    static func unit(_ index: Int, count: Int) -> CGPoint {
        guard count > 0 else { return CGPoint(x: 0, y: 1) }
        let theta = 2 * .pi * CGFloat(index) / CGFloat(count)
        return CGPoint(x: sin(theta), y: cos(theta))
    }
}

/// The radial menu's options, under `tools.radialMenu.`.
@MainActor
@Observable
final class RadialOptions {
    private(set) var rings: [RadialRing] = []
    private(set) var activation = RadialActivation.pressOrHold
    /// Around the pointer, or in the middle of the screen.
    private(set) var isAtPointer = true

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let prefix = ToolFeatureID.radialMenu.defaultsPrefix
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored var onRingsChange: (() -> Void)?

    init(defaults: UserDefaults) { self.defaults = defaults }

    func load() {
        guard !isLoaded else { return }
        isLoaded = true
        rings = RadialSupport.decode(defaults.data(forKey: prefix + "rings"))
        activation = defaults.string(forKey: prefix + "activation").flatMap(RadialActivation.init) ?? .pressOrHold
        isAtPointer = defaults.object(forKey: prefix + "atPointer") as? Bool ?? true
    }

    func setRings(_ value: [RadialRing]) {
        rings = Array(value.prefix(RadialSupport.maxRings))
        defaults.set(try? JSONEncoder().encode(rings), forKey: prefix + "rings")
        onRingsChange?()
    }

    func update(_ ring: RadialRing) { setRings(RadialSupport.replacing(ring, in: rings)) }

    func setActivation(_ value: RadialActivation) {
        activation = value
        defaults.set(value.rawValue, forKey: prefix + "activation")
    }

    func setAtPointer(_ on: Bool) {
        isAtPointer = on
        defaults.set(on, forKey: prefix + "atPointer")
    }
}
