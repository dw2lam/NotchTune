// Ported from Vorssaint (Services/Switcher/WindowEnumerator.swift, Services/Switcher/SwitcherModels.swift,
// Services/Switcher/WindowUseOrder.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import ApplicationServices

/// A window to switch to, or an app that has none.
struct AppWindow: Identifiable, Equatable, Sendable {
    var app: RunningApp
    /// Nil stands for the app itself.
    var handle: WindowHandle?
    var title = ""
    var frame = CGRect.zero
    var isMinimized = false
    var isFullscreen = false
    /// On a Space that isn't showing.
    var isElsewhere = false
    var isOnScreen = true
    /// Where a minimized window, or the last one an app closed, was open.
    var desktop: UInt64?

    // Never inlined: Swift 6.3's optimizer crashes on release builds where
    // these are (CopyPropagation: "Found outside of lifetime use").
    var id: String { @inline(never) get { handle.map { "w\($0.id)" } ?? "a\(app.pid)" } }
    var windowID: CGWindowID? { @inline(never) get { handle?.id } }
    var isHidden: Bool { app.isHidden }

    var name: String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? app.name : title
    }

    /// What VoiceOver says: the window, its app, and why it isn't in view.
    var spokenLabel: String {
        var parts = [name]
        if name.caseInsensitiveCompare(app.name) != .orderedSame { parts.append(app.name) }
        if handle == nil { parts.append("no open window") }
        if isHidden { parts.append("hidden") }
        if isMinimized { parts.append("minimized") }
        if isElsewhere { parts.append("on another desktop") }
        return parts.joined(separator: ", ")
    }
}

enum WindowCatalog {
    /// Every app's switchable windows, on-screen ones front to back.
    @MainActor
    static func list(_ system: WindowSystem, only pid: pid_t? = nil, budget: TimeInterval = 0.45) async -> [AppWindow] {
        let apps = system.apps().filter { $0.isRegular && $0.pid != system.ownPID && (pid == nil || $0.pid == pid) }
        async let server = WindowWork.run { system.windows(false) }
        async let answers = WindowWork.ask(apps.map(\.pid), budget: budget) { system.access.windows(of: $0) }
        let (windows, listed) = await (server, answers)
        return await WindowWork.run {
            build(
                apps: apps, server: windows, listed: listed, visibleSpaces: system.visibleSpaces,
                titlesAreKnown: system.canCapture(), parksWindows: system.parksWindows(), spaces: system.spaces,
                isClosed: system.isClosed
            )
        }
    }

    /// Accessibility knows an app's real windows, but leaves out the ones on
    /// other Spaces; the window server knows those, but can't tell a window
    /// from a leftover surface. A leftover belongs to no Space, and a window
    /// that was closed but kept is no longer shown on its own.
    static func build(
        apps: [RunningApp], server: [ServerWindow], listed: [pid_t: [WindowInfo]], visibleSpaces: Set<UInt64>?,
        titlesAreKnown: Bool, parksWindows: Bool = false, spaces: (CGWindowID) -> [UInt64]?,
        isClosed: (CGWindowID) -> Bool = { _ in false }
    ) -> [AppWindow] {
        let order = Dictionary(server.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: min)
        let onServer = Dictionary(server.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let owned = Dictionary(grouping: server, by: \.pid)

        func isElsewhere(_ id: CGWindowID) -> Bool {
            guard let visibleSpaces, let spaces = spaces(id), !spaces.isEmpty else { return false }
            return visibleSpaces.isDisjoint(with: spaces)
        }
        /// Nil for one that's on every desktop.
        func onlySpace(_ id: CGWindowID) -> UInt64? {
            guard let spaces = spaces(id), spaces.count == 1 else { return nil }
            return spaces[0]
        }

        /// Some apps list surfaces of their own among their windows: ones the
        /// window server doesn't know, that can't be seen, or too small to be
        /// a window. A small one counts when it's in view and has a name, like
        /// a rolled-up note.
        func isReal(_ info: WindowInfo) -> Bool {
            guard let window = onServer[info.handle.id] else { return server.isEmpty }
            guard window.alpha > 0.01, min(info.frame.width, info.frame.height) >= 10 else { return false }
            if info.frame.width >= 80, info.frame.height >= 60 { return true }
            return (window.isOnScreen || info.isMinimized) && !info.title.isEmpty
        }
        /// Listed, but put away by its app: it isn't shown though its desktop
        /// is, or has none. Stage Manager puts windows aside that are open.
        func isPutAway(_ info: WindowInfo, _ app: RunningApp) -> Bool {
            guard !parksWindows, !app.isHidden, !info.isMinimized, onServer[info.handle.id]?.isOnScreen == false else { return false }
            if isClosed(info.handle.id) { return true }
            guard let visibleSpaces, let spaces = spaces(info.handle.id) else { return false }
            return spaces.isEmpty || !visibleSpaces.isDisjoint(with: spaces)
        }

        var windows: [AppWindow] = []
        for app in apps {
            guard let answer = listed[app.pid] else {
                // It didn't answer: show what's plainly on screen. Next to a
                // window with a name, one without is a part of it.
                let shown = (owned[app.pid] ?? []).filter { $0.isOnScreen && $0.looksLikeWindow }
                let named = shown.filter { !$0.title.isEmpty }
                windows += (named.isEmpty ? shown : named).map {
                    AppWindow(app: app, handle: WindowHandle(pid: app.pid, id: $0.id), title: $0.title, frame: $0.frame)
                }
                continue
            }
            var mine: [AppWindow] = [], closedOn: UInt64?
            var seen = Set<CGWindowID>()
            for info in answer where info.isStandard && info.handle.id != 0 && isReal(info) && seen.insert(info.handle.id).inserted {
                if isPutAway(info, app) {
                    closedOn = closedOn ?? onlySpace(info.handle.id)
                    continue
                }
                let isOnScreen = onServer[info.handle.id]?.isOnScreen ?? false
                mine.append(AppWindow(
                    app: app, handle: info.handle, title: info.title, frame: info.frame,
                    isMinimized: info.isMinimized, isFullscreen: info.isFullscreen,
                    isElsewhere: !isOnScreen && !info.isMinimized && isElsewhere(info.handle.id),
                    isOnScreen: isOnScreen, desktop: info.isMinimized ? onlySpace(info.handle.id) : nil
                ))
            }
            let known = Set(answer.map(\.handle.id))
            for window in owned[app.pid] ?? [] where !window.isOnScreen && !known.contains(window.id) {
                guard window.looksLikeWindow, window.frame.width >= 200, window.frame.height >= 120,
                      !titlesAreKnown || !window.title.isEmpty
                else { continue }
                // Hiding an app stops showing its windows too.
                if !app.isHidden, isClosed(window.id) {
                    closedOn = closedOn ?? onlySpace(window.id)
                    continue
                }
                guard isElsewhere(window.id) else { continue }
                mine.append(AppWindow(
                    app: app, handle: WindowHandle(pid: app.pid, id: window.id), title: window.title,
                    frame: window.frame, isElsewhere: true, isOnScreen: false
                ))
            }
            windows += mine.isEmpty ? [AppWindow(app: app, handle: nil, isOnScreen: false, desktop: closedOn)] : mine
        }
        return withoutDeadEnds(windows).enumerated().sorted { a, b in
            func rank(_ window: AppWindow) -> Int {
                guard window.isOnScreen, let id = window.windowID else { return .max }
                return order[id] ?? .max
            }
            let (left, right) = (rank(a.element), rank(b.element))
            return left == right ? a.offset < b.offset : left < right
        }.map(\.element)
    }

    /// Picking an app that has no window opens one, so an entry for it has to
    /// lead there. A second copy of an app doesn't, as when it starts a helper
    /// from its own file: opening the app goes to the first. Nor does a helper
    /// kept inside another app, or a process that is no app at all.
    private static func withoutDeadEnds(_ windows: [AppWindow]) -> [AppWindow] {
        func name(_ app: RunningApp) -> String? { app.bundleID ?? app.bundlePath }
        var known = Set(windows.filter { $0.handle != nil }.compactMap { name($0.app) })
        return windows.filter { window in
            guard window.handle == nil else { return true }
            guard let name = name(window.app), !window.app.isHelper else { return false }
            return known.insert(name).inserted
        }
    }

    /// Last used first. Windows with no recorded use follow in the order
    /// they came, which for the ones on screen is front to back.
    static func byUse(_ windows: [AppWindow], uses: [CGWindowID: UInt64], appUses: [pid_t: UInt64]) -> [AppWindow] {
        func stamp(_ window: AppWindow) -> UInt64 {
            if let id = window.windowID { return uses[id] ?? 0 }
            return appUses[window.app.pid] ?? 0
        }
        return windows.enumerated().sorted { a, b in
            let (left, right) = (stamp(a.element), stamp(b.element))
            return left == right ? a.offset < b.offset : left > right
        }.map(\.element)
    }
}

/// Remembers which window was used last and on which desktop, from app
/// switches and from focus changes inside the front app. Watches nothing
/// while stopped.
@MainActor
final class WindowUseTracker {
    private let system: WindowSystem
    private(set) var uses: [CGWindowID: UInt64] = [:]
    private(set) var appUses: [pid_t: UInt64] = [:]
    private var desktops: [CGWindowID: UInt64] = [:]
    private var appDesktops: [pid_t: UInt64] = [:]
    private var clock: UInt64 = 0
    private var token: NSObjectProtocol?
    private var watched: (any WindowObservation)?
    private var task: Task<Void, Never>?

    init(system: WindowSystem) {
        self.system = system
    }

    var isRunning: Bool { token != nil }

    func start() {
        guard token == nil else { return }
        token = system.workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let pid = app?.processIdentifier else { return }
            MainActor.assumeIsolated { self?.follow(pid) }
        }
        if let front = system.frontApp() { follow(front.pid) }
    }

    func stop() {
        if let token { system.workspace.removeObserver(token) }
        token = nil
        task?.cancel()
        task = nil
        watched?.stop()
        watched = nil
        uses = [:]
        appUses = [:]
        desktops = [:]
        appDesktops = [:]
    }

    /// The desktop to open a minimized window, or an app's next one, on.
    func desktop(of window: AppWindow) -> UInt64? {
        // It may have been moved since it was last used.
        if let id = window.windowID { return window.desktop ?? desktops[id] }
        return appDesktops[window.app.pid] ?? window.desktop
    }

    func note(window: CGWindowID?, pid: pid_t) {
        clock += 1
        appUses[pid] = clock
        guard let window, window != 0 else { return }
        uses[window] = clock
        // Closed windows pile up slowly; the oldest go first.
        if uses.count > 400 {
            for (id, _) in uses.sorted(by: { $0.value < $1.value }).prefix(200) {
                uses[id] = nil
                desktops[id] = nil
            }
        }
    }

    private func focused(_ window: CGWindowID?, of pid: pid_t) {
        note(window: window, pid: pid)
        guard let window, window != 0, let spaces = system.spaces(window), spaces.count == 1 else { return }
        desktops[window] = spaces[0]
        appDesktops[pid] = spaces[0]
    }

    private func follow(_ pid: pid_t) {
        guard pid != system.ownPID else { return }
        note(window: nil, pid: pid)
        task?.cancel()
        watched?.stop()
        watched = nil
        task = Task { [weak self, system] in
            // Skips apps merely passed through on the way to another.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let focused = await WindowWork.run { system.access.focusedWindow(of: pid)?.handle.id }
            guard !Task.isCancelled else { return }
            self?.focused(focused, of: pid)
            let watch = await system.observe(pid, [kAXFocusedWindowChangedNotification]) { [weak self] _, id in
                self?.focused(id, of: pid)
            }
            guard !Task.isCancelled, let self, self.isRunning else { watch?.stop(); return }
            self.watched = watch
        }
    }
}

// MARK: - Watching an app's windows

protocol WindowObservation: AnyObject, Sendable {
    @MainActor func stop()
}

/// Accessibility notifications from one app, delivered on the main thread.
final class LiveWindowObservation: WindowObservation, @unchecked Sendable {
    typealias Handler = @MainActor (_ notification: String, _ window: CGWindowID?) -> Void

    /// Hands notifications on in order, each with its window's number. That
    /// is asked of the app, which may have just stopped answering, so never
    /// on the main thread.
    final class Relay: @unchecked Sendable {
        private let number: @Sendable (AXElement) -> CGWindowID?
        private let handler: Handler
        @MainActor private var last: Task<Void, Never>?
        @MainActor private var isStopped = false

        init(
            number: @escaping @Sendable (AXElement) -> CGWindowID? = { WindowPrivate.windowID(of: $0.ref) },
            _ handler: @escaping Handler
        ) {
            self.number = number
            self.handler = handler
        }

        @MainActor func received(_ notification: String, _ window: AXElement) {
            last = Task { [last, number] in
                await last?.value
                guard !isStopped else { return }
                let id = await WindowWork.run { number(window) }
                if !isStopped { handler(notification, id) }
            }
        }

        @MainActor func stop() { isStopped = true }
    }

    private let observer: AXObserver
    private let relay: Relay
    private var isStopped = false

    private init(observer: AXObserver, relay: Relay) {
        self.observer = observer
        self.relay = relay
    }

    /// Nil when the app has no Accessibility interface yet, as in its first
    /// moments after launch.
    static func start(
        _ pid: pid_t, _ notifications: [String], _ handler: @escaping Handler
    ) async -> LiveWindowObservation? {
        let relay = Relay(handler)
        let made: LiveWindowObservation? = await WindowWork.run {
            var observer: AXObserver?
            let callback: AXObserverCallback = { _, element, name, context in
                guard let context else { return }
                let relay = Unmanaged<Relay>.fromOpaque(context).takeUnretainedValue()
                let name = name as String, window = AXElement(element)
                MainActor.assumeIsolated { relay.received(name, window) }
            }
            guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return nil }
            let app = AXElement.app(pid)
            let context = Unmanaged.passUnretained(relay).toOpaque()
            let added = notifications.filter {
                AXObserverAddNotification(observer, app.ref, $0 as CFString, context) == .success
            }
            return added.isEmpty ? nil : LiveWindowObservation(observer: observer, relay: relay)
        }
        guard let made else { return nil }
        await made.attach()
        return made
    }

    @MainActor private func attach() {
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    @MainActor func stop() {
        guard !isStopped else { return }
        isStopped = true
        relay.stop()
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
}
