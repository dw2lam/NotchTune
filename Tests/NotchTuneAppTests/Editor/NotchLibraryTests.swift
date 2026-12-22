import Foundation
import Testing
@testable import NotchTuneApp

@MainActor
@Suite(.serialized)
struct NotchLibraryTests {
    /// The app with every real feature, none of them running, and nothing
    /// saved anywhere that lasts.
    static func model(on tab: IslandTab = .tools) -> (AppModel, UserDefaults) {
        let defaults = UserDefaults(suiteName: scratchSuite("notchtune.tests.\(UUID().uuidString)"))!
        let model = AppModel()
        model.tools = ToolHost(defaults: defaults, permissions: PermissionCenter(probe: PermissionProbe(
            status: { _ in .notAsked }, notifications: { .notAsked }
        )))
        model.vitalsLayout = VitalsLayoutStore(layout: .default)
        model.notchStatus = .opened
        model.notchOpenReason = .click
        model.islandActiveTab = tab
        return (model, defaults)
    }

    @Test
    func everythingIsInItOnceAndItOpensAtTheTabOnScreen() {
        let (model, _) = Self.model(on: .shelf)
        let library = NotchLibrary(model: model)
        #expect(library.currentPage == .shelf)
        #expect(library.centered == library.sections.first { $0.page == .shelf }?.items.first)
        let tabs = model.islandTabArrangement.bar.map(SettingsTab.init(islandTab:)).filter { $0 != .mirror }
        #expect(library.sections.map(\.page) == tabs + [.windows, .input, .capture, .apps])
        #expect(Set(library.items).count == library.items.count)
        let features = library.items.compactMap { if case let .feature(id) = $0 { id } else { nil } }
        #expect(Set(features) == Set(model.tools.available))
        #expect(library.items.count == features.count + VitalsWidget.allCases.count)
        for section in library.sections { #expect(!section.items.isEmpty) }
    }

    @Test
    func whatIsNotOnYetComesFirst() {
        let sections = NotchLibrary.sections(
            tabs: [.tools], features: ToolFeatureID.allCases,
            isOn: { $0 == .feature(.timers) }, isUsable: { $0 != .feature(.keepAwake) }
        )
        let tools = sections[0].items
        #expect(sections[0].page == .tools)
        #expect(tools.firstIndex(of: .feature(.timers))! == tools.count - 2)
        #expect(tools.last == .feature(.keepAwake), "what this Mac can't run is last")
    }

    @Test
    func theOrderHoldsStillWhileThingsAreAdded() throws {
        let (model, _) = Self.model()
        let library = NotchLibrary(model: model)
        let before = library.items
        let new = try #require(before.first { !library.isOn($0) && library.unavailableReason($0) == nil })
        library.add(new)
        #expect(library.isOn(new))
        #expect(library.items == before)
        #expect(library.added?.item == new && library.added?.count == 1)
        library.add(new)
        #expect(library.added?.count == 1, "already there")
        library.remove(new)
        #expect(!library.isOn(new))
    }

    /// Added to a tab that's turned off, it would show nowhere.
    @Test
    func addingTurnsItsTabOn() throws {
        let saved = (UserDefaults.standard.object(forKey: "island.hiddenTabs.v2"), UserDefaults.standard.object(forKey: "island.tabOrder"))
        defer {
            UserDefaults.standard.set(saved.0, forKey: "island.hiddenTabs.v2")
            UserDefaults.standard.set(saved.1, forKey: "island.tabOrder")
        }
        let (model, _) = Self.model()
        model.arrangeIslandTabs { $0.hide(.shelf) }
        let library = NotchLibrary(model: model)
        library.add(.feature(.snippets))
        #expect(model.isTabVisible(.shelf))
        #expect(model.islandActiveTab == .tools, "the tab on screen stays")
    }

    @Test
    func theLastWidgetCannotGo() {
        let (model, _) = Self.model(on: .system)
        let library = NotchLibrary(model: model)
        for widget in VitalsWidget.allCases { library.remove(.widget(widget)) }
        #expect(model.vitalsLayout.layout.shown.count == 1)
        let last = NotchLibraryItem.widget(model.vitalsLayout.layout.shown[0])
        #expect(library.isOn(last) && !library.canRemove(last))
    }

    @Test
    func theClosestMatchComesFirst() {
        let (model, _) = Self.model()
        let items = NotchLibrary(model: model).items
        func first(_ query: String) -> NotchLibraryItem? {
            NotchLibrary.ranked(items, for: query, lang: model.lang).first
        }
        #expect(first("clip") == .feature(.clipboardHistory))
        #expect(first("ram") == .widget(.memory))
        #expect(first("pomodoro") == .feature(.timers))
        #expect(first("caffeine") == .feature(.keepAwake))
        for app in SimilarApp.all where model.tools.isAvailable(app.feature) {
            #expect(first(app.name) == .feature(app.feature), "\(app.name)")
        }
        #expect(first("BATT") == .widget(.battery))
        #expect(first("speed test") == .widget(.network))
        #expect(first("zzzz") == nil)
    }

    @Test
    func typingRollsToTheMatchAndClearingPutsTheRestBack() throws {
        let (model, _) = Self.model()
        let library = NotchLibrary(model: model)
        let before = library.items
        library.wheel.skipsMotion = true
        library.query = "lyr"
        #expect(library.centered == .feature(.lyrics))
        let count = try #require(library.matchCount)
        #expect(count >= 1 && library.items.count == before.count)
        #expect(library.matches(library.items[0]) && !library.matches(library.items[count]))

        // Nothing found: the wheel stays where it was, and Return adds
        // nothing.
        library.query = "lyrzz"
        #expect(library.matchCount == 0 && library.centered == nil)
        library.addCentered()
        #expect(!library.isOn(.feature(.lyrics)))

        library.query = ""
        #expect(library.matchCount == nil && library.items == before)
        #expect(library.centered == .feature(.lyrics), "what was found stays in the middle")
        library.roll(to: .vitals)
        #expect(library.currentPage == .vitals)
    }

    @Test
    func returnAddsAndNeverTakesAway() {
        let (model, _) = Self.model()
        let library = NotchLibrary(model: model)
        library.wheel.skipsMotion = true
        library.query = "snippets"
        library.addCentered()
        library.addCentered()
        #expect(model.tools.store.isEnabled(.snippets))
    }

    @Test
    func whatItStillNeedsIsSaidOnceItIsOn() throws {
        let (model, _) = Self.model()
        let library = NotchLibrary(model: model)
        #expect(library.missingPermission(.feature(.windowLayout)) == nil)
        library.add(.feature(.windowLayout))
        #expect(library.missingPermission(.feature(.windowLayout)) != nil)
    }

    @Test
    func theCardsPicturesLoad() {
        for id in [ToolFeatureID.timers, .clipboardHistory, .lyrics, .volumeMixer, .windowLayout] {
            #expect(NotchLibraryPictures.image(id) != nil, "\(id)")
        }
        #expect(NotchLibraryPictures.image(.plainPaste) == nil)
        NotchLibraryPictures.unload()
    }
}
