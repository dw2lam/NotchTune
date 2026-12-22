// Ported from Vorssaint (Sources/Vorssaint/Services/AppUpdates), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

enum AppToolFetch: Equatable, Sendable {
    case data(Data)
    /// 404 or 410: there's nothing there, as opposed to a failure.
    case absent, failed
}

/// The address an app's own updater reads.
struct AppUpdateFeed: Hashable, Sendable {
    /// Sparkle's appcast, or the manifest Electron apps use.
    enum Format: Sendable { case appcast, manifest }
    let url: URL
    let format: Format
}

struct AppRelease: Equatable, Sendable {
    var version = ""
    var displayVersion = ""
    var minimumOS = ""
    var maximumOS = ""
    var minimumInstalled = ""
    var channel = ""
    var hardware = ""
    var platform = ""
    var notes: URL?
    var hasDownload = false
}

/// Reads update metadata only. Installing stays with the app that owns the
/// feed, with its signature and licence checks.
enum AppUpdateFeeds {
    static let byteLimit = 2 * 1_024 * 1_024

    /// Only named public https hosts: an app's Info.plist can't point a
    /// check at this Mac, the local network or a file.
    static func publicURL(_ value: String) -> URL? {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), host.contains("."),
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              !host.contains(":"), host.contains(where: \.isLetter),
              host.split(separator: ".").allSatisfy({ $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } })
        else { return nil }
        return url
    }

    static func feed(info: [String: Any], configuration: String?) -> AppUpdateFeed? {
        if let value = info["SUFeedURL"] as? String, let url = publicURL(value) {
            return AppUpdateFeed(url: url, format: .appcast)
        }
        // Electron's app-update.yml. A private or token-protected feed is left alone.
        guard let configuration, configuration.utf8.count <= 64 * 1_024, let fields = scalars(configuration),
              fields["channel"] == nil || fields["channel"] == "latest",
              fields["private"] != "true", fields["token"] == nil, fields["requestHeaders"] == nil else { return nil }
        switch fields["provider"] {
        case "generic":
            guard let base = fields["url"].flatMap(publicURL), base.query == nil else { return nil }
            return AppUpdateFeed(url: base.appendingPathComponent("latest-mac.yml"), format: .manifest)
        case "github":
            guard fields["host"] == nil || fields["host"] == "github.com",
                  let owner = fields["owner"], let repo = fields["repo"],
                  [owner, repo].allSatisfy({ value in
                      !value.isEmpty && value != "." && value != ".."
                          && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
                  }),
                  let url = publicURL("https://github.com/\(owner)/\(repo)/releases/latest/download/latest-mac.yml")
            else { return nil }
            return AppUpdateFeed(url: url, format: .manifest)
        default: return nil
        }
    }

    /// The flat `key: value` lines of a manifest. Nested settings, tags and
    /// aliases are never read.
    static func scalars(_ text: String) -> [String: String]? {
        var fields: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let first = line.first, !first.isWhitespace, first != "#", let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
            guard fields[key] == nil else { return nil }
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\"") {
                guard let decoded = try? JSONDecoder().decode(String.self, from: Data(value.utf8)) else { return nil }
                value = decoded
            } else if value.hasPrefix("'") {
                guard value.count >= 2, value.hasSuffix("'") else { return nil }
                value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            } else {
                if let comment = value.range(of: " #") { value = String(value[..<comment.lowerBound]) }
                if let first = value.first, "&*!{|>[".contains(first) { continue }
            }
            fields[key] = value
        }
        return fields
    }

    static func releases(_ data: Data, format: AppUpdateFeed.Format) -> [AppRelease]? {
        guard data.count <= byteLimit else { return nil }
        switch format {
        case .appcast:
            let reader = AppcastReader()
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.delegate = reader
            guard parser.parse(), reader.isFeed, !reader.releases.isEmpty else { return nil }
            return reader.releases
        case .manifest:
            guard let text = String(data: data, encoding: .utf8), let fields = scalars(text), let version = fields["version"],
                  fields["files"] != nil || fields["path"] != nil else { return nil }
            return [AppRelease(version: version, displayVersion: version, minimumOS: fields["minimumSystemVersion"] ?? "", hasDownload: true)]
        }
    }

    /// This Mac, as feeds describe their requirements.
    struct Machine: Sendable {
        var macOS: String
        /// Electron manifests name the Darwin version instead.
        var darwin: String
        var architecture: String

        static var current: Machine {
            let os = ProcessInfo.processInfo.operatingSystemVersion
            var names = utsname()
            uname(&names)
            let darwin = withUnsafeBytes(of: &names.release) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            #if arch(arm64)
            let architecture = "arm64"
            #else
            let architecture = "x86_64"
            #endif
            return Machine(macOS: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", darwin: darwin, architecture: architecture)
        }
    }

    /// The newest stable release this Mac can run that's newer than the
    /// installed app.
    static func update(for app: InstalledApp, in releases: [AppRelease], format: AppUpdateFeed.Format, machine: Machine) -> AppUpdateItem? {
        // Sparkle compares builds; the display version is only for people.
        let installed = format == .appcast && !app.build.isEmpty ? app.build : app.version
        guard isStable(installed) else { return nil }
        let system = format == .manifest ? machine.darwin : machine.macOS
        let latest = releases.filter { release in
            let shown = release.displayVersion.isEmpty ? release.version : release.displayVersion
            return release.hasDownload && release.channel.isEmpty && isStable(release.version) && isStable(shown)
                && ["", "macos"].contains(release.platform) && ["", machine.architecture].contains(release.hardware)
                && (release.minimumOS.isEmpty || AppVersion.compare(system, release.minimumOS) != .orderedAscending)
                && (release.maximumOS.isEmpty || AppVersion.compare(system, release.maximumOS) != .orderedDescending)
                && (release.minimumInstalled.isEmpty || AppVersion.compare(installed, release.minimumInstalled) != .orderedAscending)
                && AppVersion.isNewer(release.version, than: installed)
        }.max { AppVersion.compare($0.version, $1.version) == .orderedAscending }
        guard let latest else { return nil }
        let shown = latest.displayVersion.isEmpty ? latest.version : latest.displayVersion
        let isSame = AppVersion.compare(shown, app.version) == .orderedSame
        return AppUpdateItem(
            source: .feed, name: app.name, bundleID: app.bundleID, path: app.path,
            installed: isSame ? "\(app.version) (\(installed))" : app.version,
            latest: isSame ? "\(shown) (\(latest.version))" : shown, notes: latest.notes
        )
    }

    private static func isStable(_ value: String) -> Bool {
        value.first?.isNumber == true && value.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") }
    }
}

private final class AppcastReader: NSObject, XMLParserDelegate {
    var releases: [AppRelease] = []
    var isFeed = false
    private var path: [String] = []
    private var item: AppRelease?
    private var text = ""
    private var pageLink: URL?
    private static let sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    private static let fields: Set<String> = [
        "version", "shortVersionString", "minimumSystemVersion", "maximumSystemVersion", "minimumUpdateVersion",
        "channel", "hardwareRequirements", "link", "releaseNotesLink", "fullReleaseNotesLink",
    ]

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        path.append(element)
        guard path.count <= 32, releases.count < 4_096 else { return parser.abortParsing() }
        if path == ["rss", "channel"] { isFeed = true }
        if path == ["rss", "channel", "item"] { (item, pageLink) = (AppRelease(), nil) }
        text = ""
        guard path == ["rss", "channel", "item", "enclosure"] else { return }
        func attribute(_ key: String) -> String? {
            attributes["sparkle:\(key)"] ?? attributes.first { $0.key.hasSuffix(":\(key)") }?.value
        }
        item?.platform = attribute("os") ?? ""
        guard attribute("deltaFrom") == nil, ["macos", nil].contains(attribute("os")),
              let url = attributes["url"], AppUpdateFeeds.publicURL(url) != nil else { return }
        item?.hasDownload = true
        if item?.version.isEmpty == true, let version = attribute("version") { item?.version = version }
        if item?.displayVersion.isEmpty == true, let shown = attribute("shortVersionString") { item?.displayVersion = shown }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard path.count == 4, let field = path.last, Self.fields.contains(field) else { return }
        guard text.utf8.count + string.utf8.count <= 64 * 1_024 else { return parser.abortParsing() }
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let value = String(data: CDATABlock, encoding: .utf8) { self.parser(parser, foundCharacters: value) }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.count == 4, item != nil {
            if namespaceURI == Self.sparkle {
                switch element {
                case "version": item?.version = value
                case "shortVersionString": item?.displayVersion = value
                case "minimumSystemVersion": item?.minimumOS = value
                case "maximumSystemVersion": item?.maximumOS = value
                case "minimumUpdateVersion": item?.minimumInstalled = value
                case "channel": item?.channel = value
                case "hardwareRequirements": item?.hardware = value
                case "releaseNotesLink": item?.notes = AppUpdateFeeds.publicURL(value) ?? item?.notes
                case "fullReleaseNotesLink": if item?.notes == nil { item?.notes = AppUpdateFeeds.publicURL(value) }
                default: break
                }
            } else if element == "link", let url = AppUpdateFeeds.publicURL(value) {
                // An informational item: no download, only a page.
                item?.hasDownload = true
                pageLink = url
            }
        }
        if path == ["rss", "channel", "item"], var item {
            if item.notes == nil { item.notes = pageLink }
            if !item.version.isEmpty { releases.append(item) }
            self.item = nil
        }
        path.removeLast()
        text = ""
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { parser.abortParsing() }
    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        parser.abortParsing()
    }
}

/// One short-lived request with no cookies, credentials or cache. Every
/// redirect must be another public https address, and the body is capped.
final class AppToolFeedLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // Touched only on the session's own serial queue.
    private var data = Data()
    private var accepted = false
    private var redirects = 0
    private var result = AppToolFetch.failed
    private var continuation: CheckedContinuation<AppToolFetch, Never>?

    static func load(_ url: URL) async -> AppToolFetch {
        guard AppUpdateFeeds.publicURL(url.absoluteString) != nil, !Task.isCancelled else { return .failed }
        let loader = AppToolFeedLoader()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return await withCheckedContinuation { continuation in
            loader.continuation = continuation
            let session = URLSession(configuration: configuration, delegate: loader, delegateQueue: nil)
            session.dataTask(with: url).resume()
            session.finishTasksAndInvalidate()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 || status == 410 { result = .absent }
        accepted = (200..<300).contains(status) && response.expectedContentLength <= Int64(AppUpdateFeeds.byteLimit)
        completionHandler(accepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard accepted, chunk.count <= AppUpdateFeeds.byteLimit - data.count else {
            accepted = false
            return dataTask.cancel()
        }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 5, let url = request.url, AppUpdateFeeds.publicURL(url.absoluteString) != nil else {
            return completionHandler(nil)
        }
        completionHandler(URLRequest(url: url))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        continuation?.resume(returning: error == nil && accepted ? .data(data) : result)
        continuation = nil
    }
}

// MARK: - Versions

enum AppVersion {
    /// Cask versions carry a revision after a comma ("3.5.262,260717d");
    /// only the part before it lines up with what an app reports.
    static func core(_ version: String) -> String {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first?.lowercased() == "v", text.dropFirst().first?.isNumber == true { text.removeFirst() }
        return text.firstIndex(of: ",").map { String(text[..<$0]) } ?? text
    }

    /// "latest" is no number, so it can never be called an update.
    static func isComparable(_ version: String) -> Bool { core(version).contains(where: \.isNumber) }

    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        compare(core(candidate), core(installed)) == .orderedDescending
    }

    /// Part by part, numbers as numbers: 130 beats 129, 1.2 equals 1.2.0,
    /// and 5 beats 5beta.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let split = { (text: String) in text.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let left = split(lhs), right = split(rhs)
        for index in 0..<max(left.count, right.count) {
            let result = comparePart(index < left.count ? left[index] : "", index < right.count ? right[index] : "")
            if result != .orderedSame { return result }
        }
        return .orderedSame
    }

    private static func comparePart(_ lhs: String, _ rhs: String) -> ComparisonResult {
        // A missing part counts as zero.
        if lhs.isEmpty { return !rhs.isEmpty && rhs.allSatisfy { $0 == "0" } ? .orderedSame : .orderedAscending }
        if rhs.isEmpty { return lhs.allSatisfy { $0 == "0" } ? .orderedSame : .orderedDescending }
        let left = lhs.lowercased(), right = rhs.lowercased()
        if left == right { return .orderedSame }
        // The number in front decides first, so "9a" never beats "10".
        let leftNumber = String(left.prefix(while: \.isNumber)), rightNumber = String(right.prefix(while: \.isNumber))
        if leftNumber.isEmpty != rightNumber.isEmpty { return leftNumber.isEmpty ? .orderedAscending : .orderedDescending }
        if !leftNumber.isEmpty {
            let numbers = compareDigits(leftNumber, rightNumber)
            if numbers != .orderedSame { return numbers }
            let isLeftBare = leftNumber.count == left.count, isRightBare = rightNumber.count == right.count
            if isLeftBare, isRightBare { return .orderedSame }
            if isLeftBare != isRightBare { return isLeftBare ? .orderedDescending : .orderedAscending }
        }
        // "beta10" after "beta9".
        return left.compare(right, options: .numeric)
    }

    /// As text without leading zeros, so no length overflows.
    private static func compareDigits(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = lhs.drop { $0 == "0" }, right = rhs.drop { $0 == "0" }
        if left.count != right.count { return left.count < right.count ? .orderedAscending : .orderedDescending }
        return left == right ? .orderedSame : left < right ? .orderedAscending : .orderedDescending
    }
}

// MARK: - App Store

/// Apple's public lookup, the only place an App Store app's identifier goes.
enum AppStoreLookup {
    struct Entry: Equatable, Sendable {
        let bundleID: String
        let version: String
        let minimumOS: String?
        let page: URL?
    }

    static let batchSize = 20

    /// By store number: describes the Mac build even of a universal app.
    static func url(storeIDs: [String], country: String?) -> URL? {
        guard !storeIDs.isEmpty, storeIDs.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        var parts = URLComponents(string: "https://uclient-api.itunes.apple.com/WebObjects/MZStorePlatform.woa/wa/lookup")
        parts?.queryItems = [
            URLQueryItem(name: "id", value: storeIDs.joined(separator: ",")), URLQueryItem(name: "version", value: "2"),
            URLQueryItem(name: "p", value: "mdm-lockup"), URLQueryItem(name: "caller", value: "MDM"),
            URLQueryItem(name: "platform", value: "macappstore"),
        ] + (country.map { [URLQueryItem(name: "cc", value: $0)] } ?? [])
        return parts?.url
    }

    static func url(bundleIDs: [String], country: String?) -> URL? {
        guard !bundleIDs.isEmpty else { return nil }
        var parts = URLComponents(string: "https://itunes.apple.com/lookup")
        parts?.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleIDs.joined(separator: ",")), URLQueryItem(name: "entity", value: "macSoftware"),
        ] + (country.map { [URLQueryItem(name: "country", value: $0)] } ?? [])
        return parts?.url
    }

    static func parse(_ data: Data) -> [String: Entry] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var entries: [String: Entry] = [:]
        for result in root["results"] as? [[String: Any]] ?? [] {
            // A bundle lookup can answer with the iPhone app of the same name.
            guard result["kind"] as? String == "mac-software", let bundleID = result["bundleId"] as? String,
                  let version = result["version"] as? String, !version.isEmpty else { continue }
            entries[bundleID] = Entry(bundleID: bundleID, version: version, minimumOS: result["minimumOsVersion"] as? String,
                                      page: (result["trackViewUrl"] as? String).flatMap(AppUpdateFeeds.publicURL))
        }
        for result in (root["results"] as? [String: [String: Any]] ?? [:]).values {
            guard (result["deviceFamilies"] as? [String])?.contains("mac") == true, let bundleID = result["bundleId"] as? String else { continue }
            let versions = (result["offers"] as? [[String: Any]] ?? []).compactMap { offer -> String? in
                guard (offer["assets"] as? [[String: Any]])?.contains(where: { $0["flavor"] as? String == "macSoftware" }) == true
                else { return nil }
                return (offer["version"] as? [String: Any])?["display"] as? String
            }
            guard let version = versions.max(by: { AppVersion.compare($0, $1) == .orderedAscending }), !version.isEmpty else { continue }
            entries[bundleID] = Entry(bundleID: bundleID, version: version, minimumOS: result["minimumOSVersion"] as? String,
                                      page: (result["url"] as? String).flatMap(AppUpdateFeeds.publicURL))
        }
        return entries
    }

    static func update(for app: InstalledApp, entry: Entry, macOS: String) -> AppUpdateItem? {
        if let minimum = entry.minimumOS, AppVersion.compare(macOS, minimum) == .orderedAscending { return nil }
        guard AppVersion.isNewer(entry.version, than: app.version) else { return nil }
        return AppUpdateItem(source: .appStore, name: app.name, bundleID: app.bundleID, path: app.path,
                             installed: app.version, latest: entry.version, notes: entry.page)
    }
}
