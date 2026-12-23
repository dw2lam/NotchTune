// Ported from Vorssaint (Services/AutoQuit/AutoQuitService.swift, AutoQuitSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import ApplicationServices
import SwiftUI

struct QuitOnCloseOptions: WindowOptionSet {
    static let delays = 1000.0...30000.0

    /// Bundle identifiers of the apps the user picked. No others ever quit.
    var apps: [String] = []
    /// Milliseconds an app stays without a window first.
    var delay = 2000.0
    var keepsMinimized = true

    init() {}

    init(from store: OptionStore) {
        apps = store.apps("apps")
        delay = store.number("delay", 2000, in: Self.delays)
        keepsMinimized = store.bool("keepsMinimized", true)
    }

    func save(to store: OptionStore) {
        store.set("apps", apps)
        store.set("delay", delay)
        store.set("keepsMinimized", keepsMinimized)
    }
}

enum QuitOnCloseLogic {
    enum Verdict: Equatable { case hasWindows, isEmpty, unsure }

    /// Whether an app is really down to nothing. Any doubt counts as "not
    /// sure": it didn't answer, it is hidden, or macOS still shows a window
    /// of its own on some Space.
    static func verdict(
        answer: [WindowInfo]?, server: [ServerWindow], app: RunningApp, keepsMinimized: Bool,
        spaces: (CGWindowID) -> [UInt64]?, isClosed: (CGWindowID) -> Bool = { _ in false }
    ) -> Verdict {
        guard let answer else { return .unsure }
        // Open panels, dialogs and palettes count too: something is going on.
        if answer.contains(where: { !$0.isMinimized || keepsMinimized }) { return .hasWindows }
        guard !app.isHidden else { return .unsure }
        let minimized = Set(answer.filter(\.isMinimized).map(\.handle.id))
        let mine = server.filter { $0.pid == app.pid && $0.looksLikeWindow && !minimized.contains($0.id) }
        if mine.contains(where: \.isOnScreen) { return .hasWindows }
        for window in mine where window.frame.width >= 200 && window.frame.height >= 120 {
            // A window on another Space is one the user still has. A closed
            // one that the app keeps for later belongs to no Space, or since
            // macOS 26 to the one it was on.
            if isClosed(window.id) { continue }
            guard let spaces = spaces(window.id) else { return .unsure }
            if !spaces.isEmpty { return .hasWindows }
        }
        return .isEmpty
    }
}

/// Quits the apps the user picked once their last window is closed. It asks
/// the app to quit the ordinary way, so unsaved work still gets its dialog.
@MainActor
final class QuitOnCloseModule: ToolModule {
    let id = ToolFeatureID.quitOnClose
    private let hub: WindowHub
    let options: OptionBox<QuitOnCloseOptions>
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var accessChanges: SystemSignalToken?
    private var watches: [pid_t: Watch] = [:]
    /// Running apps NotchTune can't watch, so they aren't tried over and over.
    private(set) var unreachable: Set<pid_t> = []
    /// Seconds between tries: an app answers only some way into its launch.
    var attachWaits: [Double] = [0, 1, 2, 4, 8]

    @MainActor
    private final class Watch {
        var observation: (any WindowObservation)?
        var attach: Task<Void, Never>?
        var check: Task<Void, Never>?
        /// An app that never opened a window (still launching, or working in
        /// the background) has no last window to close.
        var hadWindow = false

        func stop() {
            attach?.cancel()
            check?.cancel()
            observation?.stop()
        }
    }

    init(context: ToolContext, hub: WindowHub) {
        self.hub = hub
        options = OptionBox(.quitOnClose) { context.defaults }
        options.onChange = { [weak self] _ in self?.updateWatches() }
    }

    var watchedApps: Set<pid_t> { Set(watches.keys) }

    func start() {
        guard tokens.isEmpty else { return }
        options.load()
        // Activation catches the first launches where the app is still
        // `.prohibited`.
        for name in [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
        ] {
            let center = hub.system.workspace
            tokens.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateWatches() }
            }))
        }
        accessChanges = SystemSignals.accessChanged { [weak self] in self?.permissionChanged() }
        updateWatches()
    }

    func stop() {
        for (center, token) in tokens { center.removeObserver(token) }
        tokens = []
        accessChanges?.cancel()
        accessChanges = nil
        unreachable = []
        watches.values.forEach { $0.stop() }
        watches = [:]
    }

    func permissionChanged() {
        unreachable = []
        updateWatches()
    }

    private func updateWatches() {
        guard !tokens.isEmpty else { return }
        let picked = Set(options.value.apps)
        let wanted: [RunningApp] = picked.isEmpty ? [] : hub.system.apps().filter {
            $0.isRegular && $0.pid != hub.system.ownPID && picked.contains($0.bundleID ?? "")
        }
        let pids = Set(wanted.map(\.pid))
        for (pid, watch) in watches where !pids.contains(pid) {
            watch.stop()
            watches[pid] = nil
        }
        unreachable.formIntersection(pids)
        for app in wanted where watches[app.pid] == nil && !unreachable.contains(app.pid) { attach(app.pid) }
    }

    private func attach(_ pid: pid_t) {
        let watch = Watch()
        watches[pid] = watch
        watch.attach = Task { [weak self, system = hub.system] in
            for wait in self?.attachWaits ?? [] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                let names = [
                    kAXUIElementDestroyedNotification, kAXWindowCreatedNotification,
                    kAXFocusedWindowChangedNotification, kAXWindowMiniaturizedNotification,
                ]
                let observation = await system.observe(pid, names) { [weak self] _, _ in self?.scheduleCheck(pid) }
                guard !Task.isCancelled else { observation?.stop(); return }
                if let observation {
                    watch.observation = observation
                    let answer = await WindowWork.run { system.access.windows(of: pid) }
                    if answer?.isEmpty == false { watch.hadWindow = true }
                    return
                }
            }
            // Never answered, or NotchTune isn't allowed to ask it: left alone
            // until that changes or it's opened again.
            guard let self, self.watches[pid] === watch else { return }
            self.watches[pid] = nil
            self.unreachable.insert(pid)
        }
    }

    private func scheduleCheck(_ pid: pid_t) {
        guard let watch = watches[pid] else { return }
        watch.check?.cancel()
        watch.check = Task { [weak self] in
            // A closing window lingers while it animates away.
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled else { return }
            switch await self.verdict(pid) {
            case .hasWindows: watch.hadWindow = true
            case .unsure: break
            case .isEmpty where watch.hadWindow:
                try? await Task.sleep(for: .milliseconds(Int(self.options.value.delay)))
                guard !Task.isCancelled, await self.verdict(pid) == .isEmpty,
                      !Task.isCancelled, self.watches[pid] === watch
                else { return }
                // One request: declining a save dialog must not bring it back.
                watch.hadWindow = false
                _ = self.hub.system.quit(pid)
            case .isEmpty: break
            }
        }
    }

    private func verdict(_ pid: pid_t) async -> QuitOnCloseLogic.Verdict {
        let system = hub.system, keepsMinimized = options.value.keepsMinimized
        return await WindowWork.run {
            guard let app = system.app(pid) else { return .unsure }
            return QuitOnCloseLogic.verdict(
                answer: system.access.windows(of: pid), server: system.windows(false), app: app,
                keepsMinimized: keepsMinimized, spaces: system.spaces, isClosed: system.isClosed
            )
        }
    }

    var settingsView: AnyView? {
        options.load()
        return AnyView(QuitOnCloseSettings(options: options))
    }
}

struct QuitOnCloseSettings: View {
    @Bindable var options: OptionBox<QuitOnCloseOptions>

    var body: some View {
        WindowAppListRow(
            title: "Apps", subtitle: "Only these quit. An app with unsaved work still asks first. Leave out apps that keep working with no window, like music players and chat.",
            apps: $options.value.apps
        )
        SettingsRowDivider()
        WindowSliderRow(
            title: "Wait", subtitle: "In case you open a new window.", value: $options.value.delay,
            range: QuitOnCloseOptions.delays, step: 500,
            label: { ($0 / 1000).formatted(.number.precision(.fractionLength(1))) + " s" }
        )
        SettingsRowDivider()
        SettingsToggleRow("Minimized windows count as open", isOn: $options.value.keepsMinimized)
    }
}
