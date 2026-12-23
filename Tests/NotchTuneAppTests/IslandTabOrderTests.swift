import Testing
@testable import NotchTuneApp

struct IslandTabOrderTests {
    @Test
    func aSavedOrderIsRestored() {
        let order = IslandTab.order(stored: ["mirror", "agents", "music", "shelf", "system", "gadgets"])
        #expect(order == [.mirror, .agents, .music, .shelf, .system, .gadgets, .tools, .dotStudio])
    }

    @Test
    func aSavedOrderIsAlwaysEveryTabExactlyOnce() {
        // Nothing saved yet.
        #expect(IslandTab.order(stored: []) == IslandTab.allCases)
        // Unknown names, repeats, and a tab added since it was saved.
        let order = IslandTab.order(stored: ["music", "calculator", "music", "agents"])
        #expect(order == [.music, .agents, .mirror, .system, .shelf, .gadgets, .tools, .dotStudio])
    }

    @Test
    func anOrderNobodyRearrangedFollowsTheDefault() {
        #expect(IslandTab.allCases == [.agents, .music, .mirror, .system, .shelf, .gadgets, .tools, .dotStudio])
        for former in IslandTab.formerDefaultOrders {
            #expect(IslandTab.order(stored: former) == IslandTab.allCases)
        }
        // A rearranged one is the user's.
        let mine = ["agents", "shelf", "music", "mirror", "system", "gadgets", "tools", "dotstudio"]
        #expect(IslandTab.order(stored: mine).map(\.rawValue) == mine)
    }

    @Test
    func theShelfTakesTheFirstPlaceMyspaceOrRemindersHad() {
        #expect(
            IslandTab.order(stored: ["agents", "music", "mirror", "system", "gadgets", "myspace"])
                == [.agents, .music, .mirror, .system, .gadgets, .shelf, .tools, .dotStudio]
        )
        #expect(
            IslandTab.order(stored: ["agents", "reminders", "music", "myspace", "mirror", "system", "gadgets"])
                == [.agents, .shelf, .music, .mirror, .system, .gadgets, .tools, .dotStudio]
        )
        #expect(
            IslandTab.order(stored: ["myspace", "agents", "reminders", "music", "shelf", "mirror", "system", "gadgets"])
                == [.shelf, .agents, .music, .mirror, .system, .gadgets, .tools, .dotStudio]
        )
    }

    @Test
    func turningMyspaceOffTurnedTheShelfOff() {
        #expect(IslandTab.hidden(stored: ["myspace", "music"]) == [.shelf, .music])
        #expect(IslandTab.hidden(stored: ["reminders"]) == [])
        // Older still, when Reminders was its own tab: off only if both were.
        #expect(IslandTab.hidden(legacyStored: ["myspace", "reminders", "music"]) == [.shelf, .music])
        #expect(IslandTab.hidden(legacyStored: ["myspace", "music"]) == [.music])
        #expect(IslandTab.hidden(legacyStored: ["reminders"]) == [])
        #expect(IslandTab.hidden(legacyStored: []) == [])
    }

    @Test
    func theOldPagesOpenTheShelf() {
        for name in IslandTab.shelvedNames {
            #expect(SettingsTab.route(name)?.tab == .shelf)
            #expect(SettingsTab(rawValue: name) == nil && IslandTab(rawValue: name) == nil)
        }
    }

    @Test
    func draggingTakesTheTargetsPlaceInBothDirections() {
        let start: [IslandTab] = [.agents, .music, .shelf, .gadgets, .mirror, .system]
        #expect(IslandTab.order(start, moving: .mirror, onto: .agents) == [.mirror, .agents, .music, .shelf, .gadgets, .system])
        #expect(IslandTab.order(start, moving: .agents, onto: .mirror) == [.music, .shelf, .gadgets, .mirror, .agents, .system])
    }

    @Test
    func movingStopsAtTheEnds() {
        let start: [IslandTab] = [.agents, .music, .shelf, .gadgets, .mirror, .system]
        #expect(IslandTab.order(start, moving: .agents, by: -1) == start)
        #expect(IslandTab.order(start, moving: .system, by: 1) == start)
        #expect(IslandTab.order(start, moving: .music, by: 1) == [.agents, .shelf, .music, .gadgets, .mirror, .system])
        // Past one that isn't listed, in one go.
        let absent: [IslandTab] = [.agents, .music, .dotStudio, .shelf], listed: [IslandTab] = [.agents, .music, .shelf]
        #expect(IslandTab.order(absent, moving: .music, by: 1, among: listed).filter { $0 != .dotStudio } == [.agents, .shelf, .music])
        #expect(IslandTab.order(absent, moving: .shelf, by: 1, among: listed) == absent)
    }
}
