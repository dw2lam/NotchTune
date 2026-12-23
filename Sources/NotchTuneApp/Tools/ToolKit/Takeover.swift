import AppKit
import Observation

/// An app that does one feature's job.
struct SimilarApp: Identifiable, Equatable, Sendable {
    /// Its bundle identifier.
    let id: String
    let name: String
    let feature: ToolFeatureID
    /// What it does that NotchTune doesn't, said before anyone switches.
    var beyond: String?

    /// Only close matches: switching has to leave nobody without something
    /// they had the app for.
    static let all: [SimilarApp] = [
        SimilarApp(id: "com.knollsoft.Rectangle", name: "Rectangle", feature: .windowLayout),
        SimilarApp(id: "com.knollsoft.Hookshot", name: "Rectangle Pro", feature: .windowLayout, beyond: "layouts of your own"),
        SimilarApp(id: "com.crowdcafe.windowmagnet", name: "Magnet", feature: .windowLayout),
        SimilarApp(id: "com.hegenberg.BetterSnapTool", name: "BetterSnapTool", feature: .windowLayout, beyond: "snap areas of your own"),
        SimilarApp(id: "com.manytricks.Moom", name: "Moom", feature: .windowLayout, beyond: "saved window arrangements"),
        SimilarApp(id: "com.MrKai77.Loop", name: "Loop", feature: .windowLayout, beyond: "its radial menu"),
        SimilarApp(id: "com.divisiblebyzero.Spectacle", name: "Spectacle", feature: .windowLayout),
        SimilarApp(id: "me.guillaumeb.MonitorControl", name: "MonitorControl", feature: .displays),
        SimilarApp(
            id: "pro.betterdisplay.BetterDisplay", name: "BetterDisplay", feature: .displays,
            beyond: "extra resolutions, virtual screens and brighter HDR"
        ),
        SimilarApp(id: "fyi.lunar.Lunar", name: "Lunar", feature: .displays, beyond: "brightness that changes by itself"),
        SimilarApp(id: "com.if.Amphetamine", name: "Amphetamine", feature: .keepAwake, beyond: "schedule and Wi-Fi triggers"),
        SimilarApp(id: "info.marcel-dierkes.KeepingYouAwake", name: "KeepingYouAwake", feature: .keepAwake),
        SimilarApp(id: "com.intelliscapesolutions.caffeine", name: "Caffeine", feature: .keepAwake),
        SimilarApp(id: "com.lwouis.alt-tab-macos", name: "AltTab", feature: .appSwitcher),
        SimilarApp(id: "org.p0deje.Maccy", name: "Maccy", feature: .clipboardHistory),
        SimilarApp(id: "com.pilotmoon.scroll-reverser", name: "Scroll Reverser", feature: .scrollDirection),
        SimilarApp(id: "com.caldis.Mos", name: "Mos", feature: .smoothScroll),
        SimilarApp(id: "net.freemacsoft.AppCleaner", name: "AppCleaner", feature: .uninstaller),
        SimilarApp(id: "com.max-langer.Latest", name: "Latest", feature: .appUpdates),
    ]

    /// Two of them at once get in each other's way: a window moves twice, a
    /// key steps twice. The others can stay open side by side.
    var clashes: Bool {
        switch feature {
        case .windowLayout, .displays, .appSwitcher, .scrollDirection, .smoothScroll: true
        default: false
        }
    }
}

/// What a feature took from the app it takes over from.
@MainActor
struct Adoption {
    /// "Your 24 Rectangle shortcuts work here now."
    let note: String
    /// Puts the feature's options back as they were.
    let undo: () -> Void
}

/// Moves someone from another app to the feature that does the same: its
/// setup is copied where that's possible, the feature goes on, and the app is
/// asked to quit. Always from a click, and it can be taken back.
@MainActor
@Observable
final class Takeover {
    @MainActor
    struct System {
        var isInstalled: @MainActor (String) -> Bool = {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }
        var isRunning: @MainActor (String) -> Bool = {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }
        /// The ordinary way, so it can save.
        var quit: @MainActor (String) -> Void = {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).forEach { $0.terminate() }
        }
        var open: @MainActor (String) -> Void = { id in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        var openURL: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
        /// The user may have allowed what a switch is waiting for.
        var didReturn: SystemSignal = SystemSignals.didReturn
        /// How long an app gets to quit.
        var patience: Duration = .seconds(4)
    }

    enum Stage: Equatable, Sendable {
        /// NotchTune can't do the job yet, so the app stays open.
        case needsPermission(PermissionKind)
        case quitting
        /// It asked something, or didn't want to.
        case stillOpen
        case done
    }

    struct Switch {
        let app: SimilarApp
        var stage: Stage
        let note: String?
        fileprivate let wasOn: Bool
        fileprivate let wasRunning: Bool
        fileprivate let undo: (() -> Void)?
    }

    /// The switches made since NotchTune opened, by feature.
    private(set) var switches: [ToolFeatureID: Switch] = [:]
    private var found: [ToolFeatureID: SimilarApp] = [:]
    private var running: Set<String> = []

    @ObservationIgnored private let store: ToolFeatureStore
    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let module: (ToolFeatureID) -> (any ToolModule)?
    @ObservationIgnored var system: System
    /// Only while a switch waits for a permission.
    @ObservationIgnored private var waiting: SystemSignalToken?

    static let loginItems = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!

    init(context: ToolContext, system: System = System(), module: @escaping (ToolFeatureID) -> (any ToolModule)?) {
        self.context = context
        store = context.store
        self.system = system
        self.module = module
    }

    /// Looks for the apps: as the library or a Settings page opens, never on
    /// a timer.
    func refresh() {
        var found: [ToolFeatureID: SimilarApp] = [:], running: Set<String> = []
        for app in SimilarApp.all where module(app.feature)?.unavailableReason == nil {
            guard module(app.feature) != nil, system.isInstalled(app.id) else { continue }
            let isRunning = system.isRunning(app.id)
            if isRunning { running.insert(app.id) }
            // The one in use says more than one that's only installed.
            if found[app.feature] == nil || (isRunning && !running.contains(found[app.feature]!.id)) { found[app.feature] = app }
        }
        if found != self.found { self.found = found }
        if running != self.running { self.running = running }
        goOn()
        for (feature, made) in switches where made.stage == .stillOpen && !running.contains(made.app.id) {
            switches[feature]?.stage = .done
        }
    }

    /// Carries on with the switches that were waiting for a permission.
    private func goOn() {
        for (feature, made) in switches {
            guard case .needsPermission = made.stage, missing(feature) == nil else { continue }
            switches[feature]?.stage = .quitting
            Task { await finish(feature) }
        }
    }

    private func stopWaiting() {
        let isWaiting = switches.values.contains { if case .needsPermission = $0.stage { true } else { false } }
        guard !isWaiting else { return }
        waiting?.cancel()
        waiting = nil
    }

    /// The app this feature could take over from; nil once it has.
    func offer(_ feature: ToolFeatureID) -> SimilarApp? {
        guard switches[feature] == nil, let app = found[feature] else { return nil }
        // With ours on, one that's installed but closed is left alone.
        return store.isEnabled(feature) && !running.contains(app.id) ? nil : app
    }

    /// Both are at work and get in each other's way.
    func isClashing(_ feature: ToolFeatureID) -> Bool { offer(feature)?.clashes == true && store.isEnabled(feature) }

    func takeOver(_ feature: ToolFeatureID) async {
        guard let app = offer(feature) else { return }
        let wasOn = store.isEnabled(feature)
        store.setEnabled(feature, true)
        let adoption = module(feature)?.adopt(app)
        switches[feature] = Switch(
            app: app, stage: .quitting, note: adoption?.note, wasOn: wasOn, wasRunning: running.contains(app.id), undo: adoption?.undo
        )
        await finish(feature, asks: true)
    }

    /// The app quits only once NotchTune can do its job.
    private func finish(_ feature: ToolFeatureID, asks: Bool = false) async {
        guard let made = switches[feature] else { return }
        let app = made.app
        if let missing = missing(feature) {
            switches[feature]?.stage = .needsPermission(missing)
            if waiting == nil { waiting = system.didReturn { [weak self] in self?.goOn() } }
            if asks { context.ask(for: missing) }
            return
        }
        stopWaiting()
        guard system.isRunning(app.id) else {
            switches[feature]?.stage = .done
            return
        }
        switches[feature]?.stage = .quitting
        system.quit(app.id)
        let end = ContinuousClock.now + system.patience
        while system.isRunning(app.id), .now < end { try? await Task.sleep(for: .milliseconds(80)) }
        guard switches[feature]?.stage == .quitting else {
            // Taken back while it was closing, when it couldn't be opened yet.
            if switches[feature] == nil, made.wasRunning, !system.isRunning(app.id) { system.open(app.id) }
            return
        }
        switches[feature]?.stage = system.isRunning(app.id) ? .stillOpen : .done
        running.remove(app.id)
    }

    /// Asks again, after it stayed open.
    func quitAgain(_ feature: ToolFeatureID) async { await finish(feature) }

    /// The feature as it was before, and the app open again.
    func goBack(_ feature: ToolFeatureID) {
        guard let made = switches.removeValue(forKey: feature) else { return }
        stopWaiting()
        made.undo?()
        if !made.wasOn { store.setEnabled(feature, false) }
        if made.wasRunning, !system.isRunning(made.app.id) { system.open(made.app.id) }
        if made.wasRunning { running.insert(made.app.id) }
    }

    /// The steps for the permission a switch waits for, once more.
    func askAgain(_ feature: ToolFeatureID) {
        if case let .needsPermission(kind) = switches[feature]?.stage { context.ask(for: kind) }
    }

    func openLoginItems() { system.openURL(Self.loginItems) }

    /// What it needs before it can do the job, extras included: the other app
    /// had them.
    private func missing(_ feature: ToolFeatureID) -> PermissionKind? {
        context.permissions.refresh()
        let needed = feature.permissions + feature.optionalPermissions.keys.filter { $0 == .accessibility && feature == .displays }
        return needed.first { kind in
            // The other app worked everywhere, so a few chosen apps won't do.
            [.denied, .notAsked, .limited].contains(context.permissions.status(kind))
        }
    }
}
