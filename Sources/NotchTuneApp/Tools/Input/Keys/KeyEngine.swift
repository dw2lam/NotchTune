// Ported from Vorssaint (Sources/Vorssaint/Services/SuperKey/SuperKeyService.swift,
// KeyboardDebounce/KeyboardDebounceService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreGraphics
import Foundation

struct KeyConfig: Equatable, Sendable {
    var debounce: KeyDebounce.Options?
    var superKey: SuperKey.Options?

    var events: Set<CGEventType> {
        if superKey != nil { return [.keyDown, .keyUp, .flagsChanged] }
        return debounce != nil ? [.keyDown, .keyUp] : []
    }
}

/// The one tap handler for both keyboard features: a worn key's echo is
/// dropped before it can count as a second press of anything.
final class KeyEngine: @unchecked Sendable {
    struct Actions: Sendable {
        /// The super key was tapped by itself.
        var tap: @Sendable (SuperKey.TapAction) -> Void
        /// A keyboard still sends the raw key.
        var requestMapping: @Sendable () -> Void
    }

    /// Ahead of the session, where macOS's own shortcuts are matched.
    static let tapLocation = CGEventTapLocation.cghidEventTap
    /// How often a held super key is checked against the keyboard, in case
    /// its release never reached the tap.
    static let watchInterval: TimeInterval = 1

    private let system: InputSystem
    private let actions: Actions
    /// Off the main thread and the tap's: reading the keyboard's state from
    /// either can lock up.
    private let after: @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void

    private let lock = NSLock()
    private var config = KeyConfig()
    private var debounce = KeyDebounce()
    private var state = SuperKey.State()
    private var armed = false
    /// Counts presses of the super key, so a check never ends the next one.
    private var press = 0

    init(
        system: InputSystem, actions: Actions,
        after: @escaping @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void = {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + $0, execute: $1)
        }
    ) {
        self.system = system
        self.actions = actions
        self.after = after
    }

    func update(_ config: KeyConfig) {
        lock.withLock {
            if config.debounce == nil, self.config.debounce != nil { debounce.reset() }
            if config.superKey?.source != self.config.superKey?.source { state.forget() }
            self.config = config
        }
    }

    /// Whether F18 is the super key: only while the mapping is in place, so
    /// a real F18 key keeps working otherwise.
    func arm(_ isArmed: Bool) {
        lock.withLock {
            armed = isArmed
            if !isArmed { state.forget() }
        }
    }

    var isArmed: Bool { lock.withLock { armed } }
    var isSuperKeyHeld: Bool { lock.withLock { state.isHeld } }

    /// Events went past unseen, or are about to.
    func reset() {
        lock.withLock {
            debounce.reset()
            state.forget()
        }
    }

    /// The modifiers for a click, nil unless the super key is held.
    func flagsForClick() -> CGEventFlags? {
        lock.withLock {
            guard let options = config.superKey, state.isHeld,
                  state.handle(.other, isArmed: armed) == .addModifiers else { return nil }
            return options.modifiers
        }
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        let code = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let isRepeat = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let time = system.eventTime(event)
        let hasModifiers = !event.flags.intersection(HoldKey.allFlags).isEmpty

        let step = lock.withLock { () -> (decision: SuperKey.Decision, options: SuperKey.Options?, newPress: Int?) in
            let isTrigger = code == SuperKey.triggerKeyCode && config.superKey != nil && armed
            if let options = config.debounce, type != .flagsChanged, !isTrigger,
               debounce.drops(code, isDown: type == .keyDown, isRepeat: isRepeat, at: time, options) {
                return (.swallow, nil, nil)
            }
            guard let options = config.superKey else { return (.pass, nil, nil) }
            let wasHeld = state.isHeld
            let decision = state.handle(
                Self.event(type, code, options.source, isRepeat: isRepeat, hasModifiers: hasModifiers, time: time),
                isArmed: armed)
            guard state.isHeld, !wasHeld else { return (decision, options, nil) }
            press += 1
            return (decision, options, press)
        }

        if let press = step.newPress { watch(press) }
        switch step.decision {
        case .pass:
            return event
        case .swallow:
            return nil
        case .addModifiers:
            if let options = step.options { event.flags.formUnion(options.modifiers) }
            return event
        case .tap:
            if let action = step.options?.tapAction, action != .none { actions.tap(action) }
            return nil
        case .requestMapping:
            actions.requestMapping()
            return event
        }
    }

    private static func event(
        _ type: CGEventType, _ code: CGKeyCode, _ source: SuperKey.Source, isRepeat: Bool, hasModifiers: Bool, time: UInt64
    ) -> SuperKey.Event {
        if type == .flagsChanged { return code == source.keyCode ? .unmapped : .modifier }
        guard code == SuperKey.triggerKeyCode else { return .other }
        return type == .keyDown ? .down(isRepeat: isRepeat, hasModifiers: hasModifiers, time: time) : .up(time: time)
    }

    /// A password field hides keys from every app, releases included; so can
    /// a keyboard that switches off. The key itself knows.
    private func watch(_ press: Int) {
        after(Self.watchInterval) { [weak self] in
            guard let self, isStillHeld(press) else { return }
            if system.isTriggerKeyDown(SuperKey.triggerKeyCode), !system.isSecureInputOn() {
                watch(press)
            } else {
                lock.withLock { if self.press == press { state.forget() } }
            }
        }
    }

    private func isStillHeld(_ press: Int) -> Bool { lock.withLock { state.isHeld && self.press == press } }
}
