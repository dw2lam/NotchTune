import AppKit
import Testing
@testable import NotchTuneApp

@MainActor
struct WindowTapHubTests {
    @Test
    func featuresShareOneTapPerChannelAndTheFirstToSwallowWins() {
        let desktop = FakeDesktop()
        let hub = WindowTapHub(system: desktop.system())
        let seen = Locked<[String]>([])
        #expect(desktop.taps.isEmpty)
        hub.add(.gesture, to: .clicks, events: [.leftMouseDown]) { _, event in
            seen.withLock { $0.append("gesture") }
            return event
        }
        hub.add(.dockClicks, to: .clicks, events: [.leftMouseDown, .leftMouseUp]) { type, event in
            seen.withLock { $0.append("dock") }
            return type == .leftMouseUp ? nil : event
        }
        #expect(desktop.runningTaps.count == 1)
        #expect(!desktop.send(.leftMouseDown))
        #expect(desktop.send(.leftMouseUp))
        #expect(seen.value == ["dock", "gesture", "dock"])

        // The tap stays while anyone needs it, and goes with the last.
        hub.remove(.dockClicks)
        #expect(desktop.runningTaps.map(\.events) == [[.leftMouseDown]])
        hub.remove(.gesture)
        #expect(desktop.runningTaps.isEmpty)
        #expect(!hub.isRunning(.clicks))
    }

    @Test
    func waitsForAccessibilityAndStartsOnceGranted() {
        let desktop = FakeDesktop()
        desktop.isTrusted = false
        let hub = WindowTapHub(system: desktop.system())
        hub.add(.focus, to: .moves, events: [.mouseMoved]) { _, event in event }
        #expect(desktop.runningTaps.isEmpty)
        desktop.isTrusted = true
        hub.retry()
        #expect(desktop.runningTaps.count == 1)
        hub.remove(.focus)
        #expect(desktop.runningTaps.isEmpty)
    }

    /// Permission withdrawn while a feature was on, then given back.
    @Test
    func aTapThatMacOSTakesAwayIsMadeAgain() async {
        let desktop = FakeDesktop()
        let hub = WindowTapHub(system: desktop.system())
        var losses = 0
        hub.add(.gesture, to: .clicks, events: [.leftMouseDown], onLost: { losses += 1 }) { _, _ in nil }
        hub.add(.focus, to: .moves, events: [.mouseMoved]) { _, event in event }
        desktop.isTrusted = false
        desktop.taps[0].lose()
        await eventually { losses == 1 }
        #expect(!hub.isRunning(.clicks) && hub.isRunning(.moves))
        desktop.isTrusted = true
        hub.retry()
        #expect(hub.isRunning(.clicks) && desktop.send(.leftMouseDown))
        #expect(losses == 1)
        // The old one has no say over the new.
        desktop.taps[0].lose()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(hub.isRunning(.clicks) && losses == 1)
        hub.remove(.gesture)
        hub.remove(.focus)
        #expect(desktop.runningTaps.isEmpty)
    }

    private func signals(_ desktop: FakeDesktop, _ changed: FakeSignal) -> WindowSystem {
        var system = desktop.system()
        system.accessSignals = .init(
            changed: changed.signal, returned: FakeSignal().signal, switched: FakeSignal().signal, delays: [0.02, 0.02, 0.02]
        )
        return system
    }

    /// Snapping used to need a restart: a tap macOS had switched off counted
    /// as running, so it was never made again.
    @Test
    func aTapThatHearsNothingIsMadeAgain() async {
        let desktop = FakeDesktop(), changed = FakeSignal()
        let hub = WindowTapHub(system: signals(desktop, changed))
        var losses = 0
        hub.add(.edgeSnap, to: .clicks, events: [.leftMouseDown], onLost: { losses += 1 }) { _, _ in nil }
        #expect(desktop.taps.count == 1)
        desktop.taps[0].hears = false
        changed.fire()
        #expect(desktop.taps.count == 2 && losses == 1 && !desktop.taps[0].isRunning)
        #expect(desktop.runningTaps.count == 1 && desktop.send(.leftMouseDown))
        hub.remove(.edgeSnap)
        #expect(changed.count == 0 && desktop.runningTaps.isEmpty)
    }

    /// Tried again before the news of the loss gets round: a drag that was
    /// under way must still be told.
    @Test
    func aLossIsToldEvenWhenANewTapComesFirst() async {
        let desktop = FakeDesktop(), changed = FakeSignal()
        let hub = WindowTapHub(system: signals(desktop, changed))
        var losses = 0
        hub.add(.edgeSnap, to: .clicks, events: [.leftMouseDown], onLost: { losses += 1 }) { _, _ in nil }
        desktop.taps[0].lose()
        changed.fire()
        #expect(losses == 1 && hub.isRunning(.clicks))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(losses == 1 && hub.isRunning(.clicks), "once, and the new one stays")
        hub.remove(.edgeSnap)
    }

    @Test
    func onlyTheFeaturesThatCannotStartAskForARestart() async {
        let desktop = FakeDesktop(), changed = FakeSignal()
        var system = signals(desktop, changed)
        var stuck: Set<ToolFeatureID> = []
        system.onStuck = { if $1 { stuck.insert($0) } else { stuck.remove($0) } }
        // macOS says yes, and gives nothing.
        system.accessStatus = { _ in .allowed }
        desktop.isTrusted = false
        let hub = WindowTapHub(system: system)
        hub.add(.edgeSnap, to: .clicks, events: [.leftMouseDown]) { _, event in event }
        #expect(stuck.isEmpty, "not before it was tried for a while")
        await eventually { stuck == [.windowLayout] }
        hub.add(.dockClicks, to: .clicks, events: [.leftMouseDown]) { _, event in event }
        #expect(stuck == [.windowLayout, .dockClicks])
        hub.remove(.dockClicks)
        #expect(stuck == [.windowLayout])
        desktop.isTrusted = true
        changed.fire()
        #expect(stuck.isEmpty && hub.isRunning(.clicks))
        hub.remove(.edgeSnap)
    }

    /// Left on while another user has the screen, a tap holds up their input.
    @Test
    func anotherUsersSessionIsLeftAlone() async {
        let desktop = FakeDesktop()
        let hub = WindowTapHub(system: desktop.system())
        var losses = 0
        hub.add(.quitProtection, to: .keys, events: [.keyDown], onLost: { losses += 1 }) { _, _ in nil }
        hub.add(.focus, to: .moves, events: [.mouseMoved]) { _, event in event }
        desktop.workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        #expect(desktop.runningTaps.isEmpty && losses == 1)
        desktop.workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        await eventually { desktop.runningTaps.count == 2 }
        hub.remove(.quitProtection)
        hub.remove(.focus)
        desktop.workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(400))
        #expect(desktop.runningTaps.isEmpty)
    }
}

/// Elements made here are never asked anything: only their process number
/// is read, which stays inside this process.
@MainActor
struct WindowObservationTests {
    @Test
    func aSlowAppIsAskedOffTheMainThreadAndItsNewsStaysInOrder() async {
        let askedOnMain = Locked(false)
        var heard: [String] = []
        let relay = LiveWindowObservation.Relay(number: { window in
            if Thread.isMainThread { askedOnMain.value = true }
            var pid: pid_t = 0
            AXUIElementGetPid(window.ref, &pid)
            if pid == 1 { Thread.sleep(forTimeInterval: 0.1) }
            return CGWindowID(pid)
        }) { heard.append("\($0) \($1 ?? 0)") }
        relay.received("slow", .app(1))
        relay.received("quick", .app(2))
        await eventually { heard.count == 2 }
        #expect(!askedOnMain.value)
        #expect(heard == ["slow 1", "quick 2"])

        relay.received("late", .app(1))
        relay.stop()
        try? await Task.sleep(for: .milliseconds(250))
        #expect(heard.count == 2, "nothing arrives once it's stopped")
    }
}

@MainActor
struct SpacesOrderTests {
    private final class FakeDock: @unchecked Sendable {
        var value: Bool?
        var restarts = 0
        init(_ value: Bool?) { self.value = value }
        var system: SpacesOrderSystem {
            SpacesOrderSystem(read: { self.value }, write: { self.value = $0 }, restartDock: { self.restarts += 1 })
        }
    }

    @Test(arguments: [nil, true] as [Bool?])
    func holdsTheOrderAndGivesTheOldValueBack(original: Bool?) async {
        await withFakeDesktop { _, context in
            let dock = FakeDock(original)
            let module = SpacesOrderModule(context: context, system: dock.system)
            #expect(dock.value == original && dock.restarts == 0)
            module.start()
            #expect(dock.value == false && dock.restarts == 1)
            // Quitting and launching again changes nothing and never blinks the Dock.
            module.prepareForQuit()
            SpacesOrderModule(context: context, system: dock.system).start()
            #expect(dock.value == false && dock.restarts == 1)
            module.stop()
            #expect(dock.value == original && dock.restarts == 2)
            module.stop()
            #expect(dock.restarts == 2)
        }
    }

    @Test
    func leavesAnOrderTheUserAlreadyFixedAlone() async {
        await withFakeDesktop { _, context in
            let dock = FakeDock(false)
            let module = SpacesOrderModule(context: context, system: dock.system)
            module.start()
            module.stop()
            #expect(dock.value == false && dock.restarts == 0)
        }
    }

    @Test
    func turnsItselfOffWhenTheUserTurnedRearrangingBackOn() async {
        await withFakeDesktop { _, context in
            let dock = FakeDock(true)
            context.store.setEnabled(.spacesOrder, true)
            SpacesOrderModule(context: context, system: dock.system).start()
            dock.value = true
            SpacesOrderModule(context: context, system: dock.system).start()
            #expect(dock.value == true && dock.restarts == 1)
            #expect(!context.store.isEnabled(.spacesOrder))
        }
    }

    @Test
    func finishesAChangeThatACrashInterrupted() async {
        await withFakeDesktop { _, context in
            context.defaults.set("on", forKey: "tools.spacesOrder.saved")
            context.defaults.set(true, forKey: "tools.spacesOrder.pending")
            let dock = FakeDock(true)
            let module = SpacesOrderModule(context: context, system: dock.system)
            module.start()
            #expect(dock.value == false && dock.restarts == 1)
            module.stop()
            #expect(dock.value == true)
        }
    }
}

@MainActor
struct MaximizeTests {
    private let visible = CGRect(x: 0, y: 30, width: 1600, height: 890)

    @Test
    func fillsThenGoesBack() {
        let original = CGRect(x: 100, y: 100, width: 800, height: 600)
        #expect(MaximizeLogic.target(current: original, visible: visible, remembered: nil) == visible)
        #expect(MaximizeLogic.target(current: visible, visible: visible, remembered: original) == original)
        let unknown = MaximizeLogic.target(current: visible, visible: visible, remembered: nil)
        #expect(unknown.width < visible.width && visible.contains(unknown))
    }

    private func desktop(_ frame: CGRect = CGRect(x: 100, y: 100, width: 800, height: 600)) -> FakeDesktop {
        let desktop = FakeDesktop()
        desktop.addApp(20, "Notes")
        desktop.addWindow(1, of: 20, "Note", frame) { $0.zoomButton = CGRect(x: frame.minX + 52, y: frame.minY + 8, width: 14, height: 14) }
        return desktop
    }

    @Test
    func theGreenButtonFillsTheScreenAndTheNextClickRestores() async {
        await withFakeDesktop { _, context in
            let desktop = desktop()
            let module = MaximizeModule(context: context, hub: desktop.hub())
            module.start()
            let button = CGPoint(x: 158, y: 114)
            #expect(desktop.send(.leftMouseDown, at: button))
            #expect(desktop.send(.leftMouseUp, at: button))
            await eventually { desktop.frame(1) == visible }

            desktop.windows[0].zoomButton = CGRect(x: 52, y: 38, width: 14, height: 14)
            #expect(desktop.send(.leftMouseDown, at: CGPoint(x: 58, y: 44)))
            #expect(desktop.send(.leftMouseUp, at: CGPoint(x: 58, y: 44)))
            await eventually { desktop.frame(1) == CGRect(x: 100, y: 100, width: 800, height: 600) }
            module.stop()
            #expect(desktop.runningTaps.isEmpty)
        }
    }

    /// It stops short of the screen's edges, and still counts as filled.
    @Test
    func anAppWithALargestSizeGoesBackToo() async {
        await withFakeDesktop { _, context in
            let desktop = desktop()
            desktop.windows[0].maximum = CGSize(width: 1000, height: 700)
            let module = MaximizeModule(context: context, hub: desktop.hub())
            module.start()
            for _ in 0..<2 {
                desktop.windows[0].zoomButton = CGRect(x: 152, y: 108, width: 14, height: 14)
                desktop.send(.leftMouseDown, at: CGPoint(x: 158, y: 114))
                desktop.send(.leftMouseUp, at: CGPoint(x: 158, y: 114))
                await eventually { desktop.frame(1) == CGRect(x: 0, y: 30, width: 1000, height: 700) }
                // The module hears where the window ended up just after it moved.
                await WindowWork.inOrder {}

                desktop.windows[0].zoomButton = CGRect(x: 52, y: 38, width: 14, height: 14)
                desktop.send(.leftMouseDown, at: CGPoint(x: 58, y: 44))
                desktop.send(.leftMouseUp, at: CGPoint(x: 58, y: 44))
                await eventually { desktop.frame(1) == CGRect(x: 100, y: 100, width: 800, height: 600) }
            }
            module.stop()
        }
    }

    @Test
    func leavesOtherClicksAlone() async {
        await withFakeDesktop { _, context in
            let desktop = desktop()
            context.defaults.set(["test.mail"], forKey: "tools.maximizeWindows.excluded")
            let module = MaximizeModule(context: context, hub: desktop.hub())
            module.start()
            let button = CGPoint(x: 158, y: 114)
            #expect(!desktop.send(.leftMouseDown, at: CGPoint(x: 400, y: 400)))
            #expect(!desktop.send(.leftMouseUp, at: CGPoint(x: 400, y: 400)))
            #expect(!desktop.send(.leftMouseDown, at: button, flags: .maskAlternate))
            // Let go somewhere else: nothing happens, as with any button.
            #expect(desktop.send(.leftMouseDown, at: button))
            #expect(desktop.send(.leftMouseUp, at: CGPoint(x: 300, y: 300)))
            // ⇧ enters full screen; the button then leaves it natively.
            #expect(desktop.send(.leftMouseDown, at: button, flags: .maskShift))
            #expect(desktop.send(.leftMouseUp, at: button))
            await eventually { desktop.log == ["fullscreen 1"] }
            #expect(!desktop.send(.leftMouseDown, at: button))
            desktop.windows[0].info.isFullscreen = false
            module.options.value.excluded = ["test.notes"]
            #expect(!desktop.send(.leftMouseDown, at: button))
            module.stop()
        }
    }
}

@MainActor
struct FocusFollowsMouseTests {
    private func run(
        _ change: (FakeDesktop, FocusFollowsMouseModule) -> Void = { _, _ in },
        _ body: (FakeDesktop, FocusFollowsMouseModule) async -> Void
    ) async {
        await withFakeDesktop { desktop, context in
            desktop.addApp(20, "Notes")
            desktop.addApp(30, "Mail")
            desktop.addWindow(1, of: 20, "Note", CGRect(x: 0, y: 100, width: 700, height: 600))
            desktop.addWindow(2, of: 30, "Inbox", CGRect(x: 800, y: 100, width: 700, height: 600))
            let module = FocusFollowsMouseModule(context: context, hub: desktop.hub())
            module.options.load()
            module.options.value.delay = 100
            change(desktop, module)
            module.start()
            await body(desktop, module)
            module.stop()
            #expect(desktop.runningTaps.isEmpty)
        }
    }

    @Test
    func restingInAWindowFocusesIt() async {
        await run { desktop, _ in
            #expect(!desktop.send(.mouseMoved, at: CGPoint(x: 1000, y: 300)))
            await eventually { desktop.log.contains("raise 2") }
            #expect(desktop.log.first == "forward 2")
        }
    }

    @Test
    func canFocusWithoutRaising() async {
        await run({ $1.options.value.raises = false }) { desktop, _ in
            desktop.send(.mouseMoved, at: CGPoint(x: 1000, y: 300))
            await eventually { desktop.log == ["focus 2 from 0"] }
        }
    }

    /// The pointer moved on and stopped while a slow app was coming forward.
    @Test
    func theLastMoveIsNeverMissed() async {
        await withFakeDesktop { desktop, context in
            desktop.addApp(20, "Notes")
            desktop.addApp(30, "Mail")
            desktop.addWindow(1, of: 20, "Note", CGRect(x: 0, y: 100, width: 700, height: 600))
            desktop.addWindow(2, of: 30, "Inbox", CGRect(x: 800, y: 100, width: 700, height: 600))
            desktop.front = 10
            var system = desktop.system()
            let focused = Locked<[CGWindowID]>([])
            system.focusOnly = { window, _, _ in
                focused.withLock { $0.append(window) }
                if window == 2 {
                    DispatchQueue.main.sync { MainActor.assumeIsolated { _ = desktop.send(.mouseMoved, at: CGPoint(x: 300, y: 300)) } }
                }
                return true
            }
            let module = FocusFollowsMouseModule(context: context, hub: WindowHub(system: system))
            module.options.load()
            module.options.value.delay = 100
            module.options.value.raises = false
            module.start()
            desktop.send(.mouseMoved, at: CGPoint(x: 1000, y: 300))
            await eventually { focused.value == [2, 1] }
            module.stop()
        }
    }

    /// The pointer went on while a slow app was still being asked about.
    @Test
    func aWindowThePointerLeftIsNotFocused() async {
        await withFakeDesktop { desktop, context in
            desktop.addApp(20, "Notes")
            desktop.addApp(30, "Mail")
            desktop.addWindow(1, of: 20, "Note", CGRect(x: 0, y: 100, width: 700, height: 600))
            desktop.addWindow(2, of: 30, "Inbox", CGRect(x: 800, y: 100, width: 700, height: 600))
            desktop.front = 10
            var system = desktop.system()
            let focused = Locked<[CGWindowID]>([]), lookups = Locked(0), windows = system.windows
            system.focusOnly = { window, _, _ in
                focused.withLock { $0.append(window) }
                return true
            }
            system.windows = { onScreenOnly in
                let isFirst = lookups.withLock { count in
                    count += 1
                    return count == 1
                }
                if isFirst {
                    DispatchQueue.main.sync { MainActor.assumeIsolated { _ = desktop.send(.mouseMoved, at: CGPoint(x: 300, y: 300)) } }
                }
                return windows(onScreenOnly)
            }
            let module = FocusFollowsMouseModule(context: context, hub: WindowHub(system: system))
            module.options.load()
            module.options.value.delay = 100
            module.options.value.raises = false
            module.start()
            desktop.send(.mouseMoved, at: CGPoint(x: 1000, y: 300))
            await eventually { !focused.value.isEmpty }
            #expect(focused.value == [1])
            module.stop()
        }
    }

    private func staysPut(_ change: (FakeDesktop, FocusFollowsMouseModule) -> Void) async {
        await run(change) { desktop, _ in
            desktop.send(.mouseMoved, at: CGPoint(x: 1000, y: 300))
            try? await Task.sleep(for: .milliseconds(400))
            #expect(desktop.log.isEmpty)
        }
    }

    @Test
    func pausesForDragsModifiersMenusAndExcludedApps() async {
        await staysPut { desktop, _ in desktop.isMouseDown = true }
        await staysPut { desktop, _ in desktop.flags = .maskCommand }
        await staysPut { desktop, _ in desktop.hasMenu = true }
        await staysPut { _, module in module.options.value.excluded = ["test.mail"] }
        // Already in front.
        await staysPut { desktop, _ in desktop.front = 30 }
    }
}

@MainActor
struct QuitOnCloseTests {
    private let app = RunningApp(pid: 20, bundleID: "test.preview", name: "Preview")
    private func info(_ id: CGWindowID, minimized: Bool = false) -> WindowInfo {
        WindowInfo(handle: WindowHandle(pid: 20, id: id), frame: CGRect(x: 0, y: 0, width: 500, height: 400), isMinimized: minimized)
    }
    private func server(_ id: CGWindowID, onScreen: Bool = false) -> ServerWindow {
        ServerWindow(id: id, pid: 20, frame: CGRect(x: 0, y: 0, width: 500, height: 400), isOnScreen: onScreen)
    }

    @Test
    func onlyAnAppThatIsPlainlyEmptyIsEmpty() {
        func verdict(
            _ answer: [WindowInfo]?, _ server: [ServerWindow] = [], hidden: Bool = false, keepsMinimized: Bool = true,
            spaces: [UInt64]? = [], closed: Set<CGWindowID> = []
        ) -> QuitOnCloseLogic.Verdict {
            var app = app
            app.isHidden = hidden
            return QuitOnCloseLogic.verdict(answer: answer, server: server, app: app, keepsMinimized: keepsMinimized, spaces: { _ in spaces }, isClosed: closed.contains)
        }
        #expect(verdict([]) == .isEmpty)
        #expect(verdict(nil) == .unsure)
        #expect(verdict([info(1)]) == .hasWindows)
        #expect(verdict([], hidden: true) == .unsure)
        #expect(verdict([info(1, minimized: true)]) == .hasWindows)
        #expect(verdict([info(1, minimized: true)], [server(1)], keepsMinimized: false) == .isEmpty)
        // Still drawn, or parked on another Space.
        #expect(verdict([], [server(2, onScreen: true)]) == .hasWindows)
        #expect(verdict([], [server(2)], spaces: [4]) == .hasWindows)
        // Closed, but kept by the app for later.
        #expect(verdict([], [server(2)], spaces: []) == .isEmpty)
        #expect(verdict([], [server(2)], spaces: [4], closed: [2]) == .isEmpty, "still counted to its desktop")
        #expect(verdict([], [server(2), server(3)], spaces: [4], closed: [2]) == .hasWindows)
        #expect(verdict([], [server(2)], spaces: nil) == .unsure)
    }

    @Test
    func quitsAPickedAppOnceAfterItsLastWindowCloses() async {
        await withFakeDesktop { desktop, context in
            desktop.addApp(20, "Preview")
            desktop.addApp(30, "Mail")
            let first = desktop.addWindow(1, of: 20, "A")
            let second = desktop.addWindow(2, of: 20, "B")
            let mail = desktop.addWindow(3, of: 30, "Inbox")
            let module = QuitOnCloseModule(context: context, hub: desktop.hub())
            module.start()
            // Nobody picked: nothing is watched.
            #expect(module.watchedApps.isEmpty)
            module.options.value.delay = 1000
            module.options.value.apps = ["test.preview"]
            #expect(module.watchedApps == [20])
            await eventually { desktop.observedApps == [20] }

            _ = desktop.close(first)
            _ = desktop.close(mail)
            await desktop.fire("AXUIElementDestroyed", 20, 1)
            try? await Task.sleep(for: .milliseconds(600))
            _ = desktop.close(second)
            await desktop.fire("AXUIElementDestroyed", 20, 2)
            await eventually { desktop.log.contains("quit 20") }
            // A declined save dialog isn't answered with another request.
            await desktop.fire("AXFocusedWindowChanged", 20, nil)
            try? await Task.sleep(for: .milliseconds(1700))
            #expect(desktop.log.filter { $0.hasPrefix("quit") } == ["quit 20"])
            module.stop()
            #expect(desktop.observedApps.isEmpty && module.watchedApps.isEmpty)
        }
    }

    @Test
    func anAppThatIsNotAllowedIsLeftAloneUntilPermissionsChange() async {
        await withFakeDesktop { desktop, context in
            desktop.addApp(20, "Notes")
            desktop.addWindow(1, of: 20)
            desktop.silent = [20]
            let module = QuitOnCloseModule(context: context, hub: desktop.hub())
            module.attachWaits = [0, 0.01]
            module.start()
            module.options.value.apps = ["test.notes"]
            await eventually { module.unreachable == [20] }
            #expect(desktop.log == ["refused 20", "refused 20"])
            for _ in 0..<5 { desktop.workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil) }
            try? await Task.sleep(for: .milliseconds(60))
            #expect(desktop.log.count == 2 && module.watchedApps.isEmpty)
            desktop.silent = []
            module.permissionChanged()
            await eventually { desktop.observedApps == [20] }
            module.stop()
            #expect(desktop.observedApps.isEmpty && module.unreachable.isEmpty)
        }
    }

    @Test
    func aNewWindowOrAnAppThatNeverHadOneKeepsItRunning() async {
        await withFakeDesktop { desktop, context in
            desktop.addApp(20, "Preview")
            context.defaults.set(["test.preview"], forKey: "tools.quitOnClose.apps")
            context.defaults.set(1000, forKey: "tools.quitOnClose.delay")
            let module = QuitOnCloseModule(context: context, hub: desktop.hub())
            module.start()
            await eventually { desktop.observedApps == [20] }
            await desktop.fire("AXFocusedWindowChanged", 20, nil)
            try? await Task.sleep(for: .milliseconds(1600))
            #expect(desktop.log.isEmpty)

            let window = desktop.addWindow(1, of: 20, "A")
            await desktop.fire("AXWindowCreated", 20, 1)
            try? await Task.sleep(for: .milliseconds(600))
            _ = desktop.close(window)
            await desktop.fire("AXUIElementDestroyed", 20, 1)
            try? await Task.sleep(for: .milliseconds(700))
            desktop.addWindow(2, of: 20, "B")
            try? await Task.sleep(for: .milliseconds(1000))
            #expect(!desktop.log.contains("quit 20"))
            module.stop()
        }
    }
}

@MainActor
struct DockClicksTests {
    private func window(_ id: CGWindowID, minimized: Bool = false, fullscreen: Bool = false) -> WindowInfo {
        WindowInfo(
            handle: WindowHandle(pid: 20, id: id), frame: CGRect(x: 0, y: 0, width: 500, height: 400),
            isMinimized: minimized, isFullscreen: fullscreen
        )
    }
    private func handle(_ id: CGWindowID) -> WindowHandle { WindowHandle(pid: 20, id: id) }

    @Test
    func choosesTheRightStep() {
        func step(_ action: DockClickAction, _ windows: [WindowInfo], minimized: [CGWindowID] = [], last: Bool = true) -> DockClickLogic.Step {
            DockClickLogic.step(action, windows: windows, order: [2, 1, 3], minimized: minimized.map(handle), minimizesLast: last)
        }
        #expect(step(.minimize, [window(1), window(2), window(3, fullscreen: true)]) == .minimize([handle(2), handle(1)]))
        #expect(step(.hide, [window(1)]) == .hide)
        #expect(step(.cycle, [window(1), window(2), window(3)]) == .raise(handle(3)))
        #expect(step(.cycle, [window(1)]) == .minimize([handle(1)]))
        #expect(step(.cycle, [window(1)], last: false) == .leave)
        // Nothing to act on: the Dock's own click opens or restores a window.
        #expect(step(.minimize, []) == .leave)
        #expect(step(.minimize, [window(1, minimized: true)]) == .leave)
        #expect(step(.minimize, [window(1, minimized: true), window(2, minimized: true)], minimized: [2, 1]) == .restore([handle(1), handle(2)]))
    }

    private let icon = CGPoint(x: 800, y: 970)

    private func desktop() -> FakeDesktop {
        let desktop = FakeDesktop()
        let notes = desktop.addApp(20, "Notes")
        let mail = desktop.addApp(30, "Mail")
        desktop.addWindow(1, of: 20, "One")
        desktop.addWindow(2, of: 20, "Two")
        desktop.icons = [
            DockIcon(app: notes, frame: CGRect(x: 770, y: 940, width: 60, height: 60)),
            DockIcon(app: mail, frame: CGRect(x: 830, y: 940, width: 60, height: 60)),
        ]
        return desktop
    }

    @Test
    func aClickMinimizesAndTheNextOneRestores() async {
        await withFakeDesktop { _, context in
            let desktop = desktop()
            let module = DockClicksModule(context: context, hub: desktop.hub())
            module.start()
            #expect(desktop.send(.leftMouseDown, at: icon) && desktop.send(.leftMouseUp, at: icon))
            await eventually { desktop.log == ["minimize 1", "minimize 2"] }
            try? await Task.sleep(for: .milliseconds(50))
            desktop.log = []
            #expect(desktop.send(.leftMouseDown, at: icon) && desktop.send(.leftMouseUp, at: icon))
            await eventually { desktop.log == ["restore 2", "restore 1", "raise 1"] }
            #expect(desktop.posted.isEmpty)
            module.stop()
            #expect(desktop.runningTaps.isEmpty)
        }
    }

    @Test
    func everythingElseStaysTheDocks() async {
        await withFakeDesktop { _, context in
            let desktop = desktop()
            let module = DockClicksModule(context: context, hub: desktop.hub())
            module.start()
            // Another app's icon, a modifier, elsewhere on screen.
            #expect(!desktop.send(.leftMouseDown, at: CGPoint(x: 860, y: 970)))
            #expect(!desktop.send(.leftMouseDown, at: icon, flags: .maskCommand))
            #expect(!desktop.send(.leftMouseDown, at: CGPoint(x: 800, y: 300)))
            // Dragging the icon gives the Dock its press back.
            #expect(desktop.send(.leftMouseDown, at: icon))
            #expect(!desktop.send(.leftMouseDragged, at: CGPoint(x: 800, y: 900)))
            #expect(desktop.posted.map(\.type) == [.leftMouseDown])
            #expect(!desktop.send(.leftMouseUp, at: CGPoint(x: 800, y: 900)))
            // So does holding it, for the Dock's menu.
            desktop.posted = []
            #expect(desktop.send(.leftMouseDown, at: icon))
            await eventually { desktop.posted.map(\.type) == [.leftMouseDown] }
            #expect(!desktop.send(.leftMouseUp, at: icon))
            #expect(desktop.log.isEmpty)
            // No windows left: the Dock gets the whole click.
            desktop.posted = []
            desktop.windows = []
            #expect(desktop.send(.leftMouseDown, at: icon) && desktop.send(.leftMouseUp, at: icon))
            await eventually { desktop.posted.map(\.type) == [.leftMouseDown, .leftMouseUp] }
            module.stop()
        }
    }

    @Test
    func theStripFollowsTheDock() {
        let screens = FakeDesktop().screens
        let bottom = DockLayout(edge: .bottom), left = DockLayout(edge: .left), right = DockLayout(edge: .right)
        #expect(bottom.isNear(CGPoint(x: 800, y: 980), screens: screens) && !bottom.isNear(CGPoint(x: 5, y: 300), screens: screens))
        #expect(left.isNear(CGPoint(x: 5, y: 300), screens: screens) && !left.isNear(CGPoint(x: 800, y: 980), screens: screens))
        #expect(right.isNear(CGPoint(x: 1595, y: 300), screens: screens))
        let read = DockLayout { ["orientation": "left", "autohide": 1, "tilesize": 48.0, "magnification": true, "largesize": 9999.0][$0] }
        #expect(read == DockLayout(edge: .left, hidesItself: true, tileSize: 48, hoverTileSize: 256))
        #expect(DockLayout { _ in "nonsense" } == DockLayout())
    }

    @Test
    func theDockOwnsAPointOnlyWhenNothingIsAboveIt() {
        let point = CGPoint(x: 800, y: 970), screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let dock = ServerWindow(id: 5, pid: 7, layer: 20, frame: screen)
        func owns(_ above: [ServerWindow]) -> Bool { LiveDockAccess.dockOwns(point, dock: 7, windows: above + [dock]) }
        #expect(owns([]))
        #expect(owns([ServerWindow(id: 6, pid: 9, layer: 25, frame: screen)]))
        #expect(!owns([ServerWindow(id: 6, pid: 9, layer: 25, frame: CGRect(x: 600, y: 700, width: 400, height: 280))]))
        #expect(!owns([ServerWindow(id: 6, pid: 7, layer: 101, frame: CGRect(x: 700, y: 700, width: 200, height: 290))]))
        #expect(!LiveDockAccess.dockOwns(point, dock: 7, windows: [ServerWindow(id: 1, pid: 3, frame: screen), dock]))
    }
}
