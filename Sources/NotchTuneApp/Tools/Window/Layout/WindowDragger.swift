// Ported from Vorssaint (Services/WindowLayout/WindowLayoutService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit

/// Moves or resizes the window under the pointer while modifiers are held.
@MainActor
final class WindowDragger {
    private let system: WindowSystem
    private let taps: WindowTapHub
    private let snapper: EdgeSnapper
    private let activator: WindowActivator
    private let shared = Locked(Shared())
    private var target: Target?
    /// Finds the pressed window; a quick drag can end before it answers.
    private var lookup: Task<Target?, Never>?
    private var raisedPress = 0
    var excluded: Set<String> = [] { didSet { shared.withLock { [excluded] in $0.excluded = excluded } } }
    var snap = SnapMode.always
    var raises = true

    private struct Shared: Sendable {
        var modifiers = GestureModifiers.controlCommand
        var excluded: Set<String> = []
        var press: Press?
        var presses = 0
        /// Where the pointer is now; written fast, read once per frame.
        var point = CGPoint.zero
        var flags: CGEventFlags = []
        var isScheduled = false
    }

    private struct Press: Sendable {
        let number: Int
        let location: CGPoint
        let isRight: Bool
        let resizes: Bool
        let flags: CGEventFlags
        var isDragging = false
    }

    private struct Target {
        let press: Int
        let app: RunningApp
        let window: WindowInfo
        let gesture: WindowGesture
    }

    init(system: WindowSystem, taps: WindowTapHub, snapper: EdgeSnapper, activator: WindowActivator) {
        self.system = system
        self.taps = taps
        self.snapper = snapper
        self.activator = activator
    }

    func start(_ modifiers: GestureModifiers) {
        shared.withLock { $0.modifiers = modifiers }
        let shared = shared, system = system
        taps.add(.gesture, to: .clicks, events: [
            .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp,
        ], onLost: { [weak self] in self?.abandon() }) { [weak self] type, event in
            let isRight = [.rightMouseDown, .rightMouseDragged, .rightMouseUp].contains(type)
            switch type {
            case .leftMouseDown, .rightMouseDown:
                let held = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
                let (modifiers, excluded) = shared.withLock { state in
                    state.press = nil
                    return (state.modifiers.flags, state.excluded)
                }
                let wantsResize = held == modifiers.union(.maskShift)
                // Settled before the press is kept: an app that isn't to be
                // moved needs it for a drag of its own.
                guard held == modifiers || (wantsResize && !isRight),
                      let window = system.windows(true).appWindow(at: event.location, ignoring: system.ownPID),
                      window.pid != system.ownPID, let app = system.app(window.pid), !excluded.contains(app.bundleID ?? "")
                else { return event }
                let begun = shared.withLock { state in
                    state.presses += 1
                    state.point = event.location
                    let press = Press(
                        number: state.presses, location: event.location, isRight: isRight,
                        resizes: isRight || wantsResize, flags: event.flags
                    )
                    state.press = press
                    return press
                }
                Task { @MainActor in self?.begin(begun, on: window, of: app) }
                return nil

            case .leftMouseDragged, .rightMouseDragged:
                let isOurs: (ours: Bool, schedule: Bool) = shared.withLock { state in
                    guard var press = state.press, press.isRight == isRight else { return (false, false) }
                    state.point = event.location
                    state.flags = event.flags
                    if !press.isDragging { press.isDragging = press.location.distance(to: event.location) > 4 }
                    state.press = press
                    guard press.isDragging, !state.isScheduled else { return (true, false) }
                    state.isScheduled = true
                    return (true, true)
                }
                if isOurs.schedule { Task { @MainActor in self?.step() } }
                return isOurs.ours ? nil : event

            default:
                let ended: Press? = shared.withLock { state in
                    guard let press = state.press, press.isRight == isRight else { return nil }
                    state.point = event.location
                    state.press = nil
                    return press
                }
                guard let ended else { return event }
                if ended.isDragging {
                    Task { @MainActor in self?.finish(ended) }
                } else {
                    // Only a click after all: the app gets it whole.
                    Self.replay(ended, isWhole: true, system: system)
                    Task { @MainActor in self?.target = nil }
                }
                return nil
            }
        }
    }

    func stop() {
        taps.remove(.gesture)
        abandon()
    }

    private func abandon() {
        shared.withLock { $0 = Shared(modifiers: $0.modifiers, excluded: $0.excluded, presses: $0.presses) }
        target = nil
        lookup?.cancel()
        lookup = nil
        snapper.cancel()
    }

    /// `isWhole`: with its release, too.
    private nonisolated static func replay(_ press: Press, isWhole: Bool, system: WindowSystem) {
        let types: [CGEventType] = press.isRight ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        for type in isWhole ? types : [types[0]] {
            guard let event = CGEvent(
                mouseEventSource: nil, mouseType: type, mouseCursorPosition: press.location,
                mouseButton: press.isRight ? .right : .left
            ) else { continue }
            event.flags = press.flags
            system.post(event)
        }
    }

    private func begin(_ press: Press, on window: ServerWindow, of app: RunningApp) {
        target = nil
        lookup = Task { [weak self, system] in
            let info = await WindowWork.run { system.access.window(window.id, of: window.pid) }
            guard let self else { return nil }
            guard let info, !info.isFullscreen else {
                self.giveBack(press)
                return nil
            }
            let target = Target(
                press: press.number, app: app, window: info,
                gesture: press.resizes ? .resize(at: press.location, in: info.frame) : .move
            )
            guard self.shared.value.presses == press.number else { return target }
            self.target = target
            if self.shared.value.press?.isDragging == true { self.step() }
            return target
        }
    }

    /// Nothing to move after all: the app gets its press, and the rest of
    /// the drag as it comes.
    private func giveBack(_ press: Press) {
        let isStillDown = shared.withLock { state in
            guard state.press?.number == press.number else { return false }
            state.press = nil
            return true
        }
        if isStillDown { Self.replay(press, isWhole: false, system: system) }
    }

    private func raise(_ target: Target) {
        guard raises, raisedPress != target.press else { return }
        raisedPress = target.press
        activator.activate(AppWindow(app: target.app, handle: target.window.handle, frame: target.window.frame))
    }

    private func frame(_ target: Target, from start: CGPoint, to point: CGPoint) -> CGRect {
        target.gesture.frame(from: target.window.frame, by: CGPoint(x: point.x - start.x, y: point.y - start.y))
    }

    /// One frame of the drag. The next is taken only once the app has
    /// accepted this one, so a slow app lags instead of falling behind.
    private func step() {
        guard let target, let press = shared.value.press, press.number == target.press, press.isDragging else {
            shared.withLock { $0.isScheduled = false }
            return
        }
        // Not before it really is a drag: a modifier-click must change nothing.
        raise(target)
        let (point, flags) = shared.withLock { ($0.point, $0.flags) }
        let frame = frame(target, from: press.location, to: point), resizing = target.gesture != .move
        if !resizing, snap != .off { snapper.move(to: point, allowed: snap == .always || flags.contains(.maskAlternate)) }
        Task { [weak self, system] in
            await WindowWork.inOrder { system.access.nudge(target.window.handle, to: frame, resizing: resizing) }
            guard let self else { return }
            let hasMoved = self.shared.withLock { state in
                let hasMoved = state.press?.number == target.press && state.point != point
                state.isScheduled = hasMoved
                return hasMoved
            }
            if hasMoved { self.step() }
        }
    }

    private func finish(_ press: Press) {
        let point = shared.value.point
        target = nil
        Task { [lookup, snapper, snap, system] in
            guard let target = await lookup?.value, target.press == press.number else { return snapper.cancel() }
            raise(target)
            let frame = frame(target, from: press.location, to: point), resizing = target.gesture != .move
            await WindowWork.inOrder { system.access.nudge(target.window.handle, to: frame, resizing: resizing) }
            guard !resizing, snap != .off else { return }
            await snapper.finish(target.window.handle, start: target.window.frame, at: point)
        }
    }
}
