// Ported from Vorssaint (Services/WindowLayout/WindowLayoutService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit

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
        var screens: [WindowScreen] = []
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
                // Control. One point lower still snaps, and doesn't. Not
                // with a display above: that's the way over to it, and a
                // slow drag never got past.
                let state = shared.value
                if state.isMoving, state.snapsAtTop, SnapGeometry.pressesTop(point, screens: state.screens) {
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
        let screens = system.screens()
        shared.withLock { $0.screens = screens }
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
