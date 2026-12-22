// Ported from Vorssaint (Sources/Vorssaint/Services/CommandBar/CommandBarSystemSettings.swift and
// CommandBarSystemSettingsSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// The pages of System Settings, read from the extensions macOS ships them
/// as, so a new page in a new macOS appears on its own.
enum SystemSettingsPages {
    struct Page: Equatable, Sendable {
        let bundleID: String
        let name: String
        let keywords: String

        var url: String { "x-apple.systempreferences:\(bundleID)" }
    }

    static let extensionsFolder = "/System/Library/ExtensionKit/Extensions"

    /// Enough of a page's own search words to find "resolution" under
    /// Displays, and still a small index.
    static let keywordLimit = 100

    /// A few dozen small files; off the main thread, once per start.
    static func scan(folder: String = extensionsFolder) -> [Page] {
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        let contents = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var pages: [Page] = []
        var seen = Set<String>()
        for url in contents where url.pathExtension == "appex" {
            if Task.isCancelled { return [] }
            // The bundle, not the raw plist: macOS resolves display names the
            // file itself doesn't carry.
            guard let bundle = Bundle(url: url), let info = bundle.infoDictionary, isPage(info),
                  let id = bundle.bundleIdentifier, seen.insert(id).inserted
            else { continue }
            let names = [
                bundle.localizedInfoDictionary?["CFBundleDisplayName"], info["CFBundleDisplayName"], info["CFBundleName"],
            ].compactMap { $0 as? String }
            let name = names.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                ?? url.deletingPathExtension().lastPathComponent
            pages.append(Page(bundleID: id, name: name, keywords: searchWords(in: url)))
        }
        return pages.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The folder holds every kind of extension. A page carries the Settings
    /// attributes and says it opens from its address, the only way in.
    static func isPage(_ info: [String: Any]) -> Bool {
        let attributes = info["EXAppExtensionAttributes"] as? [String: Any]
        let settings = attributes?["SettingsExtensionAttributes"] as? [String: Any]
        return settings?["allowsXAppleSystemPreferencesURLScheme"] as? Bool == true
    }

    private static func searchWords(in bundle: URL) -> String {
        let folder = bundle.appendingPathComponent("Contents/Resources/en.lproj", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "searchTerms" {
            if let terms = NSDictionary(contentsOf: file) as? [String: Any] { return keywords(terms) }
        }
        return ""
    }

    /// The section titles and index words of a page's search file, every
    /// group in name order.
    static func keywords(_ terms: [String: Any], limit: Int = keywordLimit) -> String {
        var seen = Set<String>()
        var words: [String] = []
        for key in terms.keys.sorted() {
            guard let group = terms[key] as? [String: Any],
                  let strings = group["localizableStrings"] as? [[String: Any]] else { continue }
            for entry in strings {
                let title = entry["title"] as? String ?? "", index = entry["index"] as? String ?? ""
                for word in [title] + index.split(separator: ",").map(String.init) {
                    let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !word.isEmpty, word.count <= 40, seen.insert(word.lowercased()).inserted else { continue }
                    words.append(word)
                    if words.count >= limit { return words.joined(separator: " ") }
                }
            }
        }
        return words.joined(separator: " ")
    }
}
