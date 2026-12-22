// Ported from Vorssaint (Sources/Vorssaint/Core/URLCleaning.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation
import UniformTypeIdentifiers

/// Takes tracking parameters out of a link, and nothing else: what stays is
/// kept byte for byte.
enum LinkCleaning {
    private static let everywhere: Set<String> = [
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content",
        "utm_id", "utm_name", "utm_reader", "utm_viz_id", "utm_pubreferrer",
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "gad_source", "gad_campaignid", "srsltid",
        "msclkid", "yclid", "mc_cid", "mc_eid", "igshid", "twclid", "ttclid", "li_fat_id", "epik",
        "mkt_tok", "_hsenc", "_hsmi", "__twitter_impression", "vero_id", "oly_enc_id", "oly_anon_id",
        "fb_action_ids", "fb_action_types", "fb_source", "mibextid",
    ]

    private static let amazon: Set<String> = [
        "pf_rd_i", "pf_rd_m", "pf_rd_p", "pf_rd_r", "pf_rd_s", "pf_rd_t", "pd_rd_i", "pd_rd_r", "pd_rd_w",
        "pd_rd_wg", "content-id", "ref_", "qid", "crid", "sprefix", "dib", "dib_tag",
    ]

    /// Trackers only one site uses: `t` is a tracker on X but the playback
    /// position on YouTube. Keys match the host and its subdomains.
    private static let perSite: [String: Set<String>] = [
        "youtube.com": ["si", "pp", "feature", "kw"],
        "youtu.be": ["si", "pp", "feature", "kw"],
        "twitter.com": ["s", "t", "cn", "src", "refsrc", "ref_src", "ref_url"],
        "x.com": ["s", "t", "cn", "src", "refsrc", "ref_src", "ref_url"],
        "instagram.com": ["igsh"],
        "spotify.com": ["si"],
        "linkedin.com": ["trk", "trackingid", "lipi", "refid", "rcm"],
        "google.com": ["ved", "ei", "sca_esv", "sxsrf", "gs_lcp", "gs_lp", "gs_lcrp"],
        "amazon.com": amazon, "amazon.ca": amazon, "amazon.co.uk": amazon, "amazon.de": amazon,
        "amazon.fr": amazon, "amazon.co.jp": amazon, "amazon.com.au": amazon,
        // `$` names arrive as `%24…`; names are decoded before matching.
        "reddit.com": [
            "correlation_id", "ref_campaign", "ref_source", "rdt", "share_id",
            "_branch_match_id", "$deep_link", "$3p", "$original_url",
        ],
        "tiktok.com": [
            "u_code", "preview_pb", "_d", "_t", "_r", "timestamp", "user_id",
            "share_app_name", "share_iid",
        ],
        "bilibili.com": [
            "spm_id_from", "from_spmid", "from_source", "share_source", "share_from",
            "share_medium", "share_plat", "share_tag", "share_session_id", "msource",
            "refer_from", "seid", "unique_k", "vd_source", "plat_id", "buvid", "bbid",
            "up_id", "is_story_h5", "timestamp", "ts", "visit_id", "session_id",
            "broadcast_type", "is_room_feed",
        ],
        "xiaohongshu.com": [
            "xhsshare", "author_share", "xsec_source", "share_from_user_hidden",
            "shareredid", "share_id", "exsource", "app_version", "app_platform",
            "apptime", "appuid",
        ],
    ]

    struct Result: Equatable, Sendable {
        let url: String
        /// The names taken out, in the order the link had them.
        let removed: [String]
    }

    /// What the user changed about the tables above, as a difference: names
    /// a later version adds still reach them.
    struct Rules: Equatable, Sendable {
        /// Keyed by site; `allSites` for names removed everywhere.
        var added: [String: Set<String>] = [:]
        var disabled: [String: Set<String>] = [:]

        init(added: [String: Set<String>] = [:], disabled: [String: Set<String>] = [:]) {
            self.added = added
            self.disabled = disabled
        }

        /// Reads `site|name` tokens.
        init(added: String?, disabled: String?) {
            self.added = LinkCleaning.tokens(from: added)
            self.disabled = LinkCleaning.tokens(from: disabled)
        }

        mutating func add(_ name: String, to site: String) {
            added[site, default: []].insert(name)
            disabled[site]?.remove(name)
            tidy()
        }

        /// Forgets a name the user added.
        mutating func remove(_ name: String, from site: String) {
            added[site]?.remove(name)
            disabled[site]?.remove(name)
            tidy()
        }

        mutating func setEnabled(_ name: String, on site: String, _ isEnabled: Bool) {
            if isEnabled { disabled[site]?.remove(name) } else { disabled[site, default: []].insert(name) }
            tidy()
        }

        private mutating func tidy() {
            added = added.filter { !$0.value.isEmpty }
            disabled = disabled.filter { !$0.value.isEmpty }
        }
    }

    struct Group: Identifiable, Equatable {
        struct Name: Identifiable, Equatable {
            let name: String
            let isBuiltIn: Bool
            let isEnabled: Bool
            var id: String { name }
        }

        let site: String
        let names: [Name]
        var id: String { site }
    }

    static let allSites = ""
    /// One row for every `utm_` name: they're matched by prefix.
    static let anyUTM = "utm_*"

    // MARK: Cleaning

    /// Nil when `text` isn't exactly one web link.
    static func clean(_ text: String, rules: Rules = Rules()) -> Result? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace),
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.url != nil
        else { return nil }

        // URLComponents would re-encode what it's asked to keep, so the
        // original text is cut instead, by scalars: a combining mark can't
        // hide a `&` or `#`.
        let scalars = trimmed.unicodeScalars
        let fragmentStart = scalars.firstIndex(of: "#") ?? scalars.endIndex
        guard let queryStart = scalars[..<fragmentStart].firstIndex(of: "?") else {
            return Result(url: trimmed, removed: [])
        }
        let query = scalars[scalars.index(after: queryStart)..<fragmentStart]
        let isTracker = matcher(for: host, rules: rules)
        var removed: [String] = []
        let kept = query.split(separator: "&", omittingEmptySubsequences: false).filter { pair in
            let name = decodedName(of: pair)
            guard isTracker(name) else { return true }
            if !removed.contains(name) { removed.append(name) }
            return false
        }
        guard !removed.isEmpty else { return Result(url: trimmed, removed: []) }
        let url = String(scalars[..<queryStart])
            + (kept.isEmpty ? "" : "?" + kept.map { String($0) }.joined(separator: "&"))
            + String(scalars[fragmentStart...])
        return Result(url: url, removed: removed)
    }

    /// A tracker spelled `%75tm_source` is still `utm_source`.
    private static func decodedName(of pair: String.UnicodeScalarView.SubSequence) -> String {
        let raw = String(pair.prefix { $0 != "=" })
        guard raw.contains("%") else { return raw }
        return raw.removingPercentEncoding ?? raw
    }

    private static func matcher(for host: String, rules: Rules) -> (String) -> Bool {
        let off = rules.disabled[allSites] ?? []
        var names = everywhere.filter { !$0.hasPrefix("utm_") }
            .union(rules.added[allSites] ?? []).subtracting(off)
        for site in sites(matching: host, rules: rules) {
            names.formUnion((perSite[site] ?? []).union(rules.added[site] ?? []).subtracting(rules.disabled[site] ?? []))
        }
        let matchesUTM = !off.contains(anyUTM)
        return { name in
            let name = name.lowercased()
            return names.contains(name) || (matchesUTM && name.hasPrefix("utm_"))
        }
    }

    private static func sites(matching host: String, rules: Rules) -> [String] {
        let host = host.lowercased()
        return Set(perSite.keys).union(rules.added.keys)
            .filter { !$0.isEmpty && (host == $0 || host.hasSuffix("." + $0)) }
    }

    // MARK: Editing the rules

    /// Everywhere first, then every site by name.
    static func groups(_ rules: Rules) -> [Group] {
        let everywhereNames = [anyUTM] + everywhere.filter { !$0.hasPrefix("utm_") }.sorted()
        let sites = Set(perSite.keys).union(rules.added.keys).subtracting([allSites]).sorted()
        return [group(allSites, builtIn: everywhereNames, rules: rules)]
            + sites.map { group($0, builtIn: (perSite[$0] ?? []).sorted(), rules: rules) }
    }

    private static func group(_ site: String, builtIn: [String], rules: Rules) -> Group {
        let off = rules.disabled[site] ?? []
        let added = (rules.added[site] ?? []).subtracting(builtIn).sorted()
        return Group(
            site: site,
            names: builtIn.map { .init(name: $0, isBuiltIn: true, isEnabled: !off.contains($0)) }
                + added.map { .init(name: $0, isBuiltIn: false, isEnabled: !off.contains($0)) }
        )
    }

    static func tokens(from stored: String?) -> [String: Set<String>] {
        var map: [String: Set<String>] = [:]
        for token in (stored ?? "").split(whereSeparator: { $0 == "," || $0.isNewline }) {
            let parts = token.trimmingCharacters(in: .whitespaces)
                .split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[1].isEmpty else { continue }
            map[parts[0].lowercased(), default: []].insert(parts[1].lowercased())
        }
        return map
    }

    static func stored(_ map: [String: Set<String>]) -> String {
        map.keys.sorted().flatMap { site in map[site]!.sorted().map { "\(site)|\($0)" } }.joined(separator: ",")
    }

    /// The host of whatever was typed (a host, `www.` or a whole link); nil
    /// if there isn't one.
    static func siteKey(from text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let scheme = value.range(of: "://") { value = String(value[scheme.upperBound...]) }
        if let end = value.firstIndex(where: { "/?#".contains($0) }) { value = String(value[..<end]) }
        if let login = value.lastIndex(of: "@") { value = String(value[value.index(after: login)...]) }
        // Colons inside a bracketed IPv6 host belong to the address.
        let portStart = value.hasPrefix("[") ? value.firstIndex(of: "]") ?? value.endIndex : value.startIndex
        if let port = value[portStart...].firstIndex(of: ":") { value = String(value[..<port]) }
        if value.hasPrefix("www.") { value = String(value.dropFirst(4)) }
        guard value.contains("."), !value.hasPrefix("."), !value.hasSuffix("."),
              value.allSatisfy({ !$0.isWhitespace && $0 != "|" && $0 != "," })
        else { return nil }
        return value
    }

    /// One query parameter's name; nil if it couldn't be one.
    static func parameterName(from text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty, value.allSatisfy({ !$0.isWhitespace && !"|,&=?#".contains($0) }) else { return nil }
        return value
    }

    // MARK: The clipboard

    /// Whether a link can be replaced without losing anything copied with
    /// it. A picture, a file or a document is content of its own, and the
    /// link beside it only a fallback.
    static func canRewrite(types: [String]) -> Bool {
        !types.isEmpty && !PasteboardMark.isPrivate(types) && types.allSatisfy { name in
            if plainTypes.contains(name) { return true }
            if fileTypes.contains(name) { return false }
            // Unknown to macOS: an app's private note about the copy.
            guard let type = UTType(name), type.isDeclared else { return true }
            if type.conforms(to: .fileURL) { return false }
            return type.conforms(to: .text) || type.conforms(to: .url)
                || type.conforms(to: .rtfd) || type.conforms(to: .flatRTFD)
        }
    }

    private static let plainTypes: Set<String> = [
        "public.utf8-plain-text", "public.url", "public.url-name", "NSStringPboardType", "NSURLPboardType",
        "com.apple.linkpresentation.metadata",
    ]
    private static let fileTypes: Set<String> = [
        "NSFilenamesPboardType", "com.apple.NSFilePromiseItemMetaData", "Apple files promise pasteboard type",
    ]

    /// The same HTML with the link swapped, keeping its title. Nil when the
    /// link isn't in it: then it says something else, and stays.
    static func replacing(_ link: String, with cleaned: String, inHTML html: String) -> String? {
        let escaped = link.replacingOccurrences(of: "&", with: "&amp;")
        let escapedCleaned = cleaned.replacingOccurrences(of: "&", with: "&amp;")
        let result = html
            .replacingOccurrences(of: escaped, with: escapedCleaned)
            .replacingOccurrences(of: link, with: cleaned)
        return result == html ? nil : result
    }
}
