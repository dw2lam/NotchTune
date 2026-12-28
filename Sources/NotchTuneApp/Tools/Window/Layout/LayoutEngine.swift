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
        guard window.pid != system.ownPID else {
            if let now = system.ownWindow.info()?.frame { _ = system.ownWindow.place(SnapGeometry.pulledOut(now, size: size, pointer: pointer), .topLeft) }
            return
        }
        await WindowWork.inOrder { [system] in
            guard let now = system.frame(window.id), abs(now.width - size.width) > 1 || abs(now.height - size.height) > 1
            else { return }
            _ = system.access.setFrame(SnapGeometry.pulledOut(now, size: size, pointer: pointer), anchor: .topLeft, of: window)
        }
    }

    /// An app can be in the middle of its own drag still when its window is
    /// placed, and move it back out as that ends. Soon after, it's put back.
    func hold(_ window: WindowHandle) async {
        guard window.pid != system.ownPID else { return }
        let start = ContinuousClock.now
        for wait in [70, 160] {
            try? await Task.sleep(for: .milliseconds(wait))
            // Much later, on a busy Mac, it may be the user who moved it.
            guard !Task.isCancelled, start.duration(to: .now) < .milliseconds(500) else { return }
            // In turn with the layouts: one asked for meanwhile stays.
            let task = Task { [last] in
                _ = await last?.value
                guard let placed = records[window]?.placed else { return false }
                return await WindowWork.inOrder { [system] in
                    guard let now = system.frame(window.id), !now.isClose(to: placed, tolerance: 6) else { return true }
                    return system.access.setFrame(placed, anchor: .topLeft, of: window) != nil
                }
            }
            last = task
            guard await task.value else { return }
        }
    }

    /// Where a snap would land, for its preview.
    func preview(_ action: LayoutAction, on screen: WindowScreen) -> CGRect? {
        guard let part = action.part else { return nil }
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
    private var climb = SnapClimb()
    private var action: LayoutAction?
    /// The display `action` is for, whichever one the window is on.
    private var screen: WindowScreen?
    private var isActive = false
    /// Counts the drags, so an app's late answer isn't taken for the next.
    private var drag = 0
    /// The size the dragged window was given back on its way.
    private var pulled: (window: WindowHandle, size: CGSize)?

    init(system: WindowSystem, engine: LayoutEngine, preview: any SnapPreviewPresenting) {
        self.system = system
        self.engine = engine
        self.preview = preview
    }

    func record(for window: WindowHandle) -> LayoutRecord? { engine.record(for: window) }

    /// A new drag, from where the button went down.
    func start(at point: CGPoint) {
        cancel()
        climb = SnapClimb(from: point, screens: system.screens())
    }

    func move(to point: CGPoint, allowed: Bool) {
        isActive = true
        let screens = system.screens()
        let speed = speed.add(point, at: ProcessInfo.processInfo.systemUptime)
        let (point, climbs) = edges.top == .off ? (point, false) : climb.follow(point, screens: screens)
        let next = allowed ? SnapGeometry.zone(
            at: point, screens: screens, speed: speed, edges: edges, climbs: climbs, after: action,
            swapsColumns: system.flags().contains(.maskShift)
        ) : nil
        let on = next == nil ? nil : SnapGeometry.screen(at: point, screens: screens)
        guard next != action || on != screen else { return }
        (action, screen) = (next, on)
        if next != nil { onPlace?() }
        if let next, let on, let frame = engine.preview(next, on: on) { preview.show(frame) } else { preview.hide() }
    }

    /// The window has begun to move: out of a place it was put in, it takes
    /// its old size back at once.
    func begin(_ window: WindowHandle, start: CGRect, at point: CGPoint) async {
        isActive = true
        let drag = drag
        guard restoresSize, let size = await engine.pullOut(window, from: start, pointer: point), drag == self.drag else { return }
        pulled = (window, size)
    }

    /// The window was let go. `start` is where the drag found it.
    func finish(_ window: WindowHandle, start: CGRect, at point: CGPoint) async {
        let action = action, screen = screen
        let pulled = pulled?.window == window ? pulled?.size : nil
        cancel()
        // Where it would go back to: with the size it was given on the way.
        let start = pulled.map { CGRect(origin: start.origin, size: $0) } ?? start
        if let action {
            guard let screen else { return }
            let info = window.pid == system.ownPID ? system.ownWindow.info() : await WindowWork.run { [system] in system.access.info(window) }
            guard let info else { return }
            // Only a window that was given a place is held to it.
            if await engine.perform(action, on: info, screens: [screen], from: start) { await engine.hold(window) }
        } else if let pulled {
            // The app may have held on to the size while it was dragged.
            await engine.resize(window, to: pulled, pointer: point)
        } else if restoresSize {
            await engine.pullOut(window, from: start, pointer: point)
        }
    }

    func cancel() {
        guard isActive else { return }
        drag += 1
        isActive = false
        action = nil
        screen = nil
        pulled = nil
        speed = PointerSpeed()
        preview.hide()
    }
}
