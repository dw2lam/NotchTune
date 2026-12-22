// Ported from Vorssaint (Sources/Vorssaint/Services/Homebrew), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation
import Observation

struct BrewPackage: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case formula, cask }

    let kind: Kind
    /// The token brew takes, with its tap when it has one.
    let token: String
    var name: String
    var summary = ""
    var installed: String?
    var latest: String?
    var homepage: String?
    /// False for a formula that came along as a dependency; nil if brew
    /// doesn't say.
    var isOnRequest: Bool?
    /// The app bundles a cask puts in place, as file names or full paths.
    var apps: [String] = []
    var isPinned = false
    var hasUpdate = false

    var id: String { "\(kind.rawValue):\(token)" }
}

/// The commands, built only from checked tokens.
enum Brew {
    /// Letters first, no options, no way out of a tap's folder.
    static func isToken(_ token: String) -> Bool {
        !token.contains("..") && !token.contains("//")
            && token.range(of: #"^[A-Za-z0-9][A-Za-z0-9._+@/-]*$"#, options: .regularExpression) != nil
    }

    /// Homebrew keeps a link to each app a cask installed, where that app went.
    static func isLinked(_ token: String, to path: String, brew: String) -> Bool {
        let folder = ((brew as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent + "/Caskroom/" + token
        return SafePath.names(in: folder).filter { !$0.hasPrefix(".") }.contains { version in
            SafePath.names(in: folder + "/" + version).contains { name in
                let link = folder + "/" + version + "/" + name
                return SafePath.isLink(link) && (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == path
            }
        }
    }

    static func command(_ brew: String, _ arguments: [String], timeout: TimeInterval = 60, isLong: Bool = false,
                        updates: Bool = false) -> AppToolCommand {
        var environment = [
            "PATH": "\((brew as NSString).deletingLastPathComponent):/usr/bin:/bin:/usr/sbin:/sbin",
            "HOMEBREW_NO_ENV_HINTS": "1", "HOMEBREW_NO_COLOR": "1", "HOMEBREW_NO_EMOJI": "1",
            // Remove what was confirmed, not its dependencies too.
            "HOMEBREW_NO_AUTOREMOVE": "1",
        ]
        // Listing what's installed needs nothing from the network.
        if !updates { environment["HOMEBREW_NO_AUTO_UPDATE"] = "1" }
        // A download or a build can take an hour without printing a word, and
        // stopping one halfway leaves things half installed. Only Stop does.
        return AppToolCommand(brew, arguments, environment: environment, timeout: isLong ? .infinity : timeout, outlivesApp: isLong)
    }

    static func installed(_ brew: String) -> AppToolCommand { command(brew, ["info", "--json=v2", "--installed"]) }

    /// `greedy` adds the casks brew leaves out because they update themselves.
    static func outdated(_ brew: String, greedy: Bool = false) -> AppToolCommand {
        command(brew, greedy ? ["outdated", "--cask", "--greedy", "--json=v2"] : ["outdated", "--json=v2"],
                timeout: 180, updates: true)
    }

    /// Tokens have dashes where names have spaces: "visual studio code".
    static func searchTerm(_ query: String) -> String {
        query.split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }

    static func search(_ brew: String, _ query: String, kind: BrewPackage.Kind) -> AppToolCommand? {
        let query = searchTerm(query)
        // A leading slash would make it a regular expression, a dash an option.
        guard isToken(query) else { return nil }
        return command(brew, ["search", kind == .formula ? "--formula" : "--cask", query], updates: true)
    }

    /// "firefox" on the lines brew prints, without its headings.
    static func parseSearch(_ text: String, kind: BrewPackage.Kind) -> [BrewPackage] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter(isToken)
            .map { BrewPackage(kind: kind, token: $0, name: $0) }
    }

    static func parseInstalled(_ data: Data) -> [BrewPackage]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["formulae"] != nil || root["casks"] != nil else { return nil }
        let formulae = (root["formulae"] as? [[String: Any]] ?? []).compactMap { item -> BrewPackage? in
            guard let short = item["name"] as? String else { return nil }
            let token = (item["full_name"] as? String).flatMap { isToken($0) ? $0 : nil } ?? short
            guard isToken(token) else { return nil }
            let kegs = item["installed"] as? [[String: Any]] ?? []
            let requested = kegs.compactMap { $0["installed_on_request"] as? Bool }
            return BrewPackage(
                kind: .formula, token: token, name: short, summary: item["desc"] as? String ?? "",
                installed: kegs.compactMap { $0["version"] as? String }.last,
                latest: (item["versions"] as? [String: Any])?["stable"] as? String,
                homepage: item["homepage"] as? String,
                isOnRequest: requested.isEmpty ? nil : requested.contains(true),
                isPinned: item["pinned"] as? Bool ?? false
            )
        }
        let casks = (root["casks"] as? [[String: Any]] ?? []).compactMap { item -> BrewPackage? in
            guard let token = item["token"] as? String, isToken(token) else { return nil }
            return BrewPackage(
                kind: .cask, token: token, name: (item["name"] as? [String])?.first { !$0.isEmpty } ?? token,
                summary: item["desc"] as? String ?? "", installed: item["installed"] as? String,
                latest: item["version"] as? String, homepage: item["homepage"] as? String,
                apps: appArtifacts(item["artifacts"] as? [Any] ?? [])
            )
        }
        return (casks + formulae).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// A cask can rename the bundle it installs: the target wins.
    private static func appArtifacts(_ artifacts: [Any]) -> [String] {
        var found: [String] = []
        for case let artifact as [String: Any] in artifacts {
            guard let apps = artifact["app"] as? [Any] else { continue }
            var targets = [artifact["target"] as? String].compactMap(\.self)
            targets += apps.compactMap { ($0 as? [String: Any])?["target"] as? String }
            for app in targets.isEmpty ? apps.compactMap({ $0 as? String }) : targets where app.hasSuffix(".app") {
                let name = app.hasPrefix("/") ? app : (app as NSString).lastPathComponent
                if !found.contains(name) { found.append(name) }
            }
        }
        return found
    }

    struct Outdated: Equatable, Sendable {
        let id: String
        let token: String
        let latest: String
        let isPinned: Bool
    }

    static func parseOutdated(_ data: Data) -> [Outdated]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["formulae"] != nil || root["casks"] != nil else { return nil }
        return [("formulae", BrewPackage.Kind.formula), ("casks", .cask)].flatMap { key, kind in
            (root[key] as? [[String: Any]] ?? []).compactMap { item in
                guard let token = item["name"] as? String ?? item["token"] as? String, isToken(token),
                      let latest = item["current_version"] as? String, !latest.isEmpty else { return nil }
                return Outdated(id: "\(kind.rawValue):\(token)", token: token, latest: latest,
                                isPinned: item["pinned"] as? Bool ?? false)
            }
        }
    }

    static func applying(_ outdated: [Outdated], to packages: [BrewPackage]) -> [BrewPackage] {
        let updates = Dictionary(outdated.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        return packages.map { package in
            var package = package
            // `outdated` uses a tapped formula's full name, or its short one.
            let update = updates[package.id] ?? updates["\(package.kind.rawValue):\(package.name)"]
            package.hasUpdate = update != nil
            if let update {
                package.latest = update.latest
                package.isPinned = update.isPinned
            }
            return package
        }
    }

    /// A cask whose installer needs an administrator can't ask for the
    /// password here.
    static func needsTerminal(_ output: String) -> Bool {
        let text = output.lowercased()
        return ["sudo:", "a terminal is required", "password is required", "administrator privileges"]
            .contains(where: text.contains)
    }

    /// The command as you'd type it.
    static func typed(_ arguments: [String]) -> String { (["brew"] + arguments).joined(separator: " ") }

    static let logLimit = 256 * 1024

    /// Adds a chunk of output: colours dropped, a carriage return redraws the
    /// line, and only the end is kept, where brew says how it went.
    static func appending(_ chunk: String, to log: String) -> String {
        let clean = chunk.replacingOccurrences(of: #"\x{1B}\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n")
        // Only the last line can still change.
        let end = log.lastIndex(of: "\n").map(log.index(after:)) ?? log.startIndex
        var lines = [String(log[end...])]
        for (index, line) in clean.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { lines.append("") }
            let redrawn = line.split(separator: "\r", omittingEmptySubsequences: false)
            for (part, text) in redrawn.enumerated() {
                if part > 0, !text.isEmpty { lines[lines.count - 1] = "" }
                lines[lines.count - 1] += text
            }
        }
        var result = String(log[..<end]) + lines.joined(separator: "\n")
        if result.utf8.count > logLimit { result = "…\n" + String(result.suffix(logLimit / 2)) }
        return result
    }
}

/// One thing brew was asked to change.
struct BrewAction: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case install, uninstall, upgrade, upgradeAll, cleanup }
    let kind: Kind
    var package: BrewPackage?

    var arguments: [String]? {
        var package: [String]?
        if let item = self.package, Brew.isToken(item.token) {
            package = [item.kind == .cask ? "--cask" : "--formula", item.token]
        }
        return switch kind {
        case .install: package.map { ["install"] + $0 }
        case .uninstall: package.map { ["uninstall"] + $0 }
        case .upgrade: package.map { ["upgrade"] + $0 }
        case .upgradeAll: ["upgrade"]
        case .cleanup: ["cleanup"]
        }
    }

    var title: String {
        let name = package?.name ?? ""
        return switch kind {
        case .install: "Install \(name)"
        case .uninstall: "Uninstall \(name)"
        case .upgrade: "Update \(name)"
        case .upgradeAll: "Update everything"
        case .cleanup: "Clean up"
        }
    }

    var question: String {
        switch kind {
        case .install: "Homebrew downloads and installs it, with anything it needs."
        case .uninstall: package?.kind == .cask
            ? "Homebrew deletes the app right away; it doesn't go to the Trash. Your documents stay."
            : "Homebrew deletes it right away. If other packages need it, Homebrew refuses."
        case .upgrade: package?.kind == .cask
            ? "Homebrew replaces the app with the new version, and may quit it first." : "Homebrew installs the new version."
        case .upgradeAll: "Homebrew installs these, and anything newer it finds. Apps may be quit first."
        case .cleanup: "Homebrew deletes old versions and stale downloads. What you use stays."
        }
    }
}

/// Output on its way to the window, a few times a second at most: a build
/// can print thousands of lines, and each would lay out the whole log again.
private final class BrewChunks: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting = ""

    /// True for the first of a batch, whose sender comes back to take it.
    func add(_ chunk: String) -> Bool {
        lock.withLock {
            defer { waiting += chunk }
            return waiting.isEmpty
        }
    }

    func take() -> String {
        lock.withLock {
            defer { waiting = "" }
            return waiting
        }
    }
}

@MainActor
@Observable
final class HomebrewModel {
    enum Filter: String, CaseIterable { case all, updates, casks, formulae }

    struct Operation: Equatable {
        enum Result: Equatable { case running, done, failed, needsTerminal, cancelled }
        let action: BrewAction
        var log = ""
        var result = Result.running
    }

    private(set) var brew: String?
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    private(set) var isCheckingUpdates = false
    /// Homebrew has said what's outdated, so no update means there's none.
    private(set) var hasCheckedUpdates = false
    private(set) var problem: String?
    private(set) var packages: [BrewPackage] = []
    private(set) var results: [BrewPackage]?
    private(set) var isSearching = false
    private(set) var operation: Operation?
    var pending: BrewAction?
    var query = "" { didSet { if query != oldValue { results = nil } } }
    var filter = Filter.all
    var showsDependencies: Bool { didSet { options.set("showsDependencies", showsDependencies) } }
    var checksUpdatesOnOpen: Bool { didSet { options.set("checksUpdatesOnOpen", checksUpdatesOnOpen) } }

    @ObservationIgnored let services: AppToolServices
    @ObservationIgnored private let options: AppToolOptions
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var searching: Task<Void, Never>?
    @ObservationIgnored private var working: Task<Void, Never>?

    init(services: AppToolServices, options: AppToolOptions) {
        self.services = services
        self.options = options
        showsDependencies = options.bool("showsDependencies", false)
        checksUpdatesOnOpen = options.bool("checksUpdatesOnOpen", true)
    }

    nonisolated static func findBrew(_ paths: [String]) -> String? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var updates: [BrewPackage] { packages.filter { $0.hasUpdate && !$0.isPinned } }

    var visible: [BrewPackage] {
        let words = query.lowercased().split(separator: " ")
        return packages.filter { package in
            switch filter {
            case .all: break
            case .updates: guard package.hasUpdate else { return false }
            case .casks: guard package.kind == .cask else { return false }
            case .formulae: guard package.kind == .formula else { return false }
            }
            if package.isOnRequest == false, !showsDependencies, !package.hasUpdate, words.isEmpty { return false }
            let text = "\(package.token) \(package.name) \(package.summary)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    func load(checkUpdates: Bool? = nil) {
        loading?.cancel()
        isCheckingUpdates = false
        brew = Self.findBrew(services.brewPaths)
        guard let brew else {
            hasLoaded = true
            return
        }
        let checkUpdates = checkUpdates ?? checksUpdatesOnOpen
        isLoading = true
        problem = nil
        loading = Task { [weak self, services] in
            let listed = await services.run(Brew.installed(brew), nil)
            guard !Task.isCancelled, let self else { return }
            isLoading = false
            hasLoaded = true
            guard listed.status == 0, let found = Brew.parseInstalled(listed.output) else {
                problem = Self.lastLines(listed.errors) ?? "Homebrew didn't answer."
                return
            }
            let known = packages.filter(\.hasUpdate).map {
                Brew.Outdated(id: $0.id, token: $0.token, latest: $0.latest ?? "", isPinned: $0.isPinned)
            }
            packages = Brew.applying(checkUpdates ? [] : known.filter { old in
                found.contains { $0.id == old.id && $0.installed != old.latest }
            }, to: found)
            guard checkUpdates else { return }
            hasCheckedUpdates = false
            isCheckingUpdates = true
            let outdated = await services.run(Brew.outdated(brew), nil)
            guard !Task.isCancelled else { return }
            isCheckingUpdates = false
            if outdated.status == 0, let updates = Brew.parseOutdated(outdated.output) {
                packages = Brew.applying(updates, to: packages)
                hasCheckedUpdates = true
            } else {
                problem = Self.lastLines(outdated.errors) ?? "Homebrew couldn't check for updates."
            }
        }
    }

    /// Looks for packages to install. Only when asked, with Return or a click.
    func searchOnline() {
        guard let brew else { return }
        let commands = [BrewPackage.Kind.cask, .formula].compactMap { kind in
            Brew.search(brew, query, kind: kind).map { (kind, $0) }
        }
        guard !commands.isEmpty else {
            results = []
            return
        }
        searching?.cancel()
        isSearching = true
        let asked = query
        searching = Task { [weak self, services] in
            var found: [BrewPackage] = []
            for (kind, command) in commands {
                found += Brew.parseSearch(await services.run(command, nil).text, kind: kind)
            }
            guard !Task.isCancelled, let self else { return }
            isSearching = false
            guard query == asked else { return }
            let installed = Set(packages.map(\.id))
            // An exact match first, then as brew listed them.
            let wanted = Brew.searchTerm(asked).lowercased()
            results = Array((found.filter { $0.token == wanted } + found.filter { $0.token != wanted })
                .filter { !installed.contains($0.id) }.prefix(60))
        }
    }

    /// Runs what was confirmed.
    func confirm() {
        guard let action = pending else { return }
        pending = nil
        perform(action)
    }

    private func perform(_ action: BrewAction) {
        guard let brew, let arguments = action.arguments, operation?.result != .running else { return }
        let start = "$ \(Brew.typed(arguments))\n"
        operation = Operation(action: action, log: start)
        let command = Brew.command(brew, arguments, isLong: true, updates: action.kind != .uninstall && action.kind != .cleanup)
        let chunks = BrewChunks()
        working = Task { [weak self, services] in
            let output = await services.run(command) { [weak self] chunk in
                guard chunks.add(chunk) else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(200), tolerance: .milliseconds(50))
                    self?.append(chunks.take())
                }
            }
            // Chunks hop here on their own; the full text settles the log.
            let (log, needsTerminal) = await Task.detached(priority: .userInitiated) {
                let all = output.text + output.errors
                return (Brew.appending(all, to: start), Brew.needsTerminal(all))
            }.value
            guard let self else { return }
            _ = chunks.take()
            // Turned off meanwhile: no one to tell, and no list to refresh.
            guard hasLoaded || isLoading else { return operation = nil }
            operation?.log = log
            if Task.isCancelled {
                operation?.result = .cancelled
            } else if output.status == 0 {
                operation?.result = .done
            } else {
                operation?.result = needsTerminal ? .needsTerminal : .failed
            }
            results = nil
            load(checkUpdates: false)
        }
    }

    private func append(_ chunk: String) {
        guard let log = operation?.log, operation?.result == .running else { return }
        operation?.log = Brew.appending(chunk, to: log)
    }

    func cancelOperation() { working?.cancel() }

    func dismissOperation() {
        guard operation?.result != .running else { return }
        operation = nil
    }

    /// For a cask that needs a password: the command, to paste in a terminal.
    func copyCommand() {
        guard let arguments = operation?.action.arguments else { return }
        services.copy(Brew.typed(arguments))
    }

    /// The window closed. An install in progress carries on.
    func rest() {
        loading?.cancel()
        searching?.cancel()
        isLoading = false
        isCheckingUpdates = false
        hasCheckedUpdates = false
        isSearching = false
        pending = nil
        results = nil
        query = ""
        if operation?.result != .running { operation = nil }
    }

    /// Turned off, or quitting. Brew finishes what it's doing: stopped
    /// halfway, it can leave an app missing.
    func reset() {
        rest()
        packages = []
        hasLoaded = false
        problem = nil
    }

    nonisolated static func lastLines(_ text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.suffix(2).joined(separator: "\n")
    }
}
