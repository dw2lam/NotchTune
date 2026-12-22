// Ported from Vorssaint (Services/Audio/MusicLaunchBlocker.swift and MusicLaunchSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Decides whether the Play key is what opened Music. Only a media key seen
/// just before can explain it: Siri, a script, a login item and a click all
/// open it on purpose.
struct MusicLaunchJudge: Sendable {
    static let bundleIDs: Set<String> = ["com.apple.Music", "com.apple.iTunes"]
    /// macOS needs a moment after the key to start the app.
    static let window: TimeInterval = 2

    /// `NSEvent.data1` of a system-defined event whose subtype is 8: the key
    /// in the high half, then its state and a repeat flag.
    static func isMediaKeyDown(subtype: Int, data1: Int) -> Bool {
        guard subtype == 8 else { return false }
        let bits = UInt32(truncatingIfNeeded: data1)
        let key = bits >> 16, state = (bits >> 8) & 0xFF
        // Play, next, previous, fast-forward and rewind.
        return (16...20).contains(key) && state == 0x0A && bits & 1 == 0
    }

    private(set) var lastKey: TimeInterval?
    private var judged: pid_t?

    mutating func keyPressed(at time: TimeInterval, musicIsOpen: Bool) {
        // A key an open player answers can't explain a later launch.
        lastKey = musicIsOpen ? nil : time
    }

    /// Called as Music starts and again once it's up; each process is judged
    /// once, and each key explains one launch.
    mutating func shouldBlock(pid: pid_t, now: TimeInterval, sinceUserGesture: TimeInterval) -> Bool {
        guard pid != judged else { return false }
        judged = pid
        defer { lastKey = nil }
        guard let lastKey, now.isFinite, sinceUserGesture >= 0 else { return false }
        let elapsed = now - lastKey
        // A click or key press after the media key means the user opened it.
        return (0...Self.window).contains(elapsed) && sinceUserGesture > elapsed
    }
}

/// Stops Music from opening when the Play key finds nothing to play.
@MainActor
@Observable
final class MusicBlockerModule: ToolModule {
    /// The parts of macOS it uses, replaced in tests.
    @MainActor
    struct System {
        /// Starts watching media keys; nil when macOS doesn't allow it.
        /// `onLost`: macOS took the keys away for good.
        var watchKeys: @MainActor (
            _ onKey: @escaping @MainActor (TimeInterval) -> Void, _ onLost: @escaping @MainActor @Sendable () -> Void
        ) -> InputWatch?
        /// Starts watching app launches.
        var watchLaunches: @MainActor (_ onLaunch: @escaping @MainActor (_ bundleID: String?, _ pid: pid_t) -> Void) -> () -> Void
        var musicIsOpen: @MainActor () -> Bool
        var now: @MainActor () -> TimeInterval
        var sinceUserGesture: @MainActor () -> TimeInterval
        var quit: @MainActor (pid_t) -> Bool
        var open: @MainActor (URL) -> Void
        /// The Music tab plays through Apple Music.
        var musicTabUsesMusic: @MainActor () -> Bool
        /// When macOS may have changed its mind about the keys.
        var access: AccessWatch.Signals = .live
    }

    let id = ToolFeatureID.musicBlocker
    /// Opened in Music's place; nil opens nothing.
    private(set) var replacement: URL?
    private(set) var isWatching = false

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let system: System
    @ObservationIgnored private var judge = MusicLaunchJudge()
    @ObservationIgnored private var keyWatch: InputWatch?
    @ObservationIgnored private var keyStarts = 0
    @ObservationIgnored private var stopLaunches: (() -> Void)?
    /// It may be allowed later, in System Settings, and the keys are taken
    /// away while another user has the screen.
    @ObservationIgnored private lazy var access = AccessWatch(
        system.access,
        isAllowed: { [context] in
            context.permissions.refreshControl()
            return context.permissions.status(.accessibility) == .allowed
        },
        attempt: { [weak self] in self?.watch() ?? true },
        onStuck: { [context] in context.permissions.setStuck(.musicBlocker, $0) }
    )
    @ObservationIgnored private(set) var isRunning = false

    private var options: AudioOptions { AudioOptions(feature: id, defaults: context.defaults) }

    init(context: ToolContext, system: System = .live) {
        self.context = context
        self.system = system
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        replacement = options.value("replacement", nil as String?).map { URL(fileURLWithPath: $0) }
        access.start()
    }

    func stop() {
        isRunning = false
        access.stop()
        letGo()
    }

    private func letGo() {
        keyWatch?.stop()
        keyWatch = nil
        stopLaunches?()
        stopLaunches = nil
        isWatching = false
        judge = MusicLaunchJudge()
    }

    /// Starts watching if it isn't and macOS allows it, and again if the keys
    /// stopped arriving. Never asks. True when there's nothing to put right.
    @discardableResult
    func watch() -> Bool {
        guard isRunning else { return true }
        if let keyWatch {
            if keyWatch.isWorking() { return true }
            letGo()
            startWatching()
            return false
        }
        return startWatching()
    }

    @discardableResult
    private func startWatching() -> Bool {
        context.permissions.refreshControl()
        guard context.permissions.status(.accessibility) == .allowed else { return false }
        keyStarts += 1
        // An old one has no say over the new.
        let start = keyStarts
        guard let keys = system.watchKeys({ [weak self] time in
            guard let self else { return }
            judge.keyPressed(at: time, musicIsOpen: system.musicIsOpen())
        }, { [weak self] in
            guard let self, keyStarts == start else { return }
            letGo()
            access.stopped()
        }) else { return false }
        keyWatch = keys
        stopLaunches = system.watchLaunches { [weak self] in self?.launched($0, $1) }
        isWatching = true
        return true
    }

    private func launched(_ bundleID: String?, _ pid: pid_t) {
        guard isRunning, let bundleID, MusicLaunchJudge.bundleIDs.contains(bundleID) else { return }
        let isBlocked = judge.shouldBlock(pid: pid, now: system.now(), sinceUserGesture: system.sinceUserGesture())
        guard isBlocked, !system.musicTabUsesMusic(), system.quit(pid) else { return }
        if let replacement, FileManager.default.fileExists(atPath: replacement.path) { system.open(replacement) }
    }

    func setReplacement(_ url: URL?) {
        // Music in Music's place would open and close forever.
        if let url, let bundleID = Bundle(url: url)?.bundleIdentifier, MusicLaunchJudge.bundleIDs.contains(bundleID) { return }
        replacement = url
        options.save(url?.path, "replacement")
    }

    var leavesMusicAlone: Bool { system.musicTabUsesMusic() }

    /// Allowed for chosen apps only (macOS 27.3), and `watch` needs them all.
    var needsAllApps: Bool { context.permissions.status(.accessibility) == .limited }

    var settingsView: AnyView? { AnyView(MusicBlockerSettings(module: self)) }
}

extension MusicBlockerModule.System {
    static let live = Self(
        watchKeys: { onKey, onLost in
            // Media keys arrive as system-defined events.
            guard let systemDefined = CGEventType(rawValue: 14) else { return nil }
            let tap = ToolEventTap(events: [systemDefined], options: .listenOnly, onLost: {
                DispatchQueue.main.async { MainActor.assumeIsolated(onLost) }
            }) { _, event in
                // AppKit reads these events only on the main thread.
                if let copy = event.copy() {
                    let box = EventBox(event: copy)
                    DispatchQueue.main.async {
                        guard let event = NSEvent(cgEvent: box.event), event.type == .systemDefined,
                              MusicLaunchJudge.isMediaKeyDown(subtype: Int(event.subtype.rawValue), data1: event.data1)
                        else { return }
                        let time = event.timestamp
                        MainActor.assumeIsolated { onKey(time) }
                    }
                }
                return event
            }
            return tap.started()
        },
        watchLaunches: { onLaunch in
            let center = NSWorkspace.shared.notificationCenter
            // The first usually comes before any window; the second catches a
            // launch that slipped past it.
            let observers = [NSWorkspace.willLaunchApplicationNotification, NSWorkspace.didLaunchApplicationNotification].map {
                center.addObserver(forName: $0, object: nil, queue: .main) { note in
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                    let bundleID = app.bundleIdentifier, pid = app.processIdentifier
                    MainActor.assumeIsolated { onLaunch(bundleID, pid) }
                }
            }
            return { for observer in observers { center.removeObserver(observer) } }
        },
        musicIsOpen: {
            MusicLaunchJudge.bundleIDs.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
        },
        now: { ProcessInfo.processInfo.systemUptime },
        sinceUserGesture: {
            // Modifiers don't count: fn may be how the media key is typed.
            let gestures: [CGEventType] = [
                .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .keyDown,
            ]
            return gestures.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
        },
        quit: { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
            return app.forceTerminate() || app.terminate()
        },
        open: { NSWorkspace.shared.openApplication(at: $0, configuration: NSWorkspace.OpenConfiguration()) },
        musicTabUsesMusic: { MusicPlayerKind.selected() == .appleMusic }
    )

    private struct EventBox: @unchecked Sendable { let event: CGEvent }
}

struct MusicBlockerSettings: View {
    let module: MusicBlockerModule

    private enum Choice: Hashable { case nothing, app(URL), other }

    var body: some View {
        if module.needsAllApps {
            SettingsRow(
                "Music isn't blocked yet",
                subtitle: "This needs \(PermissionKind.accessibility.title) for all apps, not only the ones you chose."
            ) { EmptyView() }
            SettingsRowDivider()
        }
        if module.leavesMusicAlone {
            SettingsRow(
                "Music is left alone", subtitle: "Your Music tab plays through Apple Music, so it may open."
            ) { EmptyView() }
            SettingsRowDivider()
        }
        SettingsPickerRow(
            "Open instead", subtitle: "When the Play key finds nothing to play. Music you open yourself always opens.",
            selection: selection, segments: choices)
    }

    private var selection: Binding<Choice> {
        Binding { module.replacement.map(Choice.app) ?? .nothing } set: { choice in
            switch choice {
            case .nothing: module.setReplacement(nil)
            case let .app(url): module.setReplacement(url)
            case .other: chooseApp()
            }
        }
    }

    private var choices: [SettingsSegment<Choice>] {
        var apps: [URL] = []
        if let spotify = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MusicPlayerKind.spotify.bundleID) { apps.append(spotify) }
        if let chosen = module.replacement, !apps.contains(chosen) { apps.append(chosen) }
        return [SettingsSegment(.nothing, "Nothing")]
            + apps.map { SettingsSegment(.app($0), $0.deletingPathExtension().lastPathComponent) }
            + [SettingsSegment(.other, "Choose an App…")]
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Choose"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            module.setReplacement(url)
        }
    }
}
