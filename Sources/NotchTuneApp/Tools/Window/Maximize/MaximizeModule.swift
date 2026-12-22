// Ported from Vorssaint (Services/WindowMaximizer.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

struct MaximizeOptions: WindowOptionSet {
    var excluded: [String] = []

    init() {}

    init(from store: OptionStore) {
        excluded = store.apps("excluded")
    }

    func save(to store: OptionStore) {
        store.set("excluded", excluded)
    }
}

enum MaximizeLogic {
    /// Where the green button can be, from a window's top-left corner. Only
    /// a click in here is worth asking the app about.
    static func mayBeZoomButton(_ point: CGPoint, window: CGRect) -> Bool {
        let (dx, dy) = (point.x - window.minX, point.y - window.minY)
        return (38...110).contains(dx) && (-6...50).contains(dy)
    }

    /// Fills the screen, or goes back to where the window was.
    static func target(current: CGRect, visible: CGRect, remembered: CGRect?) -> CGRect {
        guard current.isClose(to: visible, tolerance: 14) else { return visible }
        if let remembered, !remembered.isClose(to: visible, tolerance: 14) { return remembered }
        let size = CGSize(width: (visible.width * 0.66).rounded(), height: (visible.height * 0.72).rounded())
        return WindowAnchor(x: 0.5, y: 0.5).frame(for: size, in: visible).integral
    }
}

/// The green button fills the screen on the same Space. Holding ⇧ still
/// enters full screen; any other modifier keeps macOS's own behavior.
@MainActor
final class MaximizeModule: ToolModule {
    let id = ToolFeatureID.maximizeWindows
    private let hub: WindowHub
    let options: OptionBox<MaximizeOptions>
    private let excluded = Locked<Set<String>>([])
    private let pressed = Locked<Press?>(nil)
    private var filled: [WindowHandle: Filled] = [:]

    private struct Filled {
        let original: CGRect
        /// Where the window ended up: short of the screen if its app has a
        /// largest size.
        var frame: CGRect
    }

    private struct Press: Sendable {
        let button: CGRect
        let window: WindowInfo
        let wantsFullscreen: Bool
    }

    init(context: ToolContext, hub: WindowHub) {
        self.hub = hub
        options = OptionBox(.maximizeWindows) { context.defaults }
        options.onChange = { [weak self] in self?.excluded.value = Set($0.excluded) }
    }

    func start() {
        options.load()
        excluded.value = Set(options.value.excluded)
        let system = hub.system, excluded = excluded, pressed = pressed
        hub.taps.add(.maximize, to: .clicks, events: [.leftMouseDown, .leftMouseUp]) { [weak self] type, event in
            if type == .leftMouseDown {
                pressed.value = nil
                let press = Self.press(event, system: system, excluded: excluded.value)
                pressed.value = press
                return press == nil ? event : nil
            }
            guard let press = pressed.withLock({ value in
                defer { value = nil }
                return value
            }) else { return event }
            if press.button.insetBy(dx: -8, dy: -8).contains(event.location) {
                Task { @MainActor in self?.toggle(press) }
            }
            return nil
        }
    }

    func stop() {
        hub.taps.remove(.maximize)
        pressed.value = nil
        filled = [:]
    }

    private nonisolated static func press(_ event: CGEvent, system: WindowSystem, excluded: Set<String>) -> Press? {
        let held = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        guard held.isEmpty || held == .maskShift,
              let window = system.windows(true).appWindow(at: event.location, ignoring: system.ownPID),
              window.pid != system.ownPID, MaximizeLogic.mayBeZoomButton(event.location, window: window.frame),
              let app = system.app(window.pid), !excluded.contains(app.bundleID ?? ""),
              let button = system.access.button(at: event.location, pid: window.pid), button.kind == .zoom,
              // The green button is also the way out of full screen.
              !button.window.isFullscreen
        else { return nil }
        return Press(button: button.frame, window: button.window, wantsFullscreen: held == .maskShift)
    }

    private func toggle(_ press: Press) {
        let handle = press.window.handle
        if press.wantsFullscreen {
            WindowWork.inOrder { [system = hub.system] in _ = system.access.setFullscreen(true, handle) }
            return
        }
        guard let screen = hub.system.screens().containing(press.window.frame) else { return }
        let current = press.window.frame, last = filled[handle]
        let target = MaximizeLogic.target(
            current: last.map { current.isClose(to: $0.frame) } == true ? screen.visibleFrame : current,
            visible: screen.visibleFrame, remembered: last?.original
        )
        let fills = target == screen.visibleFrame
        if fills { filled[handle] = Filled(original: current, frame: target) }
        Task { [weak self, system = hub.system] in
            let ended = await WindowWork.inOrder { system.access.setFrame(target, anchor: .topLeft, of: handle) }
            if fills, let ended { self?.filled[handle]?.frame = ended }
        }
    }

    var settingsView: AnyView? {
        options.load()
        return AnyView(MaximizeSettings(options: options))
    }
}

struct MaximizeSettings: View {
    @Bindable var options: OptionBox<MaximizeOptions>

    var body: some View {
        Text("Click again to go back. Hold ⇧ for full screen.")
            .font(SettingsMetrics.rowSubtitleFont)
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
        SettingsRowDivider()
        WindowAppListRow(
            title: "Except in", subtitle: "The green button works as usual in these apps.", apps: $options.value.excluded
        )
    }
}
