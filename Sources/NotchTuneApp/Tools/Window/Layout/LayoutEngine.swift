// Ported from Vorssaint (Services/WindowLayout/WindowLayoutService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit

/// Puts windows in place and remembers where they were.
@MainActor
final class LayoutEngine {
    private let system: WindowSystem
    private var records: [WindowHandle: LayoutRecord] = [:]
    private var used: [WindowHandle] = []
    private var last: Task<Bool, Never>?
    var gaps = LayoutGaps()
    var repeats = LayoutRepeat.resize
    var excluded: Set<String> = []

    init(system: WindowSystem) {
        self.system = system
    }

    func forgetEverything() {
        records = [:]
        used = []
    }

    func record(for window: WindowHandle) -> LayoutRecord? { records[window] }

    /// The front app's window, or nil when that's an excluded app or one
    /// with nothing to move.
    func frontWindow() async -> (app: RunningApp, window: WindowInfo)? {
        guard let app = system.frontApp() else { return nil }
        return await window(of: app)
    }

    private func window(of app: RunningApp) async -> (app: RunningApp, window: WindowInfo)? {
        guard app.pid != system.ownPID else {
            guard let own = system.ownWindow.info() else { return await windowBehind() }
            return own.isFullscreen || own.isMinimized ? nil : (app, own)
        }
        guard allows(app) else { return nil }
        let window = await WindowWork.run { [system] in system.access.focusedWindow(of: app.pid) }
        guard let window, !window.isFullscreen, !window.isMinimized else { return nil }
        return (app, window)
    }

    /// NotchTune stays the app in front after its last window closes. What
    /// the user sees there is the next app's window.
    private func windowBehind() async -> (app: RunningApp, window: WindowInfo)? {
        for next in system.windows(true) where next.looksLikeWindow && next.pid != system.ownPID {
            guard let app = system.app(next.pid), app.isRegular else { continue }
            guard allows(app) else { return nil }
            let window = await WindowWork.run { [system] in system.access.window(next.id, of: next.pid) }
            guard let window, !window.isFullscreen, !window.isMinimized else { return nil }
            return (app, window)
        }
        return nil
    }

    /// Why a shortcut moved nothing, when the user can't tell.
    func problem() async -> String? {
        guard let app = system.frontApp(), app.pid == system.ownPID || allows(app), await window(of: app) == nil else { return nil }
        guard app.pid != system.ownPID else { return "No window to arrange." }
        let windows = await WindowWork.run { [system] in system.access.windows(of: app.pid) }
        if windows == nil, system.accessStatus(false) == .limited {
            return "macOS lets NotchTune control only some apps, and not \(app.name). Allow it in Settings."
        }
        return windows?.contains(where: \.isFullscreen) == true ? "A full-screen window can't be arranged." : "No window to arrange."
    }

    func allows(_ app: RunningApp) -> Bool {
        app.pid != system.ownPID && !excluded.contains(app.bundleID ?? "")
    }

    /// Runs `action` on `window`, or on the front window. `from` is where a
    /// dragged window started, for `restore`. False when nothing could move.
    /// One after another: each starts from where the last left the window.
    @discardableResult
    func perform(_ action: LayoutAction, on window: WindowInfo? = nil, screens: [WindowScreen]? = nil, from origin: CGRect? = nil) async -> Bool {
        let front = window == nil ? system.frontApp() : nil
        let task = Task { [last] in
            _ = await last?.value
            var target = window
            if target == nil, let front { target = await self.window(of: front)?.window }
            guard let target else { return false }
            return await place(action, target, screens, origin)
        }
        last = task
        return await task.value
    }

    private func place(_ action: LayoutAction, _ target: WindowInfo, _ screens: [WindowScreen]?, _ origin: CGRect?) async -> Bool {
        guard !target.isFullscreen else { return false }
        let handle = target.handle
        let record = records[handle]
        guard let (placement, step) = LayoutGeometry.placement(
            action, current: target.frame, screens: screens ?? system.screens(), gaps: gaps, repeats: repeats, record: record
        ) else { return false }
        let ended = if handle.pid == system.ownPID {
            system.ownWindow.place(placement.frame, placement.anchor)
        } else {
            await WindowWork.inOrder { [system] in
                system.access.setFrame(placement.frame, anchor: placement.anchor, of: handle)
            }
        }
        guard let ended else { return false }
        guard action != .restore else {
            forget(handle)
            return true
        }
        // The first move of a series is the one to come back from. A window
        // the user has moved since starts a new series.
        let isSameSeries = record.map { target.frame.isClose(to: $0.placed) || (origin?.isClose(to: $0.placed) ?? false) } ?? false
        remember(handle, LayoutRecord(
            original: isSameSeries ? record?.original ?? target.frame : origin ?? target.frame,
            action: action, step: step, placed: ended
        ))
        return true
    }

    /// Gives a window dragged out of its place the size it had before.
    /// Returns that size; nil when it had no other.
    @discardableResult
    func pullOut(_ window: WindowHandle, from start: CGRect, pointer: CGPoint) async -> CGSize? {
        guard let record = records[window], start.isClose(to: record.placed) else { return nil }
        forget(window)
        guard abs(record.original.width - start.width) > 8 || abs(record.original.height - start.height) > 8 else { return nil }
        await resize(window, to: record.original.size, pointer: pointer)
        return record.original.size
    }

    /// The size about the pointer; nothing when the window has it already.
    func resize(_ window: WindowHandle, to size: CGSize, pointer: CGPoint) async {
        await WindowWork.inOrder { [system] in
            guard let now = system.frame(window.id), abs(now.width - size.width) > 1 || abs(now.height - size.height) > 1
            else { return }
            _ = system.access.setFrame(SnapGeometry.pulledOut(now, size: size, pointer: pointer), anchor: .topLeft, of: window)
        }
    }

    /// Where a snap would land, for its preview.
    func preview(_ action: LayoutAction, at point: CGPoint) -> CGRect? {
        guard let part = action.part, let screen = system.screens().first(where: {
            $0.frame.insetBy(dx: -1, dy: -1).contains(point)
        }) else { return nil }
        return LayoutGeometry.frame(of: part, in: screen.visibleFrame, gaps: gaps)
    }

    private func remember(_ window: WindowHandle, _ record: LayoutRecord) {
        records[window] = record
        used.removeAll { $0 == window }
        used.append(window)
        while used.count > 100 { records[used.removeFirst()] = nil }
    }

    private func forget(_ window: WindowHandle) {
        records[window] = nil
        used.removeAll { $0 == window }
    }
}

/// Shows where a dragged window would land.
@MainActor
protocol SnapPreviewPresenting: AnyObject {
    /// In the window server's coordinates.
    func show(_ frame: CGRect)
    func hide()
}

/// Follows one drag to the edge of a screen: preview, then place.
@MainActor
final class EdgeSnapper {
    private let system: WindowSystem
    private let engine: LayoutEngine
    private let preview: any SnapPreviewPresenting
    var edges = SnapEdges()
    var restoresSize = true
    /// A tap on the trackpad as the window finds another place.
    var onPlace: (() -> Void)?

    private var speed = PointerSpeed()
    private var action: LayoutAction?
    private var isActive = false
    /// The size the dragged window was given back on its way.
    private var pulled: (window: WindowHandle, size: CGSize)?

    init(system: WindowSystem, engine: LayoutEngine, preview: any SnapPreviewPresenting) {
        self.system = system
        self.engine = engine
        self.preview = preview
    }

    func move(to point: CGPoint, allowed: Bool) {
        isActive = true
        let speed = speed.add(point, at: ProcessInfo.processInfo.systemUptime)
        let next = allowed ? SnapGeometry.zone(at: point, screens: system.screens(), speed: speed, edges: edges, after: action) : nil
        guard next != action else { return }
        action = next
        if next != nil { onPlace?() }
        if let next, let frame = engine.preview(next, at: point) { preview.show(frame) } else { preview.hide() }
    }

    /// The window has begun to move: out of a place it was put in, it takes
    /// its old size back at once.
    func begin(_ window: WindowHandle, start: CGRect, at point: CGPoint) async {
        isActive = true
        guard restoresSize, let size = await engine.pullOut(window, from: start, pointer: point) else { return }
        pulled = (window, size)
    }

    /// The window was let go. `start` is where the drag found it.
    func finish(_ window: WindowHandle, start: CGRect, at point: CGPoint) async {
        let action = action
        let pulled = pulled?.window == window ? pulled?.size : nil
        cancel()
        // Where it would go back to: with the size it was given on the way.
        let start = pulled.map { CGRect(origin: start.origin, size: $0) } ?? start
        if let action {
            let screens = system.screens()
            guard let screen = screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }) else { return }
            let info = await WindowWork.run { [system] in system.access.info(window) }
            guard let info else { return }
            // The display under the pointer, whichever one the window is on.
            await engine.perform(action, on: info, screens: [screen], from: start)
        } else if let pulled {
            // The app may have held on to the size while it was dragged.
            await engine.resize(window, to: pulled, pointer: point)
        } else if restoresSize {
            await engine.pullOut(window, from: start, pointer: point)
        }
    }

    func cancel() {
        guard isActive else { return }
        isActive = false
        action = nil
        pulled = nil
        speed = PointerSpeed()
        preview.hide()
    }
}

/// Watches ordinary drags for windows on their way to a screen edge. It only
/// looks: the drag itself stays the app's own.
@MainActor
final class WindowDragWatcher {
    private let system: WindowSystem
    private let taps: WindowTapHub
    private let snapper: EdgeSnapper
    private let shared = Locked(Shared())
    private var task: Task<Void, Never>?
    var allows: (RunningApp) -> Bool = { _ in true }

    private struct Shared: Sendable {
        var needsOption = false
        var snapsAtTop = true
        var pressed: CGPoint?
        var drag: Int?
        var drags = 0
        var point = CGPoint.zero
        var flags: CGEventFlags = []
        /// A window is known to be moving, so the top edge can be guarded.
        var isMoving = false
        var topEdges: [CGFloat] = []
    }

    init(system: WindowSystem, taps: WindowTapHub, snapper: EdgeSnapper) {
        self.system = system
        self.taps = taps
        self.snapper = snapper
    }

    func start(needsOption: Bool) {
        let snapsAtTop = snapper.edges.top != .off
        shared.withLock {
            $0.needsOption = needsOption
            $0.snapsAtTop = snapsAtTop
        }
        let shared = shared
        taps.add(.edgeSnap, to: .clicks, events: [.leftMouseDown, .leftMouseDragged, .leftMouseUp], onLost: { [weak self] in
            self?.abandon()
        }) { [weak self] type, event in
            let point = event.location
            switch type {
            case .leftMouseDown:
                shared.withLock {
                    $0.pressed = point
                    $0.drag = nil
                    $0.isMoving = false
                }
            case .leftMouseDragged:
                let begun: (Int, CGPoint)? = shared.withLock { state in
                    state.point = point
                    state.flags = event.flags
                    guard state.drag == nil, let pressed = state.pressed, pressed.distance(to: point) > 4 else { return nil }
                    state.drags += 1
                    state.drag = state.drags
                    return (state.drags, pressed)
                }
                if let begun { Task { @MainActor in self?.follow(begun.0, from: begun.1) } }
                // Pressing a window against the very top opens Mission
                // Control. One point lower still snaps, and doesn't.
                let state = shared.value
                if state.isMoving, state.snapsAtTop, state.topEdges.contains(where: { abs(point.y - $0) < 0.5 }) {
                    event.location = CGPoint(x: point.x, y: point.y + 1)
                }
            default:
                shared.withLock {
                    $0.pressed = nil
                    $0.drag = nil
                    $0.isMoving = false
                }
            }
            return event
        }
    }

    func stop() {
        taps.remove(.edgeSnap)
        abandon()
        shared.withLock { $0 = Shared(drags: $0.drags) }
    }

    /// Ends a drag without placing the window.
    private func abandon() {
        task?.cancel()
        task = nil
        shared.withLock {
            $0.pressed = nil
            $0.drag = nil
            $0.isMoving = false
        }
        snapper.cancel()
    }

    /// Samples the window and pointer while the button is down, instead of
    /// answering every event.
    private func follow(_ drag: Int, from pressed: CGPoint) {
        task?.cancel()
        snapper.cancel()
        // Displays come and go between drags.
        let tops = system.screens().map(\.frame.minY)
        shared.withLock { $0.topEdges = tops }
        task = Task { [weak self, system, shared] in
            // By now the window may have slid out from under the point that
            // was pressed, or lag behind the pointer. Whichever of the two
            // windows moves is the one being dragged.
            let now = shared.value.point
            let candidates: [ServerWindow] = await WindowWork.run {
                let windows = system.windows(true)
                let hits = [pressed, now].compactMap { windows.appWindow(at: $0, ignoring: system.ownPID) }
                return hits.count == 2 && hits[0].id == hits[1].id ? [hits[0]] : hits
            }
            var moving: ServerWindow?
            var handle: WindowHandle?
            var start = CGRect.zero
            var samples = 0
            while !Task.isCancelled, !candidates.isEmpty {
                let state = shared.value
                guard state.drag == drag else { break }
                if moving == nil {
                    samples += 1
                    let frames = await WindowWork.run { candidates.map { system.frame($0.id) } }
                    let drags = zip(candidates, frames).map { window, frame in
                        frame.map { SnapGeometry.drag(from: window.frame, now: $0, samples: samples) } ?? .unrelated
                    }
                    guard drags.contains(where: { $0 != .unrelated }) else { return }
                    if let index = drags.firstIndex(of: .moving) {
                        let window = candidates[index]
                        guard let self, window.pid != system.ownPID, let app = system.app(window.pid), self.allows(app) else { return }
                        moving = window
                        start = self.startFrame(window) ?? window.frame
                        shared.withLock { if $0.drag == drag { $0.isMoving = true } }
                        // Only a window with a place to leave is asked for now.
                        if self.snapper.record(for: WindowHandle(pid: window.pid, id: window.id)) != nil {
                            handle = await WindowWork.run { system.access.window(window.id, of: window.pid)?.handle }
                            if let handle { await self.snapper.begin(handle, start: start, at: state.point) }
                        }
                    }
                }
                if moving != nil {
                    self?.snapper.move(to: state.point, allowed: !state.needsOption || state.flags.contains(.maskAlternate))
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard !Task.isCancelled, let self, let moving else { return }
            if handle == nil { handle = await WindowWork.run { system.access.window(moving.id, of: moving.pid)?.handle } }
            guard let handle else { return self.snapper.cancel() }
            await self.snapper.finish(handle, start: start, at: shared.value.point)
        }
    }

    /// The window was already on its way when it was first measured: if it
    /// left a place it had been put in, that's where the drag began.
    private func startFrame(_ window: ServerWindow) -> CGRect? {
        guard let record = snapper.record(for: WindowHandle(pid: window.pid, id: window.id)),
              window.frame.isClose(to: record.placed, tolerance: 80),
              abs(window.frame.width - record.placed.width) < 8, abs(window.frame.height - record.placed.height) < 8
        else { return nil }
        return record.placed
    }
}

extension EdgeSnapper {
    func record(for window: WindowHandle) -> LayoutRecord? { engine.record(for: window) }
}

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
