// Ported from Vorssaint (Services/DockClick/DockClickService.swift, DockClickSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

enum DockClickAction: String, CaseIterable, Sendable {
    case minimize, hide, cycle
}

struct DockClicksOptions: WindowOptionSet {
    var action = DockClickAction.minimize
    /// One window can't be cycled; minimize it instead.
    var minimizesLast = true
    var excluded: [String] = []

    init() {}

    init(from store: OptionStore) {
        action = store.choice("action", .minimize)
        minimizesLast = store.bool("minimizesLast", true)
        excluded = store.apps("excluded")
    }

    func save(to store: OptionStore) {
        store.set("action", action.rawValue)
        store.set("minimizesLast", minimizesLast)
        store.set("excluded", excluded)
    }
}

enum DockClickLogic {
    enum Step: Equatable, Sendable {
        case minimize([WindowHandle])
        case hide
        case raise(WindowHandle)
        /// Brings back what an earlier click minimized, rear one first.
        case restore([WindowHandle])
        /// The Dock's own answer is the right one.
        case leave
    }

    /// What a click on the front app's icon does. `order` is the app's
    /// windows front to back; `minimized` what an earlier click put away.
    static func step(
        _ action: DockClickAction, windows: [WindowInfo], order: [CGWindowID], minimized: [WindowHandle],
        minimizesLast: Bool
    ) -> Step {
        let open = windows.filter { $0.isStandard && !$0.isMinimized && !$0.isFullscreen }
        guard !open.isEmpty else {
            let ours = minimized.filter { handle in windows.contains { $0.handle == handle && $0.isMinimized } }
            // Without ours, the Dock restores one window or opens a new one.
            return ours.isEmpty || windows.contains(where: \.isFullscreen) ? .leave : .restore(ours.reversed())
        }
        let ranked = open.map(\.handle).sorted {
            (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max)
        }
        switch action {
        case .minimize: return .minimize(ranked)
        case .hide: return .hide
        case .cycle:
            // The rearmost comes forward, so clicking on visits them all.
            guard ranked.count > 1, let last = ranked.last else { return minimizesLast ? .minimize(ranked) : .leave }
            return .raise(last)
        }
    }
}

/// Clicking the front app's Dock icon minimizes, hides or cycles its
/// windows. Every other click, drag, long press and modifier-click stays the
/// Dock's own.
@MainActor
final class DockClicksModule: ToolModule {
    let id = ToolFeatureID.dockClicks
    private let hub: WindowHub
    let options: OptionBox<DockClicksOptions>
    private let shared = Locked(Shared())
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    /// What a click minimized, front to back, per app.
    private var minimized: [pid_t: [WindowHandle]] = [:]

    private struct Shared: Sendable {
        var front: RunningApp?
        var screens: [WindowScreen] = []
        var layout = DockLayout()
        var excluded: Set<String> = []
        var press: Press?
        var presses = 0
    }

    private struct Press: Sendable {
        let number: Int
        let location: CGPoint
        let icon: DockIcon
    }

    init(context: ToolContext, hub: WindowHub) {
        self.hub = hub
        options = OptionBox(.dockClicks) { context.defaults }
        options.onChange = { [weak self] options in
            self?.shared.withLock { $0.excluded = Set(options.excluded) }
        }
    }

    func start() {
        guard tokens.isEmpty else { return }
        options.load()
        shared.withLock { $0.excluded = Set(options.value.excluded) }
        // The Dock says nothing when its own settings change; reading them
        // again on every app switch keeps up well enough, and costs little.
        let centers: [(NotificationCenter, Notification.Name)] = [
            (hub.system.workspace, NSWorkspace.didActivateApplicationNotification),
            (.default, NSApplication.didChangeScreenParametersNotification),
        ]
        tokens = centers.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
        addTap()
    }

    func stop() {
        hub.taps.remove(.dockClicks)
        for (center, token) in tokens { center.removeObserver(token) }
        tokens = []
        minimized = [:]
        shared.withLock { $0 = Shared() }
    }

    private func refresh() {
        let front = hub.system.frontApp(), screens = hub.system.screens(), layout = hub.system.dock.layout()
        shared.withLock {
            $0.front = front
            $0.screens = screens
            $0.layout = layout
        }
        let running = Set(hub.system.apps().map(\.pid))
        minimized = minimized.filter { running.contains($0.key) }
    }

    private func addTap() {
        let shared = shared, system = hub.system
        hub.taps.add(
            .dockClicks, to: .clicks, events: [.leftMouseDown, .leftMouseUp, .leftMouseDragged],
            onLost: { shared.withLock { $0.press = nil } }
        ) { [weak self] type, event in
            switch type {
            case .leftMouseDown:
                let state = shared.withLock { state in
                    state.press = nil
                    return state
                }
                let held = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
                guard held.isEmpty, let front = state.front, front.pid != system.ownPID,
                      !state.excluded.contains(front.bundleID ?? ""),
                      state.layout.isNear(event.location, screens: state.screens),
                      let icon = system.dock.icon(at: event.location), icon.app.pid == front.pid
                else { return event }
                let press = shared.withLock { state in
                    state.presses += 1
                    let press = Press(number: state.presses, location: event.location, icon: icon)
                    state.press = press
                    return press
                }
                Task { @MainActor in self?.expectLongPress(press) }
                return nil

            case .leftMouseDragged:
                guard let press = shared.value.press else { return event }
                guard press.location.distance(to: event.location) > 6 else { return nil }
                // Dragging the icon somewhere: hand the Dock its press.
                shared.withLock { $0.press = nil }
                Self.replayPress(press, system: system)
                return event

            default:
                guard let press = shared.withLock({ state in
                    defer { state.press = nil }
                    return state.press
                }) else { return event }
                Task { @MainActor in self?.click(press) }
                return nil
            }
        }
    }

    /// Holding an icon opens its menu, which needs the press the tap kept.
    private func expectLongPress(_ press: Press) {
        Task { [shared, system = hub.system] in
            try? await Task.sleep(for: .milliseconds(450))
            let isStillDown = shared.withLock { state in
                guard state.press?.number == press.number else { return false }
                state.press = nil
                return true
            }
            if isStillDown { Self.replayPress(press, system: system) }
        }
    }

    private nonisolated static func replayPress(_ press: Press, system: WindowSystem) {
        guard let down = CGEvent(
            mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: press.location, mouseButton: .left
        ) else { return }
        system.post(down)
    }

    private nonisolated static func replayClick(_ press: Press, system: WindowSystem) {
        replayPress(press, system: system)
        guard let up = CGEvent(
            mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: press.location, mouseButton: .left
        ) else { return }
        system.post(up)
    }

    private func click(_ press: Press) {
        let pid = press.icon.app.pid
        let system = hub.system, options = options.value, earlier = minimized[pid] ?? []
        Task { [weak self] in
            let step: DockClickLogic.Step = await WindowWork.inOrder {
                guard let windows = system.access.windows(of: pid) else { return .leave }
                let order = system.windows(true).filter { $0.pid == pid }.map(\.id)
                let step = DockClickLogic.step(
                    options.action, windows: windows, order: order, minimized: earlier,
                    minimizesLast: options.minimizesLast
                )
                switch step {
                case .minimize(let handles): handles.forEach { system.access.setMinimized(true, $0) }
                case .restore(let handles):
                    handles.forEach { system.access.setMinimized(false, $0) }
                    if let front = handles.last { system.access.raise(front) }
                case .raise(let handle): system.access.raise(handle)
                case .hide, .leave: break
                }
                return step
            }
            switch step {
            case .minimize(let handles): self?.minimized[pid] = handles
            case .restore: self?.minimized[pid] = nil
            case .hide: system.hide(pid)
            case .raise: break
            case .leave: Self.replayClick(press, system: system)
            }
        }
    }

    var settingsView: AnyView? {
        options.load()
        return AnyView(DockClicksSettings(options: options))
    }
}

struct DockClicksSettings: View {
    @Bindable var options: OptionBox<DockClicksOptions>

    var body: some View {
        SettingsPickerRow(
            "Clicking the front app's icon", subtitle: "Click again to bring back what it minimized.",
            selection: $options.value.action, style: .segmentedBelow, segments: [
                SettingsSegment(.minimize, "Minimizes it"), SettingsSegment(.hide, "Hides it"),
                SettingsSegment(.cycle, "Cycles its windows"),
            ]
        )
        if options.value.action == .cycle {
            SettingsRowDivider()
            SettingsToggleRow("Minimize when there's one window", isOn: $options.value.minimizesLast)
        }
        SettingsRowDivider()
        WindowAppListRow(
            title: "Except", subtitle: "The Dock works as usual for these apps.", apps: $options.value.excluded
        )
    }
}
