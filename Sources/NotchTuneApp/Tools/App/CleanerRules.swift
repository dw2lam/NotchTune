// Ported from Vorssaint (Sources/Vorssaint/Services/Cleaner), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

enum CleanerCategory: String, CaseIterable, Identifiable, Sendable {
    case caches, packages, logs, developer, simulators, leftovers, downloads

    var id: String { rawValue }

    var title: String {
        switch self {
        case .caches: "App caches"
        case .packages: "Package managers"
        case .logs: "Logs"
        case .developer: "Xcode"
        case .simulators: "Old simulators"
        case .leftovers: "Leftovers of removed apps"
        case .downloads: "Old downloads"
        }
    }

    var symbol: String {
        switch self {
        case .caches: "internaldrive"
        case .packages: "shippingbox"
        case .logs: "doc.plaintext"
        case .developer: "hammer"
        case .simulators: "iphone"
        case .leftovers: "app.dashed"
        case .downloads: "arrow.down.circle"
        }
    }

    var explanation: String {
        switch self {
        case .caches: "Apps rebuild these. The first launch after may be slower."
        case .packages: "Downloads that npm, pip, Homebrew and others fetch again when needed."
        case .logs: "Diagnostic text and crash reports."
        case .developer: "Build products Xcode makes again, and debug symbols it copies again from a connected device."
        case .simulators: "Simulators whose iOS version is no longer installed, with the apps in them."
        case .leftovers: "Window state, web caches and login items whose app is gone."
        case .downloads: "In your Downloads folder, untouched for a long time. Look before you clean."
        }
    }
}

struct CleanerItem: Identifiable, Equatable, Sendable {
    let path: String
    let category: CleanerCategory
    let name: String
    var detail = ""
    let size: Int64
    /// The file as it was scanned; anything else now at that path is left alone.
    let identity: FileIdentity
    /// Safe enough to start selected.
    let isRecommended: Bool
    var id: String { path }
}

/// The only places the Cleaner may take anything from.
///
/// Every path is judged here twice, when it's found and again right before
/// it goes to the Trash. A path passes only if it's one of the listed
/// folders, or directly inside one that lists its contents, is really there
/// with no symbolic link on the way from the home folder, sits on the home
/// folder's own disk, and is still the file that was scanned.
struct CleanerAllowlist: Sendable {
    enum Rule: Equatable, Sendable {
        /// The things directly inside the folder, not the folder.
        case contents
        /// The folder itself: a cache its owner makes again.
        case folder
    }

    struct Root: Equatable, Sendable {
        let path: String
        let rule: Rule
        init(_ path: String, _ rule: Rule) { (self.path, self.rule) = (path, rule) }
    }

    enum Refusal: Error, Equatable { case outside, link, changed, otherDisk, protected }

    /// Relative to the home folder.
    static let roots: [CleanerCategory: [Root]] = [
        .caches: [Root("Library/Caches", .contents)],
        .packages: [
            Root("Library/Caches", .contents), Root(".npm/_cacache", .folder), Root(".bun/install/cache", .folder),
            Root(".cache/yarn", .folder), Root(".cache/pip", .folder), Root(".cache/uv", .folder), Root(".gradle/caches", .folder),
            Root(".cargo/registry/cache", .folder), Root("go/pkg/mod/cache", .folder),
        ],
        .logs: [Root("Library/Logs", .contents)],
        .developer: [
            Root("Library/Developer/Xcode/DerivedData", .folder), Root("Library/Developer/Xcode/DocumentationCache", .folder),
            Root("Library/Developer/CoreSimulator/Caches", .folder), Root("Library/Developer/Xcode/iOS DeviceSupport", .folder),
            Root("Library/Developer/Xcode/watchOS DeviceSupport", .folder), Root("Library/Developer/Xcode/tvOS DeviceSupport", .folder),
        ],
        .simulators: [Root("Library/Developer/CoreSimulator/Devices", .contents)],
        .leftovers: [
            Root("Library/Saved Application State", .contents), Root("Library/HTTPStorages", .contents),
            Root("Library/LaunchAgents", .contents),
        ],
        .downloads: [Root("Downloads", .contents)],
    ]

    let home: String

    /// Nil when `path` may go; otherwise why not.
    func refusal(_ path: String, category: CleanerCategory, identity: FileIdentity?) -> Refusal? {
        guard let parts = SafePath.components(of: path, below: home) else { return .outside }
        let relative = parts.joined(separator: "/")
        let isListed = (Self.roots[category] ?? []).contains { root in
            switch root.rule {
            case .folder: relative == root.path
            case .contents: parts.dropLast().joined(separator: "/") == root.path
            }
        }
        guard isListed else { return .outside }
        let name = parts[parts.count - 1]
        // Hidden entries are bookkeeping; `.localized` names are macOS's own.
        if Self.roots[category]?.contains(Root(relative, .folder)) != true,
           name.hasPrefix(".") || name.lowercased().hasSuffix(".localized") { return .protected }
        if category == .caches || category == .packages, CleanerRules.isExcludedCache(name) { return .protected }
        guard SafePath.isReal(path, below: home) else { return .link }
        guard let found = SafePath.identity(path), found == identity else { return .changed }
        guard found.device == SafePath.identity(home)?.device else { return .otherDisk }
        return nil
    }

    /// The names in one of the listed folders, unless the way to it goes
    /// through a link.
    func contents(of root: String) -> [String] {
        let path = home + "/" + root
        guard SafePath.isReal(path, below: home) else { return [] }
        return SafePath.names(in: path)
    }
}

/// What may be offered, and what starts selected.
enum CleanerRules {
    // MARK: Caches

    /// Never offered: NotchTune's own, and ones known to break things when
    /// they go (sound output, sign-ins, plug-in licences, blank settings).
    /// Spotify's holds offline music and customizations.
    private static let excludedCaches = [
        "app.notchtune", "cloudkit", "com.apple.bird", "com.apple.coreaudio", "com.apple.audio.", "coreaudiod",
        "com.apple.systempreferences", "com.apple.controlcenter", "com.apple.finder", "com.apple.dock",
        "com.apple.fontregistry", "com.apple.ats", "com.apple.akd", "com.apple.authkit", "com.paceap.",
        "com.native-instruments", "com.fabfilter", "com.spotify.client",
    ]

    /// Plain-named folders known to hold only downloads or build products.
    /// Any other plain name can't be tied to an app, so it starts unselected.
    private static let packageCaches: Set<String> = [
        "homebrew", "pip", "node-gyp", "yarn", "npm", "electron", "cypress", "typescript", "puppeteer",
    ]
    private static let otherPackageCaches: Set<String> = ["cocoapods", "go-build", "ms-playwright", "org.swift.swiftpm", "pnpm", "bazel"]

    static func isExcludedCache(_ name: String) -> Bool {
        let name = name.lowercased()
        return excludedCaches.contains { name.hasPrefix($0) }
    }

    static func isPackageCache(_ name: String) -> Bool {
        packageCaches.contains(name.lowercased()) || otherPackageCaches.contains(name.lowercased())
    }

    /// Apple's caches come back but slowly, and a running app is using its
    /// own: both are listed and left unselected.
    static func recommendsCache(_ name: String, running: Set<String>, audioPlugins: Set<String>) -> Bool {
        let lowered = name.lowercased()
        if packageCaches.contains(lowered) || lowered == "google" { return !(lowered == "google" && running.contains { $0.hasPrefix("com.google.") }) }
        guard looksLikeBundleID(name), !lowered.hasPrefix("com.apple."), !otherPackageCaches.contains(lowered) else { return false }
        return !isOwned(lowered, by: running) && !isOwned(lowered, by: audioPlugins)
    }

    // MARK: Ownership

    /// Shipped inside many vendors' apps, so never the mark of a removed one.
    private static let sharedParts = [
        "org.sparkle-project", "com.plausiblelabs", "com.crashlytics", "com.segment", "io.sentry", "com.amplitude",
        "com.rollbar", "com.google.keystone", "com.google.softwareupdate", "org.cups", "org.swift",
    ]

    /// At least two plain parts, each with a letter: "com.maker.App".
    static func looksLikeBundleID(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { part in
            part.contains { $0.isASCII && $0.isLetter }
                && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }
    }

    /// The app a Library entry belongs to, if its name says so clearly.
    /// Only one extension is dropped: "com.maker.Service.plist" is
    /// com.maker.Service's.
    static func owner(ofEntry name: String) -> String? {
        var owner = name
        for suffix in [".plist", ".savedstate", ".binarycookies"] where name.lowercased().hasSuffix(suffix) {
            owner = String(name.dropLast(suffix.count))
            break
        }
        // A group's or a team's folder can belong to several apps.
        let first = owner.split(separator: ".").first.map(String.init) ?? ""
        let isTeam = first.count == 10 && first.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
        guard looksLikeBundleID(owner), !isTeam, !["group", "systemgroup"].contains(first.lowercased()) else { return nil }
        return owner
    }

    /// The exact identifier or one a dot away in either direction:
    /// com.maker.App keeps com.maker.App.helper, and com.maker keeps both.
    static func isOwned(_ candidate: String, by installed: Set<String>) -> Bool {
        let candidate = candidate.lowercased()
        return installed.contains(candidate) || installed.contains { candidate.hasPrefix($0 + ".") || $0.hasPrefix(candidate + ".") }
    }

    /// Vendors name updaters and suites under one namespace, so anything of
    /// a vendor counts as in use while one of its apps is installed. Code
    /// hosts are shared by strangers and prove nothing.
    static func sharesVendor(_ candidate: String, with installed: Set<String>) -> Bool {
        func vendor(_ id: String) -> String? {
            let parts = id.lowercased().split(separator: ".")
            guard parts.count >= 2, !["github", "gitlab", "bitbucket", "sourceforge", "googlecode"].contains(String(parts[1])) else { return nil }
            return parts[0] + "." + parts[1]
        }
        guard let wanted = vendor(candidate) else { return false }
        return installed.contains { vendor($0) == wanted }
    }

    /// A leftover only if nothing suggests its app might still be around.
    static func isOrphan(_ owner: String, installed: Set<String>, isKnown: (String) -> Bool) -> Bool {
        let lowered = owner.lowercased()
        return !ProtectedApps.isProtected(owner) && !sharedParts.contains { lowered == $0 || lowered.hasPrefix($0 + ".") }
            && !isOwned(owner, by: installed) && !sharesVendor(owner, with: installed) && !isKnown(owner)
    }

    /// The label of a login item whose every program is gone, or nil. A bare
    /// command says nothing, and a disk may just not be connected.
    static func orphanedAgent(_ plist: [String: Any], isAbsent: (String) -> Bool) -> String? {
        let programs = [plist["Program"], (plist["ProgramArguments"] as? [Any])?.first]
            .compactMap { $0 as? String }.filter { $0.hasPrefix("/") }
        guard let label = plist["Label"] as? String, !ProtectedApps.isProtected(label), !programs.isEmpty,
              programs.allSatisfy({ !$0.hasPrefix("/Volumes/") && isAbsent($0) }) else { return nil }
        return label
    }

    /// Gone, as opposed to unreadable.
    static func isAbsent(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) != 0 && errno == ENOENT
    }

    // MARK: Simulators and downloads

    /// The devices `simctl` says it can't run any more: folder name and what to call it.
    static func unavailableSimulators(_ data: Data) -> [String: String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let runtimes = root["devices"] as? [String: [[String: Any]]] else { return [:] }
        var found: [String: String] = [:]
        for (runtime, devices) in runtimes {
            // "com.apple.CoreSimulator.SimRuntime.iOS-17-2"
            let system = (runtime.split(separator: ".").last ?? "").split(separator: "-", maxSplits: 1)
                .enumerated().map { $0 == 0 ? String($1) : $1.replacingOccurrences(of: "-", with: ".") }.joined(separator: " ")
            for device in devices where device["isAvailable"] as? Bool == false {
                guard let udid = device["udid"] as? String, UUID(uuidString: udid) != nil else { continue }
                found[udid] = "\(device["name"] as? String ?? "Simulator") · \(system)"
            }
        }
        return found
    }

    static let downloadAges = [0, 30, 60, 90, 180, 365]

    /// Nothing happened to it for `days`: not added, changed or opened.
    static func isOld(_ dates: [Date?], now: Date, days: Int) -> Bool {
        guard days > 0, let latest = dates.compactMap(\.self).max() else { return false }
        return now.timeIntervalSince(latest) >= Double(days) * 86_400
    }
}
