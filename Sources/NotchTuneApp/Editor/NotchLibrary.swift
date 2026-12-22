import Observation
import SwiftUI

/// Something the notch can have more or less of.
enum NotchLibraryItem: Hashable, Identifiable, Sendable {
    case widget(VitalsWidget)
    case feature(ToolFeatureID)

    var id: String {
        switch self {
        case let .widget(widget): "widget.\(widget.rawValue)"
        case let .feature(id): "feature.\(id.rawValue)"
        }
    }

    var symbol: String {
        switch self {
        case let .widget(widget): widget.systemImage
        case let .feature(id): id.info.symbol
        }
    }

    @MainActor
    func title(_ lang: LanguageManager) -> String {
        switch self {
        case let .widget(widget): lang.t(widget.titleKey)
        case let .feature(id): id.title
        }
    }

    @MainActor
    func summary(_ lang: LanguageManager) -> String {
        switch self {
        case let .widget(widget): lang.t("\(widget.titleKey).detail") + "."
        case let .feature(id): id.info.summary
        }
    }

    /// The tab it shows in; nil when it works away from the notch.
    var tab: IslandTab? {
        switch self {
        case .widget: .system
        case let .feature(id): id.home.islandTab
        }
    }

    /// What people call it elsewhere, for the search.
    var searchWords: String {
        switch self {
        case let .widget(widget):
            switch widget {
            case .cpu: "processor cores load heat"
            case .gpu: "graphics video load heat"
            case .fans: "cooling rpm speed temperature thermal"
            case .memory: "ram pressure swap"
            case .battery: "power charge watts health"
            case .storage: "disk drive ssd space volume"
            case .network: "wifi internet ip traffic speed test download upload"
            }
        case let .feature(id): id.searchWords
        }
    }
}

/// The library: everything the notch can have, on one wheel, in the order of
/// the tabs and then what works away from the notch. It opens at what fits
/// the tab on screen, and typing brings the matches together and rolls to the
/// closest.
@MainActor
@Observable
final class NotchLibrary {
    /// A run of the wheel: a Settings page's features (and, for Vitals, its
    /// widgets).
    struct Section: Identifiable, Equatable {
        let page: SettingsTab
        let items: [NotchLibraryItem]
        var id: SettingsTab { page }
    }

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored let wheel: WheelModel
    /// In the wheel's order. Fixed while the library is open, so nothing
    /// moves from under the pointer as it's added.
    let sections: [Section]
    /// What the wheel holds, in order: the matches first while there's
    /// something to look for.
    private(set) var items: [NotchLibraryItem]
    /// The first this many of `items` match; nil with nothing typed.
    private(set) var matchCount: Int?
    /// The last one added, and how many so far: a card pops when it is.
    private(set) var added: (item: NotchLibraryItem, count: Int)?

    var query = "" {
        didSet { if query != oldValue { search() } }
    }

    /// Points of travel per card.
    static let cardSpacing: CGFloat = 174

    init(model: AppModel) {
        self.model = model
        sections = Self.sections(
            tabs: model.islandTabArrangement.bar, features: model.tools.available,
            isOn: { Self.isOn($0, model) }, isUsable: { Self.unavailableReason($0, model) == nil }
        )
        let items = sections.flatMap(\.items)
        self.items = items
        let tab = SettingsTab(islandTab: model.islandActiveTab)
        let start = sections.first { $0.page == tab }?.items.first.flatMap(items.firstIndex)
        wheel = WheelModel(
            count: items.count, centered: start ?? 0, spacing: Self.cardSpacing,
            loops: items.count >= DrumWheel<NotchLibraryItem, NotchLibraryCard>.fewestToLoop
        )
        // What a feature still needs is shown once it's on.
        model.tools.permissions.refresh()
        model.tools.lookForSimilarApps()
    }

    // MARK: Contents

    /// The tabs' pages in the bar's order, then the pages of what works away
    /// from the notch. In each, what isn't on yet comes first and what this
    /// Mac can't run last.
    static func sections(
        tabs: [IslandTab], features: [ToolFeatureID],
        isOn: (NotchLibraryItem) -> Bool, isUsable: (NotchLibraryItem) -> Bool
    ) -> [Section] {
        let pages = tabs.map(SettingsTab.init(islandTab:)) + [.windows, .input, .capture, .apps]
        return pages.compactMap { page in
            let widgets = page == .vitals ? VitalsLayout.defaultOrder.map(NotchLibraryItem.widget) : []
            let all = widgets + page.featureSections.flatMap(\.features).filter(features.contains).map(NotchLibraryItem.feature)
            guard !all.isEmpty else { return nil }
            let usable = all.filter(isUsable)
            return Section(page: page, items: usable.filter { !isOn($0) } + usable.filter(isOn) + all.filter { !isUsable($0) })
        }
    }

    /// The card in the middle; nil when nothing matches what's typed.
    var centered: NotchLibraryItem? {
        matchCount == 0 ? nil : middle
    }

    private var middle: NotchLibraryItem? {
        items.indices.contains(wheel.centered) ? items[wheel.centered] : nil
    }

    /// Where the card in the middle belongs.
    var currentPage: SettingsTab? {
        guard let middle else { return nil }
        return sections.first { $0.items.contains(middle) }?.page
    }

    /// Rolls to a page's first card, and lets go of the search.
    func roll(to page: SettingsTab) {
        query = ""
        guard let first = sections.first(where: { $0.page == page })?.items.first,
              let index = items.firstIndex(of: first) else { return }
        wheel.spin(to: index)
    }

    func matches(_ item: NotchLibraryItem) -> Bool {
        guard let matchCount else { return true }
        return items.firstIndex(of: item).map { $0 < matchCount } ?? false
    }

    // MARK: Search

    /// The matches, the closest first: named so, then one of its words named
    /// so, then known by the word (the sooner it's listed the better), then
    /// described so.
    static func ranked(_ items: [NotchLibraryItem], for query: String, lang: LanguageManager) -> [NotchLibraryItem] {
        let typed = query.trimmingCharacters(in: .whitespaces).lowercased()
        let scored = items.compactMap { item -> (item: NotchLibraryItem, score: Int)? in
            let title = item.title(lang)
            if title.lowercased().hasPrefix(typed) { return (item, 0) }
            if SettingsSearch.matches(query, title) { return (item, 1) }
            if SettingsSearch.matches(query, "\(title) \(item.searchWords)") {
                let words = item.searchWords.split(separator: " ").map(String.init)
                return (item, 2 + (words.firstIndex { SettingsSearch.matches(query, $0) } ?? words.count))
            }
            if SettingsSearch.matches(query, "\(title) \(item.summary(lang)) \(item.searchWords)") { return (item, .max) }
            return nil
        }
        // Sorting keeps the wheel's order between two as close.
        return scored.enumerated()
            .sorted { ($0.element.score, $0.offset) < ($1.element.score, $1.offset) }
            .map(\.element.item)
    }

    private func search() {
        guard let model else { return }
        let middle = middle
        let all = sections.flatMap(\.items)
        guard SettingsSearch.isQuery(query) else {
            // Everything back in its place, around the card in the middle.
            matchCount = nil
            arrange(all, around: middle)
            return
        }
        let found = Self.ranked(all, for: query, lang: model.lang)
        matchCount = found.count
        guard !found.isEmpty else { return }
        arrange(found + all.filter { !found.contains($0) }, around: middle)
        wheel.spin(to: 0)
    }

    private func arrange(_ order: [NotchLibraryItem], around middle: NotchLibraryItem?) {
        items = order
        wheel.reload(count: order.count, centered: middle.flatMap(order.firstIndex) ?? 0)
    }

    // MARK: Adding and removing

    private static func isOn(_ item: NotchLibraryItem, _ model: AppModel) -> Bool {
        switch item {
        case let .widget(widget): model.vitalsLayout.layout.isShown(widget)
        case let .feature(id): model.tools.store.isEnabled(id)
        }
    }

    private static func unavailableReason(_ item: NotchLibraryItem, _ model: AppModel) -> String? {
        guard case let .feature(id) = item else { return nil }
        return model.tools.module(id)?.unavailableReason
    }

    func isOn(_ item: NotchLibraryItem) -> Bool {
        guard let model else { return false }
        return Self.isOn(item, model) && Self.unavailableReason(item, model) == nil
    }

    /// Why this Mac can't have it, or nil.
    func unavailableReason(_ item: NotchLibraryItem) -> String? {
        model.flatMap { Self.unavailableReason(item, $0) }
    }

    /// Vitals keeps at least one widget.
    func canRemove(_ item: NotchLibraryItem) -> Bool {
        guard let model, isOn(item) else { return false }
        if case let .widget(widget) = item { return model.vitalsLayout.layout.canHide(widget) }
        return true
    }

    /// What it still has to be allowed before it works.
    func missingPermission(_ item: NotchLibraryItem) -> String? {
        guard let model, case let .feature(id) = item, isOn(item) else { return nil }
        return ToolFeatureRow.permissionNotes(for: id, status: model.tools.permissions.status)
            .first(where: \.isBlocking)?.text
    }

    /// An app the feature could take over from.
    func similarApp(_ item: NotchLibraryItem) -> SimilarApp? {
        guard case let .feature(id) = item else { return nil }
        return model?.tools.takeover.offer(id)
    }

    /// How a switch from another app went.
    func takeover(_ item: NotchLibraryItem) -> Takeover.Switch? {
        guard case let .feature(id) = item else { return nil }
        return model?.tools.takeover.switches[id]
    }

    func switchOver(_ item: NotchLibraryItem) async {
        guard let model, case let .feature(id) = item, similarApp(item) != nil else { return }
        added = (item, (added?.count ?? 0) + 1)
        if let tab = item.tab, !model.isTabVisible(tab) { model.arrangeIslandTabs { $0.show(tab) } }
        NotchHaptics.play(.confirm)
        await model.tools.takeover.takeOver(id)
    }

    func goBack(_ item: NotchLibraryItem) {
        guard let model, case let .feature(id) = item else { return }
        model.tools.takeover.goBack(id)
        NotchHaptics.play(.decline)
    }

    /// Adds it, and turns its tab on if that was off: it would show nowhere.
    func add(_ item: NotchLibraryItem) {
        guard let model, !isOn(item), unavailableReason(item) == nil else { return }
        switch item {
        case let .widget(widget): model.vitalsLayout.update { $0.show(widget) }
        case let .feature(id): model.tools.store.setEnabled(id, true)
        }
        if let tab = item.tab, !model.isTabVisible(tab) {
            model.arrangeIslandTabs { $0.show(tab) }
        }
        added = (item, (added?.count ?? 0) + 1)
        NotchHaptics.play(.confirm)
    }

    func remove(_ item: NotchLibraryItem) {
        guard let model, canRemove(item) else { return }
        switch item {
        case let .widget(widget): model.vitalsLayout.update { $0.hide(widget) }
        case let .feature(id): model.tools.store.setEnabled(id, false)
        }
        NotchHaptics.play(.decline)
    }

    /// Return, or a click on the card in the middle: adds it. Never takes
    /// away, so a stray key can't undo anything.
    func addCentered() {
        guard let centered else { return }
        withAnimation(.smooth(duration: 0.25)) { add(centered) }
    }
}
