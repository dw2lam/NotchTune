// Ported from Vorssaint (Sources/Vorssaint/Services/MouseButtons/
// MouseButtonShortcutService.swift, MiddleClick/MiddleClickService.swift,
// SuperKey/SuperKeyService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreGraphics
import Foundation

/// A Back or Forward press that was taken from the app under it.
struct NavigationPress: @unchecked Sendable {
    let button: SideButton
    let pid: pid_t
    /// The press itself, to give back if the app has no such command.
    let down: CGEvent
}

/// The one tap handler for every mouse button feature.
final class ButtonEngine: @unchecked Sendable {
    struct Actions: Sendable {
        var press: @Sendable (ToolShortcut) -> Void
        var drag: @Sendable (DesktopDrag.Action) -> Void
        var navigate: @Sendable (NavigationPress) -> Void
        var capture: @Sendable (Int64) -> Void
        /// Nothing is held any more.
        var becameIdle: @Sendable () -> Void
    }

    static let tapLocation = CGEventTapLocation.cgSessionEventTap

    private let system: InputSystem
    private let actions: Actions
    /// The super key's modifiers while it is held.
    private let superKeyFlags: @Sendable () -> CGEventFlags?
    private let fingers: @Sendable () -> MiddleClick.Fingers

    private let lock = NSLock()
    private var config = ButtonConfig()
    private var leaveAlone: Set<pid_t> = []
    /// The front app, when Back and Forward should go to its menu.
    private var navigates: pid_t?
    private var machine = ButtonMachine()
    private var held: CGEvent?

    init(
        system: InputSystem, actions: Actions,
        superKeyFlags: @escaping @Sendable () -> CGEventFlags?,
        fingers: @escaping @Sendable () -> MiddleClick.Fingers
    ) {
        self.system = system
        self.actions = actions
        self.superKeyFlags = superKeyFlags
        self.fingers = fingers
    }

    func update(_ config: ButtonConfig, leaveAlone: Set<pid_t>, navigates: pid_t?) {
        lock.withLock {
            self.config = config
            self.leaveAlone = leaveAlone
            self.navigates = navigates
        }
    }

    /// Some press is still half done: keep the tap until its release.
    var isBusy: Bool { lock.withLock { machine.isBusy } }

    func isLeftAlone(at point: CGPoint) -> Bool {
        let apps = lock.withLock { leaveAlone }
        return Self.isLeftAlone(apps, at: point, system)
    }

    /// Reading the window list takes a moment, so it is only read for a
    /// press that would otherwise be changed, and with apps to leave alone.
    private static func isLeftAlone(_ apps: Set<pid_t>, at point: CGPoint, _ system: InputSystem) -> Bool {
        guard !apps.isEmpty, let pid = system.appUnder(point) else { return false }
        return apps.contains(pid)
    }

    func handle(_ type: CGEventType, _ event: CGEvent, postAhead: (CGEvent) -> Void) -> CGEvent? {
        guard let phase = Self.phase(type) else { return event }
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        let point = event.location

        let step = lock.withLock { () -> (verdict: ButtonMachine.Verdict, held: CGEvent?, lostMiddle: Bool, idle: Bool, pid: pid_t?) in
            let wasBusy = machine.isBusy
            let apps = leaveAlone, front = navigates, system = system
            let verdict = machine.handle(
                ButtonMachine.Event(phase: phase, button: button, point: point, time: system.eventTime(event)), config,
                ButtonMachine.Surroundings(
                    isLeftAlone: { Self.isLeftAlone(apps, at: point, system) },
                    // The desktop belongs to no window; that's Finder's.
                    canNavigate: { front != nil && (system.appUnder(point) ?? front) == front },
                    fingers: fingers))
            var press: CGEvent?
            if verdict == .hold {
                held = event.copy()
            } else if verdict == .release {
                press = held
                held = nil
            } else if !machine.isBusy {
                held = nil
            }
            return (verdict, press, machine.takeLostMiddle(), wasBusy && !machine.isBusy, front)
        }

        if step.lostMiddle { releaseMiddle(at: point) }
        defer { if step.idle { actions.becameIdle() } }

        switch step.verdict {
        case .pass:
            return withSuperKey(event, phase)
        case .swallow, .hold:
            return nil
        case .middle:
            event.type = switch phase {
            case .down: .otherMouseDown
            case .drag: .otherMouseDragged
            case .up: .otherMouseUp
            }
            event.setIntegerValueField(.mouseEventButtonNumber, value: MouseInput.middle)
            return withSuperKey(event, phase)
        case let .shortcut(shortcut):
            actions.press(shortcut)
            return nil
        case let .drag(action):
            actions.drag(action)
            return nil
        case let .navigate(side):
            guard let pid = step.pid, let down = event.copy() else { return nil }
            actions.navigate(NavigationPress(button: side, pid: pid, down: down))
            return nil
        case let .captured(button):
            actions.capture(button)
            return nil
        case .release:
            guard let down = step.held else { return event }
            // Where the release is and when, so the app sees one short click.
            down.location = point
            down.timestamp = event.timestamp
            down.setIntegerValueField(.eventSourceUserData, value: ToolEventTap.ownEventMark)
            postAhead(down)
            return event
        }
    }

    private static func phase(_ type: CGEventType) -> PressPhase? {
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: .down
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: .drag
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: .up
        default: nil
        }
    }

    /// Apps read a click's modifiers off the press.
    private func withSuperKey(_ event: CGEvent, _ phase: PressPhase) -> CGEvent {
        if phase == .down, let flags = superKeyFlags() { event.flags.formUnion(flags) }
        return event
    }

    // MARK: Letting go

    /// The tap was off for a moment.
    func interrupted() {
        let isLeftDown = lock.withLock {
            held = nil
            return machine.interrupted(at: system.uptime(), isDown: system.isButtonDown)
        }
        if isLeftDown { releaseMiddle(at: system.pointer()) }
    }

    /// Sleep, another user, quitting: nothing may stay pressed. True if an
    /// event had to be posted.
    @discardableResult
    func reset() -> Bool {
        let isLeftDown = lock.withLock {
            held = nil
            return machine.reset()
        }
        if isLeftDown { releaseMiddle(at: system.pointer()) }
        return isLeftDown
    }

    private func releaseMiddle(at point: CGPoint) {
        guard let up = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: .otherMouseUp,
                               mouseCursorPosition: point, mouseButton: .center) else { return }
        system.post(up, .hardware)
    }

    /// A tap of the trackpad becomes a whole middle click where the pointer is.
    func middleTap() {
        let point = system.pointer()
        guard lock.withLock({ config.middleClick }), !isLeftAlone(at: point) else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(mouseEventSource: source, mouseType: .otherMouseDown, mouseCursorPosition: point, mouseButton: .center),
              let up = CGEvent(mouseEventSource: source, mouseType: .otherMouseUp, mouseCursorPosition: point, mouseButton: .center)
        else { return }
        for event in [down, up] {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            if let flags = superKeyFlags() { event.flags.formUnion(flags) }
            system.post(event, .hardware)
        }
        lock.withLock { machine.madeMiddleClick(at: system.uptime()) }
    }
}
