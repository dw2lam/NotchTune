import Foundation

/// A kind of result the bar can offer. Raw values are saved, so they never
/// change.
enum CommandBarSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case actions, apps, windows, notch, macSettings, saved, files, calculator, emoji, web

    var id: String { rawValue }

    var title: String {
        switch self {
        case .actions: "Tools"
        case .apps: "Apps"
        case .windows: "Open windows"
        case .notch: "Notch tabs and settings"
        case .macSettings: "System Settings"
        case .saved: "Your shortcuts"
        case .files: "Files"
        case .calculator: "Calculator and conversions"
        case .emoji: "Emoji"
        case .web: "Web search"
        }
    }

    var detail: String {
        switch self {
        case .actions: "Everything your other features can do, like locking the screen or a new timer."
        case .apps: "Apps in your Applications folders."
        case .windows: "Jump to a window by its title. Needs \(PermissionKind.accessibility.title)."
        case .notch: "Open a notch tab or a page of these settings."
        case .macSettings: "Pages of System Settings, like Displays."
        case .saved: "The links, folders and scripts you add below."
        case .files: "Files by name, from the index macOS already keeps."
        case .calculator: "Math, units, dates and time zones. Nothing leaves your Mac."
        case .emoji: "Start with a colon, like :fire."
        case .web: "Offered last. Opens your browser."
        }
    }

    /// Where a source stands among equally good matches.
    var rankBoost: Int {
        switch self {
        case .saved: 60
        case .apps: 50
        case .actions: 40
        case .windows: 20
        case .notch: 10
        case .macSettings: 0
        case .files: -20
        case .calculator, .emoji, .web: 0
        }
    }

    /// Whether choosing a row teaches the bar anything. A window or an
    /// answer is a different one next time.
    var remembersUse: Bool {
        switch self {
        case .windows, .calculator, .web: false
        default: true
        }
    }
}

/// What a row does. Data rather than a closure, so rows can be built and
/// ranked off the main thread.
enum CommandBarAction: Equatable, Sendable {
    case open(path: String)
    case openURL(String)
    case tile(id: String)
    case notchTab(IslandTab)
    case settings(SettingsTab)
    case window(pid: Int32, title: String, index: Int)
    case copy(String)
    case emoji(String)
    /// A saved search with nothing typed after its name yet.
    case complete(String)
    case script(path: String, argument: String)
}

enum CommandBarIcon: Equatable, Sendable {
    /// The app's own icon.
    case app(path: String)
    /// The Finder's icon for a kind of file, without touching the file.
    case fileType(String, isFolder: Bool)
    case symbol(String)
    case text(String)
}

struct CommandBarItem: Identifiable, Equatable, Sendable {
    let id: String
    let source: CommandBarSource
    let title: String
    var subtitle = ""
    let icon: CommandBarIcon
    var keywords = ""
    let action: CommandBarAction
    /// Asks before running, because it loses something.
    var confirmation: String?

    /// The file ⌘Return shows in Finder.
    var revealPath: String? {
        if case let .open(path) = action { path } else { nil }
    }

    /// What ⌘C copies.
    var copyText: String? {
        switch action {
        case let .open(path): path
        case let .openURL(url): url
        case let .copy(text), let .emoji(text): text
        default: nil
        }
    }
}

/// A row ready to be ranked.
struct CommandBarEntry: Sendable {
    let item: CommandBarItem
    let text: CommandBarText

    init(_ item: CommandBarItem, alias: String = "") {
        self.item = item
        text = CommandBarText(title: item.title, keywords: item.keywords, alias: alias)
    }
}

enum CommandBarRanker {
    struct Ranked: Sendable {
        let item: CommandBarItem
        let match: CommandBarMatch
    }

    /// The best `limit` rows for `query`, best first. Rows that match equally
    /// well keep the order they came in.
    static func rank(
        _ sections: [[CommandBarEntry]], query: String, usage: [String: CommandBarUse] = [:],
        now: Double = 0, limit: Int
    ) -> [Ranked] {
        let query = CommandBarQuery(query)
        guard !query.isEmpty, limit > 0 else { return [] }
        var found: [Ranked] = []
        for section in sections {
            if Task.isCancelled { return [] }
            for entry in section {
                guard var match = CommandBarSearch.match(entry.text, query) else { continue }
                match.score += entry.item.source.rankBoost
                if !usage.isEmpty { match.score += CommandBarUsage.boost(for: usage[entry.item.id], now: now) }
                found.append(Ranked(item: entry.item, match: match))
            }
        }
        // Typos and scattered letters only help when nothing really matched.
        if found.contains(where: { $0.match.tier >= 3 }) {
            found.removeAll { $0.match.tier == 1 && $0.match.score < 40 * query.tokens.count }
        }
        let order = found.indices.sorted {
            found[$0].match == found[$1].match ? $0 < $1 : found[$0].match > found[$1].match
        }
        return order.prefix(limit).map { found[$0] }
    }

    /// What an empty field offers: what the user runs, best habit first.
    static func suggestions(
        _ sections: [[CommandBarEntry]], usage: [String: CommandBarUse], now: Double, limit: Int
    ) -> [CommandBarItem] {
        var used: [(item: CommandBarItem, boost: Int)] = []
        for section in sections {
            for entry in section {
                guard let use = usage[entry.item.id] else { continue }
                used.append((entry.item, CommandBarUsage.boost(for: use, now: now)))
            }
        }
        used.sort { $0.boost == $1.boost ? $0.item.title < $1.item.title : $0.boost > $1.boost }
        return used.prefix(limit).map(\.item)
    }
}
