import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

/// Something the search in the open notch can find.
enum NotchSearchItem: Identifiable {
    /// Something a feature does.
    case action(ToolTile)
    case tab(IslandTab)
    /// A feature or a Vitals widget, on or off.
    case part(NotchLibraryItem)
    /// A setting that isn't a feature.
    case setting(SettingsSearch.Entry)

    /// Saved with how often it ran, so it never changes.
    var id: String {
        switch self {
        case let .action(tile): "action.\(tile.id)"
        case let .tab(tab): "tab.\(tab.rawValue)"
        case let .part(item): item.id
        case let .setting(entry): "setting.\(entry.id)"
        }
    }
}

/// The search in the open notch (⌘K): it finds whatever a feature does, every
/// feature, tab, widget and setting, and runs it, opens it, or turns it on
/// or off.
@MainActor
@Observable
final class NotchSearch {
    @ObservationIgnored private weak var model: AppModel?
    /// Turns features and widgets on and off, the way the library does.
    @ObservationIgnored let library: NotchLibrary
    @ObservationIgnored private var entries: [Entry] = []
    @ObservationIgnored private var usage: [String: CommandBarUse]

    private(set) var results: [NotchSearchItem] = []
    /// What Return acts on.
    private(set) var selectedID: String?
    /// The arrows moved it, so the list follows.
    private(set) var keySteps = 0

    var query = "" {
        didSet { if query != oldValue { search() } }
    }

    private struct Entry {
        let item: NotchSearchItem
        let key: TextKey
        /// Between two that match as well.
        let rank: Int
    }

    static let usageKey = "notch.search.usage"
    private static let limit = 40

    // Cache only the text. A tile's action, title and rank can change even
    // while its ID stays the same. Keep at most one catalog per open search.
    private struct TextKey: Hashable {
        let title: String
        let keywords: String
        let summary: String
    }

    private struct IndexedText {
        let text: CommandBarText
        let words: [String]

        init(_ key: TextKey) {
            text = CommandBarText(title: key.title, keywords: key.keywords)
            words = SettingsSearch.words("\(key.title) \(key.keywords) \(key.summary)")
        }
    }

    @ObservationIgnored private var index: [TextKey: IndexedText] = [:]

    init(model: AppModel) {
        self.model = model
        library = NotchLibrary(model: model)
        usage = CommandBarUsage.decode(model.tools.context.defaults.data(forKey: Self.usageKey))
        search()
    }

    // MARK: Finding

    /// What there is to find now: turning a feature on adds what it does.
    private func reload() {
        guard let model else { return }
        let lang = model.lang
        func entry(_ item: NotchSearchItem, _ title: String, _ words: String, summary: String = "", rank: Int) -> Entry {
            Entry(item: item, key: TextKey(title: title, keywords: words, summary: summary), rank: rank)
        }
        // One named as its feature is the feature's own row.
        let actions = model.tools.searchActions.filter { $0.title != $0.feature.title }.map {
            entry(.action($0), $0.title, "\($0.feature.title) \($0.feature.searchWords)", rank: 40)
        }
        let tabs = model.islandListedTabs.map {
            entry(.tab($0), $0.title, "tab \(SettingsTab(islandTab: $0).searchWords)", rank: 30)
        }
        let parts = library.sections.flatMap(\.items).map {
            entry(.part($0), $0.title(lang), $0.searchWords, summary: $0.summary(lang), rank: library.isOn($0) ? 20 : 10)
        }
        let absent = Set(model.islandAbsentTabs.map(SettingsTab.init(islandTab:)))
        let settings = SettingsSearch.entries(lang).filter { setting in
            // A tab's page is behind the tab's own row.
            !absent.contains(setting.page) && !(setting.anchor == nil && setting.page.islandTab != nil && setting.title == setting.page.label(lang))
        }.map { entry(.setting($0), $0.title, "\($0.words) \($0.page.label(lang))", rank: 0) }
        entries = actions + tabs + parts + settings
    }

    private func search() {
        results = found()
        selectedID = results.first?.id
    }

    /// What's found after a feature went on or off: the rows stay where they
    /// are, what it no longer does goes, and what it does now comes last.
    private func refresh() {
        let now = found()
        let current = Dictionary(now.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let before = Set(results.map(\.id))
        results = results.compactMap { current[$0.id] } + now.filter { !before.contains($0.id) }
        if selected == nil { selectedID = results.first?.id }
    }

    private func found() -> [NotchSearchItem] {
        reload()
        let now = Date().timeIntervalSinceReferenceDate
        let typed = CommandBarQuery(query)
        if typed.isEmpty {
            // What's used the most, then one thing from each feature, the
            // tabs, and the rest of what can be done.
            let used = entries.filter { usage[$0.item.id] != nil }
                .sorted { CommandBarUsage.boost(for: usage[$0.item.id], now: now) > CommandBarUsage.boost(for: usage[$1.item.id], now: now) }
                .prefix(5).map(\.item)
            var seen: Set<ToolFeatureID> = []
            var first: [NotchSearchItem] = [], tabs: [NotchSearchItem] = [], others: [NotchSearchItem] = []
            for item in entries.map(\.item) where !used.contains(where: { $0.id == item.id }) {
                switch item {
                case let .action(tile): if seen.insert(tile.feature).inserted { first.append(item) } else { others.append(item) }
                case .tab: tabs.append(item)
                case .part, .setting: break
                }
            }
            return Array((used + first + tabs + others).prefix(Self.limit))
        } else {
            var current = [TextKey: IndexedText](minimumCapacity: entries.count)
            let found = entries.compactMap { entry -> (item: NotchSearchItem, match: CommandBarMatch)? in
                let indexed = index[entry.key] ?? IndexedText(entry.key)
                current[entry.key] = indexed
                guard var match = CommandBarSearch.match(indexed.text, typed) else { return nil }
                match.score += entry.rank + CommandBarUsage.boost(for: usage[entry.item.id], now: now)
                return (entry.item, match)
            }
            index = current
            // Typos only help when nothing really matched.
            let best = found.contains { $0.match.tier >= 2 } ? found.filter { $0.match.tier >= 2 || $0.match.score >= 100 } : found
            let named = best.enumerated()
                .sorted { $0.element.match == $1.element.match ? $0.offset < $1.offset : $0.element.match > $1.element.match }
                .map(\.element.item)
            // Then what's only described so.
            var results = Array(named.prefix(Self.limit))
            guard results.count < Self.limit else { return results }
            let words = SettingsSearch.words(query)
            guard !words.isEmpty else { return results }
            let ids = Set(named.map(\.id))
            for entry in entries {
                guard let indexed = index[entry.key], SettingsSearch.matches(words, indexed.words), !ids.contains(entry.item.id) else { continue }
                results.append(entry.item)
                if results.count == Self.limit { break }
            }
            return results
        }
    }

    // MARK: Moving

    var selected: NotchSearchItem? { results.first { $0.id == selectedID } }

    /// The arrows. It stops at both ends.
    func move(by step: Int) {
        guard let index = results.firstIndex(where: { $0.id == selectedID }) else { return }
        let next = min(max(index + step, 0), results.count - 1)
        guard next != index else { return }
        selectedID = results[next].id
        keySteps += 1
    }

    // MARK: What a row says

    func title(_ item: NotchSearchItem) -> String {
        guard let lang = model?.lang else { return "" }
        return switch item {
        case let .action(tile): tile.title
        case let .tab(tab): tab.title
        case let .part(part): part.title(lang)
        case let .setting(entry): entry.title
        }
    }

    func detail(_ item: NotchSearchItem) -> String {
        guard let lang = model?.lang else { return "" }
        return switch item {
        case let .action(tile): tile.feature.title
        case .tab: "Tab"
        case let .part(part): library.unavailableReason(part) ?? library.missingPermission(part) ?? part.summary(lang)
        case let .setting(entry):
            entry.title == entry.page.label(lang) ? "Settings" : "Settings, \(entry.page.label(lang))"
        }
    }

    func symbol(_ item: NotchSearchItem) -> String {
        switch item {
        case let .action(tile): tile.symbol
        case let .tab(tab): tab.systemImage
        case let .part(part): part.symbol
        case let .setting(entry): entry.page.icon
        }
    }

    /// It's still waiting for the user to allow something.
    func needsAttention(_ item: NotchSearchItem) -> Bool {
        guard case let .part(part) = item else { return false }
        return library.missingPermission(part) != nil
    }

    /// For the rows with a switch; nil for the rest.
    func isOn(_ item: NotchSearchItem) -> Bool? {
        guard case let .part(part) = item, library.unavailableReason(part) == nil else { return nil }
        return library.isOn(part)
    }

    /// Vitals keeps at least one widget.
    func canToggle(_ item: NotchSearchItem) -> Bool {
        guard case let .part(part) = item else { return false }
        return !library.isOn(part) || library.canRemove(part)
    }

    func toggle(_ item: NotchSearchItem) {
        guard case let .part(part) = item, canToggle(item) else { return }
        if library.isOn(part) { library.remove(part) } else { library.add(part) }
        refresh()
    }

    // MARK: Doing it

    private enum Deed {
        case run(ToolTile), show(IslandTab), turnOn, options
    }

    private func deed(_ item: NotchSearchItem) -> Deed {
        switch item {
        case let .action(tile): return .run(tile)
        case let .tab(tab): return .show(tab)
        case .setting: return .options
        case let .part(part):
            guard library.unavailableReason(part) == nil else { return .options }
            guard library.isOn(part) else { return .turnOn }
            guard library.missingPermission(part) == nil else { return .options }
            if let id = part.feature, let tile = model?.tools.searchActions.first(where: { $0.feature == id && $0.title == id.title }) {
                return .run(tile)
            }
            return part.tab.map(Deed.show) ?? .options
        }
    }

    /// What Return does, in a word or two.
    func verb(_ item: NotchSearchItem) -> String {
        switch deed(item) {
        case let .run(tile): return tile.title == tile.feature.title ? "Open" : "Run"
        case .show: return "Open"
        case .turnOn: return "Turn On"
        case .options:
            if case .part = item { return needsAttention(item) ? "Set Up" : "Options" }
            return "Open"
        }
    }

    /// Return, or a click. Turning something on stays here: Return again
    /// opens it.
    func run(_ item: NotchSearchItem) {
        guard let model else { return }
        if case .part = item {} else { NotchHaptics.play(.buttons) }
        remember(item)
        switch deed(item) {
        case .turnOn:
            toggle(item)
        case let .run(tile):
            model.closeNotchSearch()
            if tile.closesNotch {
                if model.notchStatus == .opened { model.notchClose() }
            } else if let tab = tile.feature.home.islandTab, model.isTabVisible(tab) {
                // What it did shows on its card.
                model.islandActiveTab = tab
            }
            tile.action()
        case let .show(tab):
            model.closeNotchSearch()
            if !model.isTabVisible(tab) { model.arrangeIslandTabs { $0.show(tab) } }
            model.islandActiveTab = tab
        case .options:
            openOptions(item)
        }
    }

    func runSelected() {
        if let selected { run(selected) }
    }

    /// ⌘Return: the row's own place in Settings.
    func openOptions(_ item: NotchSearchItem) {
        guard let model else { return }
        let (page, anchor): (SettingsTab, String?) = switch item {
        case let .action(tile): (tile.feature.settingsPage, tile.feature.rawValue)
        case let .tab(tab): (SettingsTab(islandTab: tab), nil)
        case let .part(.feature(id)): (id.settingsPage, id.rawValue)
        case .part(.widget): (.vitals, SettingsAnchor.vitalsWidgets)
        case let .setting(entry): (entry.page, entry.anchor)
        }
        model.closeNotchSearch()
        model.performWhatsNewAction(.openSettings(page, anchor: anchor))
    }

    /// Only on this Mac, and only which rows: never what was typed.
    private func remember(_ item: NotchSearchItem) {
        usage = CommandBarUsage.recording(usage, id: item.id, now: Date().timeIntervalSinceReferenceDate)
        if let data = try? JSONEncoder().encode(usage) { model?.tools.context.defaults.set(data, forKey: Self.usageKey) }
    }
}

extension AppModel {
    /// ⌘K belongs to the open notch's tabs: not to a card, a notice or a
    /// file being dropped.
    var canSearchNotch: Bool {
        notchStatus == .opened && notchOpenReason != .drag && islandSurface == .sessionList()
    }

    func toggleNotchSearch() {
        guard overlay.search == nil else { return closeNotchSearch() }
        guard canSearchNotch else { return }
        withAnimation(.smooth(duration: 0.3)) {
            endEditingNotch()
            overlay.isShowingUsage = false
            overlay.search = NotchSearch(model: self)
        }
    }

    func closeNotchSearch() {
        guard overlay.search != nil else { return }
        withAnimation(.smooth(duration: 0.3)) { overlay.search = nil }
    }

    /// The search's keys, while the notch has the keyboard: true when it was
    /// one of them. ⌘K opens it and closes it; Escape takes what's typed
    /// away first.
    func handleNotchSearchKey(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags, isRepeat: Bool = false) -> Bool {
        guard notchStatus == .opened else { return false }
        if modifiers == .command, ToolShortcut.keyName(code) == "K" {
            guard overlay.search != nil || canSearchNotch else { return false }
            if !isRepeat { toggleNotchSearch() }
            return true
        }
        guard let search = overlay.search else { return false }
        switch (Int(code), modifiers) {
        case (kVK_Escape, []):
            if search.query.isEmpty { closeNotchSearch() } else { search.query = "" }
        case (kVK_UpArrow, []): search.move(by: -1)
        case (kVK_DownArrow, []): search.move(by: 1)
        case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []):
            if !isRepeat { search.runSelected() }
        case (kVK_Return, .command), (kVK_ANSI_KeypadEnter, .command):
            if let selected = search.selected { search.openOptions(selected) }
        default: return false
        }
        return true
    }
}
