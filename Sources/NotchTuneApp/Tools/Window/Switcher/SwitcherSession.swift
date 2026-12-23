// Ported from Vorssaint (Services/Switcher/SwitcherSupport.swift, Services/Switcher/SwitcherModels.swift),
// GPL-3.0-or-later. Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox

enum SwitcherLook: String, CaseIterable, Sendable { case pictures, list }
enum SwitcherEntries: String, CaseIterable, Sendable { case windows, apps }
/// Where windows that aren't in view go.
enum SwitcherPlace: String, CaseIterable, Sendable { case inOrder, last, hide }

struct SwitcherOptions: WindowOptionSet {
    var look = SwitcherLook.pictures
    var size = PreviewSize.medium
    var entries = SwitcherEntries.windows
    var takesCommandTab = false
    /// Stays after the keys are let go, until Return, a click or Esc.
    var staysOpen = false
    /// W, Q, M and H act on the selected window.
    var hasKeys = true
    var followsPointer = true
    var onlyThisSpace = false
    var onlyThisDisplay = false
    var minimized = SwitcherPlace.last
    var hidden = SwitcherPlace.last
    /// Apps with no open window. Picking one opens a window.
    var showsEmptyApps = true
    /// Minimized and closed windows open again on the desktop they were on.
    var returnsToDesktop = true
    var excluded: [String] = []

    init() {}

    init(from store: OptionStore) {
        look = store.choice("look", .pictures)
        size = store.choice("size", .medium)
        entries = store.choice("entries", .windows)
        takesCommandTab = store.bool("takesCommandTab", false)
        staysOpen = store.bool("staysOpen", false)
        hasKeys = store.bool("hasKeys", true)
        followsPointer = store.bool("followsPointer", true)
        onlyThisSpace = store.bool("onlyThisSpace", false)
        onlyThisDisplay = store.bool("onlyThisDisplay", false)
        minimized = store.choice("minimized", .last)
        hidden = store.choice("hidden", .last)
        showsEmptyApps = store.bool("showsEmptyApps", true)
        returnsToDesktop = store.bool("returnsToDesktop", true)
        excluded = store.apps("excluded")
    }

    func save(to store: OptionStore) {
        store.set("look", look.rawValue)
        store.set("size", size.rawValue)
        store.set("entries", entries.rawValue)
        store.set("takesCommandTab", takesCommandTab)
        store.set("staysOpen", staysOpen)
        store.set("hasKeys", hasKeys)
        store.set("followsPointer", followsPointer)
        store.set("onlyThisSpace", onlyThisSpace)
        store.set("onlyThisDisplay", onlyThisDisplay)
        store.set("minimized", minimized.rawValue)
        store.set("hidden", hidden.rawValue)
        store.set("showsEmptyApps", showsEmptyApps)
        store.set("returnsToDesktop", returnsToDesktop)
        store.set("excluded", excluded)
    }
}

enum SwitcherScope: Equatable, Sendable {
    case everything
    case app(pid_t)
}

enum SwitcherFilter {
    /// `windows` come last used first; what's left keeps that order, with
    /// the ones the user wants out of the way at the end.
    static func apply(
        _ windows: [AppWindow], options: SwitcherOptions, scope: SwitcherScope, screens: [WindowScreen], display: WindowScreen?
    ) -> [AppWindow] {
        var kept = windows.filter { window in
            if case .app(let pid) = scope { return window.app.pid == pid && window.handle != nil }
            if options.excluded.contains(window.app.bundleID ?? "") { return false }
            if window.handle == nil { return options.showsEmptyApps && (options.hidden != .hide || !window.isHidden) }
            if window.isMinimized, options.minimized == .hide { return false }
            if window.isHidden, options.hidden == .hide { return false }
            if options.onlyThisSpace, window.isElsewhere { return false }
            if options.onlyThisDisplay, let display, screens.containing(window.frame)?.id != display.id { return false }
            return true
        }
        guard scope == .everything else { return kept }
        if options.entries == .apps {
            // An app is as recent as its latest window, and in view if any
            // of its windows is.
            var seen = Set<pid_t>()
            let inView = Set(kept.filter { !$0.isMinimized }.map(\.app.pid))
            kept = kept.filter { (!$0.isMinimized || !inView.contains($0.app.pid)) && seen.insert($0.app.pid).inserted }
            kept = kept.map { window in
                var window = window
                window.title = ""
                return window
            }
        }
        func isLast(_ window: AppWindow) -> Bool {
            window.handle == nil || (window.isMinimized && options.minimized == .last)
                || (window.isHidden && options.hidden == .last)
        }
        return kept.filter { !isLast($0) } + kept.filter(isLast)
    }

    /// Every word typed has to be somewhere in the title or the app's name.
    /// Names that start with the text come first.
    static func search(_ windows: [AppWindow], _ query: String) -> [AppWindow] {
        func plain(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        }
        let words = plain(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return windows }
        let found = windows.filter { window in
            let text = plain(window.name + " " + window.app.name)
            return words.allSatisfy(text.contains)
        }
        func starts(_ window: AppWindow) -> Bool {
            plain(window.name).hasPrefix(first) || plain(window.app.name).hasPrefix(first)
        }
        return found.filter(starts) + found.filter { !starts($0) }
    }
}

/// The list while it's open: what's shown, what's selected, what's typed.
struct SwitcherSession: Equatable, Sendable {
    private(set) var all: [AppWindow]
    private(set) var items: [AppWindow]
    private(set) var selected: String?
    private(set) var query = ""
    private(set) var isSearching = false

    /// `current` is the window in front: the first press goes past it, to
    /// the one used before.
    init(_ windows: [AppWindow], current: pid_t?, steps: Int) {
        all = windows
        items = windows
        guard !windows.isEmpty else { return }
        let startsOnCurrent = windows[0].app.pid == current
        // One step lands on the last used window that isn't this one.
        let index = steps > 0 && !startsOnCurrent ? steps - 1 : steps
        selected = windows[Self.wrap(index, windows.count)].id
    }

    private static func wrap(_ index: Int, _ count: Int) -> Int { ((index % count) + count) % count }

    var index: Int? { items.firstIndex { $0.id == selected } }
    var selection: AppWindow? { items.first { $0.id == selected } }

    /// A held key stops at the ends instead of going around.
    mutating func move(_ steps: Int, wraps: Bool = true) {
        guard let index, !items.isEmpty else { return }
        let next = index + steps
        selected = items[wraps ? Self.wrap(next, items.count) : min(max(next, 0), items.count - 1)].id
    }

    /// To the row above or below, or nowhere when there is none.
    mutating func moveRow(_ rows: Int, columns: Int) {
        guard let index, columns > 0 else { return }
        let next = index + rows * columns
        if items.indices.contains(next) {
            selected = items[next].id
        } else if rows > 0, index / columns < (items.count - 1) / columns {
            // The last row is shorter: its end.
            selected = items.last?.id
        }
    }

    mutating func select(_ id: String) {
        if items.contains(where: { $0.id == id }) { selected = id }
    }

    mutating func startSearch() { isSearching = true }

    mutating func type(_ text: String) {
        guard isSearching, query.count < 60 else { return }
        query += text
        search()
    }

    mutating func deleteBackward() {
        guard !query.isEmpty else { return }
        query.removeLast()
        search()
    }

    private mutating func search() {
        items = SwitcherFilter.search(all, query)
        selected = items.first?.id
    }

    /// A new look at the same windows, after one was closed or minimized.
    /// Everything stays where it is; what's new goes to the end.
    mutating func refresh(_ windows: [AppWindow]) {
        let old = index ?? 0
        let places = Dictionary(all.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: min)
        all = windows.enumerated().sorted {
            let left = places[$0.element.id] ?? Int.max, right = places[$1.element.id] ?? Int.max
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
        items = SwitcherFilter.search(all, query)
        if selection == nil { selected = items.isEmpty ? nil : items[min(old, items.count - 1)].id }
    }
}

/// How the list fits on a display. The panel keeps this size while it's
/// open, so searching never makes it jump.
struct SwitcherLayout: Equatable, Sendable {
    static let padding: CGFloat = 12
    static let spacing: CGFloat = 6
    static let bar: CGFloat = 30
    static let cardPadding: CGFloat = 7
    static let caption: CGFloat = 24
    static let rowHeight: CGFloat = 36
    static let listWidth: CGFloat = 520

    var look = SwitcherLook.pictures
    var picture: CGFloat = 0
    var columns = 1
    var size = CGSize.zero
    var scrolls = false

    static func cardWidth(_ picture: CGFloat) -> CGFloat { picture + cardPadding * 2 }
    static func cardHeight(_ picture: CGFloat) -> CGFloat { (picture * 0.625).rounded() + cardPadding * 2 + caption }

    init(look: SwitcherLook, size choice: PreviewSize, count: Int, on area: CGSize) {
        self.look = look
        let count = max(count, 1)
        let most = CGSize(width: area.width * 0.92 - Self.padding * 2, height: area.height * 0.86 - Self.padding * 2 - Self.bar)
        func length(_ count: Int, _ step: CGFloat) -> CGFloat { CGFloat(count) * step + CGFloat(count - 1) * Self.spacing }

        guard look == .pictures else {
            let rows = CGFloat(count) * Self.rowHeight + CGFloat(count - 1) * 2
            scrolls = rows > most.height
            size = CGSize(
                width: min(Self.listWidth, most.width) + Self.padding * 2, height: min(rows, most.height) + Self.padding * 2 + Self.bar
            )
            return
        }
        // Smaller pictures before scrolling.
        let sizes = PreviewSize.allCases.map(\.width).filter { $0 <= choice.width }.reversed()
        for picture in sizes {
            let step = Self.cardWidth(picture) + Self.spacing
            let fitting = max(1, Int((most.width + Self.spacing) / step))
            var columns = min(count, fitting)
            // Two even rows look better than a full one and a leftover.
            let rows = (count + columns - 1) / columns
            if rows > 1 { columns = min(columns, max((count + rows - 1) / rows, min(3, columns))) }
            let height = length(rows, Self.cardHeight(picture))
            self.picture = picture
            self.columns = columns
            scrolls = height > most.height
            size = CGSize(
                // Wide enough for the bar even with a single window.
                width: max(length(columns, Self.cardWidth(picture)), 300) + Self.padding * 2,
                height: min(height, most.height) + Self.padding * 2 + Self.bar
            )
            if !scrolls { return }
        }
    }

    func frame(in area: CGRect) -> CGRect {
        CGRect(
            x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(),
            width: size.width, height: size.height
        )
    }
}

/// What a key does while the list is open.
enum SwitcherKey: Equatable, Sendable {
    case move(Int)
    case row(Int)
    case choose, cancel, search, delete
    case type(String)
    case close, quit, minimize, hide
    case ignore

    static func read(
        _ code: UInt16, name: String, isShifted: Bool, trigger: UInt16?, isSearching: Bool, hasKeys: Bool
    ) -> SwitcherKey {
        switch Int(code) {
        case kVK_Tab: return .move(isShifted ? -1 : 1)
        case kVK_RightArrow: return .move(1)
        case kVK_LeftArrow: return .move(-1)
        case kVK_DownArrow: return .row(1)
        case kVK_UpArrow: return .row(-1)
        case kVK_Return, kVK_ANSI_KeypadEnter: return .choose
        case kVK_Escape: return .cancel
        case kVK_Delete: return isSearching ? .delete : .ignore
        case kVK_Space: return isSearching ? .type(" ") : .search
        default: break
        }
        if isSearching { return name.count == 1 ? .type(name.lowercased()) : .ignore }
        if code == trigger { return .move(isShifted ? -1 : 1) }
        guard hasKeys else { return .ignore }
        return switch name {
        case "W": .close
        case "Q": .quit
        case "M": .minimize
        case "H": .hide
        default: .ignore
        }
    }
}
