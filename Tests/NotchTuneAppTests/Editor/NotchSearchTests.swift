import AppKit
import Carbon.HIToolbox
import Testing
@testable import NotchTuneApp

/// The search in the open notch, by its keys. Nothing it could run is
/// started: the features are on, not running.
@MainActor
@Suite(.serialized)
struct NotchSearchTests {
    private static let k = UInt16(kVK_ANSI_K), esc = UInt16(kVK_Escape), enter = UInt16(kVK_Return)

    private func opened(on tab: IslandTab = .tools) -> (model: AppModel, defaults: UserDefaults) {
        let (model, defaults) = NotchLibraryTests.model(on: tab)
        #expect(model.handleNotchSearchKey(Self.k, .command))
        return (model, defaults)
    }

    private func titles(_ search: NotchSearch, _ query: String) -> [String] {
        search.query = query
        return search.results.map(search.title)
    }

    @Test
    func commandKOpensItOnlyInTheOpenNotch() {
        let (model, _) = NotchLibraryTests.model()
        #expect(!model.handleNotchSearchKey(Self.k, []), "a letter")
        #expect(!model.handleNotchSearchKey(Self.k, [.command, .shift]))
        #expect(model.overlay.search == nil)

        model.notchStatus = .closed
        #expect(!model.handleNotchSearchKey(Self.k, .command) && model.overlay.search == nil)
        model.notchStatus = .opened
        model.islandSurface = .sessionList(actionableSessionID: "a")
        #expect(!model.handleNotchSearchKey(Self.k, .command) && model.overlay.search == nil, "an agent's card")
        model.islandSurface = .sessionList()
        model.notchOpenReason = .drag
        #expect(!model.handleNotchSearchKey(Self.k, .command) && model.overlay.search == nil)
        model.notchOpenReason = .hover

        #expect(model.handleNotchSearchKey(Self.k, .command) && model.overlay.search != nil)
        #expect(!model.overlay.shouldAutoCollapseOnMouseLeave, "the hand is on the keyboard")
        #expect(model.handleNotchSearchKey(Self.k, .command, isRepeat: true) && model.overlay.search != nil, "a key held down")
        #expect(model.handleNotchSearchKey(Self.k, .command) && model.overlay.search == nil)
    }

    @Test
    func escapeTakesTheTextThenTheSearch() throws {
        let (model, _) = opened()
        let search = try #require(model.overlay.search)
        search.query = "timer"
        #expect(model.handleNotchSearchKey(Self.esc, []))
        #expect(search.query.isEmpty && model.overlay.search != nil)
        #expect(model.handleNotchSearchKey(Self.esc, []) && model.overlay.search == nil)
        #expect(!model.handleNotchSearchKey(Self.esc, []), "no longer its key")
    }

    @Test
    func onlyOnePageIsOverTheTabs() {
        let (model, _) = opened()
        model.beginEditingNotch()
        #expect(model.overlay.search == nil && model.isEditingNotch)
        #expect(model.handleNotchSearchKey(Self.k, .command))
        #expect(model.overlay.search != nil && !model.isEditingNotch)
        model.islandActiveTab = .agents
        #expect(model.overlay.search == nil)
        model.toggleNotchSearch()
        model.notchOpenReason = .notification
        #expect(model.overlay.search == nil, "a card took the notch")
    }

    @Test
    func itFindsWhatPeopleTypeFor() throws {
        let (model, _) = opened()
        let search = try #require(model.overlay.search)
        #expect(titles(search, "dark").first == "Dark Mode")
        #expect(titles(search, "stopw").first == "Start Stopwatch")
        #expect(titles(search, "awake").contains("Keep Your Mac Awake"))
        #expect(titles(search, "vitals").first == "Vitals")
        #expect(titles(search, "rectangle").contains(ToolFeatureID.windowLayout.title), "known by another app's name")
        #expect(titles(search, "ram").contains("Memory"))
        #expect(titles(search, "login").first == "Launch at Login")
        #expect(titles(search, "sceenshot").contains(ToolFeatureID.screenshot.title), "a letter missed")
        #expect(titles(search, "xqzzy").isEmpty && search.selected == nil)
    }

    /// Every feature, tab and widget is there by its own name, once.
    @Test
    func everythingIsFoundByItsName() throws {
        let (model, _) = opened()
        let search = try #require(model.overlay.search)
        for item in search.library.items {
            search.query = item.title(model.lang)
            #expect(search.results.prefix(4).contains { $0.id == item.id }, "\(item.title(model.lang)): \(search.results.prefix(4).map(search.title))")
            #expect(Set(search.results.map(\.id)).count == search.results.count)
        }
        for tab in model.islandListedTabs {
            search.query = tab.title
            #expect(search.results.first?.id == "tab.\(tab.rawValue)", "\(tab.title): \(search.results.prefix(3).map(search.title))")
        }
    }

    @Test
    func returnTurnsOnThenOpens() throws {
        let (model, defaults) = opened(on: .agents)
        let search = try #require(model.overlay.search)
        search.query = ToolFeatureID.quitApps.title
        let row = try #require(search.selected)
        #expect(row.id == "feature.quitApps" && search.isOn(row) == false && search.verb(row) == "Turn On")
        #expect(model.handleNotchSearchKey(Self.enter, []))
        #expect(model.tools.store.isEnabled(.quitApps) && model.overlay.search != nil)
        #expect(search.selected?.id == row.id && search.verb(row) == "Open")
        #expect(model.handleNotchSearchKey(Self.enter, []))
        #expect(model.overlay.search == nil && model.islandActiveTab == .tools)
        #expect(model.tools.store.isEnabled(.quitApps), "Return never turns off")
        #expect(defaults.data(forKey: NotchSearch.usageKey) != nil)

        model.toggleNotchSearch()
        #expect(model.overlay.search?.selected?.id == row.id, "what's used comes first")
    }

    @Test
    func theSwitchWorksBothWays() throws {
        let (model, _) = opened()
        let search = try #require(model.overlay.search)
        let clipboard = NotchSearchItem.part(.feature(.clipboardHistory))
        search.toggle(clipboard)
        #expect(model.tools.store.isEnabled(.clipboardHistory))
        search.toggle(clipboard)
        #expect(!model.tools.store.isEnabled(.clipboardHistory))
        for widget in VitalsWidget.allCases { search.toggle(.part(.widget(widget))) }
        let shown = model.vitalsLayout.layout.shown
        #expect(shown.count >= 1)
        #expect(shown.count > 1 || !search.canToggle(.part(.widget(shown[0]))), "Vitals keeps one")
    }

    @Test
    func theArrowsStopAtTheEnds() throws {
        let (model, _) = opened()
        let search = try #require(model.overlay.search)
        let features = search.results.prefix(3).compactMap { if case let .action(tile) = $0 { tile.feature } else { nil } }
        #expect(Set(features).count == 3, "one thing from each feature to start with")
        let first = search.results[0].id, second = search.results[1].id
        #expect(model.handleNotchSearchKey(UInt16(kVK_UpArrow), []) && search.selectedID == first)
        #expect(model.handleNotchSearchKey(UInt16(kVK_DownArrow), []) && search.selectedID == second)
        for _ in 0..<100 { search.move(by: 1) }
        #expect(search.selectedID == search.results.last?.id)
    }

    /// What it did shows on its card, so its tab is what comes next.
    @Test
    func runningSomethingGoesToItsTab() throws {
        let (model, _) = opened(on: .agents)
        let search = try #require(model.overlay.search)
        var ran = 0
        search.run(.action(ToolTile(id: "t", feature: .timers, title: "Start", symbol: "timer", closesNotch: false) { ran += 1 }))
        #expect(ran == 1 && model.overlay.search == nil && model.islandActiveTab == .tools && model.notchStatus == .opened)
        model.toggleNotchSearch()
        try #require(model.overlay.search).run(.action(ToolTile(id: "l", feature: .quickToggles, title: "Lock", symbol: "lock") { ran += 1 }))
        #expect(ran == 2 && model.notchStatus == .closed)
    }

    @Test
    func aTabThatWasOffComesBack() throws {
        let saved = UserDefaults.standard.object(forKey: "island.hiddenTabs.v2")
        defer { UserDefaults.standard.set(saved, forKey: "island.hiddenTabs.v2") }
        let (model, _) = NotchLibraryTests.model()
        model.arrangeIslandTabs { $0.hide(.shelf) }
        model.toggleNotchSearch()
        try #require(model.overlay.search).run(.tab(.shelf))
        #expect(model.isTabVisible(.shelf) && model.islandActiveTab == .shelf)
    }

    @Test
    func whatAFeatureDoesComesAndGoesWithIt() throws {
        let (model, _) = opened()
        let search = try #require(model.overlay.search)
        #expect(titles(search, "eject").first == "Eject Disks", "whether or not anyone has looked for disks")
        #expect(titles(search, "stopwatch").first == "Start Stopwatch")
        let timers = try #require(search.results.first { $0.id == "feature.timers" })
        search.toggle(timers)
        #expect(!search.results.contains { $0.id.hasPrefix("action.timers") }, "no longer what it does")
        #expect(search.selected != nil)
        search.toggle(timers)
        #expect(search.results.contains { $0.id == "action.timers.stopwatch" })
        #expect(Set(search.results.map(\.id)).count == search.results.count)
    }

    @Test
    func punctuationFindsNothing() throws {
        let (model, _) = opened()
        let search = try #require(model.overlay.search)
        for typed in ["?", "…", "/"] { #expect(titles(search, typed).isEmpty && search.selected == nil, "\(typed): \(titles(search, typed))") }
        // A hyphen is in a name or two, which is a match.
        #expect(titles(search, "-").count < 10)
        #expect(!titles(search, "  ").isEmpty, "a space is nothing typed")
    }

}
