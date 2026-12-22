// Ported from Vorssaint (Services/FocusFollowsMouse/FocusFollowsMouseService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

struct FocusFollowsMouseOptions: WindowOptionSet {
    static let delays = 100.0...2000.0

    /// Milliseconds the pointer stays in a window before it's focused.
    var delay = 250.0
    var raises = true
    var waitsForStop = false
    var excluded: [String] = []

    init() {}

    init(from store: OptionStore) {
        delay = store.number("delay", 250, in: Self.delays)
        raises = store.bool("raises", true)
        waitsForStop = store.bool("waitsForStop", false)
        excluded = store.apps("excluded")
    }

    func save(to store: OptionStore) {
        store.set("delay", delay)
        store.set("raises", raises)
        store.set("waitsForStop", waitsForStop)
        store.set("excluded", excluded)
    }
}

/// Focuses the window the pointer rests in. While the pointer is still,
/// nothing runs: a move arms one check, and the check arms another only
/// until its window is focused or ruled out.
@MainActor
final class FocusFollowsMouseModule: ToolModule {
    let id = ToolFeatureID.focusFollowsMouse
    private let hub: WindowHub
    let options: OptionBox<FocusFollowsMouseOptions>
    private let pointer = Locked(Pointer())
    private var candidate: (id: CGWindowID, since: ContinuousClock.Instant)?
    /// Already focused, or not something to focus: left alone until the
    /// pointer goes somewhere else.
    private var settled: CGWindowID?
    private var check: Task<Void, Never>?
    private var tokens: [NSObjectProtocol] = []

    private struct Pointer: Sendable {
        var location = CGPoint.zero
        var movedAt = ContinuousClock.now
        var isArmed = false
    }

    init(context: ToolContext, hub: WindowHub) {
        self.hub = hub
        options = OptionBox(.focusFollowsMouse) { context.defaults }
    }

    func start() {
        guard tokens.isEmpty else { return }
        options.load()
        let pointer = pointer
        hub.taps.add(.focus, to: .moves, events: [.mouseMoved]) { [weak self] _, event in
            let location = event.location
            let arms = pointer.withLock { state in
                state.location = location
                state.movedAt = .now
                defer { state.isArmed = true }
                return !state.isArmed
            }
            if arms { Task { @MainActor in self?.schedule() } }
            return event
        }
        // Another Space or app under a still pointer: what was settled no
        // longer is, but focus moves only once the pointer does.
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            tokens.append(hub.system.workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.settled = nil
                    self?.candidate = nil
                }
            })
        }
    }

    func stop() {
        hub.taps.remove(.focus)
        check?.cancel()
        check = nil
        tokens.forEach(hub.system.workspace.removeObserver)
        tokens = []
        candidate = nil
        settled = nil
        pointer.withLock { $0.isArmed = false }
    }

    private var delay: Duration { .milliseconds(Int(options.value.delay)) }

    private func schedule() {
        guard !tokens.isEmpty else { return }
        check?.cancel()
        check = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = self?.nextWait() else { break }
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self else { return }
                let seen = self.pointer.value
                guard await self.evaluate(seen) else { continue }
                // Moved on in the meantime, it said so to nobody: look again.
                let isDone = self.pointer.withLock { state in
                    if state.movedAt == seen.movedAt { state.isArmed = false }
                    return !state.isArmed
                }
                if isDone { return }
            }
            guard !Task.isCancelled else { return }
            self?.pointer.withLock { $0.isArmed = false }
        }
    }

    /// Checks a few times per delay, so leaving a window restarts its wait.
    private func nextWait() -> Duration { max(.milliseconds(40), delay / 4) }

    /// True once there's nothing more to do until the pointer moves again.
    private func evaluate(_ state: Pointer) async -> Bool {
        let system = hub.system
        // A press, a drag or a held modifier means the pointer is busy.
        let modifiers = system.flags().intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        guard !system.isMouseDown(), modifiers.isEmpty else {
            candidate = nil
            return state.movedAt.duration(to: .now) > .seconds(1)
        }
        guard let window = system.windowUnder(state.location) else {
            candidate = nil
            return true
        }
        if window == settled { return true }
        let now = ContinuousClock.now
        if candidate?.id != window { candidate = (window, now) }
        guard let candidate, candidate.since.duration(to: now) >= delay else { return false }
        if options.value.waitsForStop, state.movedAt.duration(to: now) < delay { return false }
        settled = window
        self.candidate = nil
        await focus(window)
        return true
    }

    private func focus(_ window: CGWindowID) async {
        let system = hub.system, options = options.value
        let front = system.frontApp()?.pid
        let target: (window: AppWindow, previous: CGWindowID?)? = await WindowWork.run {
            let windows = system.windows(true)
            guard !windows.hasOpenMenu, let found = windows.first(where: { $0.id == window }), found.looksLikeWindow,
                  found.pid != system.ownPID, let app = system.app(found.pid), app.isRegular,
                  !options.excluded.contains(app.bundleID ?? "")
            else { return nil }
            var previous: CGWindowID?
            if front == found.pid {
                previous = system.access.focusedWindow(of: found.pid)?.handle.id
                if previous == window { return nil }
            }
            guard let info = system.access.window(window, of: found.pid), info.isStandard else { return nil }
            return (AppWindow(app: app, handle: info.handle, title: info.title, frame: info.frame), previous)
        }
        guard let target, !Task.isCancelled, !tokens.isEmpty else { return }
        // A slow app can take its time to answer, and the pointer moves on.
        guard system.windowUnder(pointer.value.location) == window else {
            settled = nil
            return
        }
        if options.raises {
            hub.activator.activate(target.window)
        } else {
            await WindowWork.inOrder { _ = system.focusOnly(window, target.window.app.pid, target.previous) }
        }
    }

    var settingsView: AnyView? {
        options.load()
        return AnyView(FocusFollowsMouseSettings(options: options))
    }
}

struct FocusFollowsMouseSettings: View {
    @Bindable var options: OptionBox<FocusFollowsMouseOptions>
    var canKeepOrder = WindowPrivate.canFocusWithoutRaising

    var body: some View {
        WindowSliderRow(
            title: "Delay", subtitle: "How long the pointer stays in a window first.", value: $options.value.delay,
            range: FocusFollowsMouseOptions.delays, label: WindowSliderRow.seconds
        )
        SettingsRowDivider()
        if canKeepOrder {
            SettingsToggleRow(
                "Bring the window to the front", subtitle: "Off: it takes the keyboard but stays behind other windows.",
                isOn: $options.value.raises
            )
            SettingsRowDivider()
        }
        SettingsToggleRow("Wait until the pointer stops", isOn: $options.value.waitsForStop)
        SettingsRowDivider()
        WindowAppListRow(
            title: "Except", subtitle: "Pointing at these apps never focuses them. Nothing moves while you drag, hold a modifier key or have a menu open.",
            apps: $options.value.excluded
        )
    }
}
