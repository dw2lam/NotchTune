import Testing
@testable import NotchTuneApp

struct IslandTabOrderTests {
    @Test
    func aSavedOrderIsRestored() {
        let order = IslandTab.order(stored: ["mirror", "agents", "music", "myspace", "system", "gadgets"])
        #expect(order == [.mirror, .agents, .music, .myspace, .system, .gadgets, .tools, .shelf])
    }

    @Test
    func aSavedOrderIsAlwaysEveryTabExactlyOnce() {
        // Nothing saved yet.
        #expect(IslandTab.order(stored: []) == IslandTab.allCases)
        // Unknown names, repeats, and a tab added since it was saved.
        let order = IslandTab.order(stored: ["music", "calculator", "music", "agents"])
        #expect(order == [.music, .agents, .mirror, .system, .myspace, .gadgets, .tools, .shelf])
    }

    @Test
    func theDefaultPutsMirrorAndVitalsBeforeMyspace() {
        #expect(IslandTab.allCases == [.agents, .music, .mirror, .system, .myspace, .gadgets, .tools, .shelf])
        // An order nobody rearranged follows the new default…
        for former in IslandTab.formerDefaultOrders {
            #expect(IslandTab.order(stored: former) == IslandTab.allCases)
        }
        // …but a rearranged one is the user's.
        let mine = ["agents", "myspace", "music", "mirror", "system", "gadgets", "tools", "shelf"]
        #expect(IslandTab.order(stored: mine).map(\.rawValue) == mine)
    }

    @Test
    func myspaceTakesTheOldRemindersTabsPlaceWhenItCameFirst() {
        // Reminders before Myspace: the merged tab sits where Reminders was.
        #expect(
            IslandTab.order(stored: ["agents", "reminders", "music", "myspace", "mirror", "system", "gadgets"])
                == [.agents, .myspace, .music, .mirror, .system, .gadgets, .tools, .shelf]
        )
        // Myspace first: it keeps its place.
        #expect(
            IslandTab.order(stored: ["myspace", "agents", "reminders", "music", "mirror", "system", "gadgets"])
                == [.myspace, .agents, .music, .mirror, .system, .gadgets, .tools, .shelf]
        )
    }

    @Test
    func myspaceStaysOffOnlyIfBothOldTabsWere() {
        #expect(IslandTab.hidden(legacyStored: ["myspace", "reminders", "music"]) == [.myspace, .music])
        // Reminders was still on: its reminders are in Myspace now.
        #expect(IslandTab.hidden(legacyStored: ["myspace", "music"]) == [.music])
        #expect(IslandTab.hidden(legacyStored: ["reminders"]) == [])
        #expect(IslandTab.hidden(legacyStored: []) == [])
    }

    @Test
    func theOldRemindersSettingsPageOpensMyspace() {
        #expect(SettingsTab.route("reminders")?.tab == .myspace)
        #expect(SettingsTab.allCases.allSatisfy { $0.rawValue != "reminders" })
    }

    @Test
    func draggingTakesTheTargetsPlaceInBothDirections() {
        let start: [IslandTab] = [.agents, .music, .myspace, .gadgets, .mirror, .system]
        #expect(IslandTab.order(start, moving: .mirror, onto: .agents) == [.mirror, .agents, .music, .myspace, .gadgets, .system])
        #expect(IslandTab.order(start, moving: .agents, onto: .mirror) == [.music, .myspace, .gadgets, .mirror, .agents, .system])
    }

    @Test
    func movingStopsAtTheEnds() {
        let start: [IslandTab] = [.agents, .music, .myspace, .gadgets, .mirror, .system]
        #expect(IslandTab.order(start, moving: .agents, by: -1) == start)
        #expect(IslandTab.order(start, moving: .system, by: 1) == start)
        #expect(IslandTab.order(start, moving: .music, by: 1) == [.agents, .myspace, .music, .gadgets, .mirror, .system])
    }
}
