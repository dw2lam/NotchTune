// Ported from Vorssaint (Sources/Vorssaint/Services/QuickTools/QuickTogglesSupport.swift, QuitAppsPanelController.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Observation

/// One running app, reduced to what the rules read.
struct QuitApp: Equatable, Identifiable, Sendable {
    var pid: Int32
    var bundleID: String?
    var name: String
    var bundlePath: String?
    /// Shows in the Dock; menu bar and background apps don't.
    var isRegular = true
    var isTerminated = false

    var id: Int32 { pid }
}

enum QuitAppsRules {
    static let finder = "com.apple.finder"
    static let phone = "com.apple.mobilephone"
    /// Always kept: Finder only comes back by itself after a crash, and
    /// quitting Phone would drop a call.
    static let alwaysKept = [finder, phone]

    static func sanitizedKept(_ bundleIDs: [String], own: String?) -> [String] {
        EverydayApps.sanitized(bundleIDs).filter { !alwaysKept.contains($0) && $0 != own }
    }

    /// Finder has no row (it would come straight back), nor does NotchTune.
    /// Kept apps do, so one can still be quit by hand.
    static func lists(_ app: QuitApp, own: String?) -> Bool {
        guard let id = app.bundleID, !id.isEmpty, id != finder, id != own else { return false }
        return app.isRegular && !app.isTerminated
    }

    /// Whom "Quit All" asks. Keeping the front app leaves out that one
    /// process; the kept apps stay kept either way.
    static func targets(_ apps: [QuitApp], kept: Set<String>, own: String?, keeping front: Int32? = nil) -> [Int32] {
        apps.filter { app in
            lists(app, own: own) && app.pid != front
                && !kept.contains(app.bundleID ?? "") && !alwaysKept.contains(app.bundleID ?? "")
        }
        .map(\.pid)
    }

    /// Adds each process's memory to the app it runs inside ("Chrome Helper"
    /// to Chrome), the innermost one when apps nest.
    static func memory(
        of apps: [Int32: String], samples: [(pid: Int32, path: String?, bytes: UInt64)]
    ) -> [Int32: UInt64] {
        let bundles = apps.map { (pid: $0.key, folder: $0.value + "/") }.sorted { $0.folder.count > $1.folder.count }
        var total: [Int32: UInt64] = [:]
        for sample in samples {
            // Two copies of one app: each keeps its own.
            let owner = apps[sample.pid] != nil
                ? sample.pid
                : sample.path.flatMap { path in bundles.first { path.hasPrefix($0.folder) }?.pid }
            if let owner { total[owner, default: 0] += sample.bytes }
        }
        return total
    }
}

/// The apps and what can be done to them, replaceable in tests.
@MainActor
struct QuitAppsSystem {
    var ownBundleID: String?
    var apps: () -> [QuitApp]
    var icon: (Int32) -> NSImage?
    var frontPID: () -> Int32?
    var memory: ([Int32: String]) async -> [Int32: UInt64]
    var quit: (Int32) -> Bool
    var forceQuit: (Int32) -> Bool
    var observe: (@escaping @MainActor () -> Void) -> EverydayCancel

    static let live = QuitAppsSystem(
        ownBundleID: Bundle.main.bundleIdentifier,
        apps: {
            NSWorkspace.shared.runningApplications
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
                .map { app in
                    QuitApp(
                        pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                        name: app.localizedName ?? app.bundleIdentifier ?? "App",
                        bundlePath: app.bundleURL?.path, isRegular: app.activationPolicy == .regular,
                        isTerminated: app.isTerminated
                    )
                }
        },
        icon: { NSRunningApplication(processIdentifier: $0)?.icon },
        frontPID: {
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            return front == ProcessInfo.processInfo.processIdentifier ? nil : front
        },
        memory: { apps in
            await Task.detached(priority: .utility) {
                let reader = LibprocUsageReader()
                return QuitAppsRules.memory(of: apps, samples: reader.snapshot().samples.map {
                    (pid: $0.pid, path: reader.executablePath(pid: $0.pid), bytes: $0.footprintBytes)
                })
            }.value
        },
        quit: { NSRunningApplication(processIdentifier: $0)?.terminate() ?? false },
        forceQuit: { NSRunningApplication(processIdentifier: $0)?.forceTerminate() ?? false },
        observe: { changed in
            let list = NSWorkspace.shared.observe(\.runningApplications) { _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated(changed) }
            }
            let center = NSWorkspace.shared.notificationCenter
            let front = center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated(changed) }
            return {
                list.invalidate()
                center.removeObserver(front)
            }
        }
    )
}

enum QuitAppsOrder: String, Sendable { case name, memory }

@MainActor
@Observable
final class QuitAppsStore {
    enum Question: Equatable {
        case all, allButFront
        case force(Int32)
    }

    /// How long an app gets to close before it counts as still open.
    static let patience: Duration = .seconds(4)
    static let memoryInterval: Duration = .seconds(5)

    var kept: [String] { didSet { saved.set("kept", kept) } }
    var order: QuitAppsOrder { didSet { saved.set("order", order.rawValue) } }

    private(set) var apps: [QuitApp] = []
    private(set) var front: Int32?
    private(set) var memory: [Int32: UInt64] = [:]
    /// Asked to quit just now.
    private(set) var quitting: Set<Int32> = []
    /// Asked, and still open: it may be showing a question, or be stuck.
    private(set) var stuck: Set<Int32> = []
    private(set) var question: Question?

    @ObservationIgnored let system: QuitAppsSystem
    @ObservationIgnored private let saved: EverydayDefaults
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private var icons: [Int32: NSImage] = [:]
    @ObservationIgnored private var cancelObserving: EverydayCancel?
    @ObservationIgnored private var memoryTask: Task<Void, Never>?

    init(defaults: UserDefaults, system: QuitAppsSystem, patience: Duration = QuitAppsStore.patience) {
        saved = EverydayDefaults(defaults, .quitApps)
        self.system = system
        self.patience = patience
        kept = QuitAppsRules.sanitizedKept(saved.strings("kept") ?? [], own: system.ownBundleID)
        order = saved.choice("order", .name)
    }

    // MARK: Looking

    /// The card came on screen. Nothing runs while it isn't.
    func appear() {
        guard cancelObserving == nil else { return }
        refresh()
        cancelObserving = system.observe { [weak self] in self?.refresh() }
        memoryTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.measure()
                try? await Task.sleep(for: Self.memoryInterval)
            }
        }
    }

    func disappear() {
        cancelObserving?()
        cancelObserving = nil
        memoryTask?.cancel()
        memoryTask = nil
        question = nil
        stuck = []
        icons = [:]
    }

    func refresh() {
        let found = system.apps().filter { QuitAppsRules.lists($0, own: system.ownBundleID) }
        if found != apps { apps = found }
        front = system.frontPID()
        let open = Set(found.map(\.pid))
        quitting.formIntersection(open)
        stuck.formIntersection(open)
        icons = icons.filter { open.contains($0.key) }
        if case let .force(pid) = question, !open.contains(pid) { question = nil }
    }

    func measure() async {
        let paths = Dictionary(apps.compactMap { app in app.bundlePath.map { (app.pid, $0) } }, uniquingKeysWith: { $1 })
        let found = await system.memory(paths)
        if !Task.isCancelled { memory = found }
    }

    func icon(_ pid: Int32) -> NSImage? {
        if let icon = icons[pid] { return icon }
        let icon = system.icon(pid)
        icons[pid] = icon
        return icon
    }

    var sorted: [QuitApp] {
        let byName = apps.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.pid < $1.pid : order == .orderedAscending
        }
        guard order == .memory else { return byName }
        return byName.sorted { memory[$0.pid] ?? 0 > memory[$1.pid] ?? 0 }
    }

    func isKept(_ app: QuitApp) -> Bool {
        app.bundleID.map { kept.contains($0) || QuitAppsRules.alwaysKept.contains($0) } ?? false
    }

    func isAlwaysKept(_ app: QuitApp) -> Bool { QuitAppsRules.alwaysKept.contains(app.bundleID ?? "") }

    func targets(keepingFront: Bool) -> [Int32] {
        QuitAppsRules.targets(apps, kept: Set(kept), own: system.ownBundleID, keeping: keepingFront ? front : nil)
    }

    var frontApp: QuitApp? { apps.first { $0.pid == front } }

    // MARK: Quitting

    func ask(_ question: Question) { self.question = question }
    func dismissQuestion() { question = nil }

    func answer() {
        guard let question else { return }
        self.question = nil
        refresh()
        switch question {
        case .all: targets(keepingFront: false).forEach(quit)
        case .allButFront: targets(keepingFront: true).forEach(quit)
        case let .force(pid):
            guard apps.contains(where: { $0.pid == pid }) else { return }
            follow(pid, system.forceQuit(pid))
        }
    }

    /// Asks politely: an app with unsaved work shows its own question.
    func quit(_ pid: Int32) {
        guard apps.contains(where: { $0.pid == pid }), !quitting.contains(pid) else { return }
        follow(pid, system.quit(pid))
    }

    private func follow(_ pid: Int32, _ wasAsked: Bool) {
        stuck.remove(pid)
        guard wasAsked else {
            stuck.insert(pid)
            return
        }
        quitting.insert(pid)
        let patience = patience
        Task {
            try? await Task.sleep(for: patience)
            guard quitting.remove(pid) != nil else { return }
            stuck.insert(pid)
            refresh()
        }
    }

    // MARK: Kept apps

    func setKept(_ isKept: Bool, _ bundleID: String) {
        kept = QuitAppsRules.sanitizedKept(
            isKept ? kept + [bundleID] : kept.filter { $0 != bundleID }, own: system.ownBundleID
        )
    }
}
