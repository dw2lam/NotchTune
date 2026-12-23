import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Testing
@testable import NotchTuneApp

private func window(
    _ id: CGWindowID, _ name: String = "App", pid: pid_t = 20, _ title: String = "", isMinimized: Bool = false,
    isHidden: Bool = false, isElsewhere: Bool = false, frame: CGRect = CGRect(x: 10, y: 10, width: 500, height: 400)
) -> AppWindow {
    AppWindow(
        app: RunningApp(pid: pid, bundleID: "test.\(name.lowercased())", name: name, isHidden: isHidden),
        handle: id == 0 ? nil : WindowHandle(pid: pid, id: id), title: title, frame: frame, isMinimized: isMinimized,
        isElsewhere: isElsewhere
    )
}

struct WindowCatalogTests {
    private let app = RunningApp(pid: 20, bundleID: "test.notes", name: "Notes")

    private func build(
        _ server: [ServerWindow], _ listed: [pid_t: [WindowInfo]], titlesAreKnown: Bool = true, spaces: [CGWindowID: [UInt64]] = [:],
        closed: Set<CGWindowID> = [], isHidden: Bool = false, parksWindows: Bool = false
    ) -> [AppWindow] {
        var app = app
        app.isHidden = isHidden
        return WindowCatalog.build(
            apps: [app], server: server, listed: listed, visibleSpaces: [1], titlesAreKnown: titlesAreKnown,
            parksWindows: parksWindows, spaces: { spaces[$0] }, isClosed: { closed.contains($0) }
        )
    }

    private func info(_ id: CGWindowID, _ title: String = "", isStandard: Bool = true, isMinimized: Bool = false) -> WindowInfo {
        WindowInfo(
            handle: WindowHandle(pid: 20, id: id), title: title, frame: CGRect(x: 0, y: 0, width: 600, height: 400),
            isMinimized: isMinimized, isStandard: isStandard
        )
    }

    private func server(_ id: CGWindowID, _ title: String = "", isOnScreen: Bool = true) -> ServerWindow {
        ServerWindow(id: id, pid: 20, frame: CGRect(x: 0, y: 0, width: 600, height: 400), title: title, isOnScreen: isOnScreen)
    }

    @Test
    func listsFrontToBackAndLeavesOutPalettes() {
        let windows = build([server(2), server(1), server(3)], [20: [info(1), info(2), info(3, isStandard: false)]])
        #expect(windows.map(\.id) == ["w2", "w1"])
    }

    @Test
    func findsWindowsOnOtherSpacesButNotLeftovers() {
        let windows = build(
            [server(1), server(4, "Far", isOnScreen: false), server(5, "Leftover", isOnScreen: false), server(6, isOnScreen: false)],
            [20: [info(1)]], spaces: [1: [1], 4: [2], 5: [], 6: [2]]
        )
        #expect(windows.map(\.id) == ["w1", "w4"])
        #expect(windows[1].isElsewhere && windows[1].title == "Far")
        // Without Screen Recording no title is known, so none is required.
        #expect(build([server(1), server(6, isOnScreen: false)], [20: [info(1)]], titlesAreKnown: false, spaces: [6: [2]]).count == 2)
    }

    @Test
    func aClosedWindowIsNotOnAnotherDesktopButItsAppRemembersWhere() {
        let kept = [server(4, "Far", isOnScreen: false), server(5, "Older", isOnScreen: false)]
        let spaces: [CGWindowID: [UInt64]] = [1: [1], 4: [2], 5: [3], 6: [1, 2, 3], 7: [2]]
        #expect(build([server(1)] + kept, [20: [info(1)]], spaces: spaces, closed: [4, 5]).map(\.id) == ["w1"])
        let empty = build(kept, [20: []], spaces: spaces, closed: [4, 5])
        #expect(empty.map(\.id) == ["a20"] && empty[0].desktop == 2)
        // One that was on every desktop says nothing about where.
        #expect(build([server(6, "Pinned", isOnScreen: false)], [20: []], spaces: spaces, closed: [6])[0].desktop == nil)
        // Hiding an app takes its windows off the screen as well.
        let hidden = build(kept, [20: []], spaces: spaces, closed: [4, 5], isHidden: true)
        #expect(hidden.map(\.id) == ["w4", "w5"] && hidden[0].isElsewhere)
        let minimized = build([server(7, "Down", isOnScreen: false)], [20: [info(7, "Down", isMinimized: true)]], spaces: spaces)
        #expect(minimized[0].desktop == 2 && !minimized[0].isElsewhere)
    }

    /// The report: an app's one window, and the surfaces macOS gives every
    /// app, 64x64 and one a menu bar high for each desktop. Here the app lists
    /// them all as windows, some twice.
    @Test
    func surfacesAnAppListsAreNoWindows() {
        func surface(_ id: CGWindowID, _ size: CGSize, isOnScreen: Bool = false, alpha: Double = 1) -> (ServerWindow, WindowInfo) {
            let frame = CGRect(origin: .zero, size: size)
            return (ServerWindow(id: id, pid: 20, alpha: alpha, frame: frame, isOnScreen: isOnScreen),
                    WindowInfo(handle: WindowHandle(pid: 20, id: id), frame: frame))
        }
        let square = surface(2, CGSize(width: 64, height: 64))
        let strips = (3...6).map { surface($0, CGSize(width: 1800, height: 39)) }
        let seen = [
            surface(7, CGSize(width: 1, height: 1), isOnScreen: true), surface(8, CGSize(width: 64, height: 64), isOnScreen: true),
            surface(9, CGSize(width: 900, height: 700), isOnScreen: true, alpha: 0),
        ]
        let all = [square] + strips + seen
        let spaces = Dictionary(uniqueKeysWithValues: (1...9).map { (CGWindowID($0), [UInt64(1 + $0 % 2)]) })
        let windows = build([server(1, "Main")] + all.map(\.0), [20: [info(1, "Main"), info(1, "Main")] + all.map(\.1) + [info(99, "Gone")]], spaces: spaces)
        #expect(windows.map(\.id) == ["w1"])
        // A rolled-up note is small, but there.
        var note = surface(10, CGSize(width: 300, height: 18), isOnScreen: true)
        note.1.title = "Shopping"
        #expect(build([note.0], [20: [note.1]]).map(\.id) == ["w10"])
    }

    @Test
    func aWindowItsAppPutAwayIsNotListed() {
        let kept = [server(1, "Main"), server(2, "Kept", isOnScreen: false)]
        let both: [pid_t: [WindowInfo]] = [20: [info(1, "Main"), info(2, "Kept")]]
        #expect(build(kept, both, spaces: [1: [1], 2: [1]]).map(\.id) == ["w1"], "its desktop is showing, and it isn't")
        #expect(build(kept, both, spaces: [1: [1], 2: []]).map(\.id) == ["w1"], "on no desktop")
        #expect(build(kept, both, spaces: [1: [1], 2: [2]], closed: [2]).map(\.id) == ["w1"])
        // Real ones that aren't in view all stay.
        #expect(build(kept, both, spaces: [1: [1], 2: [2]]).map(\.id) == ["w1", "w2"], "on another desktop")
        #expect(build(kept, both).map(\.id) == ["w1", "w2"], "nobody knows")
        #expect(build(kept, both, spaces: [1: [1], 2: [1]], parksWindows: true).map(\.id) == ["w1", "w2"], "put aside by Stage Manager")
        #expect(build(kept, both, spaces: [1: [1], 2: [1]], isHidden: true).count == 2)
        let minimized: [pid_t: [WindowInfo]] = [20: [info(1, "Main"), info(2, "Kept", isMinimized: true)]]
        #expect(build(kept, minimized, spaces: [1: [1], 2: [1]]).map(\.id) == ["w1", "w2"])
        // Its app has none left, and opens the next where that one was.
        let empty = build([kept[1]], [20: [info(2, "Kept")]], spaces: [2: [1]])
        #expect(empty.map(\.id) == ["a20"] && empty[0].desktop == 1)
    }

    /// A blank tile that opens nothing.
    @Test
    func anAppWithNoWindowIsListedOnlyIfPickingItOpensOne() {
        func list(_ apps: [RunningApp], _ listed: [pid_t: [WindowInfo]]) -> [String] {
            WindowCatalog.build(
                apps: apps, server: [server(1, "Main")], listed: listed, visibleSpaces: [1], titlesAreKnown: true, spaces: { _ in [1] }
            ).map(\.id)
        }
        let main = RunningApp(pid: 20, bundleID: "test.term", name: "Term", bundlePath: "/Applications/Term.app")
        let copy = RunningApp(pid: 21, bundleID: "test.term", name: "Term", bundlePath: "/Applications/Term.app")
        #expect(list([copy, main], [20: [info(1, "Main")], 21: []]) == ["w1"], "another copy has the window")
        #expect(list([main, copy], [20: [], 21: []]) == ["a20"], "neither has: once")
        let helper = RunningApp(pid: 22, bundleID: "test.term.helper", name: "Term", bundlePath: "/Applications/Term.app/Contents/Helpers/Term Helper.app")
        let process = RunningApp(pid: 23, bundleID: nil, name: "java")
        #expect(list([main, helper, process], [20: [info(1, "Main")], 22: [], 23: []]) == ["w1"])
        // Windows of theirs are windows, and an app that comes in another is one.
        #expect(list([helper], [22: [info(1, "Main")]]) == ["w1"])
        let simulator = RunningApp(pid: 24, bundleID: "test.sim", name: "Simulator", bundlePath: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app")
        #expect(list([simulator], [24: []]) == ["a24"])
    }

    @Test
    func anAppThatDoesNotAnswerStillShowsWhatIsOnScreen() {
        #expect(build([server(1, "A"), server(2, "B", isOnScreen: false)], [:]).map(\.id) == ["w1"])
        #expect(build([server(3), server(1, "A")], [:]).map(\.id) == ["w1"], "a part of it")
        #expect(build([server(3)], [:], titlesAreKnown: false).map(\.id) == ["w3"])
        let empty = build([], [20: []])
        #expect(empty.count == 1 && empty[0].handle == nil && empty[0].id == "a20")
    }

    @Test
    func lastUsedComesFirst() {
        let windows = [window(1), window(2), window(3), window(0, pid: 21)]
        #expect(WindowCatalog.byUse(windows, uses: [3: 5, 2: 9], appUses: [21: 7]).map(\.id) == ["w2", "a21", "w3", "w1"])
    }

    @Test
    func saysWhyAWindowIsNotInView() {
        #expect(window(1, "Notes", "Shopping", isMinimized: true).spokenLabel == "Shopping, Notes, minimized")
        #expect(window(0, "Notes").spokenLabel == "Notes, no open window")
    }
}

struct SwitcherSessionTests {
    private let windows = [window(1, "Mail", pid: 1, "Inbox"), window(2, "Notes", pid: 2, "Café list"), window(3, "Maps", pid: 3, "Toronto")]
    private let screens = [
        WindowScreen(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), visibleFrame: CGRect(x: 0, y: 30, width: 1000, height: 700)),
        WindowScreen(id: 2, frame: CGRect(x: 1000, y: 0, width: 1000, height: 800), visibleFrame: CGRect(x: 1000, y: 0, width: 1000, height: 800)),
    ]

    @Test
    func theFirstPressSkipsTheWindowInFront() {
        #expect(SwitcherSession(windows, current: 1, steps: 1).selected == "w2")
        #expect(SwitcherSession(windows, current: 1, steps: 2).selected == "w3")
        #expect(SwitcherSession(windows, current: 1, steps: -1).selected == "w3")
        // The front app has no window in the list: the first is already another.
        #expect(SwitcherSession(windows, current: 99, steps: 1).selected == "w1")
        #expect(SwitcherSession([windows[0]], current: 1, steps: 1).selected == "w1")
        #expect(SwitcherSession([], current: 1, steps: 1).selection == nil)
    }

    @Test
    func movingGoesAroundUnlessTheKeyIsHeld() {
        var session = SwitcherSession(windows, current: 1, steps: 2)
        session.move(1, wraps: false)
        #expect(session.selected == "w3")
        session.move(1)
        #expect(session.selected == "w1")
        session.move(-1)
        #expect(session.selected == "w3")
    }

    @Test
    func rowsMoveUpAndDown() {
        var session = SwitcherSession((1...5).map { window($0) }, current: nil, steps: 1)
        session.moveRow(-1, columns: 3)
        #expect(session.selected == "w1")
        session.moveRow(1, columns: 3)
        #expect(session.selected == "w4")
        session.select("w3")
        session.moveRow(1, columns: 3)
        #expect(session.selected == "w5")
        session.moveRow(1, columns: 3)
        #expect(session.selected == "w5")
    }

    @Test
    func searchingFindsTitlesAndAppsWithoutAccents() {
        var session = SwitcherSession(windows, current: 1, steps: 1)
        session.type("x")
        #expect(session.query.isEmpty)
        session.startSearch()
        for letter in "cafe" { session.type(String(letter)) }
        #expect(session.items.map(\.id) == ["w2"] && session.selected == "w2")
        session.type(" maps")
        #expect(session.items.isEmpty && session.selection == nil)
        session.move(1)
        for _ in 0..<9 { session.deleteBackward() }
        #expect(session.query.isEmpty && session.items.count == 3)
        // Names that start with the text come first.
        #expect(SwitcherFilter.search([window(1, "Mail", "Trip to"), window(2, "Tot", "x")], "to").map(\.id) == ["w2", "w1"])
    }

    @Test
    func aClosedWindowPassesTheSelectionToItsNeighbor() {
        var session = SwitcherSession(windows, current: 1, steps: 1)
        session.refresh([windows[2], windows[0]])
        #expect(session.items.map(\.id) == ["w1", "w3"] && session.selected == "w3")
        session.refresh([windows[0]])
        #expect(session.selected == "w1")
        session.refresh([])
        #expect(session.selection == nil)
    }

    private func filter(_ windows: [AppWindow], scope: SwitcherScope = .everything, _ change: (inout SwitcherOptions) -> Void) -> [String] {
        var options = SwitcherOptions()
        change(&options)
        return SwitcherFilter.apply(windows, options: options, scope: scope, screens: screens, display: screens[0]).map(\.id)
    }

    @Test
    func filtersLeaveOutOrMoveToTheEnd() {
        let list = [
            window(1, isMinimized: true), window(2, "Hid", pid: 21, isHidden: true), window(3, "Far", pid: 22, isElsewhere: true),
            window(0, "Empty", pid: 23), window(4, "Side", pid: 24, frame: CGRect(x: 1200, y: 0, width: 300, height: 300)),
        ]
        #expect(filter(list) { _ in } == ["w3", "w4", "w1", "w2", "a23"])
        #expect(filter(list) { $0.showsEmptyApps = false; $0.minimized = .inOrder; $0.hidden = .hide } == ["w1", "w3", "w4"])
        #expect(filter(list) { $0.minimized = .hide; $0.hidden = .inOrder } == ["w2", "w3", "w4", "a23"])
        #expect(filter(list) { $0.showsEmptyApps = false; $0.onlyThisSpace = true; $0.onlyThisDisplay = true; $0.excluded = ["test.hid"] } == ["w1"])
        // The front app's own list ignores filters meant for the whole one.
        #expect(filter(list, scope: .app(20)) { $0.minimized = .hide } == ["w1"])
    }

    @Test
    func oneEntryPerAppPrefersAWindowInView() {
        let list = [window(1, isMinimized: true), window(2, "Mail", pid: 21, "Inbox"), window(3), window(4, "Mail", pid: 21, "Sent")]
        #expect(filter(list) { $0.entries = .apps } == ["w2", "w3"])
    }

    @Test
    func theListFitsItsDisplay() {
        let area = CGSize(width: 1440, height: 860)
        for look in SwitcherLook.allCases {
            for size in PreviewSize.allCases {
                for count in [0, 1, 3, 7, 16, 60] {
                    let layout = SwitcherLayout(look: look, size: size, count: count, on: area)
                    #expect(layout.size.width <= area.width && layout.size.height <= area.height)
                    #expect(layout.columns >= 1)
                }
            }
        }
        let few = SwitcherLayout(look: .pictures, size: .medium, count: 4, on: area)
        #expect(few.columns == 4 && !few.scrolls && few.picture == PreviewSize.medium.width)
        #expect(SwitcherLayout(look: .pictures, size: .medium, count: 8, on: area).columns == 4)
        // More windows: smaller pictures first, then scrolling.
        #expect(SwitcherLayout(look: .pictures, size: .large, count: 16, on: area).picture < PreviewSize.large.width)
        #expect(SwitcherLayout(look: .pictures, size: .large, count: 60, on: area).scrolls)
    }

    @Test
    func keysMeanTypingOnlyWhileSearching() {
        func read(_ code: UInt16, _ name: String, searching: Bool = false, keys: Bool = true, shift: Bool = false) -> SwitcherKey {
            SwitcherKey.read(code, name: name, isShifted: shift, trigger: 50, isSearching: searching, hasKeys: keys)
        }
        #expect(read(48, "⇥") == .move(1) && read(48, "⇥", shift: true) == .move(-1))
        #expect(read(50, "`") == .move(1) && read(50, "`", searching: true) == .type("`"))
        #expect(read(13, "W") == .close && read(13, "W", searching: true) == .type("w"))
        #expect(read(13, "W", keys: false) == .ignore)
        // By letter, not by place: on a French keyboard Q is where A was.
        #expect(read(0, "Q") == .quit)
        #expect(read(49, "Space") == .search && read(49, "Space", searching: true) == .type(" "))
        #expect(read(122, "F1", searching: true) == .ignore)
    }
}

final class FakeSystemShortcuts: @unchecked Sendable {
    private let lock = NSLock()
    private var _on: Set<Int32> = [1, 2, 27]
    var canChange = true
    var refuses = false
    var on: Set<Int32> { get { lock.withLock { _on } } set { lock.withLock { _on = newValue } } }

    var shortcuts: SystemShortcuts {
        SystemShortcuts(canChange: { self.canChange }, isOn: { self.on.contains($0) }, set: { id, isOn in
            if self.refuses, !isOn { return false }
            if isOn { self.on.insert(id) } else { self.on.remove(id) }
            return true
        })
    }
}

@MainActor
final class FakeSwitcherPanel: SwitcherPresenting {
    var model: SwitcherModel?
    var actions = SwitcherActions()
    var frame = CGRect.zero
    var shows = 0
    func show(_ model: SwitcherModel, frame: CGRect, actions: SwitcherActions) {
        self.model = model
        self.frame = frame
        self.actions = actions
        shows += 1
    }
    func hide() { model = nil }
    func announce(_ text: String) {}
}

@MainActor
struct AppSwitcherModuleTests {
    private static let names: [UInt16: String] = [0: "A", 12: "Q", 13: "W", 2: "D", 46: "M", 4: "H", 17: "T"]
    private let option = CGEventFlags.maskAlternate

    private func run(
        change: (ToolContext) -> Void = { _ in },
        _ body: (FakeDesktop, AppSwitcherModule, WindowHub, FakeSwitcherPanel, FakeSystemShortcuts) async throws -> Void
    ) async rethrows {
        try await withFakeDesktop { desktop, context in
            desktop.addApp(20, "Notes")
            desktop.addApp(21, "Mail")
            desktop.addApp(22, "Maps")
            desktop.addWindow(1, of: 20, "Shopping")
            desktop.addWindow(2, of: 21, "Inbox")
            desktop.addWindow(3, of: 22, "Toronto")
            desktop.addWindow(4, of: 20, "Recipes")
            change(context)
            let hub = desktop.hub(), panel = FakeSwitcherPanel(), system = FakeSystemShortcuts()
            let module = AppSwitcherModule(
                context: context, hub: hub, presenter: panel, system: system.shortcuts, keyName: { Self.names[$0] ?? "?" }
            )
            #expect(desktop.taps.isEmpty)
            module.start()
            module.start()
            // Nothing listens to the keyboard until the shortcut is pressed.
            #expect(desktop.runningTaps.isEmpty)
            await eventually { desktop.observedApps == [20] }
            try await body(desktop, module, hub, panel, system)
            module.stop()
            #expect(desktop.runningTaps.isEmpty && desktop.observedApps.isEmpty)
            #expect(panel.model == nil && hub.shortcuts.shortcut("appSwitcher.open") == nil)
            #expect(system.on == [1, 2, 27])
        }
    }

    @Test
    func holdingAndLettingGoSwitchesToTheLastWindow() async {
        await run { desktop, _, hub, panel, _ in
            desktop.flags = option
            desktop.press(hub, "appSwitcher.open")
            await eventually { panel.model != nil }
            #expect(panel.model?.session.items.map(\.id) == ["w1", "w2", "w3", "w4"])
            #expect(panel.model?.session.selected == "w2")
            #expect(desktop.send(.keyDown, flags: option, key: 48))
            await eventually { panel.model?.session.selected == "w3" }
            #expect(desktop.send(.keyUp, flags: option, key: 48))
            desktop.flags = []
            #expect(!desktop.send(.flagsChanged, key: 58))
            await eventually { desktop.log.contains("forward 3") }
            #expect(panel.model == nil && desktop.runningTaps.isEmpty)
        }
    }

    @Test
    func aQuickTapSwitchesWithoutShowingAnything() async {
        await run { desktop, module, hub, panel, _ in
            desktop.press(hub, "appSwitcher.open")
            await eventually { desktop.log.contains("forward 2") }
            #expect(panel.shows == 0 && !module.isOpen)
        }
    }

    /// Presses the shortcut and picks an entry, by what's typed on its card.
    private func pick(_ id: String, _ desktop: FakeDesktop, _ hub: WindowHub, _ panel: FakeSwitcherPanel) async {
        desktop.flags = option
        desktop.press(hub, "appSwitcher.open")
        await eventually { panel.model != nil }
        guard let window = panel.model?.session.items.first(where: { $0.id == id }) else {
            Issue.record("\(id) isn't in \(panel.model?.session.items.map(\.id) ?? [])")
            return
        }
        desktop.log = []
        panel.actions.choose(window)
        desktop.flags = []
    }

    @Test
    func anAppOnAnotherDesktopTakesYouThere() async {
        for entries in SwitcherEntries.allCases {
            await run(change: { OptionStore(.appSwitcher, in: $0.defaults).set("entries", entries.rawValue) }) { desktop, _, hub, panel, _ in
                desktop.rows = [DesktopRow(desktops: [1, 2, 3], current: 1)]
                desktop.addWindow(5, of: 22, "Ottawa") { $0.spaces = [3]; $0.isListed = false; $0.isOnScreen = false }
                desktop.windows.removeAll { $0.info.handle.id == 3 }
                await pick("w5", desktop, hub, panel)
                await eventually { desktop.log.contains("forward 5") }
                #expect(desktop.rows[0].current == 3 && desktop.front == 22)
            }
        }
    }

    @Test
    func aClosedAppOpensOnTheDesktopItWasLastOn() async {
        for returns in [true, false] {
            await run(change: { OptionStore(.appSwitcher, in: $0.defaults).set("returnsToDesktop", returns) }) { desktop, module, hub, panel, _ in
                desktop.rows = [DesktopRow(desktops: [1, 2], current: 1)]
                desktop.windows[0].spaces = [2]
                await desktop.fire(kAXFocusedWindowChangedNotification, 20, 1)
                desktop.windows.removeAll { $0.info.handle.pid == 20 }
                #expect(module.tracker.desktop(of: AppWindow(app: desktop.apps[0], handle: nil)) == 2)
                await pick("a20", desktop, hub, panel)
                await eventually { desktop.log.contains("reopen 20") }
                #expect(desktop.log == (returns ? ["right", "desktop 2"] : []) + ["activate 20", "reopen 20"])
            }
        }
    }

    /// Dragged to another desktop, then minimized without leaving the app.
    @Test
    func aMovedWindowOpensWhereItWasMovedTo() async {
        await run { desktop, module, _, _, _ in
            desktop.rows = [DesktopRow(desktops: [1, 2], current: 1)]
            desktop.windows[0].spaces = [2]
            await desktop.fire(kAXFocusedWindowChangedNotification, 20, 1)
            @MainActor func desktopNow(_ live: UInt64?) -> UInt64? {
                module.tracker.desktop(of: AppWindow(app: desktop.apps[0], handle: WindowHandle(pid: 20, id: 1), isMinimized: true, desktop: live))
            }
            #expect(desktopNow(1) == 1 && desktopNow(nil) == 2)
        }
    }

    @Test
    func aMinimizedWindowOpensOnTheDesktopItWasLastOn() async {
        await run { desktop, _, hub, panel, _ in
            desktop.rows = [DesktopRow(desktops: [1, 2], current: 1)]
            desktop.addWindow(5, of: 22, "Ottawa", isMinimized: true) { $0.spaces = [2] }
            await pick("w5", desktop, hub, panel)
            await eventually { desktop.log.contains("raise 5") }
            #expect(desktop.log.prefix(5) == ["right", "desktop 2", "restore 5", "forward 5", "raise 5"])
        }
    }

    @Test
    func aPressSeenTwiceCountsOnce() async {
        await run { desktop, _, hub, panel, _ in
            desktop.flags = option
            desktop.press(hub, "appSwitcher.open")
            await eventually { panel.model != nil }
            desktop.press(hub, "appSwitcher.open")
            desktop.send(.keyDown, flags: option, key: 48)
            // The arrow is taken after the key before it.
            desktop.send(.keyDown, flags: option, key: 124)
            await eventually { panel.model?.session.selected == "w4" }
            // The other way around, and going back.
            desktop.send(.keyDown, flags: [option, .maskShift], key: 48)
            await eventually { panel.model?.session.selected == "w3" }
            desktop.press(hub, "appSwitcher.open.reverse")
            #expect(panel.model?.session.selected == "w3")
            desktop.press(hub, "appSwitcher.open.reverse")
            #expect(panel.model?.session.selected == "w2")
        }
    }

    @Test
    func escapeAndClicksOutsideCancel() async {
        await run { desktop, module, hub, panel, _ in
            desktop.flags = option
            desktop.press(hub, "appSwitcher.open")
            await eventually { panel.model != nil }
            #expect(desktop.send(.keyDown, flags: option, key: 53))
            await eventually { !module.isOpen }
            // Still held, it doesn't reach the app underneath.
            #expect(desktop.send(.keyDown, flags: option, key: 53, isRepeat: true))
            #expect(desktop.send(.keyUp, flags: option, key: 53))
            await eventually { desktop.runningTaps.isEmpty }

            desktop.press(hub, "appSwitcher.open")
            await eventually { panel.model != nil }
            #expect(!desktop.send(.leftMouseDown, at: panel.frame.center))
            try? await Task.sleep(for: .milliseconds(30))
            #expect(module.isOpen)
            #expect(!desktop.send(.leftMouseDown, at: CGPoint(x: 5, y: 990)))
            await eventually { !module.isOpen }
            #expect(!desktop.log.contains { $0.hasPrefix("forward") })
        }
    }

    @Test
    func searchKeepsTheListOpenAndReturnChooses() async {
        await run { desktop, module, hub, panel, _ in
            desktop.flags = option
            desktop.press(hub, "appSwitcher.open")
            await eventually { panel.model != nil }
            desktop.send(.keyDown, flags: option, key: 49)
            await eventually { panel.model?.session.isSearching == true }
            desktop.flags = []
            desktop.send(.flagsChanged, key: 58)
            desktop.send(.keyDown, key: 17)
            await eventually { panel.model?.session.query == "t" }
            #expect(panel.model?.session.selected == "w3")
            #expect(module.isOpen)
            desktop.send(.keyDown, key: 36)
            desktop.send(.keyUp, key: 36)
            await eventually { desktop.log.contains("forward 3") }
        }
    }

    @Test
    func theSecondShortcutShowsOnlyTheFrontAppsWindows() async {
        await run { desktop, _, hub, panel, _ in
            desktop.flags = option
            desktop.press(hub, "appSwitcher.appWindows")
            await eventually { panel.model != nil }
            #expect(panel.model?.session.items.map(\.id) == ["w1", "w4"] && panel.model?.session.selected == "w4")
        }
    }

    @Test
    func keysActOnTheSelectedWindow() async {
        await run { desktop, _, hub, panel, _ in
            desktop.flags = option
            desktop.press(hub, "appSwitcher.open")
            await eventually { panel.model != nil }
            desktop.send(.keyDown, flags: option, key: 13)
            await eventually { desktop.log.contains("close 2") }
            // Its app has none left, and stays to be opened again.
            await eventually { panel.model?.session.items.map(\.id) == ["w1", "w3", "w4", "a21"] }
            #expect(panel.model?.session.selected == "w3")
            desktop.send(.keyDown, flags: option, key: 46)
            await eventually { desktop.log.contains("minimize 3") }
            await eventually { panel.model?.session.items.first { $0.id == "w3" }?.isMinimized == true }
            desktop.send(.keyDown, flags: option, key: 12)
            await eventually { desktop.log.contains("quit 22") }
        }
    }

    @Test
    func thePointerSelectsOnlyOnceItMoves() async throws {
        try await run { desktop, _, hub, panel, _ in
            desktop.flags = option
            desktop.press(hub, "appSwitcher.open")
            await eventually { panel.model != nil }
            let last = try #require(panel.model?.session.items.last)
            panel.actions.point(last)
            #expect(panel.model?.session.selected == "w2")
            desktop.pointer = CGPoint(x: 300, y: 300)
            panel.actions.point(last)
            #expect(panel.model?.session.selected == "w4")
            // The keys may scroll the list under a pointer that rests.
            desktop.press(hub, "appSwitcher.open")
            let chosen = panel.model?.session.selected
            #expect(chosen != "w4")
            panel.actions.point(last)
            #expect(panel.model?.session.selected == chosen)
            desktop.pointer = CGPoint(x: 310, y: 300)
            panel.actions.point(last)
            #expect(panel.model?.session.selected == "w4")
            panel.actions.choose(last)
            await eventually { desktop.log.contains("forward 4") }
        }
    }

    /// "Only chosen apps" in System Settings: the rest answer nothing.
    @Test
    func anAppThatIsNotAllowedStillShowsWhatIsOnScreen() async {
        await run { desktop, _, hub, panel, _ in
            desktop.silent = [21]
            desktop.flags = option
            desktop.press(hub, "appSwitcher.open")
            await eventually { panel.model != nil }
            #expect(panel.model?.session.items.map(\.id).sorted() == ["w1", "w2", "w3", "w4"])
            desktop.flags = []
            await eventually { desktop.log.contains("forward 2") }
        }
    }

    @Test
    func stayingOpenWatchesNoKeys() async {
        await run { desktop, module, hub, panel, _ in
            module.options.value.staysOpen = true
            desktop.press(hub, "appSwitcher.open")
            await eventually { panel.model != nil }
            let reads = desktop.flagReads
            try? await Task.sleep(for: .milliseconds(200))
            #expect(desktop.flagReads == reads && module.isOpen)
        }
    }

    @Test
    func withoutPermissionTheShortcutOpensNothing() async {
        await run { desktop, module, hub, _, _ in
            desktop.isTrusted = false
            desktop.press(hub, "appSwitcher.open")
            #expect(!module.isOpen && desktop.runningTaps.isEmpty)
        }
    }

    @Test
    func losingTheKeysClosesTheSwitcher() async {
        await run { desktop, module, hub, panel, _ in
            desktop.flags = option
            desktop.press(hub, "appSwitcher.open")
            await eventually { panel.model != nil }
            desktop.taps.first { $0.channel == .keys }?.lose()
            await eventually { !module.isOpen }
            #expect(panel.model == nil && !desktop.log.contains { $0.hasPrefix("forward") })
        }
    }

    @Test
    func commandTabIsTakenAndAlwaysGivenBack() async {
        await run { desktop, module, hub, panel, system in
            #expect(system.on == [1, 2, 27])
            module.options.value.takesCommandTab = true
            #expect(system.on == [27])
            #expect(hub.shortcuts.shortcut("appSwitcher.commandTab") != nil)
            desktop.flags = .maskCommand
            desktop.press(hub, "appSwitcher.commandTab")
            await eventually { panel.model != nil }
            module.cancel()

            // Without Accessibility the switcher can't answer ⌘Tab.
            desktop.isTrusted = false
            desktop.workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
            #expect(system.on == [1, 2, 27] && hub.shortcuts.shortcut("appSwitcher.commandTab") == nil)
            desktop.isTrusted = true
            desktop.workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
            #expect(system.on == [27])
            module.prepareForQuit()
            #expect(system.on == [1, 2, 27])
        }
    }

    /// Neither switcher answered ⌘Tab then.
    @Test
    func commandTabStaysWithMacOSWhenItCantBeHad() async {
        let commandTab = ToolShortcut(keyCode: UInt16(kVK_Tab), modifiers: .command)
        for taken in [commandTab, ToolShortcut(keyCode: UInt16(kVK_Tab), modifiers: [.command, .shift])] {
            await run { desktop, module, hub, _, system in
                desktop.takenShortcuts = [taken]
                module.options.value.takesCommandTab = true
                #expect(system.on == [1, 2, 27])
                #expect(hub.shortcuts.shortcut("appSwitcher.commandTab") == nil && hub.shortcuts.conflicts.isEmpty)
                desktop.workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
                #expect(system.on == [1, 2, 27])

                desktop.takenShortcuts = []
                module.options.value.takesCommandTab = false
                module.options.value.takesCommandTab = true
                #expect(system.on == [27])
                // Something takes it while a shortcut is being recorded.
                hub.shortcuts.record("tests.row") { _ in }
                desktop.takenShortcuts = [taken]
                #expect(system.on == [27])
                hub.shortcuts.stopRecording()
                #expect(system.on == [1, 2, 27])
            }
        }
    }

    @Test
    func aCrashWithCommandTabTakenIsRepaired() async {
        await withFakeDesktop { _, context in
            let system = FakeSystemShortcuts()
            // The user had turned ⇧⌘Tab off themselves.
            system.on = [1, 27]
            let crashed = CommandTabTakeover(system.shortcuts) { context.defaults }
            #expect(crashed.take() && system.on == [27])
            let next = CommandTabTakeover(system.shortcuts) { context.defaults }
            next.giveBack()
            #expect(system.on == [1, 27])
            next.giveBack()
            #expect(system.on == [1, 27])

            system.refuses = true
            #expect(!next.take() && system.on == [1, 27])
            system.canChange = false
            #expect(!next.take() && !next.isAvailable)
        }
    }

    @Test
    func optionsSurviveARoundTripAndBadValuesFallBack() async {
        await withFakeDesktop { _, context in
            let store = OptionStore(.appSwitcher, in: context.defaults)
            var options = SwitcherOptions()
            options.look = .list
            options.size = .large
            options.entries = .apps
            options.takesCommandTab = true
            options.staysOpen = true
            options.hasKeys = false
            options.followsPointer = false
            options.onlyThisSpace = true
            options.onlyThisDisplay = true
            options.minimized = .hide
            options.hidden = .inOrder
            options.showsEmptyApps = false
            options.returnsToDesktop = false
            options.excluded = ["a", "b"]
            options.save(to: store)
            #expect(SwitcherOptions(from: store) == options)
            store.set("look", 7)
            store.set("minimized", "nowhere")
            #expect(SwitcherOptions(from: store).look == .pictures && SwitcherOptions(from: store).minimized == .last)
        }
    }
}

@MainActor
struct WindowActivatorTests {
    @Test
    func restoresAndUnhidesBeforeBringingForward() async {
        await withFakeDesktop { desktop, _ in
            desktop.addApp(20, "Notes", isHidden: true)
            desktop.addWindow(1, of: 20, "One", isMinimized: true)
            let activator = WindowActivator(system: desktop.system())
            activator.activate(AppWindow(app: desktop.apps[0], handle: WindowHandle(pid: 20, id: 1), isMinimized: true))
            await eventually { desktop.log.contains("raise 1") }
            #expect(desktop.log.prefix(4) == ["unhide 20", "restore 1", "forward 1", "raise 1"])
            desktop.log = []
            activator.activate(AppWindow(app: desktop.apps[0], handle: nil))
            #expect(desktop.log.last == "activate 20")
        }
    }

    /// Notes has window 1 here and window 2 three desktops away.
    private func far(_ body: (FakeDesktop, WindowActivator, AppWindow) async -> Void) async {
        await withFakeDesktop { desktop, _ in
            desktop.addApp(20, "Notes")
            desktop.rows = [DesktopRow(desktops: [4, 1, 7, 2], current: 1)]
            desktop.addWindow(1, of: 20, "Here")
            desktop.addWindow(2, of: 20, "Far") { $0.spaces = [2]; $0.isListed = false; $0.isOnScreen = false }
            let window = AppWindow(
                app: desktop.apps[0], handle: WindowHandle(pid: 20, id: 2), title: "Far", isElsewhere: true, isOnScreen: false
            )
            await body(desktop, WindowActivator(system: desktop.system()), window)
        }
    }

    @Test
    func goesToAWindowsDesktopStepByStepWhenMacOSStaysPut() async {
        await far { desktop, activator, window in
            activator.activate(window)
            await eventually { desktop.log.contains("forward 2") }
            #expect(desktop.log.filter { $0 != "raise 2" } == ["activate 20", "right", "desktop 7", "right", "desktop 2", "forward 2"])
            #expect(desktop.windows[0].info.handle.id == 2 && desktop.front == 20)
        }
    }

    @Test
    func leavesItToMacOSWhereThatGoesThere() async {
        for following in [FakeDesktop.Following.raising, .activating] {
            await far { desktop, activator, window in
                desktop.following = following
                activator.activate(window)
                await eventually { desktop.log.contains("desktop 2") }
                await eventually { desktop.windows[0].info.handle.id == 2 && desktop.front == 20 }
                #expect(!desktop.log.contains("right") && !desktop.log.contains("left"))
            }
        }
    }

    @Test
    func saysWhenADesktopIsOutOfReach() async {
        await far { desktop, activator, window in
            var strandings = 0
            activator.onStranded = { strandings += 1 }
            desktop.hasDesktopShortcuts = false
            activator.activate(window)
            await eventually { strandings == 1 }
            #expect(desktop.rows[0].current == 1 && desktop.log.contains("activate 20"))
            // On, but something else answers to it: pressed once, not over
            // and over, and nothing to turn on.
            desktop.hasDesktopShortcuts = true
            desktop.takesDesktopShortcut = false
            desktop.log = []
            #expect(await !DesktopTrip(system: desktop.system()).reach(2, isFollowed: false))
            #expect(desktop.log == ["right"] && strandings == 1)
            // A desktop that's gone.
            #expect(await !DesktopTrip(system: desktop.system()).reach(99, isFollowed: false))
            #expect(desktop.log == ["right"])
        }
    }

    @Test
    func theShortcutIsPressedOnTheDisplayInQuestion() async {
        await withFakeDesktop { desktop, _ in
            desktop.rows = [
                DesktopRow(desktops: [1, 2], current: 1, frame: CGRect(x: 0, y: 0, width: 1600, height: 1000)),
                DesktopRow(desktops: [5, 6], current: 6, frame: CGRect(x: 1600, y: 0, width: 1000, height: 1000)),
            ]
            desktop.pointer = CGPoint(x: 40, y: 50)
            let trip = DesktopTrip(system: desktop.system())
            #expect(await trip.reach(5, isFollowed: false))
            #expect(desktop.log == ["pointer 2100", "left", "desktop 5", "pointer 40"])
            #expect(desktop.rows.map(\.current) == [1, 5] && desktop.pointer == CGPoint(x: 40, y: 50))
            desktop.log = []
            #expect(await trip.reach(2, isFollowed: false))
            #expect(desktop.log == ["right", "desktop 2"])
        }
    }

    @Test
    func aClickAfterArrivingHasTheLastWord() async {
        await far { desktop, activator, window in
            desktop.sinceClick = 0
            activator.activate(window)
            await eventually { desktop.rows[0].current == 2 }
            desktop.front = 33
            try? await Task.sleep(for: .milliseconds(900))
            #expect(desktop.front == 33 && !desktop.log.contains("forward 2"))
        }
    }

    @Test
    func aClosedAppOpensHereWhenItsDesktopIsGone() async {
        await withFakeDesktop { desktop, _ in
            desktop.addApp(20, "Notes", isHidden: true)
            WindowActivator(system: desktop.system()).reopen(AppWindow(app: desktop.apps[0], handle: nil), on: 99)
            await eventually { desktop.log.contains("reopen 20") }
            #expect(desktop.log == ["unhide 20", "activate 20", "reopen 20"])
        }
    }

    @Test
    func theTrackerFollowsFocusAndForgetsWhenStopped() async {
        await withFakeDesktop { desktop, _ in
            desktop.addApp(20, "Notes")
            desktop.addWindow(1, of: 20)
            desktop.addWindow(2, of: 20)
            let tracker = WindowUseTracker(system: desktop.system())
            tracker.start()
            await eventually { desktop.observedApps == [20] }
            #expect(tracker.uses[1] != nil)
            await desktop.fire(kAXFocusedWindowChangedNotification, 20, 2)
            #expect(tracker.uses[2]! > tracker.uses[1]!)
            tracker.stop()
            #expect(tracker.uses.isEmpty && desktop.observedApps.isEmpty)
        }
    }
}
