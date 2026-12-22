// Ported from Vorssaint (Sources/Vorssaint/Services/Uninstall), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation
import Observation

/// Something an app left in the Library folder.
struct UninstallItem: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case app = "App", support = "Application Support", caches = "Caches", preferences = "Preferences"
        case container = "Container", scripts = "Scripts", state = "Window state", web = "Web data", logs = "Logs"
        case agent = "Login item"
    }

    let path: String
    let kind: Kind
    let size: Int64
    let identity: FileIdentity
    /// Matched by the app's identifier. A match by name alone starts
    /// unselected: two apps can share one.
    let isExact: Bool
    var id: String { path }
}

struct UninstallPlan: Equatable, Sendable {
    let app: InstalledApp
    let bundle: UninstallItem
    var leftovers: [UninstallItem]
    /// Another copy of the app keeps using the same files.
    var hasOtherCopy = false
    /// The cask that installed it, if Homebrew did.
    var cask: String?
}

enum UninstallRefusal: Error, Equatable {
    case notAnApp, insideAnotherApp, system, link, unidentified

    var text: String {
        switch self {
        case .notAnApp: "That isn't an app."
        case .insideAnotherApp: "That app is part of another one."
        case .system: "That app is part of macOS, or NotchTune itself, and stays."
        case .link: "That's an alias. Drop the app itself."
        case .unidentified: "That app doesn't say what it's called, so its files can't be told apart."
        }
    }
}

/// Finds and removes what belongs to one app. Matching is by exact
/// identifier or exact name, never by part of one.
struct Uninstaller: Sendable {
    let services: AppToolServices
    /// Other apps' containers are read only when macOS already allows it;
    /// looking without permission would make it ask.
    var readsContainers = false

    static func check(_ path: String) -> Result<InstalledApp, UninstallRefusal> {
        guard path.lowercased().hasSuffix(".app"), !path.split(separator: "/").contains("..") else { return .failure(.notAnApp) }
        if SafePath.isLink(path) { return .failure(.link) }
        guard SafePath.isFolder(path) else { return .failure(.notAnApp) }
        if path.split(separator: "/").dropLast().contains(where: { $0.lowercased().hasSuffix(".app") }) { return .failure(.insideAnotherApp) }
        if ProtectedApps.isSystemPath(path) || path == Bundle.main.bundlePath { return .failure(.system) }
        guard let app = InstalledApps.read(path), isUsable(app.bundleID) else { return .failure(.unidentified) }
        return ProtectedApps.isProtected(app.bundleID) ? .failure(.system) : .success(app)
    }

    /// "com.maker.App": never one word, a path or a wildcard, any of which
    /// could name somebody else's folder.
    static func isUsable(_ bundleID: String) -> Bool {
        let parts = bundleID.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }
    }

    /// Too common to say whose folder it is.
    private static let sharedNames: Set<String> = [
        "adobe", "apple", "audio", "cache", "caches", "code", "crashreporter", "data", "dock", "google", "helper", "home", "homebrew",
        "installer", "jetbrains", "launcher", "logs", "microsoft", "mozilla", "music", "notes", "photos", "player", "steam", "sync",
        "syncservices", "update", "updater", "temp",
    ]

    /// The entries of one Library folder that are the app's.
    static func matches(_ name: String, in folder: String, app: InstalledApp) -> (kind: UninstallItem.Kind, isExact: Bool)? {
        let id = app.bundleID.lowercased(), entry = name.lowercased()
        let isNamed = entry == app.name.lowercased() && entry.count >= 3 && !sharedNames.contains(entry)
        switch folder {
        case "Application Support": return entry == id ? (.support, true) : isNamed ? (.support, false) : nil
        case "Caches": return entry == id ? (.caches, true) : isNamed ? (.caches, false) : nil
        case "Logs": return entry == id || entry == id + ".log" ? (.logs, true) : isNamed ? (.logs, false) : nil
        case "Preferences": return entry == id + ".plist" ? (.preferences, true) : nil
        case "Preferences/ByHost":
            // com.maker.App.<this Mac's UUID>.plist
            guard entry.hasPrefix(id + "."), entry.hasSuffix(".plist"),
                  UUID(uuidString: String(name.dropFirst(id.count + 1).dropLast(6))) != nil else { return nil }
            return (.preferences, true)
        case "Containers": return entry == id ? (.container, true) : nil
        case "Application Scripts": return entry == id ? (.scripts, true) : nil
        case "Saved Application State": return entry == id + ".savedstate" ? (.state, true) : nil
        case "HTTPStorages", "Cookies": return entry == id || entry == id + ".binarycookies" ? (.web, true) : nil
        case "WebKit": return entry == id ? (.web, true) : nil
        default: return nil
        }
    }

    static let folders = [
        "Application Support", "Caches", "Logs", "Preferences", "Preferences/ByHost", "Containers", "Application Scripts",
        "Saved Application State", "HTTPStorages", "Cookies", "WebKit",
    ]

    /// A login item is the app's only if it runs something inside it, or
    /// carries its exact identifier and runs nothing else that exists.
    static func ownsAgent(_ plist: [String: Any], app: InstalledApp) -> Bool {
        let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [Any])?.first as? String
        if let program, program.hasPrefix(app.path + "/"), !program.split(separator: "/").contains("..") { return true }
        guard (plist["Label"] as? String)?.lowercased() == app.bundleID.lowercased() else { return false }
        return program.map { !SafePath.exists($0) } ?? true
    }

    func plan(for app: InstalledApp) -> UninstallPlan? {
        guard let bundle = item(app.path, .app, isExact: true) else { return nil }
        let hasOtherCopy = hasOtherCopy(of: app)
        return UninstallPlan(app: app, bundle: bundle, leftovers: hasOtherCopy ? [] : leftovers(of: app),
                             hasOtherCopy: hasOtherCopy, cask: cask(of: app))
    }

    /// Another copy that uses the same files: with the installed apps, or
    /// anywhere else macOS knows one. The Trash, a disk image and Xcode's
    /// own folder don't count. Nothing in the copy is read, which could make
    /// macOS ask about the folder it's in.
    private func hasOtherCopy(of app: InstalledApp) -> Bool {
        let id = app.bundleID.lowercased()
        if InstalledApps.scan(services.applicationFolders).contains(where: { $0.path != app.path && $0.bundleID.lowercased() == id }) {
            return true
        }
        let identity = SafePath.identity(app.path)
        return services.appPaths(app.bundleID).contains { path in
            SafePath.isFolder(path) && SafePath.identity(path) != identity && !path.hasPrefix(app.path + "/")
                && !path.split(separator: "/").contains { $0 == ".Trash" || $0 == ".Trashes" }
                && !path.hasPrefix(services.home + "/Library/Developer/") && !SafePath.isOnReadOnlyDisk(path)
        }
    }

    private func leftovers(of app: InstalledApp) -> [UninstallItem] {
        let library = services.home + "/Library"
        var found: [UninstallItem] = []
        for folder in Self.folders where folder != "Containers" || readsContainers {
            guard SafePath.isReal(library + "/" + folder, below: services.home) else { continue }
            for name in SafePath.names(in: library + "/" + folder) {
                guard let match = Self.matches(name, in: folder, app: app),
                      let item = item(library + "/" + folder + "/" + name, match.kind, isExact: match.isExact),
                      allows(item, app: app) else { continue }
                found.append(item)
            }
        }
        for name in SafePath.names(in: library + "/LaunchAgents") {
            if let item = item(library + "/LaunchAgents/" + name, .agent, isExact: true), allows(item, app: app) { found.append(item) }
        }
        return found.sorted { ($0.isExact ? 0 : 1, -$0.size) < ($1.isExact ? 0 : 1, -$1.size) }
    }

    private func item(_ path: String, _ kind: UninstallItem.Kind, isExact: Bool) -> UninstallItem? {
        guard let identity = SafePath.identity(path), let size = SafePath.size(path) else { return nil }
        return UninstallItem(path: path, kind: kind, size: size, identity: identity, isExact: isExact)
    }

    /// The one gate every leftover passes, when found and again right before
    /// it moves: in a listed Library folder, no link on the way, the file
    /// that was measured, and still the app's by its exact name.
    func allows(_ item: UninstallItem, app: InstalledApp) -> Bool {
        guard let parts = SafePath.components(of: item.path, below: services.home), parts.count >= 3, parts[0] == "Library",
              let name = parts.last, SafePath.isReal(item.path, below: services.home),
              SafePath.identity(item.path) == item.identity else { return false }
        let folder = parts[1..<(parts.count - 1)].joined(separator: "/")
        if folder == "LaunchAgents" {
            guard name.hasSuffix(".plist"), let plist = NSDictionary(contentsOfFile: item.path) as? [String: Any] else { return false }
            return Self.ownsAgent(plist, app: app)
        }
        return Self.folders.contains(folder) && Self.matches(name, in: folder, app: app) != nil
    }

    /// Homebrew keeps a link to each app it installed, so nothing needs to run.
    private func cask(of app: InstalledApp) -> String? {
        for brew in services.brewPaths {
            let room = ((brew as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent + "/Caskroom"
            for token in SafePath.names(in: room) where Brew.isToken(token) {
                for version in SafePath.names(in: room + "/" + token) where !version.hasPrefix(".") {
                    let link = room + "/" + token + "/" + version + "/" + app.fileName
                    if SafePath.isLink(link), (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == app.path { return token }
                }
            }
        }
        return nil
    }

    struct Outcome: Equatable, Sendable {
        var moved = 0
        var bytes: Int64 = 0
        var kept: [UninstallItem] = []
        /// The app itself didn't go, so nothing else was touched.
        var appStayed = false
    }

    /// The app first: if it can't go, its files must not either.
    func remove(_ plan: UninstallPlan, leftovers: [UninstallItem]) -> Outcome {
        var outcome = Outcome()
        guard case .success(let app) = Self.check(plan.app.path), app.bundleID == plan.app.bundleID,
              SafePath.identity(app.path) == plan.bundle.identity, (try? services.trash(app.path)) != nil else {
            outcome.kept = [plan.bundle]
            outcome.appStayed = true
            return outcome
        }
        outcome.moved = 1
        outcome.bytes = plan.bundle.size
        // One may have turned up since the plan was made.
        guard !leftovers.isEmpty, !hasOtherCopy(of: plan.app) else {
            outcome.kept = leftovers
            return outcome
        }
        for item in leftovers {
            // Its login item may point into the bundle that just moved; the
            // path it names still says whose it is.
            guard plan.leftovers.contains(item), allows(item, app: plan.app), (try? services.trash(item.path)) != nil else {
                outcome.kept.append(item)
                continue
            }
            outcome.moved += 1
            outcome.bytes += item.size
        }
        return outcome
    }
}

@MainActor
@Observable
final class UninstallerModel {
    enum Phase: Equatable {
        case list, reading(String), plan(UninstallPlan), removing(String), done(String, Uninstaller.Outcome)
    }

    private(set) var phase = Phase.list
    private(set) var apps: [InstalledApp] = []
    private(set) var isLoading = false
    private(set) var problem: String?
    /// The app is open, so it can't go yet.
    private(set) var runningPID: pid_t?
    var query = ""
    var selected: Set<String> = []
    var isConfirming = false

    @ObservationIgnored let services: AppToolServices
    @ObservationIgnored var hasAccess: @MainActor () -> Bool = { false }
    @ObservationIgnored private var work: Task<Void, Never>?

    init(services: AppToolServices) { self.services = services }

    var visibleApps: [InstalledApp] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.bundleID.localizedCaseInsensitiveContains(query) }
    }

    func load() {
        work?.cancel()
        phase = .list
        isLoading = true
        let folders = services.applicationFolders
        work = Task { [weak self] in
            let search = Task.detached(priority: .utility) {
                InstalledApps.scan(folders).filter { if case .success = Uninstaller.check($0.path) { true } else { false } }
            }
            let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            guard !Task.isCancelled, let self else { return }
            apps = found
            isLoading = false
        }
    }

    func drop(_ paths: [String]) {
        guard let path = paths.first else { return }
        choose(path)
    }

    func choose(_ path: String) {
        if case .removing = phase { return }
        problem = nil
        // A dropped folder comes with a slash at the end.
        let path = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        switch Uninstaller.check(path) {
        case .failure(let refusal): problem = refusal.text
        case .success(let app):
            work?.cancel()
            isLoading = false
            phase = .reading(app.name)
            let uninstaller = Uninstaller(services: services, readsContainers: hasAccess())
            work = Task { [weak self] in
                let search = Task.detached(priority: .utility) { uninstaller.plan(for: app) }
                let plan = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
                guard !Task.isCancelled, let self else { return }
                guard let plan else {
                    phase = .list
                    problem = "\(app.name) couldn't be read."
                    return
                }
                selected = Set(plan.leftovers.filter(\.isExact).map(\.id))
                phase = .plan(plan)
                checkRunning()
            }
        }
    }

    func back() {
        if case .removing = phase { return }
        load()
    }

    func toggle(_ item: UninstallItem) {
        if selected.remove(item.id) == nil { selected.insert(item.id) }
    }

    func chosen(_ plan: UninstallPlan) -> [UninstallItem] { plan.leftovers.filter { selected.contains($0.id) } }

    @discardableResult
    func checkRunning() -> Bool {
        guard case .plan(let plan) = phase else { return false }
        runningPID = services.runningApps().first { $0.path == plan.app.path }?.pid
        return runningPID != nil
    }

    /// Asks the app to quit, and looks again for a few seconds: it may want
    /// to save something first.
    func quit() {
        guard let pid = runningPID else { return }
        services.quitApp(pid)
        work = Task { [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, checkRunning() else { return }
            }
        }
    }

    func askToRemove() {
        guard !checkRunning() else { return }
        isConfirming = true
    }

    func confirm() {
        guard isConfirming, case .plan(let plan) = phase else { return }
        isConfirming = false
        // It may have been opened while the question was up.
        guard !checkRunning() else { return }
        let items = chosen(plan)
        let uninstaller = Uninstaller(services: services, readsContainers: true)
        phase = .removing(plan.app.name)
        work = Task { [weak self] in
            let outcome = await Task.detached(priority: .utility) { uninstaller.remove(plan, leftovers: items) }.value
            guard let self else { return }
            phase = .done(plan.app.name, outcome)
        }
    }

    func rest() {
        if case .removing = phase { return }
        reset()
    }

    func reset() {
        work?.cancel()
        work = nil
        phase = .list
        apps = []
        isLoading = false
        problem = nil
        runningPID = nil
        query = ""
        selected = []
        isConfirming = false
    }
}
