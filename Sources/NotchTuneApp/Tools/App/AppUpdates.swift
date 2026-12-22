// Ported from Vorssaint (Sources/Vorssaint/Services/AppUpdates), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import CoreServices
import Observation

/// An app with a newer version waiting.
struct AppUpdateItem: Identifiable, Hashable, Sendable {
    enum Source: String, Sendable { case homebrew, appStore, feed }
    let source: Source
    let name: String
    let bundleID: String
    let path: String
    let installed: String
    let latest: String
    /// Release notes, or the page that has them.
    var notes: URL?
    /// The cask to upgrade, for one Homebrew looks after.
    var cask: String?

    var id: String { path }
}

/// Leave one app alone: for good, or only this version.
struct AppUpdateRule: Codable, Equatable, Identifiable, Sendable {
    let bundleID: String
    let name: String
    var version: String?
    var id: String { bundleID }

    func hides(_ item: AppUpdateItem) -> Bool {
        item.bundleID == bundleID && (version == nil || version == item.latest)
    }
}

enum AppUpdateSchedule: String, CaseIterable, Sendable {
    case manual, daily, weekly

    var interval: TimeInterval? {
        switch self {
        case .manual: nil
        case .daily: 86_400
        case .weekly: 7 * 86_400
        }
    }

    /// When to check next. An overdue check waits a few minutes, so it
    /// doesn't pile onto a launch or a wake.
    func next(after last: Date?, now: Date) -> Date? {
        guard let interval else { return nil }
        let soonest = now.addingTimeInterval(300)
        // A clock set back must not postpone it for years.
        guard let last, last <= now else { return soonest }
        return max(soonest, last.addingTimeInterval(interval))
    }
}

/// One look at everything installed. Goes online only to each app's own
/// feed, Apple's store lookup and through the user's own Homebrew.
struct AppUpdateCheck: Sendable {
    struct Sources: Equatable, Sendable { var feeds = true, appStore = true, homebrew = true }
    struct Result: Equatable, Sendable {
        var items: [AppUpdateItem] = []
        /// Apps whose feed, or the store, gave no usable answer.
        var unchecked: [String] = []
        /// How many apps have no source we can ask.
        var withoutSource = 0
        var homebrewFailed = false
    }

    let services: AppToolServices
    var sources = Sources()
    /// Identifiers to leave out entirely; nothing is asked about them.
    var ignored: Set<String> = []
    var machine = AppUpdateFeeds.Machine.current
    var country = Locale.current.region?.identifier

    func run() async -> Result {
        var result = Result()
        let apps = InstalledApps.scan(services.applicationFolders).filter {
            !ProtectedApps.isProtected($0.bundleID) && !ignored.contains($0.bundleID)
        }
        var covered = Set<String>()
        if sources.homebrew, let brew = HomebrewModel.findBrew(services.brewPaths) {
            await checkHomebrew(brew, apps: apps, covered: &covered, into: &result)
        }
        guard !Task.isCancelled else { return result }

        let store = apps.filter { $0.isFromAppStore && !$0.version.isEmpty }
        if sources.appStore { await checkStore(store, into: &result) }
        guard !Task.isCancelled else { return result }

        var feeds: [AppUpdateFeed: [InstalledApp]] = [:]
        for app in apps where !app.isFromAppStore && !covered.contains(app.path) {
            if let feed = Self.feed(of: app) { feeds[feed, default: []].append(app) } else { result.withoutSource += 1 }
        }
        if sources.feeds { await check(feeds, into: &result) }
        result.items.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        result.unchecked = Array(Set(result.unchecked)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return result
    }

    static func feed(of app: InstalledApp) -> AppUpdateFeed? {
        guard let info = InstalledApps.info(app.path) else { return nil }
        let path = app.path + "/Contents/Resources/app-update.yml"
        let configuration = SafePath.exists(path) ? try? String(contentsOfFile: path, encoding: .utf8) : nil
        return AppUpdateFeeds.feed(info: info, configuration: configuration)
    }

    /// Four at a time, each feed once, with a limit for the whole pass.
    private func check(_ feeds: [AppUpdateFeed: [InstalledApp]], into result: inout Result) async {
        let deadline = Date().addingTimeInterval(90)
        var waiting = feeds.sorted { $0.key.url.absoluteString < $1.key.url.absoluteString }[...]
        await withTaskGroup(of: (AppUpdateFeed, [InstalledApp], AppToolFetch).self) { group in
            func startNext() {
                guard Date() < deadline, !Task.isCancelled, let (feed, apps) = waiting.popFirst() else { return }
                group.addTask(priority: .utility) { [services] in (feed, apps, await services.fetch(feed.url)) }
            }
            for _ in 0..<4 { startNext() }
            for await (feed, apps, answer) in group {
                if case .data(let data) = answer, let releases = AppUpdateFeeds.releases(data, format: feed.format) {
                    result.items += apps.compactMap { AppUpdateFeeds.update(for: $0, in: releases, format: feed.format, machine: machine) }
                } else {
                    result.unchecked += apps.map(\.name)
                }
                startNext()
            }
        }
        result.unchecked += waiting.flatMap { $0.value.map(\.name) }
    }

    private func checkStore(_ apps: [InstalledApp], into result: inout Result) async {
        var entries: [String: AppStoreLookup.Entry] = [:]
        let numbered = apps.compactMap { app in Self.storeID(of: app.path).map { (app, $0) } }
        for batch in numbered.batches(of: AppStoreLookup.batchSize) {
            guard !Task.isCancelled, let url = AppStoreLookup.url(storeIDs: batch.map(\.1), country: country) else { continue }
            if case .data(let data) = await services.fetch(url) { entries.merge(AppStoreLookup.parse(data)) { $1 } }
        }
        // By identifier for what's left: some listings only answer to one.
        for batch in apps.filter({ entries[$0.bundleID] == nil }).batches(of: AppStoreLookup.batchSize) {
            guard !Task.isCancelled, let url = AppStoreLookup.url(bundleIDs: batch.map(\.bundleID), country: country) else { continue }
            if case .data(let data) = await services.fetch(url) { entries.merge(AppStoreLookup.parse(data)) { old, _ in old } }
        }
        for app in apps {
            guard let entry = entries[app.bundleID] else {
                result.unchecked.append(app.name)
                continue
            }
            if let item = AppStoreLookup.update(for: app, entry: entry, macOS: machine.macOS) { result.items.append(item) }
        }
    }

    /// The store's number for an app, from Spotlight's index of this Mac.
    private static func storeID(of path: String) -> String? {
        guard let item = MDItemCreate(nil, path as CFString),
              let number = MDItemCopyAttribute(item, "kMDItemAppStoreAdamID" as CFString) as? NSNumber else { return nil }
        return number.stringValue
    }

    private func checkHomebrew(_ brew: String, apps: [InstalledApp], covered: inout Set<String>, into result: inout Result) async {
        let listed = await services.run(Brew.installed(brew), nil)
        guard listed.status == 0, let packages = Brew.parseInstalled(listed.output) else {
            result.homebrewFailed = true
            return
        }
        let casks = packages.filter { $0.kind == .cask }
        guard !casks.isEmpty, !Task.isCancelled else { return }
        let outdated = await services.run(Brew.outdated(brew, greedy: true), nil)
        guard outdated.status == 0, let updates = Brew.parseOutdated(outdated.output) else {
            result.homebrewFailed = true
            return
        }
        let owned = Self.owners(of: apps, casks: casks, folders: services.applicationFolders, brew: brew)
        // One app, one row: its own feed isn't asked as well.
        covered = Set(owned.map(\.0.path))
        result.items += Self.caskUpdates(updates, owned: owned)
    }

    /// Which cask put each app there. Only an app at the very path the cask
    /// names, or with its exact file name in an Applications folder, and
    /// never one two casks could claim. Of two copies with that name, it's
    /// the one Homebrew's own link leads to.
    static func owners(of apps: [InstalledApp], casks: [BrewPackage], folders: [String], brew: String) -> [(InstalledApp, BrewPackage)] {
        let names = Dictionary(grouping: apps.filter { folders.contains(($0.path as NSString).deletingLastPathComponent) }, by: \.fileName)
        return apps.compactMap { app in
            guard !app.isFromAppStore else { return nil }
            let claims = casks.filter { cask in
                cask.apps.contains {
                    $0.hasPrefix("/") ? $0 == app.path : folders.contains((app.path as NSString).deletingLastPathComponent) && $0 == app.fileName
                }
            }
            guard claims.count == 1 else { return nil }
            let isOnlyOne = claims[0].apps.contains(app.path) || names[app.fileName, default: []].count == 1
            return isOnlyOne || Brew.isLinked(claims[0].token, to: app.path, brew: brew) ? (app, claims[0]) : nil
        }
    }

    /// A receipt outlives an app that updated itself, so the version the app
    /// reports is the one that counts.
    static func caskUpdates(_ updates: [Brew.Outdated], owned: [(InstalledApp, BrewPackage)]) -> [AppUpdateItem] {
        owned.compactMap { app, cask in
            guard let update = updates.first(where: { $0.id == cask.id }), !update.isPinned, AppVersion.isComparable(update.latest),
                  !app.version.isEmpty, AppVersion.isNewer(update.latest, than: app.version) else { return nil }
            return AppUpdateItem(source: .homebrew, name: app.name, bundleID: app.bundleID, path: app.path, installed: app.version,
                                 latest: AppVersion.core(update.latest), notes: cask.homepage.flatMap(AppUpdateFeeds.publicURL),
                                 cask: cask.token)
        }
    }
}

extension Array {
    func batches(of size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}

@MainActor
@Observable
final class AppUpdatesModel {
    enum Upgrade: Equatable { case running, failed(String) }

    private(set) var isChecking = false
    private(set) var result: AppUpdateCheck.Result?
    private(set) var lastCheck: Date?
    private(set) var rules: [AppUpdateRule]
    private(set) var upgrades: [String: Upgrade] = [:]
    var pending: AppUpdateItem?
    var schedule: AppUpdateSchedule { didSet { options.set("schedule", schedule.rawValue); onScheduleChange() } }
    var usesFeeds: Bool { didSet { options.set("usesFeeds", usesFeeds) } }
    var usesAppStore: Bool { didSet { options.set("usesAppStore", usesAppStore) } }
    var usesHomebrew: Bool { didSet { options.set("usesHomebrew", usesHomebrew) } }

    @ObservationIgnored let services: AppToolServices
    @ObservationIgnored private let options: AppToolOptions
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored var onScheduleChange: @MainActor () -> Void = {}

    init(services: AppToolServices, options: AppToolOptions) {
        self.services = services
        self.options = options
        schedule = options.choice("schedule", .manual)
        usesFeeds = options.bool("usesFeeds", true)
        usesAppStore = options.bool("usesAppStore", true)
        usesHomebrew = options.bool("usesHomebrew", true)
        let last = options.defaults.double(forKey: options.key("lastCheck"))
        lastCheck = last > 0 ? Date(timeIntervalSince1970: last) : nil
        rules = options.defaults.data(forKey: options.key("ignored"))
            .flatMap { try? JSONDecoder().decode([AppUpdateRule].self, from: $0) } ?? []
    }

    var items: [AppUpdateItem] { (result?.items ?? []).filter { item in !rules.contains { $0.hides(item) } } }

    /// `isScheduled` marks a check nobody is watching, which may post a
    /// notification about what's new since the last one.
    func check(isScheduled: Bool = false) {
        guard !isChecking else { return }
        isChecking = true
        let check = AppUpdateCheck(
            services: services, sources: .init(feeds: usesFeeds, appStore: usesAppStore, homebrew: usesHomebrew),
            ignored: Set(rules.filter { $0.version == nil }.map(\.bundleID))
        )
        checking = Task { [weak self] in
            // Awaiting a detached task doesn't pass a cancellation on.
            let work = Task.detached(priority: .utility) { await check.run() }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self else { return }
            isChecking = false
            finish(result, isScheduled: isScheduled)
        }
    }

    private func finish(_ result: AppUpdateCheck.Result, isScheduled: Bool) {
        self.result = result
        upgrades = upgrades.filter { $0.value == .running }
        let now = services.now()
        lastCheck = now
        options.set("lastCheck", now.timeIntervalSince1970)
        // What was announced stays known across launches; one stubborn
        // update isn't announced every week.
        let names = items.map { "\($0.bundleID) \($0.latest)" }
        let fresh = Set(names).subtracting(options.strings("announced"))
        if isScheduled, !fresh.isEmpty {
            services.notify("notchtune.appUpdates.available", "App updates",
                            items.count == 1 ? "\(items[0].name) \(items[0].latest) is available." : "\(items.count) apps have updates.")
        }
        // An app that couldn't be asked this time keeps its last one.
        let others = options.strings("announced").filter { known in !items.contains { known.hasPrefix($0.bundleID + " ") } }
        options.set("announced", names + others)
        onScheduleChange()
    }

    func cancelCheck() {
        checking?.cancel()
        checking = nil
        isChecking = false
        onScheduleChange()
    }

    func ignore(_ item: AppUpdateItem, onlyThisVersion: Bool) {
        setRules(rules.filter { $0.bundleID != item.bundleID }
            + [AppUpdateRule(bundleID: item.bundleID, name: item.name, version: onlyThisVersion ? item.latest : nil)])
    }

    func removeRule(_ rule: AppUpdateRule) { setRules(rules.filter { $0.id != rule.id }) }

    private func setRules(_ new: [AppUpdateRule]) {
        rules = new
        options.set("ignored", try? JSONEncoder().encode(new))
    }

    /// Upgrades the confirmed cask. Everything else is opened, and updates itself.
    func confirmUpgrade() {
        guard let item = pending else { return }
        pending = nil
        guard let cask = item.cask, Brew.isToken(cask), let brew = HomebrewModel.findBrew(services.brewPaths),
              !upgrades.values.contains(.running) else { return }
        upgrades[item.id] = .running
        let command = Brew.command(brew, ["upgrade", "--cask", "--greedy", cask], isLong: true, updates: true)
        Task { [weak self, services] in
            let output = await services.run(command, nil)
            guard let self else { return }
            if output.status == 0 {
                upgrades[item.id] = nil
                result?.items.removeAll { $0.id == item.id }
            } else if Brew.needsTerminal(output.text + output.errors) {
                upgrades[item.id] = .failed("Needs your password. Run \(Brew.typed(["upgrade", "--cask", cask])) in a terminal.")
            } else {
                upgrades[item.id] = .failed(HomebrewModel.lastLines(output.text + output.errors) ?? "Homebrew couldn't update it.")
            }
        }
    }

    func openToUpdate(_ item: AppUpdateItem) {
        switch item.source {
        case .appStore: services.open(URL(string: "macappstore://showUpdatesPage")!)
        case .feed, .homebrew: services.open(URL(fileURLWithPath: item.path))
        }
    }

    func reset() {
        cancelCheck()
        // Brew finishes what it's doing: stopped halfway, it can leave an
        // app missing.
        upgrades = upgrades.filter { $0.value == .running }
        pending = nil
        result = nil
    }
}
