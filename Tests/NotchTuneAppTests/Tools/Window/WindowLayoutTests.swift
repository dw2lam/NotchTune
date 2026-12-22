import AppKit
import Testing
@testable import NotchTuneApp

struct LayoutGeometryTests {
    private let main = WindowScreen(id: 1, frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 900))
    private let side = WindowScreen(id: 2, frame: CGRect(x: 1600, y: 0, width: 1200, height: 800), visibleFrame: CGRect(x: 1600, y: 0, width: 1200, height: 800))
    private let window = CGRect(x: 200, y: 200, width: 700, height: 500)

    private func place(
        _ action: LayoutAction, from current: CGRect? = nil, gaps: LayoutGaps = LayoutGaps(), repeats: LayoutRepeat = .nothing,
        record: LayoutRecord? = nil, screens: [WindowScreen]? = nil
    ) -> CGRect? {
        LayoutGeometry.placement(
            action, current: current ?? window, screens: screens ?? [main, side], gaps: gaps, repeats: repeats, record: record
        )?.placement.frame
    }

    @Test
    func everyLayoutStaysOnTheVisibleScreen() {
        for action in LayoutAction.allCases {
            guard let frame = place(action, gaps: LayoutGaps(inner: 16, outer: 8)) else { continue }
            let area = action == .nextDisplay || action == .previousDisplay ? side.visibleFrame : main.visibleFrame
            #expect(area.contains(frame), "\(action)")
        }
        #expect(place(.leftHalf) == CGRect(x: 0, y: 30, width: 800, height: 900))
        #expect(place(.bottomRight) == CGRect(x: 800, y: 480, width: 800, height: 450))
        #expect(place(.maximize) == main.visibleFrame)
        #expect(place(.center) == CGRect(x: 450, y: 230, width: 700, height: 500))
    }

    @Test
    func thirdsMeetExactly() {
        let frames = [LayoutAction.leftThird, .centerThird, .rightThird].compactMap { place($0) }
        #expect(frames[0].maxX == frames[1].minX && frames[1].maxX == frames[2].minX)
        #expect(frames[2].maxX == main.visibleFrame.maxX)
        #expect(place(.leftTwoThirds)?.maxX == frames[1].maxX)
    }

    @Test
    func gapsAreEvenBetweenWindowsAndAtTheEdges() throws {
        let gaps = LayoutGaps(inner: 20, outer: 12)
        let left = try #require(place(.leftHalf, gaps: gaps)), right = try #require(place(.rightHalf, gaps: gaps))
        #expect(right.minX - left.maxX == 20)
        #expect(left.minX == 12 && right.maxX == 1588 && left.minY == 42 && left.maxY == 918)
        let bottom = try #require(place(.bottomLeft, gaps: gaps)), top = try #require(place(.topLeft, gaps: gaps))
        #expect(bottom.minY - top.maxY == 20)
    }

    @Test
    func repeatingAHalfCyclesItsSize() throws {
        var current = window
        var record: LayoutRecord?
        var widths: [CGFloat] = []
        for _ in 0..<4 {
            let (placement, step) = try #require(LayoutGeometry.placement(
                .rightHalf, current: current, screens: [main], gaps: LayoutGaps(), repeats: .resize, record: record
            ))
            #expect(placement.frame.maxX == 1600)
            current = placement.frame
            record = LayoutRecord(original: window, action: .rightHalf, step: step, placed: current)
            widths.append(current.width)
        }
        #expect(widths == [800, 1067, 533, 800])
        // Moved since: starts over.
        #expect(place(.rightHalf, from: window, repeats: .resize, record: record)?.width == 800)
    }

    @Test
    func repeatingAHalfCanMoveOnToTheNextDisplay() {
        let placed = CGRect(x: 800, y: 30, width: 800, height: 900)
        let record = LayoutRecord(original: window, action: .rightHalf, placed: placed)
        #expect(place(.rightHalf, from: placed, repeats: .nextDisplay, record: record) == CGRect(x: 1600, y: 0, width: 600, height: 800))
        // Nothing over there: stays.
        #expect(place(.rightHalf, from: placed, repeats: .nextDisplay, record: record, screens: [main]) == placed)
    }

    @Test
    func anotherDisplayKeepsTheLayoutOrTheRelativePlace() {
        let placed = CGRect(x: 0, y: 30, width: 800, height: 900)
        let record = LayoutRecord(original: window, action: .leftHalf, placed: placed)
        #expect(place(.nextDisplay, from: placed, record: record) == CGRect(x: 1600, y: 0, width: 600, height: 800))
        let corner = CGRect(x: 900, y: 430, width: 700, height: 500)
        #expect(place(.nextDisplay, from: corner) == CGRect(x: 2100, y: 300, width: 700, height: 500))
        #expect(place(.nextDisplay, screens: [main]) == nil)
        #expect(LayoutGeometry.carry(CGRect(x: 0, y: 30, width: 1600, height: 900), from: main.visibleFrame, to: side.visibleFrame) == side.visibleFrame)
        #expect(place(.restore) == nil)
    }

    @Test
    func aWindowThatKeepsItsOwnSizeLinesUpWithTheRightEdge() {
        let target = CGRect(x: 800, y: 480, width: 800, height: 450), size = CGSize(width: 780, height: 440)
        let frame = LayoutGeometry.anchor(for: LayoutAction.bottomRight.part!).frame(for: size, in: target)
        #expect(frame.maxX == 1600 && frame.maxY == 930)
        #expect(LayoutGeometry.anchor(for: LayoutAction.leftHalf.part!) == WindowAnchor(x: 0, y: 0))
        #expect(LayoutGeometry.anchor(for: LayoutAction.maximize.part!).x == 0.5)
    }

    @Test
    func suggestedShortcutsNeverClash() {
        let shortcuts = LayoutAction.allCases.compactMap(\.suggestedShortcut)
        #expect(Set(shortcuts).count == shortcuts.count)
        #expect(shortcuts.allSatisfy { $0.isUsable })
    }

    // MARK: Snapping

    private func zone(_ x: CGFloat, _ y: CGFloat, speed: CGFloat = 1000, edges: SnapEdges = SnapEdges()) -> LayoutAction? {
        SnapGeometry.zone(at: CGPoint(x: x, y: y), screens: [main, side], speed: speed, edges: edges)
    }

    @Test
    func edgesAndCornersSnap() {
        #expect(zone(0, 500) == .leftHalf)
        #expect(zone(700, 0) == .maximize)
        #expect(zone(0, 20) == .topLeft && zone(60, 0) == .topLeft)
        #expect(zone(0, 980) == .bottomLeft)
        #expect(zone(700, 500) == nil)
        #expect(zone(700, 999.5) == nil)
        #expect(zone(2799.9, 400) == .rightHalf)
        // The very last point a pointer reaches is the display's edge itself.
        #expect(zone(2800, 400) == .rightHalf)

        #expect(zone(700, 0, edges: SnapEdges(top: .topHalf)) == .topHalf)
        #expect(zone(700, 0, edges: SnapEdges(top: .off)) == nil)
        #expect(zone(700, 999, edges: SnapEdges(bottom: .thirds)) == .centerThird)
        #expect(zone(300, 999, edges: SnapEdges(bottom: .thirds)) == .leftThird)
        #expect(zone(300, 999, edges: SnapEdges(bottom: .bottomHalf)) == .bottomHalf)
        #expect(zone(0, 20, edges: SnapEdges(corners: false)) == .leftHalf)
    }

    @Test
    func theEdgeBetweenTwoDisplaysSnapsOnlyWhenThePointerSlowsDown() {
        #expect(zone(1595, 400, speed: 1500) == nil)
        #expect(zone(1595, 400, speed: 100) == .rightHalf)
        #expect(zone(1604, 400, speed: 100) == .leftHalf)
        // Below the shorter display there's nowhere to cross to.
        #expect(zone(1595, 850, speed: 1500, edges: SnapEdges(corners: false)) == .rightHalf)
        var speed = PointerSpeed()
        #expect(speed.add(.zero, at: 1) > 1000)
        #expect(abs(speed.add(CGPoint(x: 30, y: 0), at: 1.05) - 600) < 1)
        #expect(speed.add(CGPoint(x: 30, y: 0), at: 1.2) > 1000)
    }

    @Test
    func tellsAMovedWindowFromAResizeOrASelection() {
        #expect(SnapGeometry.drag(from: window, now: window, samples: 3) == .waiting)
        #expect(SnapGeometry.drag(from: window, now: window, samples: 40) == .unrelated)
        #expect(SnapGeometry.drag(from: window, now: window.offsetBy(dx: 5, dy: 0), samples: 3) == .moving)
        #expect(SnapGeometry.drag(from: window, now: CGRect(x: 210, y: 200, width: 690, height: 500), samples: 3) == .unrelated)
        let pulled = SnapGeometry.pulledOut(CGRect(x: 0, y: 30, width: 1600, height: 900), size: CGSize(width: 800, height: 600), pointer: CGPoint(x: 1200, y: 40))
        #expect(pulled == CGRect(x: 600, y: 30, width: 800, height: 600))
    }

    @Test
    func resizingFollowsTheNearestEdges() {
        let frame = CGRect(x: 100, y: 100, width: 300, height: 300)
        #expect(WindowGesture.resize(at: CGPoint(x: 390, y: 250), in: frame) == .resize(x: 1, y: 0))
        #expect(WindowGesture.resize(at: CGPoint(x: 110, y: 110), in: frame) == .resize(x: -1, y: -1))
        #expect(WindowGesture.resize(at: CGPoint(x: 260, y: 240), in: frame) == .resize(x: 1, y: -1))
        #expect(WindowGesture.resize(x: 1, y: 0).frame(from: frame, by: CGPoint(x: 50, y: 90)) == CGRect(x: 100, y: 100, width: 350, height: 300))
        // Shrinking past the smallest size keeps the far edge still.
        let small = WindowGesture.resize(x: -1, y: -1).frame(from: frame, by: CGPoint(x: 900, y: 900))
        #expect(small == CGRect(x: 280, y: 320, width: 120, height: 80))
        #expect(WindowGesture.move.frame(from: frame, by: CGPoint(x: -20, y: 5)) == frame.offsetBy(dx: -20, dy: 5))
    }

    @Test
    func readsWhetherMacOSSnapsToo() {
        if #available(macOS 15, *) {
            #expect(SystemTiling.isOn { _ in nil })
            #expect(SystemTiling.isOn { $0 == "EnableTilingByEdgeDrag" ? false : nil })
            #expect(!SystemTiling.isOn { _ in false })
        }
    }
}

@MainActor
final class FakeSnapPreview: SnapPreviewPresenting {
    var frame: CGRect?
    var shown: [CGRect] = []
    func show(_ frame: CGRect) { self.frame = frame; shown.append(frame) }
    func hide() { frame = nil }
}

@MainActor
final class FakePicker: LayoutPickerPresenting {
    var choose: (@MainActor (LayoutAction) -> Void)?
    var appName: String?
    var canRestore = false
    func show(app: RunningApp, hasDisplays: Bool, canRestore: Bool, choose: @escaping @MainActor (LayoutAction) -> Void) {
        appName = app.name
        self.canRestore = canRestore
        self.choose = choose
    }
    func hide() { choose = nil }
}

@MainActor
struct WindowLayoutModuleTests {
    private let original = CGRect(x: 100, y: 100, width: 800, height: 600)
    private let leftHalf = CGRect(x: 0, y: 30, width: 800, height: 890)

    private func run(_ body: (FakeDesktop, WindowLayoutModule, WindowHub, FakeSnapPreview, FakePicker) async throws -> Void) async rethrows {
        try await withFakeDesktop { desktop, context in
            desktop.addApp(20, "Notes")
            desktop.addWindow(1, of: 20, "Note", original)
            let hub = desktop.hub(), preview = FakeSnapPreview(), picker = FakePicker()
            let module = WindowLayoutModule(context: context, hub: hub, preview: preview, picker: picker)
            #expect(desktop.taps.isEmpty)
            module.start()
            try await body(desktop, module, hub, preview, picker)
            module.stop()
            #expect(desktop.runningTaps.isEmpty)
            #expect(hub.shortcuts.shortcut("windowLayout.leftHalf") == nil)
            #expect(preview.frame == nil && picker.choose == nil)
        }
    }

    @Test
    func placesTheFrontWindowAndRestoresTheFirstFrame() async {
        await run { desktop, module, _, _, _ in
            #expect(await module.engine.perform(.leftHalf))
            #expect(desktop.frame(1) == leftHalf)
            await module.engine.perform(.maximize)
            #expect(desktop.frame(1)?.width == 1600)
            await module.engine.perform(.restore)
            #expect(desktop.frame(1) == original)
            #expect(await !module.engine.perform(.restore))

            // Moved by hand in between: that's the new place to go back to.
            await module.engine.perform(.leftHalf)
            desktop.windows[0].info.frame = original.offsetBy(dx: 300, dy: 50)
            await module.engine.perform(.rightHalf)
            await module.engine.perform(.restore)
            #expect(desktop.frame(1) == original.offsetBy(dx: 300, dy: 50))
        }
    }

    /// Two quick presses: the second starts from where the first ends.
    @Test
    func actionsRunOneAfterAnother() async {
        await run { desktop, module, _, _, _ in
            await module.engine.perform(.leftHalf)
            await module.engine.perform(.leftHalf)
            let second = desktop.frame(1)
            await module.engine.perform(.restore)
            #expect(desktop.frame(1) == original && second != leftHalf)

            async let first = module.engine.perform(.leftHalf)
            async let next = module.engine.perform(.leftHalf)
            #expect(await [first, next] == [true, true])
            #expect(desktop.frame(1) == second)
            await module.engine.perform(.restore)
            #expect(desktop.frame(1) == original)
        }
    }

    @Test
    func leavesExcludedAppsAndFullScreenWindowsAlone() async {
        await run { desktop, module, _, _, _ in
            module.options.value.excluded = ["test.notes"]
            #expect(await !module.engine.perform(.leftHalf))
            module.options.value.excluded = []
            desktop.windows[0].info.isFullscreen = true
            #expect(await !module.engine.perform(.leftHalf))
            desktop.windows[0].info.isFullscreen = false
            desktop.silent = [20]
            #expect(await !module.engine.perform(.leftHalf))
            #expect(desktop.log.isEmpty)
        }
    }

    /// Where a new shortcut is tried first: right where it was recorded.
    @Test
    func aShortcutWorksWithSettingsInFront() async {
        await run { desktop, module, hub, _, _ in
            desktop.addApp(FakeDesktop.ownPID, "NotchTune")
            desktop.front = FakeDesktop.ownPID
            desktop.ownWindow = original
            module.useSuggestedShortcuts()
            desktop.press(hub, "windowLayout.maximize")
            await eventually { desktop.ownWindow == CGRect(x: 0, y: 30, width: 1600, height: 890) }
            #expect(await module.engine.perform(.restore))
            #expect(desktop.ownWindow == original && desktop.log.isEmpty && desktop.frame(1) == original)

            // Settings closed: NotchTune is still in front, with the window
            // behind it all there is to see.
            desktop.ownWindow = nil
            desktop.press(hub, "windowLayout.leftHalf")
            await eventually { desktop.frame(1) == leftHalf }
            module.options.value.excluded = ["test.notes"]
            #expect(await !module.engine.perform(.rightHalf))
        }
    }

    @Test
    func aShortcutThatCantMoveAnythingSaysWhy() async {
        await run { desktop, module, _, _, _ in
            #expect(await module.problem() == nil)
            desktop.isTrusted = false
            #expect(await module.problem()?.contains("Window Layout needs") == true)
            desktop.isTrusted = true
            desktop.windows[0].info.isFullscreen = true
            #expect(await module.problem() == "A full-screen window can't be arranged.")
            desktop.windows = []
            #expect(await module.problem() == "No window to arrange.")
            // Allowed for chosen apps, and this isn't one of them.
            desktop.isLimited = true
            desktop.silent = [20]
            #expect(await module.problem()?.contains("not Notes") == true)
            // Left alone because the user said so.
            module.options.value.excluded = ["test.notes"]
            #expect(await module.problem() == nil)
        }
    }

    /// A real window, off screen: it keeps to the limits its edges keep to.
    @Test
    func theSettingsWindowIsPlacedWithinItsLimits() throws {
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 860, height: 640), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentMinSize = CGSize(width: 700, height: 500)
        window.contentMaxSize = CGSize(width: 1000, height: 100_000)
        let before = OwnWindow.info(window).frame
        let target = CGRect(x: -30000, y: 20_000, width: 1400, height: 900)
        let maximized = OwnWindow.place(window, target, LayoutGeometry.anchor(for: CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(maximized == CGRect(x: -29_800, y: 20_000, width: 1000, height: 900), "centered, and under the menu bar")
        #expect(OwnWindow.info(window).frame == maximized)
        #expect(OwnWindow.place(window, CGRect(x: -30000, y: 20_000, width: 400, height: 900), .topLeft).width == 700)
        #expect(OwnWindow.place(window, before, .topLeft) == before)
        window.close()
    }

    @Test
    func anotherWindowArrangerIsNamed() {
        let rectangle = RunningApp(pid: 3, bundleID: "com.knollsoft.Rectangle", name: "Rectangle", isRegular: false)
        #expect(OtherArranger.running([RunningApp(pid: 2, bundleID: "test.notes", name: "Notes"), rectangle]) == "Rectangle")
        #expect(OtherArranger.running([]) == nil)
    }

    @Test
    func shortcutsAreSavedAndRun() async {
        await run { desktop, module, hub, _, picker in
            #expect(module.shortcuts.isEmpty)
            module.useSuggestedShortcuts()
            #expect(hub.shortcuts.shortcut("windowLayout.leftHalf") == LayoutAction.leftHalf.suggestedShortcut)
            #expect(hub.shortcuts.conflicts.isEmpty)
            let mine = ToolShortcut(keyCode: 0, modifiers: [.command, .control])
            module.setShortcut(mine, for: "picker")
            #expect(hub.shortcuts.shortcut("windowLayout.picker") == mine)
            hub.shortcuts.fire(number: 1)
            await eventually { desktop.frame(1) == leftHalf }
            module.clearShortcuts()
            #expect(module.shortcuts.isEmpty && hub.shortcuts.shortcut("windowLayout.leftHalf") == nil)
        }
    }

    @Test
    func thePickerArrangesTheWindowThatWasInFront() async {
        await run { desktop, module, _, _, picker in
            #expect(module.tiles.map(\.id) == ["windowLayout.picker"])
            module.tiles[0].action()
            await eventually { picker.choose != nil }
            #expect(picker.appName == "Notes" && !picker.canRestore)
            picker.choose?(.topHalf)
            await eventually { desktop.frame(1) == CGRect(x: 0, y: 30, width: 1600, height: 445) }
        }
    }

    /// Drags as a user would: the window follows because its app moves it.
    /// Each step waits until the window has been looked at, however long a
    /// busy machine takes.
    private func drag(_ desktop: FakeDesktop, from start: CGPoint, to end: CGPoint, moving: Bool = true, flags: CGEventFlags = []) async {
        let origin = desktop.windows[0].info.frame
        desktop.send(.leftMouseDown, at: start)
        for part in [1.0 / 6, 1] {
            let by = CGPoint(x: (end.x - start.x) * part, y: (end.y - start.y) * part)
            if moving { desktop.windows[0].info.frame = origin.offsetBy(dx: by.x, dy: by.y) }
            let reads = desktop.frameReads
            #expect(!desktop.send(.leftMouseDragged, at: CGPoint(x: start.x + by.x, y: start.y + by.y), flags: flags))
            if moving {
                await eventually("looks at the window") { desktop.frameReads > reads }
            } else {
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    @Test
    func draggingToAnEdgePreviewsAndPlaces() async {
        await run { desktop, module, _, preview, _ in
            await drag(desktop, from: CGPoint(x: 400, y: 110), to: CGPoint(x: 0, y: 500))
            await eventually { preview.frame == leftHalf }
            desktop.send(.leftMouseUp, at: CGPoint(x: 0, y: 500))
            await eventually { desktop.frame(1) == leftHalf }
            #expect(preview.frame == nil)

            // Dragged away again, it takes its old size back.
            await drag(desktop, from: CGPoint(x: 400, y: 40), to: CGPoint(x: 700, y: 300))
            desktop.send(.leftMouseUp, at: CGPoint(x: 700, y: 300))
            await eventually { desktop.frame(1)?.size == original.size }
        }
    }

    /// At the very top macOS would open Mission Control instead.
    @Test
    func theTopEdgeOfADisplayAddedLaterIsGuardedToo() async {
        await run { desktop, _, _, _, _ in
            desktop.screens.append(WindowScreen(
                id: 2, frame: CGRect(x: 1600, y: -200, width: 1600, height: 1000),
                visibleFrame: CGRect(x: 1600, y: -170, width: 1600, height: 970)
            ))
            @MainActor func top(_ x: CGFloat) -> CGFloat? {
                let event = CGEvent(
                    mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: CGPoint(x: x, y: -200), mouseButton: .left
                )!
                return desktop.runningTaps.last?.handler(.leftMouseDragged, event)?.location.y
            }
            await drag(desktop, from: CGPoint(x: 400, y: 110), to: CGPoint(x: 1700, y: -100))
            await eventually { top(1700) == -199 }
            desktop.send(.leftMouseUp, at: CGPoint(x: 1700, y: -100))
        }
    }

    @Test
    func aDragThatIsLostPlacesNothing() async {
        await run { desktop, _, _, preview, _ in
            await drag(desktop, from: CGPoint(x: 400, y: 110), to: CGPoint(x: 0, y: 500))
            await eventually { preview.frame == leftHalf }
            desktop.taps.last?.lose()
            await eventually { preview.frame == nil }
            try? await Task.sleep(for: .milliseconds(100))
            #expect(desktop.log.isEmpty)
        }
    }

    @Test
    func onlyRealWindowMovesSnapAndOptionCanBeRequired() async {
        await run { desktop, module, _, preview, _ in
            // Selecting text near the edge.
            await drag(desktop, from: CGPoint(x: 400, y: 300), to: CGPoint(x: 0, y: 500), moving: false)
            desktop.send(.leftMouseUp, at: CGPoint(x: 0, y: 500))
            #expect(preview.shown.isEmpty)
            module.options.value.snap = .withOption
            await drag(desktop, from: CGPoint(x: 400, y: 110), to: CGPoint(x: 0, y: 500))
            #expect(preview.shown.isEmpty)
            desktop.send(.leftMouseUp, at: CGPoint(x: 0, y: 500))
            try? await Task.sleep(for: .milliseconds(80))
            desktop.windows[0].info.frame = original
            await drag(desktop, from: CGPoint(x: 400, y: 110), to: CGPoint(x: 0, y: 500), flags: .maskAlternate)
            await eventually { preview.frame == leftHalf }
            module.options.value.snap = .off
            #expect(preview.frame == nil && desktop.runningTaps.isEmpty)
        }
    }

    @Test
    func modifiersMoveAndResizeFromAnywhere() async {
        await run { desktop, module, _, _, _ in
            module.options.value.snap = .off
            #expect(desktop.runningTaps.isEmpty)
            module.options.value.gesture = true
            module.options.value.gestureRaises = false
            let hold: CGEventFlags = [.maskControl, .maskCommand]
            #expect(!desktop.send(.leftMouseDown, at: CGPoint(x: 400, y: 300)))
            #expect(!desktop.send(.leftMouseUp, at: CGPoint(x: 400, y: 300)))

            #expect(desktop.send(.leftMouseDown, at: CGPoint(x: 400, y: 300), flags: hold))
            #expect(desktop.send(.leftMouseDragged, at: CGPoint(x: 450, y: 320), flags: hold))
            await eventually { desktop.frame(1) == original.offsetBy(dx: 50, dy: 20) }
            #expect(desktop.send(.leftMouseUp, at: CGPoint(x: 460, y: 330), flags: hold))
            await eventually { desktop.frame(1) == original.offsetBy(dx: 60, dy: 30) }

            // The right button resizes the corner it's nearest to.
            #expect(desktop.send(.rightMouseDown, at: CGPoint(x: 940, y: 710), flags: hold))
            #expect(desktop.send(.rightMouseDragged, at: CGPoint(x: 990, y: 740), flags: hold))
            #expect(desktop.send(.rightMouseUp, at: CGPoint(x: 990, y: 740), flags: hold))
            await eventually { desktop.frame(1) == CGRect(x: 160, y: 130, width: 850, height: 630) }
            #expect(desktop.posted.isEmpty)
        }
    }

    @Test
    func aModifierDragSnapsOnlyWithOptionWhenAsked() async {
        await run { desktop, module, _, preview, _ in
            module.options.value.snap = .withOption
            module.options.value.gesture = true
            let hold: CGEventFlags = [.maskControl, .maskCommand], edge = CGPoint(x: 0, y: 500)
            #expect(desktop.send(.leftMouseDown, at: CGPoint(x: 400, y: 300), flags: hold))
            #expect(desktop.send(.leftMouseDragged, at: edge, flags: hold))
            await eventually { desktop.frame(1) == original.offsetBy(dx: -400, dy: 200) }
            #expect(preview.shown.isEmpty)
            #expect(desktop.send(.leftMouseDragged, at: CGPoint(x: 0, y: 501), flags: hold.union(.maskAlternate)))
            await eventually { preview.frame == leftHalf }
            #expect(desktop.send(.leftMouseUp, at: CGPoint(x: 0, y: 501), flags: hold))
            await eventually { desktop.frame(1) == leftHalf }
        }
    }

    /// The app needs the press itself to answer a drag of its own.
    @Test
    func aModifierDragWithNothingToMoveBelongsToTheApp() async {
        await run { desktop, module, _, _, _ in
            module.options.value.snap = .off
            module.options.value.gesture = true
            let hold: CGEventFlags = [.maskControl, .maskCommand], inside = CGPoint(x: 400, y: 300)
            @MainActor func isKept(_ point: CGPoint) -> [Bool] {
                [
                    desktop.send(.leftMouseDown, at: point, flags: hold),
                    desktop.send(.leftMouseDragged, at: CGPoint(x: point.x + 50, y: point.y), flags: hold),
                    desktop.send(.leftMouseUp, at: CGPoint(x: point.x + 50, y: point.y), flags: hold),
                ]
            }
            #expect(isKept(CGPoint(x: 1500, y: 900)) == [false, false, false], "the desktop")
            module.options.value.excluded = ["test.notes"]
            #expect(isKept(inside) == [false, false, false], "an excluded app")
            module.options.value.excluded = []
            desktop.addApp(FakeDesktop.ownPID, "NotchTune")
            desktop.addWindow(2, of: FakeDesktop.ownPID, "Settings", CGRect(x: 1000, y: 100, width: 400, height: 400))
            #expect(isKept(CGPoint(x: 1100, y: 300)) == [false, false, false], "NotchTune's own window")

            // Only the app can say that a window is full screen: it gets the
            // press back, and the rest of the drag.
            desktop.windows[0].info.isFullscreen = true
            #expect(desktop.send(.leftMouseDown, at: inside, flags: hold))
            await eventually { desktop.posted.map(\.type) == [.leftMouseDown] }
            #expect(desktop.posted.allSatisfy { $0.flags.contains(hold) })
            #expect(!desktop.send(.leftMouseDragged, at: CGPoint(x: 450, y: 300), flags: hold))
            #expect(!desktop.send(.leftMouseUp, at: CGPoint(x: 450, y: 300), flags: hold))
            #expect(desktop.log.isEmpty && desktop.frame(1) == original)
        }
    }

    @Test
    func aModifierClickThatNeverMovesReachesTheApp() async {
        await run { desktop, module, _, _, _ in
            module.options.value.gesture = true
            let hold: CGEventFlags = [.maskControl, .maskCommand]
            #expect(desktop.send(.leftMouseDown, at: CGPoint(x: 400, y: 300), flags: hold))
            #expect(desktop.send(.leftMouseUp, at: CGPoint(x: 401, y: 300), flags: hold))
            #expect(desktop.posted.map(\.type) == [.leftMouseDown, .leftMouseUp])
            #expect(desktop.posted.allSatisfy { $0.flags.contains(hold) })
            try? await Task.sleep(for: .milliseconds(60))
            #expect(desktop.log.isEmpty)
        }
    }

    @Test
    func optionsSurviveARoundTripAndBadValuesFallBack() async {
        await withFakeDesktop { _, context in
            let store = OptionStore(.windowLayout, in: context.defaults)
            var options = WindowLayoutOptions()
            options.snap = .withOption
            options.edges = SnapEdges(top: .off, bottom: .thirds, corners: false)
            options.gesture = true
            options.modifiers = .controlOption
            options.repeats = .nextDisplay
            options.gaps = LayoutGaps(inner: 12, outer: 24)
            options.excluded = ["a"]
            options.save(to: store)
            #expect(WindowLayoutOptions(from: store) == options)
            store.set("gap.inner", -40)
            store.set("snap", "sometimes")
            #expect(WindowLayoutOptions(from: store).gaps.inner == 0)
            #expect(WindowLayoutOptions(from: store).snap == .always)
        }
    }
}
