import AppKit
import SwiftUI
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
        // From the last display it comes around to the first.
        let far = CGRect(x: 2200, y: 0, width: 600, height: 800)
        let last = LayoutRecord(original: window, action: .rightHalf, placed: far)
        #expect(place(.rightHalf, from: far, repeats: .nextDisplay, record: last) == CGRect(x: 0, y: 30, width: 800, height: 900))
    }

    @Test
    func largerAndSmallerKeepTheEdgesTheWindowSitsOn() throws {
        #expect(place(.larger) == CGRect(x: 185, y: 185, width: 730, height: 530))
        #expect(place(.smaller) == CGRect(x: 215, y: 215, width: 670, height: 470))
        let left = CGRect(x: 0, y: 30, width: 800, height: 900)
        #expect(place(.larger, from: left) == CGRect(x: 0, y: 30, width: 830, height: 900))
        #expect(place(.smaller, from: left) == CGRect(x: 0, y: 45, width: 770, height: 870))
        let corner = CGRect(x: 800, y: 480, width: 800, height: 450)
        #expect(place(.larger, from: corner) == CGRect(x: 770, y: 450, width: 830, height: 480))
        // Full already, and never under a quarter of the screen.
        #expect(place(.larger, from: main.visibleFrame) == nil)
        var frame = window
        for _ in 0..<60 { frame = place(.smaller, from: frame) ?? frame }
        #expect(frame.width == 400 && frame.height == 225)
        #expect(place(.smaller, from: frame) == nil)
        // A window smaller than that isn't blown up by Smaller.
        #expect(place(.smaller, from: CGRect(x: 500, y: 400, width: 200, height: 150)) == nil)
    }

    @Test
    func fullHeightKeepsTheWidth() {
        #expect(place(.maximizeHeight) == CGRect(x: 200, y: 30, width: 700, height: 900))
        #expect(place(.maximizeHeight, gaps: LayoutGaps(inner: 10, outer: 10)) == CGRect(x: 200, y: 40, width: 700, height: 880))
    }

    @Test
    func fourthsAndSixthsFillTheScreen() {
        let fourths = [LayoutAction.firstFourth, .secondFourth, .thirdFourth, .lastFourth].compactMap { place($0) }
        #expect(fourths.map(\.minX) == [0, 400, 800, 1200] && fourths.last?.maxX == 1600)
        let sixths = [LayoutAction.topLeftSixth, .topCenterSixth, .topRightSixth, .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth]
            .compactMap { place($0) }
        #expect(sixths.count == 6 && sixths[0].maxX == sixths[1].minX && sixths[1].maxX == sixths[2].minX && sixths[2].maxX == 1600)
        #expect(sixths[0].maxY == sixths[3].minY && sixths[5].maxY == 930)
        let middle = place(.centerTwoThirds)
        #expect(middle.map { abs($0.midX - 800) <= 1 && abs($0.width - 1067) <= 1 } == true)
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

    private func zone(
        _ x: CGFloat, _ y: CGFloat, speed: CGFloat = 1000, edges: SnapEdges = SnapEdges(), after previous: LayoutAction? = nil
    ) -> LayoutAction? {
        SnapGeometry.zone(at: CGPoint(x: x, y: y), screens: [main, side], speed: speed, edges: edges, after: previous)
    }

    /// Rectangle's own areas: small corners, then a top or bottom half, then
    /// the side.
    @Test
    func sidesCanMeanTheTopOrBottomHalfNearTheirCorners() {
        let edges = SnapEdges(sides: .halves)
        #expect(zone(0, 10, edges: edges) == .topLeft)
        #expect(zone(0, 60, edges: edges) == .topHalf && zone(0, 144, edges: edges) == .topHalf)
        #expect(zone(0, 160, edges: edges) == .leftHalf && zone(0, 500, edges: edges) == .leftHalf)
        #expect(zone(0, 900, edges: edges) == .bottomHalf && zone(0, 995, edges: edges) == .bottomLeft)
        #expect(zone(2799.9, 60, edges: edges) == .topHalf && zone(2799.9, 400, edges: edges) == .rightHalf)
        #expect(zone(60, 0, edges: edges) == .maximize, "the corner is small now")
        #expect(zone(0, 500, edges: SnapEdges(sides: .off)) == nil)
        #expect(zone(0, 20, edges: SnapEdges(sides: .off)) == .topLeft)
    }

    @Test
    func aThirdBecomesTwoWhenDraggedOnToTheMiddle() {
        let edges = SnapEdges(bottom: .thirds)
        #expect(zone(800, 999, edges: edges) == .centerThird)
        #expect(zone(800, 999, edges: edges, after: .leftThird) == .leftTwoThirds)
        #expect(zone(820, 999, edges: edges, after: .leftTwoThirds) == .leftTwoThirds, "it stays")
        #expect(zone(800, 999, edges: edges, after: .rightThird) == .rightTwoThirds)
        #expect(zone(1300, 999, edges: edges, after: .leftTwoThirds) == .rightThird)
        #expect(zone(800, 999, edges: edges, after: .maximize) == .centerThird)
    }

    /// Four apps side by side.
    @Test
    func theEdgeCanBeCutIntoFourColumns() {
        for edges in [SnapEdges(bottom: .fourths), SnapEdges(top: .fourths)] {
            let y: CGFloat = edges.top == .fourths ? 0 : 999
            #expect([300, 500, 900, 1300].map { zone($0, y, edges: edges) }
                == [.firstFourth, .secondFourth, .thirdFourth, .lastFourth])
            // Dragged on, a middle one takes in the one before.
            #expect(zone(500, y, edges: edges, after: .firstFourth) == .firstThreeFourths)
            #expect(zone(520, y, edges: edges, after: .firstThreeFourths) == .firstThreeFourths, "it stays")
            #expect(zone(900, y, edges: edges, after: .secondFourth) == .centerHalf)
            #expect(zone(500, y, edges: edges, after: .thirdFourth) == .centerHalf)
            #expect(zone(900, y, edges: edges, after: .lastFourth) == .lastThreeFourths)
            #expect(zone(1300, y, edges: edges, after: .centerHalf) == .lastFourth)
        }
        #expect(LayoutAction.centerHalf.part == CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
        #expect(LayoutAction.firstThreeFourths.part?.maxX == 0.75 && LayoutAction.lastThreeFourths.part?.minX == 0.25)
    }

    @Test
    func shiftSwapsThreeColumnsForFour() {
        func swapped(_ x: CGFloat, _ bottom: SnapBottomEdge, after previous: LayoutAction? = nil) -> LayoutAction? {
            SnapGeometry.zone(
                at: CGPoint(x: x, y: 999), screens: [main], speed: 0, edges: SnapEdges(bottom: bottom), after: previous, swapsColumns: true
            )
        }
        #expect(swapped(300, .thirds) == .firstFourth && swapped(900, .thirds) == .thirdFourth)
        #expect(swapped(900, .thirds, after: .centerThird) == .thirdFourth)
        #expect(swapped(300, .fourths) == .leftThird && swapped(900, .fourths) == .centerThird)
        #expect(swapped(700, .bottomHalf) == .bottomHalf)
    }

    @Test
    func sixthsComeFromTheCorners() {
        let edges = SnapEdges(top: .sixths, bottom: .sixths)
        #expect(zone(700, 0, edges: edges) == .maximize && zone(700, 999, edges: edges) == .centerThird)
        #expect(zone(300, 999, edges: edges, after: .bottomLeft) == .bottomLeftSixth)
        #expect(zone(700, 999, edges: edges, after: .bottomLeftSixth) == .bottomCenterSixth)
        #expect(zone(1300, 999, edges: edges, after: .bottomCenterSixth) == .bottomRightSixth)
        #expect(zone(300, 0, edges: edges, after: .topLeft) == .topLeftSixth)
        #expect(zone(1300, 0, edges: edges, after: .topRight) == .topRightSixth)
        #expect(zone(700, 0, edges: edges, after: .maximize) == .maximize)
    }

    @Test
    func edgesAndCornersSnap() {
        #expect(zone(0, 500) == .leftHalf)
        #expect(zone(700, 0) == .maximize)
        #expect(zone(0, 20) == .topLeft && zone(60, 0) == .topLeft)
        #expect(zone(0, 980) == .bottomLeft)
        #expect(zone(700, 500) == nil)
        #expect(zone(700, 999.5) == .centerThird && zone(700, 999.5, edges: SnapEdges(bottom: .off)) == nil)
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
        #expect(SnapGeometry.drag(from: window, now: window) == .waiting)
        #expect(SnapGeometry.drag(from: window, now: window.offsetBy(dx: 5, dy: 0)) == .moving)
        #expect(SnapGeometry.drag(from: window, now: CGRect(x: 210, y: 200, width: 690, height: 500)) == .unrelated)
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

    /// Until the windows have been noted: nothing here is as slow as a hand.
    private func press(_ desktop: FakeDesktop, at point: CGPoint) async {
        let reads = desktop.listReads
        desktop.send(.leftMouseDown, at: point)
        if !desktop.runningTaps.isEmpty { await eventually("notes the windows") { desktop.listReads > reads } }
    }

    /// Drags as a user would: the window follows because its app moves it.
    /// It goes on once the window was seen to move, however long a busy
    /// machine takes, and keeps whatever size it was given on the way.
    private func drag(_ desktop: FakeDesktop, from start: CGPoint, to end: CGPoint, moving: Bool = true, flags: CGEventFlags = []) async {
        let origin = desktop.windows[0].info.frame.origin
        await press(desktop, at: start)
        // As close behind the pointer as a real drag is first looked at.
        for part in [min(1.0 / 6, 50 / start.distance(to: end)), 1] {
            let by = CGPoint(x: (end.x - start.x) * part, y: (end.y - start.y) * part)
            if moving { desktop.windows[0].info.frame.origin = CGPoint(x: origin.x + by.x, y: origin.y + by.y) }
            let reads = desktop.frameReads
            #expect(!desktop.send(.leftMouseDragged, at: CGPoint(x: start.x + by.x, y: start.y + by.y), flags: flags))
            if moving, part < 1, !desktop.runningTaps.isEmpty {
                await eventually("looks at the window") { desktop.frameReads > reads }
            } else if !moving {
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

            // Dragged away again, it takes its old size back at once.
            await drag(desktop, from: CGPoint(x: 400, y: 40), to: CGPoint(x: 700, y: 300))
            await eventually { desktop.frame(1)?.size == original.size }
            // The app holds on to the size it had: asked again on release.
            desktop.windows[0].info.frame.size = leftHalf.size
            desktop.send(.leftMouseUp, at: CGPoint(x: 700, y: 300))
            await eventually { desktop.frame(1)?.size == original.size }
            #expect(module.engine.record(for: desktop.windows[0].info.handle) == nil)
        }
    }

    /// The Dock keeps a window over the whole display, above every app. Clicks
    /// go through it, and so does looking for the window they're on.
    @Test
    func theDocksWindowOverEverythingIsLookedThrough() {
        let display = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let app = ServerWindow(id: 1, pid: 20, frame: CGRect(x: 0, y: 39, width: 1800, height: 1067))
        let dock = ServerWindow(id: 2, pid: 2, layer: 20, frame: display), menu = ServerWindow(id: 3, pid: 2, layer: 101, frame: CGRect(x: 0, y: 30, width: 200, height: 300))
        #expect([dock, app].appWindow(at: CGPoint(x: 900, y: 60)) == app)
        #expect([menu, dock, app].appWindow(at: CGPoint(x: 100, y: 60)) == nil, "but not a menu")
        #expect([dock].appWindow(at: CGPoint(x: 900, y: 60)) == nil)
    }

    /// Right after a drop, its place is still looked after.
    @Test
    func aShortcutRightAfterADropHasTheLastWord() async {
        await run { desktop, module, _, preview, _ in
            for wait in [0, 60, 66, 72, 80, 150] {
                desktop.windows[0].info.frame = original
                await drag(desktop, from: CGPoint(x: 400, y: 110), to: CGPoint(x: 0, y: 500))
                await eventually { preview.frame == leftHalf }
                desktop.send(.leftMouseUp, at: CGPoint(x: 0, y: 500))
                await eventually { desktop.frame(1) == leftHalf }
                try? await Task.sleep(for: .milliseconds(wait))
                await module.engine.perform(.maximize)
                try? await Task.sleep(for: .milliseconds(260))
                #expect(desktop.frame(1) == CGRect(x: 0, y: 30, width: 1600, height: 890), "\(wait)")
                await module.engine.perform(.restore)
            }
        }
    }

    /// Thrown at the edge and let go at once, before anyone had a look.
    @Test
    func aQuickDragSnapsWhereItIsLetGo() async {
        await run { desktop, _, _, preview, _ in
            for _ in 0..<3 {
                desktop.windows[0].info.frame = original
                await press(desktop, at: CGPoint(x: 400, y: 110))
                desktop.windows[0].info.frame = original.offsetBy(dx: 390, dy: -80)
                desktop.send(.leftMouseDragged, at: CGPoint(x: 790, y: 30))
                desktop.send(.leftMouseUp, at: CGPoint(x: 800, y: 0))
                await eventually { desktop.frame(1) == CGRect(x: 0, y: 30, width: 1600, height: 890) }
                await eventually { preview.frame == nil }
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
    }

    /// Held a while before it goes anywhere, it's still a window's drag.
    @Test
    func aWindowThatTakesItsTimeSnapsToo() async {
        await run { desktop, _, _, preview, _ in
            await press(desktop, at: CGPoint(x: 400, y: 110))
            desktop.send(.leftMouseDragged, at: CGPoint(x: 400, y: 100))
            await eventually { desktop.frameReads > 24 }
            desktop.windows[0].info.frame = original.offsetBy(dx: 2, dy: 0)
            desktop.send(.leftMouseDragged, at: CGPoint(x: 800, y: 1))
            await eventually { preview.frame == CGRect(x: 0, y: 30, width: 1600, height: 890) }
            desktop.send(.leftMouseUp, at: CGPoint(x: 800, y: 1))
            await eventually { desktop.frame(1) == CGRect(x: 0, y: 30, width: 1600, height: 890) }
        }
    }

    /// The app ends its own drag after the window was placed.
    @Test
    func aWindowItsAppMovesBackOutIsPutBack() async {
        await run { desktop, _, _, preview, _ in
            await drag(desktop, from: CGPoint(x: 400, y: 110), to: CGPoint(x: 0, y: 500))
            await eventually { preview.frame == leftHalf }
            desktop.send(.leftMouseUp, at: CGPoint(x: 0, y: 500))
            await eventually { desktop.frame(1) == leftHalf }
            desktop.windows[0].info.frame = leftHalf.offsetBy(dx: 13, dy: 9)
            await eventually { desktop.frame(1) == leftHalf }
            // Moved later, it's the user's doing.
            try? await Task.sleep(for: .milliseconds(700))
            desktop.windows[0].info.frame = leftHalf.offsetBy(dx: 40, dy: 0)
            try? await Task.sleep(for: .milliseconds(250))
            #expect(desktop.frame(1) == leftHalf.offsetBy(dx: 40, dy: 0))
        }
    }

    @Test
    func theSettingsWindowSnapsAsWell() async {
        await run { desktop, _, _, preview, _ in
            desktop.addApp(FakeDesktop.ownPID, "NotchTune")
            desktop.addWindow(900, of: FakeDesktop.ownPID, "Settings", original)
            desktop.windows.swapAt(0, desktop.windows.count - 1)
            desktop.ownWindow = original
            await drag(desktop, from: CGPoint(x: 400, y: 110), to: CGPoint(x: 800, y: 0))
            await eventually { preview.frame == CGRect(x: 0, y: 30, width: 1600, height: 890) }
            desktop.send(.leftMouseUp, at: CGPoint(x: 800, y: 0))
            await eventually { desktop.ownWindow == CGRect(x: 0, y: 30, width: 1600, height: 890) }
        }
    }

    /// On its way from one place to another, it's the size before the first
    /// one that it goes back to.
    @Test
    func aWindowDraggedFromPlaceToPlaceRemembersItsOwnSize() async {
        await run { desktop, module, _, preview, _ in
            await module.engine.perform(.leftHalf)
            await drag(desktop, from: CGPoint(x: 400, y: 40), to: CGPoint(x: 1599.9, y: 500))
            await eventually { preview.frame?.minX == 800 }
            desktop.send(.leftMouseUp, at: CGPoint(x: 1599.9, y: 500))
            await eventually { desktop.frame(1) == CGRect(x: 800, y: 30, width: 800, height: 890) }
            await module.engine.perform(.restore)
            #expect(desktop.frame(1)?.size == original.size)
        }
    }

    @Test
    func theOldSizeStaysAwayWhenThatIsOff() async {
        await run { desktop, module, _, _, _ in
            module.options.value.restoresSize = false
            await module.engine.perform(.leftHalf)
            await drag(desktop, from: CGPoint(x: 400, y: 40), to: CGPoint(x: 700, y: 300))
            desktop.send(.leftMouseUp, at: CGPoint(x: 700, y: 300))
            let dropped = desktop.windows[0].info.frame
            try? await Task.sleep(for: .milliseconds(350))
            #expect(desktop.frame(1) == dropped && dropped.size == leftHalf.size, "and it isn't put back")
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

    /// A display above doesn't stop the pointer at the top of the one below.
    @Test
    func theTopSnapsUnderAnotherDisplayToo() async {
        await run { desktop, _, _, preview, _ in
            desktop.screens.append(WindowScreen(
                id: 2, frame: CGRect(x: 0, y: -1000, width: 1600, height: 1000), visibleFrame: CGRect(x: 0, y: -970, width: 1600, height: 970)
            ))
            let filled = CGRect(x: 0, y: 30, width: 1600, height: 890)
            // Thrown into the menu bar, right to the edge, and a bit too far;
            // much further it's on its way to the display above.
            for (y, ends) in [(25.0, filled), (0, filled), (-0.5, filled), (-30, filled), (-300, nil)] as [(CGFloat, CGRect?)] {
                desktop.windows[0].info.frame = original
                await drag(desktop, from: CGPoint(x: 400, y: 110), to: CGPoint(x: 700, y: y))
                if ends != nil { await eventually { preview.frame == ends } }
                let dropped = desktop.windows[0].info.frame
                desktop.send(.leftMouseUp, at: CGPoint(x: 700, y: y))
                if let ends {
                    await eventually { desktop.frame(1) == ends }
                } else {
                    try? await Task.sleep(for: .milliseconds(200))
                    #expect(desktop.frame(1) == dropped && preview.frame == nil)
                }
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
    }

    /// Down from the display above, the menu bar is only crossed.
    @Test
    func comingDownFromTheDisplayAboveIsNoClimb() {
        func screen(_ id: CGDirectDisplayID, _ y: CGFloat) -> WindowScreen {
            WindowScreen(
                id: id, frame: CGRect(x: 0, y: y, width: 1600, height: 1000), visibleFrame: CGRect(x: 0, y: y + 30, width: 1600, height: 970)
            )
        }
        let screens = [screen(2, -1000), screen(1, 0)]
        func at(_ y: CGFloat) -> CGPoint { CGPoint(x: 700, y: y) }
        var climb = SnapClimb(from: at(-500), screens: screens)
        #expect(!climb.follow(at(20), screens: screens).climbs)
        #expect(climb.follow(at(-10), screens: screens).point == at(-10), "and back up")
        _ = climb.follow(at(300), screens: screens)
        #expect(climb.follow(at(20), screens: screens).climbs, "once below it, up again is one")
        #expect(climb.follow(at(-10), screens: screens).point == at(0))
        #expect(climb.follow(at(-300), screens: screens).point == at(-300))
        #expect(climb.follow(at(-10), screens: screens).point == at(-10), "home is up there now")
        let fast: CGFloat = 5000
        #expect(SnapGeometry.zone(at: at(20), screens: screens, speed: fast, edges: SnapEdges(), climbs: true) == .maximize)
        #expect(SnapGeometry.zone(at: at(20), screens: screens, speed: fast, edges: SnapEdges()) == nil)
        #expect(SnapGeometry.zone(at: at(40), screens: screens, speed: fast, edges: SnapEdges(), climbs: true) == nil)
    }

    /// A window on its way to the display above isn't pushed back from it,
    /// which held a slow drag on the main display (issue #39).
    @Test
    func aWindowCanCrossToTheDisplayAbove() {
        func screen(_ id: CGDirectDisplayID, _ frame: CGRect) -> WindowScreen { WindowScreen(id: id, frame: frame, visibleFrame: frame) }
        let main = screen(1, CGRect(x: 0, y: 0, width: 1800, height: 1169))
        let above = screen(2, CGRect(x: 400, y: -1080, width: 1920, height: 1080))
        let beside = screen(3, CGRect(x: 2320, y: 300, width: 1000, height: 800))
        let all = [main, above, beside]
        #expect(!SnapGeometry.pressesTop(CGPoint(x: 900, y: 0), screens: all))
        #expect(SnapGeometry.pressesTop(CGPoint(x: 100, y: 0), screens: all), "nothing over that part")
        #expect(SnapGeometry.pressesTop(CGPoint(x: 900, y: 0), screens: [main]))
        #expect(SnapGeometry.pressesTop(CGPoint(x: 900, y: -1080), screens: all))
        #expect(!SnapGeometry.pressesTop(CGPoint(x: 100, y: 300), screens: all), "another display's top, off to the side")
        #expect(!SnapGeometry.pressesTop(CGPoint(x: 100, y: 5), screens: all))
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
            try? await Task.sleep(for: .milliseconds(600))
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
            options.edges = SnapEdges(top: .off, bottom: .thirds, sides: .halves, corners: false)
            options.taps = false
            options.gesture = true
            options.modifiers = .controlOption
            options.repeats = .nextDisplay
            options.gaps = LayoutGaps(inner: 12, outer: 24)
            options.excluded = ["a"]
            options.save(to: store)
            #expect(WindowLayoutOptions(from: store) == options)
            // 2.6.0 saved the bottom edge as off without being asked.
            options.edges.bottom = .off
            options.save(to: store)
            #expect(WindowLayoutOptions(from: store).edges.bottom == .off, "turned off here, it stays off")
            context.defaults.removeObject(forKey: "tools.windowLayout.edge.sections")
            #expect(WindowLayoutOptions(from: store).edges.bottom == .thirds)
            store.set("gap.inner", -40)
            store.set("snap", "sometimes")
            #expect(WindowLayoutOptions(from: store).gaps.inner == 0)
            #expect(WindowLayoutOptions(from: store).snap == .always)
        }
    }
}

/// What Rectangle saves, read into Window Layout's own options.
struct RectangleSetupTests {
    private func setup(_ saved: [String: Any]) -> RectangleSetup { RectangleSetup { saved[$0] } }

    @Test
    func anUntouchedOneIsItsDefaults() {
        let plain = setup([:])
        #expect(plain.snap == .always && plain.restoresSize && !plain.taps && plain.repeats == .resize && plain.gap == 0)
        #expect(plain.edges == SnapEdges(top: .maximize, bottom: .thirds, sides: .halves, corners: true))
        // The set for those who didn't pick the common one: ⌥⌘ and arrows.
        #expect(plain.shortcuts[.leftHalf] == ToolShortcut(keyCode: 123, modifiers: [.command, .option]))
        #expect(plain.shortcuts[.leftThird] == nil)
        let common = setup(["alternateDefaultShortcuts": 1])
        #expect(common.shortcuts[.leftHalf] == ToolShortcut(keyCode: 123, modifiers: [.control, .option]))
        #expect(common.shortcuts[.centerTwoThirds] == ToolShortcut(keyCode: 15, modifiers: [.control, .option]))
        #expect(common.shortcuts[.rightTwoThirds] == ToolShortcut(keyCode: 17, modifiers: [.control, .option]))
        #expect(common.shortcuts[.firstFourth] == nil, "no keys of their own")
        let tall = ToolShortcut(keyCode: 126, modifiers: [.control, .option, .shift])
        #expect(common.shortcuts[.maximizeHeight] == tall && plain.shortcuts[.maximizeHeight] == tall)
        #expect(LayoutAction.maximizeHeight.suggestedShortcut == nil)
        #expect(Set(common.shortcuts.values).count == common.shortcuts.count)
        #expect(Set(plain.shortcuts.values).count == plain.shortcuts.count)
    }

    @Test
    func readsWhatWasChanged() {
        let mine = setup([
            "alternateDefaultShortcuts": true, "hapticFeedbackOnSnap": 1, "subsequentExecutionMode": 1, "gapSize": 12.0,
            "unsnapRestore": 2, "snapModifiers": Int(NSEvent.ModifierFlags.option.rawValue),
            "disabledApps": #"["com.apple.Terminal"]"#, "fullIgnoreBundleIds": #"["org.videolan.vlc"]"#,
            "maximize": ["keyCode": 3, "modifierFlags": Int(NSEvent.ModifierFlags([.control, .command]).rawValue)],
            // Cleared, and one with no modifier.
            "center": [String: Any](), "topLeft": ["keyCode": 0, "modifierFlags": 0],
            "moveLeft": ["keyCode": 4, "modifierFlags": Int(NSEvent.ModifierFlags([.control, .command]).rawValue)],
            "firstFourth": ["keyCode": 18, "modifierFlags": Int(NSEvent.ModifierFlags([.control, .option]).rawValue)],
        ])
        #expect(mine.taps && mine.repeats == .nextDisplay && mine.gap == 12 && !mine.restoresSize && mine.snap == .withOption)
        #expect(mine.excluded == ["com.apple.Terminal", "org.videolan.vlc"])
        #expect(mine.shortcuts[.maximize] == ToolShortcut(keyCode: 3, modifiers: [.control, .command]))
        #expect(mine.shortcuts[.center] == nil && mine.shortcuts[.topLeft] == nil)
        #expect(mine.shortcuts[.firstFourth] == ToolShortcut(keyCode: 18, modifiers: [.control, .option]))
        #expect(mine.missing == 1 && mine.summary.contains("1 more"))
        let options = mine.applied(to: WindowLayoutOptions())
        #expect(options.gaps == LayoutGaps(inner: 12, outer: 12) && options.taps && !options.gesture)
        #expect(setup(["windowSnapping": 2]).snap == .off && setup(["windowSnapping": 1]).snap == .always)
        #expect(setup(["subsequentExecutionMode": 2]).repeats == .nothing)
    }

    @Test
    func readsItsSnapAreas() {
        // A dictionary keyed by whole numbers is written as a list of pairs.
        func areas(_ json: String) -> SnapEdges { setup(["landscapeSnapAreas": json]).edges }
        #expect(areas(#"[1,{"action":15},2,{"action":2},4,{"compound":-2},5,{"compound":-3},7,{"compound":-4}]"#)
            == SnapEdges(top: .maximize, bottom: .thirds, sides: .halves, corners: true))
        #expect(areas(#"[2,{"action":11},4,{"action":0},5,{"action":1},7,{"action":10}]"#)
            == SnapEdges(top: .topHalf, bottom: .bottomHalf, sides: .half, corners: false))
        #expect(areas(#"[2,{"compound":-9},7,{"compound":-9}]"#).bottom == .fourths)
        #expect(areas(#"[2,{"compound":-4}]"#).top == .thirds && areas(#"[2,{"compound":-9}]"#).top == .fourths)
        let sixths = areas(#"[2,{"compound":-7},7,{"compound":-8}]"#)
        #expect(sixths.top == .sixths && sixths.bottom == .sixths)
        let eighths = areas(#"[2,{"compound":-11},7,{"compound":-12}]"#)
        #expect(eighths.top == .maximize && eighths.bottom == .thirds, "the nearest there is")
        #expect(areas("[]") == SnapEdges(top: .off, bottom: .off, sides: .off, corners: false))
        #expect(areas("nonsense") == SnapEdges(top: .maximize, bottom: .thirds, sides: .halves, corners: true))
    }
}

@MainActor
struct WindowLayoutTakeoverTests {
    private let rectangle = SimilarApp.all.first { $0.id == RectangleSetup.bundleID }!

    @Test
    func worksLikeTheAppItTookOverFromAndBack() async {
        await withFakeDesktop { desktop, context in
            let hub = desktop.hub()
            let module = WindowLayoutModule(context: context, hub: hub, preview: FakeSnapPreview(), picker: FakePicker())
            module.start()
            let picker = ToolShortcut(keyCode: 35, modifiers: [.control, .option])
            module.setShortcut(picker, for: WindowLayoutModule.pickerAction)
            module.setShortcut(ToolShortcut(keyCode: 46, modifiers: [.control, .option]), for: LayoutAction.maximize.rawValue)
            module.options.value.gesture = true
            let before = (module.options.value, module.shortcuts)

            desktop.otherOptions = ["alternateDefaultShortcuts": 1, "subsequentExecutionMode": 1, "gapSize": 8]
            let adoption = module.adopt(rectangle)
            #expect(adoption?.note.contains("Rectangle shortcuts") == true)
            #expect(module.options.value.repeats == .nextDisplay && module.options.value.gaps.inner == 8)
            #expect(module.options.value.gesture, "what Rectangle doesn't have stays")
            #expect(module.shortcuts["maximize"] == LayoutAction.maximize.suggestedShortcut)
            #expect(hub.shortcuts.shortcut("windowLayout.leftHalf") == LayoutAction.leftHalf.suggestedShortcut)
            #expect(module.shortcuts[WindowLayoutModule.pickerAction] == picker)
            #expect(WindowLayoutOptions(from: OptionStore(.windowLayout, in: context.defaults)) == module.options.value)

            adoption?.undo()
            #expect(module.options.value == before.0 && module.shortcuts == before.1)
            #expect(hub.shortcuts.shortcut("windowLayout.leftHalf") == nil)
            // The others come with the usual set; what was chosen here stays.
            let magnet = SimilarApp.all.first { $0.name == "Magnet" }!
            _ = module.adopt(magnet)
            #expect(module.shortcuts["maximize"]?.keyCode == 46 && module.shortcuts["leftHalf"] != nil)
            module.stop()
        }
    }

    @Test
    func theMapDoesWhatAScreenDoes() {
        let edges = SnapEdges(bottom: .thirds, sides: .halves), size = SnapMap.size
        #expect(SnapMap.zone(CGPoint(x: size.width / 2, y: 3), edges, nil) == .maximize)
        #expect(SnapMap.zone(CGPoint(x: 4, y: size.height / 2), edges, nil) == .leftHalf)
        #expect(SnapMap.zone(CGPoint(x: size.width - 2, y: 3), edges, nil) == .topRight)
        #expect(SnapMap.zone(CGPoint(x: size.width / 2, y: size.height - 2), edges, .leftThird) == .leftTwoThirds)
        #expect(SnapMap.zone(CGPoint(x: size.width / 2, y: size.height / 2), edges, nil) == nil)
        #expect(SnapMap.zone(CGPoint(x: 4, y: 26), edges, nil) == .topHalf)
        #expect(SnapMap.place(at: CGPoint(x: 1, y: 1)) == .corners && SnapMap.place(at: CGPoint(x: 1, y: 80)) == .sides)
        #expect(SnapMap.place(at: CGPoint(x: 120, y: 1)) == .top && SnapMap.place(at: CGPoint(x: 120, y: 80)) == nil)
    }

    @Test
    func everyLayoutHasACell() {
        #expect(LayoutShortcutGrid.common.count == 20)
        #expect(Set(LayoutShortcutGrid.common + LayoutShortcutGrid.others) == Set(LayoutAction.allCases))
        for action in LayoutAction.allCases { #expect(!action.title.isEmpty) }
    }

    @Test
    func rendersSettings() async throws {
        try await withFakeDesktop { desktop, context in
            let module = WindowLayoutModule(context: context, hub: desktop.hub(), preview: FakeSnapPreview(), picker: FakePicker())
            module.start()
            @MainActor func render(_ name: String, showsMore: Bool = false) throws {
                try renderToolView(VStack(alignment: .leading, spacing: 0) {
                    WindowLayoutSettings(module: module, options: module.options, systemAlsoSnaps: showsMore, showsMore: showsMore)
                }, name: name, width: 600)
            }
            try render("layout-settings")
            module.useSuggestedShortcuts()
            module.options.value.edges = SnapEdges(bottom: .thirds, sides: .halves)
            module.options.value.gesture = true
            try render("layout-settings-more", showsMore: true)
            for place in SnapMap.Place.allCases {
                try renderToolView(
                    SnapMap(edges: .constant(SnapEdges(bottom: .thirds, sides: .halves)), gaps: LayoutGaps(inner: 16, outer: 16), place: place),
                    name: "layout-map-\(place)", width: 540
                )
            }
            for (name, edges, place) in [
                ("fourths", SnapEdges(bottom: .fourths), SnapMap.Place.bottom), ("sixths", SnapEdges(bottom: .sixths), .bottom),
                ("top-fourths", SnapEdges(top: .fourths), .top),
            ] {
                try renderToolView(SnapMap(edges: .constant(edges), place: place), name: "layout-map-\(name)", width: 540)
            }
            try renderToolView(LayoutPickerView(appName: "Rex", hasDisplays: true, canRestore: true) { _ in }, name: "layout-picker-all", width: 340)
            let allowedBefore = PermissionCenter(probe: PermissionProbe(status: { _ in .allowed }, notifications: { .denied }), era: .accessibility)
            allowedBefore.noteAccessAtLaunch()
            try renderToolView(VStack(alignment: .leading, spacing: 14) {
                StuckNote(permissions: context.permissions)
                StuckNote(permissions: allowedBefore)
                PermissionGuideView(permissions: context.permissions, kind: .accessibility)
            }, name: "restart-and-guide", width: 560)
            try renderToolView(LayoutShortcutGrid(module: module, showsAll: true), name: "layout-grid-all", width: 560)
            module.stop()
        }
    }
}
