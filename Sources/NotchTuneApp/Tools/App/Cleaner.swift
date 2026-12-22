// Ported from Vorssaint (Sources/Vorssaint/Services/Cleaner), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation
import Observation

/// Looks for things worth cleaning, one category at a time. Reads only.
struct CleanerScanner: Sendable {
    let services: AppToolServices
    var categories: Set<CleanerCategory> = Set(CleanerCategory.allCases)
    var downloadDays = 90
    /// Lowercased identifiers of the apps open now.
    var running: Set<String> = []
    /// Where audio plug-ins live; they keep licences in caches named after them.
    var audioFolders: [String]
    /// Where Xcode is, to ask which simulators it can still run.
    var developerFolder: String?

    private var allowlist: CleanerAllowlist { CleanerAllowlist(home: services.home) }

    init(services: AppToolServices, categories: Set<CleanerCategory> = Set(CleanerCategory.allCases), downloadDays: Int = 90,
         running: Set<String> = [], audioFolders: [String]? = nil, developerFolder: String? = nil) {
        self.services = services
        self.categories = categories
        self.downloadDays = downloadDays
        self.running = running
        self.audioFolders = audioFolders ?? [services.home + "/Library/Audio/Plug-Ins", "/Library/Audio/Plug-Ins"]
        self.developerFolder = developerFolder
    }

    /// `found` is called as each category finishes. Stops early when cancelled.
    func run(_ found: @Sendable (CleanerCategory, [CleanerItem]) async -> Void) async {
        for category in CleanerCategory.allCases where categories.contains(category) {
            guard !Task.isCancelled else { return }
            let items = await scan(category)
            guard !Task.isCancelled else { return }
            await found(category, items.filter { $0.size > 0 || category == .leftovers }.sorted { $0.size > $1.size })
        }
    }

    func scan(_ category: CleanerCategory) async -> [CleanerItem] {
        switch category {
        case .caches:
            let plugins = audioPlugins()
            return entries("Library/Caches", category) { name in
                CleanerRules.isPackageCache(name) ? nil
                    : ("", CleanerRules.recommendsCache(name, running: running, audioPlugins: plugins))
            }
        case .packages:
            return entries("Library/Caches", category) { name in
                CleanerRules.isPackageCache(name) ? ("", CleanerRules.recommendsCache(name, running: [], audioPlugins: [])) : nil
            } + folders(category) { _ in false }
        case .logs:
            return entries("Library/Logs", category) { _ in ("", true) }
        case .developer:
            // Taking build products from under Xcode can break a build.
            let isXcodeOpen = running.contains("com.apple.dt.xcode")
            // Debug symbols come back only from the device itself.
            return folders(category) { !$0.hasSuffix("DeviceSupport") && !($0.hasSuffix("DerivedData") && isXcodeOpen) }
        case .simulators: return await simulators()
        case .leftovers: return leftovers()
        case .downloads: return downloads()
        }
    }

    // MARK: Categories

    private func entries(_ root: String, _ category: CleanerCategory,
                         _ judge: (String) -> (detail: String, isRecommended: Bool)?) -> [CleanerItem] {
        allowlist.contents(of: root).compactMap { name in
            guard let (detail, isRecommended) = judge(name) else { return nil }
            return item(root + "/" + name, category, name: name, detail: detail, isRecommended: isRecommended)
        }
    }

    private func folders(_ category: CleanerCategory, _ isRecommended: (String) -> Bool) -> [CleanerItem] {
        (CleanerAllowlist.roots[category] ?? []).filter { $0.rule == .folder }.compactMap { root in
            item(root.path, category, name: Self.folderNames[root.path] ?? (root.path as NSString).lastPathComponent,
                 isRecommended: isRecommended(root.path))
        }
    }

    private static let folderNames = [
        ".npm/_cacache": "npm", ".bun/install/cache": "Bun", ".cache/yarn": "Yarn", ".cache/pip": "pip", ".cache/uv": "uv",
        ".gradle/caches": "Gradle", ".cargo/registry/cache": "Cargo", "go/pkg/mod/cache": "Go modules",
        "Library/Developer/Xcode/DerivedData": "Derived data", "Library/Developer/Xcode/DocumentationCache": "Documentation cache",
        "Library/Developer/CoreSimulator/Caches": "Simulator caches", "Library/Developer/Xcode/iOS DeviceSupport": "iOS debug symbols",
        "Library/Developer/Xcode/watchOS DeviceSupport": "watchOS debug symbols",
        "Library/Developer/Xcode/tvOS DeviceSupport": "tvOS debug symbols",
    ]

    /// Every item is built here, and only if the allowlist agrees.
    private func item(_ relative: String, _ category: CleanerCategory, name: String, detail: String = "",
                      isRecommended: Bool) -> CleanerItem? {
        let path = services.home + "/" + relative
        guard !Task.isCancelled, let identity = SafePath.identity(path),
              allowlist.refusal(path, category: category, identity: identity) == nil, let size = SafePath.size(path) else { return nil }
        return CleanerItem(path: path, category: category, name: name, detail: detail, size: size, identity: identity, isRecommended: isRecommended)
    }

    private func simulators() async -> [CleanerItem] {
        let root = "Library/Developer/CoreSimulator/Devices"
        let present = allowlist.contents(of: root)
        // Run directly: `xcrun` without Xcode offers to install developer tools.
        guard !present.isEmpty, let tool = developerFolder.map({ $0 + "/usr/bin/simctl" }),
              FileManager.default.isExecutableFile(atPath: tool) else { return [] }
        let list = await services.run(AppToolCommand(tool, ["list", "devices", "-j"], timeout: 60), nil)
        guard list.status == 0 else { return [] }
        let old = CleanerRules.unavailableSimulators(list.output)
        return present.compactMap { name in old[name].flatMap { item(root + "/" + name, .simulators, name: $0, isRecommended: false) } }
    }

    private func installed() -> Set<String> {
        Set(InstalledApps.scan(services.applicationFolders + ["/System/Applications"]).map { $0.bundleID.lowercased() })
            .union(running).union(audioPlugins())
    }

    private func leftovers() -> [CleanerItem] {
        let installed = installed()
        let isKnown = { [services] (id: String) in services.appPath(id) != nil }
        let state = ["Library/Saved Application State", "Library/HTTPStorages"].flatMap { root in
            entries(root, .leftovers) { name in
                guard let owner = CleanerRules.owner(ofEntry: name),
                      CleanerRules.isOrphan(owner, installed: installed, isKnown: isKnown) else { return nil }
                return (root.hasSuffix("State") ? "Window state" : "Web cache", false)
            }
        }
        return state + entries("Library/LaunchAgents", .leftovers) { name in
            guard Self.orphanedAgent(services.home + "/Library/LaunchAgents/" + name, installed: installed, isKnown: isKnown) != nil
            else { return nil }
            return ("Login item whose app is gone", true)
        }
    }

    static func orphanedAgent(_ path: String, installed: Set<String>, isKnown: (String) -> Bool) -> String? {
        guard path.hasSuffix(".plist"), !SafePath.isLink(path),
              let plist = NSDictionary(contentsOfFile: path) as? [String: Any],
              let label = CleanerRules.orphanedAgent(plist, isAbsent: CleanerRules.isAbsent),
              CleanerRules.isOrphan(label, installed: installed, isKnown: isKnown) else { return nil }
        return label
    }

    private func downloads() -> [CleanerItem] {
        let now = services.now()
        return entries("Downloads", .downloads) { name in
            guard let dates = Self.dates(services.home + "/Downloads/" + name),
                  CleanerRules.isOld(dates, now: now, days: downloadDays) else { return nil }
            let latest = dates.compactMap(\.self).max() ?? now
            return ("Last touched \(latest.formatted(date: .abbreviated, time: .omitted))", false)
        }
    }

    /// Nil when it can't be told, which includes a folder with too much in it
    /// to look through.
    static func dates(_ path: String, limit: Int = 50_000) -> [Date?]? {
        var url = URL(fileURLWithPath: path)
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: [
            .addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey, .contentAccessDateKey,
        ]) else { return nil }
        let dates = [values.addedToDirectoryDate, values.creationDate, values.contentModificationDate]
        guard SafePath.isFolder(path) else { return dates + [values.contentAccessDate] }
        // A folder's own dates say nothing about the files further down, and
        // its access date is only the last time something listed it.
        guard let newest = SafePath.newestChange(in: path, limit: limit) else { return nil }
        return dates + [newest]
    }

    private func audioPlugins() -> Set<String> {
        let kinds: Set<String> = ["component", "vst", "vst3", "clap", "aaxplugin"]
        var found = Set<String>()
        for folder in audioFolders {
            for kind in SafePath.names(in: folder) {
                for name in SafePath.names(in: folder + "/" + kind) where kinds.contains((name as NSString).pathExtension.lowercased()) {
                    if let id = InstalledApps.info(folder + "/" + kind + "/" + name)?["CFBundleIdentifier"] as? String { found.insert(id.lowercased()) }
                }
            }
        }
        return found
    }
}

struct CleanerOutcome: Equatable, Sendable {
    var moved = 0
    var bytes: Int64 = 0
    /// Names of what stayed.
    var kept: [String] = []
}

extension CleanerScanner {
    /// Moves confirmed items to the Trash. Each is judged again first: hours
    /// may have passed since the scan.
    func clean(_ items: [CleanerItem]) -> CleanerOutcome {
        var outcome = CleanerOutcome()
        let installed = items.contains { $0.category == .leftovers } ? installed() : []
        for item in items {
            guard allowlist.refusal(item.path, category: item.category, identity: item.identity) == nil,
                  isStillClean(item, installed: installed),
                  (try? services.trash(item.path)) != nil else {
                outcome.kept.append(item.name)
                continue
            }
            outcome.moved += 1
            outcome.bytes += item.size
        }
        return outcome
    }

    private func isStillClean(_ item: CleanerItem, installed: Set<String>) -> Bool {
        let isKnown = { [services] (id: String) in services.appPath(id) != nil }
        switch item.category {
        case .developer:
            // Xcode was opened since. Selected by hand while it ran, it goes.
            return !(item.isRecommended && item.path.hasSuffix("/DerivedData") && running.contains("com.apple.dt.xcode"))
        case .leftovers:
            if item.path.contains("/Library/LaunchAgents/") {
                return Self.orphanedAgent(item.path, installed: installed, isKnown: isKnown) != nil
            }
            return CleanerRules.owner(ofEntry: (item.path as NSString).lastPathComponent)
                .map { CleanerRules.isOrphan($0, installed: installed, isKnown: isKnown) } ?? false
        case .downloads:
            return CleanerRules.isOld(Self.dates(item.path) ?? [], now: services.now(), days: downloadDays)
        case .caches:
            // Its app was opened since. Selected by hand while it ran, it goes.
            return !item.isRecommended || CleanerRules.recommendsCache((item.path as NSString).lastPathComponent, running: running, audioPlugins: [])
        case .packages, .logs, .simulators:
            return true
        }
    }
}

@MainActor
@Observable
final class CleanerModel {
    enum Phase: Equatable {
        case idle, scanning(CleanerCategory?), results, cleaning
        case done(CleanerOutcome)
    }

    enum Confirm: Equatable { case clean, emptyTrash }

    private(set) var phase = Phase.idle
    private(set) var items: [CleanerItem] = []
    var selected: Set<String> = []
    var expanded: Set<CleanerCategory> = []
    var confirming: Confirm?
    /// Bytes in the Trash; nil when macOS doesn't let us look.
    private(set) var trashSize: Int64?
    private(set) var trashEmptied: Bool?
    var categories: Set<CleanerCategory> {
        didSet { options.set("skipped", CleanerCategory.allCases.filter { !categories.contains($0) }.map(\.rawValue)) }
    }
    var downloadDays: Int { didSet { options.set("downloadDays", downloadDays) } }

    @ObservationIgnored let services: AppToolServices
    @ObservationIgnored private let options: AppToolOptions
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored var developerFolder: @Sendable () -> String? = CleanerModel.selectedXcode

    init(services: AppToolServices, options: AppToolOptions) {
        self.services = services
        self.options = options
        categories = Set(CleanerCategory.allCases).subtracting(options.strings("skipped").compactMap(CleanerCategory.init))
        downloadDays = options.int("downloadDays", 90, allowed: CleanerRules.downloadAges)
    }

    /// The developer folder `xcode-select` points at, or the usual Xcode.
    nonisolated static func selectedXcode() -> String? {
        let selected = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")
        return [selected, "/Applications/Xcode.app/Contents/Developer"].compactMap(\.self).first(where: SafePath.isFolder)
    }

    var selectedItems: [CleanerItem] { items.filter { selected.contains($0.id) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.size } }
    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }

    private func scanner() -> CleanerScanner {
        var wanted = categories
        if downloadDays == 0 { wanted.remove(.downloads) }
        return CleanerScanner(
            services: services, categories: wanted, downloadDays: downloadDays,
            running: Set(services.runningApps().compactMap { $0.bundleID?.lowercased() }),
            developerFolder: wanted.contains(.simulators) ? developerFolder() : nil
        )
    }

    func scan() {
        cancel()
        phase = .scanning(nil)
        items = []
        selected = []
        expanded = []
        trashSize = nil
        trashEmptied = nil
        let scanner = scanner()
        let trash = services.home + "/.Trash"
        let add: @Sendable (CleanerCategory, [CleanerItem]) async -> Void = { [weak self] in await self?.add($1, from: $0) }
        work = Task { [weak self] in
            let search = Task.detached(priority: .utility) {
                await scanner.run(add)
                // Unreadable without Full Disk Access, and that isn't "empty".
                let names = try? FileManager.default.contentsOfDirectory(atPath: trash)
                return names.map { names in
                    names.filter { !$0.hasPrefix(".") }.reduce(Int64(0)) { $0 + (SafePath.size(trash + "/" + $1) ?? 0) }
                }
            }
            let trashSize = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            guard !Task.isCancelled, let self else { return }
            self.trashSize = trashSize
            phase = .results
        }
    }

    private func add(_ found: [CleanerItem], from category: CleanerCategory) {
        guard case .scanning = phase else { return }
        items += found
        selected.formUnion(found.filter(\.isRecommended).map(\.id))
        let rest = CleanerCategory.allCases.drop { $0 != category }.dropFirst()
        phase = .scanning(rest.first { categories.contains($0) })
    }

    func cancel() {
        work?.cancel()
        work = nil
        if case .scanning = phase { phase = .idle; items = []; selected = [] }
    }

    func toggle(_ item: CleanerItem) {
        if selected.remove(item.id) == nil { selected.insert(item.id) }
    }

    func toggleAll(_ category: CleanerCategory) {
        let ids = items.filter { $0.category == category }.map(\.id)
        if ids.allSatisfy(selected.contains) { selected.subtract(ids) } else { selected.formUnion(ids) }
    }

    /// Runs what the confirmation showed.
    func confirm() {
        let asked = confirming
        confirming = nil
        switch asked {
        case .clean: clean()
        case .emptyTrash: emptyTrash()
        case nil: break
        }
    }

    private func clean() {
        let chosen = selectedItems
        guard phase == .results, !chosen.isEmpty else { return }
        phase = .cleaning
        let scanner = scanner()
        work = Task { [weak self] in
            let outcome = await Task.detached(priority: .utility) { scanner.clean(chosen) }.value
            guard let self, phase == .cleaning else { return }
            phase = .done(outcome)
            items = []
            selected = []
        }
    }

    private func emptyTrash() {
        Task { [weak self, services] in
            let isEmpty = await services.emptyTrash()
            guard let self else { return }
            trashEmptied = isEmpty
            if isEmpty { trashSize = 0 }
        }
    }

    /// The window closed: a scan stops, a clean in progress finishes.
    func rest() {
        confirming = nil
        guard phase != .cleaning else { return }
        reset()
    }

    func reset() {
        work?.cancel()
        work = nil
        phase = .idle
        items = []
        selected = []
        expanded = []
        confirming = nil
        trashSize = nil
        trashEmptied = nil
    }
}
