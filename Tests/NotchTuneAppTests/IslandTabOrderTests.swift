import Testing
@testable import NotchTuneApp

struct IslandTabOrderTests {
    @Test
    func aSavedOrderIsRestored() {
        let order = IslandTab.order(stored: ["mirror", "agents", "music", "reminders", "myspace", "system", "gadgets"])
        #expect(order == [.mirror, .agents, .music, .reminders, .myspace, .system, .gadgets])
    }

    @Test
    func aSavedOrderIsAlwaysEveryTabExactlyOnce() {
        // Nothing saved yet.
        #expect(IslandTab.order(stored: []) == IslandTab.allCases)
        // Unknown names, repeats, and a tab added since it was saved.
        let order = IslandTab.order(stored: ["music", "calculator", "music", "agents"])
        #expect(order == [.music, .agents, .mirror, .system, .myspace, .reminders, .gadgets])
    }

    @Test
    func theDefaultPutsMirrorAndVitalsBeforeMyspaceAndReminders() {
        #expect(IslandTab.allCases == [.agents, .music, .mirror, .system, .myspace, .reminders, .gadgets])
        // An order nobody rearranged follows the new default…
        for former in IslandTab.formerDefaultOrders {
            #expect(IslandTab.order(stored: former) == IslandTab.allCases)
        }
        // …but a rearranged one is the user's.
        let mine = ["agents", "myspace", "music", "reminders", "mirror", "system", "gadgets"]
        #expect(IslandTab.order(stored: mine).map(\.rawValue) == mine)
    }

    @Test
    func draggingTakesTheTargetsPlaceInBothDirections() {
        let start: [IslandTab] = [.agents, .music, .myspace, .reminders, .mirror, .system]
        #expect(IslandTab.order(start, moving: .mirror, onto: .agents) == [.mirror, .agents, .music, .myspace, .reminders, .system])
        #expect(IslandTab.order(start, moving: .agents, onto: .mirror) == [.music, .myspace, .reminders, .mirror, .agents, .system])
    }

    @Test
    func movingStopsAtTheEnds() {
        let start: [IslandTab] = [.agents, .music, .myspace, .reminders, .mirror, .system]
        #expect(IslandTab.order(start, moving: .agents, by: -1) == start)
        #expect(IslandTab.order(start, moving: .system, by: 1) == start)
        #expect(IslandTab.order(start, moving: .music, by: 1) == [.agents, .myspace, .music, .reminders, .mirror, .system])
    }
}
