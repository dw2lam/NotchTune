// Ported from Vorssaint (Sources/Vorssaint/Services/RadialMenu/RadialMenuService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox
import Observation

/// The ring's window, replaceable in tests so nothing shows on screen.
@MainActor
protocol RadialPresenting: AnyObject {
    func prepare()
    func show(center: CGPoint)
    /// Lets the ring shrink away, then takes the window off screen.
    func hide()
    func close()
}

struct RadialSlice: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let icon: CommandBarIcon
    let target: LaunchTarget
}

enum RadialTrigger: Equatable {
    case shortcut(ToolShortcut)
    case button(Int)
    /// A click on a tile or in Settings: nothing is held.
    case click
}

/// One ring from opening to closing. The pointer is read on a timer that
/// exists only while the ring is up.
@MainActor
@Observable
final class RadialSession {
    struct Level: Equatable {
        let ring: RadialRing
        let slices: [RadialSlice]
    }

    @MainActor
    struct Environment {
        var pointer: () -> CGPoint
        var modifiers: () -> NSEvent.ModifierFlags
        var visibleFrame: () -> CGRect
        /// Calls back about 60 times a second; returns what stops it.
        var track: (@escaping @MainActor () -> Void) -> () -> Void
        var now: () -> TimeInterval

        static let live = Environment(
            pointer: { NSEvent.mouseLocation },
            modifiers: { NSEvent.modifierFlags },
            visibleFrame: {
                let pointer = NSEvent.mouseLocation
                let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
                return screen?.visibleFrame ?? .zero
            },
            track: { tick in
                let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in MainActor.assumeIsolated { tick() } }
                timer.tolerance = 1.0 / 240
                RunLoop.main.add(timer, forMode: .common)
                return { timer.invalidate() }
            },
            now: { ProcessInfo.processInfo.systemUptime }
        )
    }

    /// A ring left open and untouched this long closes itself.
    static let idleLimit: TimeInterval = 20

    /// The rings from the first to the one showing.
    private(set) var levels: [Level] = []
    private(set) var highlighted: Int?
    /// False while the ring is being placed and once it starts closing.
    private(set) var isOpen = false
    /// The shortcut or button is still down.
    private(set) var isHeld = false

    @ObservationIgnored private let environment: Environment
    @ObservationIgnored private let presenter: () -> (any RadialPresenting)?
    @ObservationIgnored private let slices: (RadialRing) -> [RadialSlice]
    @ObservationIgnored private let ring: (UUID) -> RadialRing?
    @ObservationIgnored private let run: (RadialSlice) -> Void
    @ObservationIgnored private var stopTracking: (() -> Void)?
    @ObservationIgnored private var trigger = RadialTrigger.click
    @ObservationIgnored private var activation = RadialActivation.pressOrHold
    @ObservationIgnored private var center = CGPoint.zero
    @ObservationIgnored private var pointerAtOpen = CGPoint.zero
    @ObservationIgnored private var lastPointer = CGPoint.zero
    @ObservationIgnored private var lastActivity: TimeInterval = 0
    @ObservationIgnored private var pointerIsPointing = false

    init(
        environment: Environment, presenter: @escaping () -> (any RadialPresenting)?,
        slices: @escaping (RadialRing) -> [RadialSlice], ring: @escaping (UUID) -> RadialRing?,
        run: @escaping (RadialSlice) -> Void
    ) {
        self.environment = environment
        self.presenter = presenter
        self.slices = slices
        self.ring = ring
        self.run = run
    }

    var current: Level? { levels.last }
    var isSubring: Bool { levels.count > 1 }

    // MARK: Opening and closing

    /// False when the ring has nothing it could run.
    @discardableResult
    func begin(_ ring: RadialRing, trigger: RadialTrigger, activation: RadialActivation, atPointer: Bool) -> Bool {
        if isOpen { end() }
        let slices = slices(ring)
        guard !slices.isEmpty else { return false }
        self.trigger = trigger
        // Read once: a change in Settings mid-gesture never mixes the two.
        self.activation = activation
        isHeld = switch trigger {
        case _ where activation == .press: false
        case let .shortcut(shortcut): shortcut.modifiers != 0
        case .button: true
        case .click: false
        }
        levels = [Level(ring: ring, slices: slices)]
        highlighted = nil
        let frame = environment.visibleFrame()
        let pointer = environment.pointer()
        center = RadialLayout.center(atPointer ? pointer : CGPoint(x: frame.midX, y: frame.midY), in: frame)
        rearmPointer(pointer)
        lastActivity = environment.now()
        presenter()?.show(center: center)
        isOpen = true
        stopTracking = environment.track { [weak self] in self?.tick() }
        return true
    }

    /// The slices stay while the ring shrinks away, or it would fade out as a
    /// bare disc.
    func end() {
        guard isOpen else { return }
        isOpen = false
        isHeld = false
        stopTracking?()
        stopTracking = nil
        presenter()?.hide()
    }

    // MARK: Input

    /// The pointer's direction, and whether the shortcut is still held.
    func tick() {
        guard isOpen else { return }
        if isHeld, case let .shortcut(shortcut) = trigger, !environment.modifiers().isSuperset(of: shortcut.flags) {
            return released()
        }
        let pointer = environment.pointer()
        let now = environment.now()
        guard pointer != lastPointer else {
            if !isHeld, now - lastActivity > Self.idleLimit { end() }
            return
        }
        lastPointer = pointer
        lastActivity = now
        if !pointerIsPointing {
            // A trackpad tremor must not take the highlight from the arrows.
            guard hypot(pointer.x - pointerAtOpen.x, pointer.y - pointerAtOpen.y) >= RadialLayout.activationDistance
            else { return }
            pointerIsPointing = true
        }
        let slice = RadialGeometry.slice(
            dx: pointer.x - center.x, dy: pointer.y - center.y, count: current?.slices.count ?? 0
        )
        if slice != highlighted { highlighted = slice }
    }

    /// The button that opened the ring came up.
    func buttonReleased(_ button: Int) {
        guard isOpen, isHeld, trigger == .button(button) else { return }
        // The pointer may have moved since the last tick.
        tick()
        released()
    }

    private func released() {
        guard isOpen, isHeld else { return }
        switch activation.release(hasSelection: highlighted != nil) {
        case .stayOpen: isHeld = false
        case .dismiss: end()
        case .select: if let highlighted { select(highlighted) }
        }
    }

    /// A click in the ring's window: outside the ring closes it, the middle
    /// steps back, a slice runs.
    func click() {
        guard isOpen else { return }
        tick()
        let pointer = environment.pointer()
        let distance = hypot(pointer.x - center.x, pointer.y - center.y)
        if distance > RadialLayout.diameter / 2 {
            end()
        } else if distance < RadialLayout.deadZone {
            stepBack()
        } else if let highlighted {
            select(highlighted)
        }
    }

    func select(_ index: Int) {
        guard isOpen, let level = current, level.slices.indices.contains(index) else { return }
        let slice = level.slices[index]
        if slice.target.kind == .ring {
            guard let id = UUID(uuidString: slice.target.value), let ring = ring(id) else { return }
            let slices = slices(ring)
            guard !slices.isEmpty else { return }
            // Two rings can point at each other: going back in unwinds.
            if let earlier = levels.firstIndex(where: { $0.ring.id == id }) {
                levels.removeSubrange((earlier + 1)...)
            } else {
                levels.append(Level(ring: ring, slices: slices))
            }
            highlighted = nil
            isHeld = false
            lastActivity = environment.now()
            // Or a double click would run whatever sits in the same place.
            rearmPointer(environment.pointer())
            return
        }
        end()
        run(slice)
    }

    /// Esc, or a click in the middle.
    func stepBack() {
        guard isOpen else { return }
        if isSubring {
            levels.removeLast()
            highlighted = nil
            rearmPointer(environment.pointer())
        } else {
            end()
        }
    }

    private func rearmPointer(_ pointer: CGPoint) {
        pointerIsPointing = false
        pointerAtOpen = pointer
        lastPointer = pointer
    }

    func key(_ keyCode: Int, characters: String?) -> Bool {
        guard isOpen, let count = current?.slices.count, count > 0 else { return false }
        lastActivity = environment.now()
        switch keyCode {
        case kVK_Escape: stepBack()
        case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space: if let highlighted { select(highlighted) }
        case kVK_RightArrow, kVK_DownArrow: rotate(1, count)
        case kVK_LeftArrow, kVK_UpArrow: rotate(-1, count)
        default:
            guard let digit = characters?.first?.wholeNumberValue, (1...min(count, 9)).contains(digit) else { return false }
            select(digit - 1)
        }
        return true
    }

    private func rotate(_ step: Int, _ count: Int) {
        // Reaching for the arrows means browsing, unless it's hold only.
        if activation != .hold { isHeld = false }
        let from = highlighted ?? (step > 0 ? -1 : 0)
        highlighted = ((from + step) % count + count) % count
        rearmPointer(environment.pointer())
    }
}
