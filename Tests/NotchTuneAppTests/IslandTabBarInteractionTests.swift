import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Drives the tab bar's press gesture with mouse events sent straight to an
/// offscreen window in this process (`NSWindow.sendEvent`): nothing is posted
/// to the system's event stream and nothing appears on screen. Checks a click
/// switches tabs, a hold enters arrange mode without switching, and a drag
/// in arrange mode reorders.
@MainActor
@Suite(.serialized)
struct IslandTabBarInteractionTests {
    private static let barSize = CGSize(width: OverlayPanelController.preferredNotchOpenedPanelWidth - 32, height: 30)

    /// The hosted bar's laid-out tab frames, kept current.
    @MainActor
    final class FramesBox {
        var frames: [IslandTab: CGRect] = [:]
    }

    private let framesBox = FramesBox()

    @Test
    func aClickSwitchesTabs() async throws {
        try await withHostedBar { model, window, frames in
            let music = try #require(frames[.music])
            await click(window, at: CGPoint(x: music.midX, y: music.midY))
            #expect(model.islandActiveTab == .music)
            #expect(!model.isArrangingNotch)
        }
    }

    @Test
    func aHoldEntersArrangeModeWithoutSwitching() async throws {
        try await withHostedBar { model, window, frames in
            let music = try #require(frames[.music])
            let point = CGPoint(x: music.midX, y: music.midY)
            send(.leftMouseDown, at: point, in: window)
            await settle(seconds: HoldToEdit.duration + 0.25)
            #expect(model.isArrangingNotch)
            send(.leftMouseUp, at: point, in: window)
            await settle(seconds: 0.1)
            #expect(model.islandActiveTab == .agents)
            #expect(model.isArrangingNotch)
        }
    }

    /// While editing, a click still switches tabs: the next one's cards are
    /// edited then. The plus beside Done opens the library, and there a click
    /// on a tab rolls to what fits it.
    @Test
    func editingKeepsClicksAndThePlusOpensTheLibrary() async throws {
        try await withHostedBar { model, window, _ in
            model.beginEditingNotch()
            await settle(seconds: 0.4)
            let music = try #require(Self.liveTabFrames(framesBox)[.music])
            await click(window, at: CGPoint(x: music.midX, y: music.midY))
            #expect(model.islandActiveTab == .music)
            #expect(model.isArrangingNotch)

            let plus = CGPoint(x: Self.barSize.width - 42, y: Self.barSize.height / 2)
            await click(window, at: plus)
            let library = try #require(model.overlay.library)
            #expect(library.currentPage == .music)
            #expect(model.isEditingNotch && !model.isArrangingNotch)

            let gadgets = try #require(Self.liveTabFrames(framesBox)[.gadgets])
            await click(window, at: CGPoint(x: gadgets.midX, y: gadgets.midY))
            #expect(model.islandActiveTab == .gadgets)
            #expect(model.overlay.library === library)
            // Nothing draws the wheel here: roll it by hand.
            while library.wheel.advance(by: 0.016) {}
            #expect(library.currentPage == .gadgets)

            await click(window, at: plus)
            #expect(model.overlay.library == nil && model.isArrangingNotch)
        }
    }

    @Test
    func aShortPressThatSlidesOffIsNeitherClickNorHold() async throws {
        try await withHostedBar { model, window, frames in
            let music = try #require(frames[.music])
            send(.leftMouseDown, at: CGPoint(x: music.midX, y: music.midY), in: window)
            await settle(seconds: 0.05)
            send(.leftMouseDragged, at: CGPoint(x: music.midX, y: music.midY + 60), in: window)
            await settle(seconds: HoldToEdit.duration + 0.2)
            #expect(!model.isArrangingNotch)
            send(.leftMouseUp, at: CGPoint(x: music.midX, y: music.midY + 60), in: window)
            await settle(seconds: 0.1)
            #expect(model.islandActiveTab == .agents)
        }
    }

    @Test
    func draggingInArrangeModeReorders() async throws {
        try await withHostedBar { model, window, frames in
            model.beginEditingNotch()
            await settle(seconds: 0.1)
            let agents = try #require(frames[.agents])
            let mirror = try #require(frames[.mirror])
            var point = CGPoint(x: agents.midX, y: agents.midY)
            send(.leftMouseDown, at: point, in: window)
            // Walk the pointer right, past Music, Shelf and Audio.
            while point.x < mirror.midX {
                point.x += 12
                send(.leftMouseDragged, at: point, in: window)
                await settle(seconds: 0.01)
            }
            send(.leftMouseUp, at: point, in: window)
            await settle(seconds: 0.1)
            #expect(model.islandTabOrder.firstIndex(of: .agents)! >= 3)
            #expect(model.islandTabOrder.first == .music)
            #expect(model.isArrangingNotch)
        }
    }

    @Test
    func holdingThenDraggingMovesTheTabInOnePress() async throws {
        try await withHostedBar { model, window, frames in
            let music = try #require(frames[.music])
            let reminders = try #require(frames[.gadgets])
            var point = CGPoint(x: music.midX, y: music.midY)
            send(.leftMouseDown, at: point, in: window)
            await settle(seconds: HoldToEdit.duration + 0.2)
            #expect(model.isArrangingNotch)
            while point.x < reminders.midX {
                point.x += 10
                send(.leftMouseDragged, at: point, in: window)
                await settle(seconds: 0.01)
            }
            send(.leftMouseUp, at: point, in: window)
            await settle(seconds: 0.1)
            #expect(model.islandVisibleTabs.prefix(4) == [.agents, .shelf, .gadgets, .music])
            #expect(model.islandActiveTab == .agents)
        }
    }

    @Test
    func theBadgesHideAndShowAndDoneLeaves() async throws {
        try await withHostedBar { model, window, frames in
            model.beginEditingNotch()
            await settle(seconds: 0.2)
            // The minus disc sits over the pill's top-left corner.
            let mirror = try #require(frames[.mirror])
            await click(window, at: CGPoint(x: mirror.minX + 3, y: mirror.maxY + 3))
            #expect(model.islandHiddenTabs == IslandTab.optIn.union([.mirror]))
            #expect(model.isArrangingNotch)

            // Mirror now waits, dimmed, after System; its plus brings it back.
            let system = try #require(frames[.system])
            let mirrorOffMinX = system.maxX - mirror.width
            await settle(seconds: 0.4)
            await click(window, at: CGPoint(x: mirrorOffMinX + 3, y: mirror.maxY + 3))
            #expect(model.islandHiddenTabs == IslandTab.optIn)
            #expect(model.islandVisibleTabs.last == .mirror)

            // Agents has no badge: a click on its corner hides nothing.
            let agents = try #require(frames[.agents])
            await click(window, at: CGPoint(x: agents.minX + 3, y: agents.maxY + 3))
            #expect(model.islandHiddenTabs == IslandTab.optIn)

            // Done sits at the right end of the bar.
            await click(window, at: CGPoint(x: Self.barSize.width - 20, y: Self.barSize.height / 2))
            #expect(!model.isArrangingNotch)
        }
    }

    /// Centred and full width: a click lands on the tab drawn there, and a
    /// drag in arrange mode reorders (the drag math measures from the row's
    /// start, which isn't the bar's left edge when centred).
    @Test(arguments: [IslandTabBarLayout.centered, .fullWidth])
    func otherLayoutsClickAndDrag(layout: IslandTabBarLayout) async throws {
        try await withHostedBar(layout: layout) { model, window, _ in
            var frames = Self.liveTabFrames(framesBox)
            let music = try #require(frames[.music])
            let agents = try #require(frames[.agents])
            if layout == .centered {
                let last = try #require(frames[.system])
                // Centred: equal margins either side of the group.
                #expect(abs(agents.minX - (Self.barSize.width - last.maxX)) < 1.5)
            } else {
                // Full width: equal shares from edge to edge.
                #expect(abs(agents.width - music.width) < 1)
                #expect(agents.minX < 1)
                #expect(try #require(frames[.system]).maxX > Self.barSize.width - 1)
            }

            await click(window, at: CGPoint(x: music.midX, y: music.midY))
            #expect(model.islandActiveTab == .music)

            model.beginEditingNotch()
            await settle(seconds: 0.4)
            frames = Self.liveTabFrames(framesBox)
            let start = try #require(frames[.agents])
            let target = try #require(frames[.mirror])
            var point = CGPoint(x: start.midX, y: start.midY)
            send(.leftMouseDown, at: point, in: window)
            // A small nudge lifts the pill but doesn't pass Music yet: the
            // lifted pill stays under the pointer, wherever the row starts.
            point.x += 12
            send(.leftMouseDragged, at: point, in: window)
            await settle(seconds: 0.05)
            #expect(model.islandTabOrder.first == .agents)
            while point.x < target.midX {
                point.x += 12
                send(.leftMouseDragged, at: point, in: window)
                await settle(seconds: 0.01)
            }
            send(.leftMouseUp, at: point, in: window)
            await settle(seconds: 0.1)
            #expect(model.islandTabOrder.first == .music)
            #expect(model.islandTabOrder.firstIndex(of: .agents)! >= 3)
            #expect(model.isArrangingNotch)
            model.endEditingNotch()
        }
    }

    // MARK: On glass

    private func middle(of tab: IslandTab) throws -> CGPoint {
        let frame = try #require(Self.liveTabFrames(framesBox)[tab])
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func slide(_ window: NSWindow, from start: CGPoint, to end: CGPoint) async {
        var point = start
        while point != end {
            point.x += min(20, max(-20, end.x - point.x))
            point.y += min(20, max(-20, end.y - point.y))
            send(.leftMouseDragged, at: point, in: window)
            await settle(seconds: 0.01)
        }
    }

    /// Picked up, held as long as one likes and slid along; the tab is the
    /// one it's let go over. Holding it doesn't edit the notch.
    @Test(arguments: IslandTabBarLayout.allCases)
    func theGlassTabIsPickedUpAndSlidAlong(layout: IslandTabBarLayout) async throws {
        try await withHostedBar(layout: layout, usesGlass: true) { model, window, _ in
            await click(window, at: try middle(of: .music))
            #expect(model.islandActiveTab == .music)

            let (music, mirror, agents) = (try middle(of: .music), try middle(of: .mirror), try middle(of: .agents))
            send(.leftMouseDown, at: music, in: window)
            await settle(seconds: HoldToEdit.duration + 0.3)
            #expect(!model.isEditingNotch && model.islandActiveTab == .music)
            await slide(window, from: music, to: mirror)
            // The rest of the notch changing meanwhile doesn't take it away.
            model.notchOpenReason = .hover
            await settle(seconds: 0.1)
            #expect(model.islandActiveTab == .music, "only once it's let go")
            send(.leftMouseUp, at: mirror, in: window)
            await settle(seconds: 0.2)
            #expect(model.islandActiveTab == .mirror && !model.isEditingNotch)

            // Past the end of the bar it's the last one there.
            send(.leftMouseDown, at: mirror, in: window)
            await slide(window, from: mirror, to: CGPoint(x: -40, y: agents.y))
            send(.leftMouseUp, at: CGPoint(x: -40, y: agents.y), in: window)
            await settle(seconds: 0.2)
            #expect(model.islandActiveTab == .agents)
        }
    }

    /// Pressing another tab brings the pill over; it's that tab's once it's
    /// let go, and nothing changes when that's well off the bar.
    @Test
    func anotherGlassTabIsTakenWhenItsLetGo() async throws {
        try await withHostedBar(usesGlass: true) { model, window, _ in
            let music = try middle(of: .music)
            send(.leftMouseDown, at: music, in: window)
            await settle(seconds: HoldToEdit.duration + 0.2)
            #expect(model.islandActiveTab == .agents && !model.isEditingNotch)
            send(.leftMouseUp, at: music, in: window)
            await settle(seconds: 0.2)
            #expect(model.islandActiveTab == .music)

            let away = CGPoint(x: try middle(of: .mirror).x, y: music.y - 90)
            send(.leftMouseDown, at: music, in: window)
            await slide(window, from: music, to: away)
            send(.leftMouseUp, at: away, in: window)
            await settle(seconds: 0.2)
            #expect(model.islandActiveTab == .music && !model.isEditingNotch)
        }
    }

    /// Edited, it's the same bar: a hold and a drag move a tab.
    @Test
    func editingOnGlassStillReorders() async throws {
        try await withHostedBar(usesGlass: true) { model, window, _ in
            model.beginEditingNotch()
            await settle(seconds: 0.4)
            let (agents, mirror) = (try middle(of: .agents), try middle(of: .mirror))
            send(.leftMouseDown, at: agents, in: window)
            await slide(window, from: agents, to: mirror)
            send(.leftMouseUp, at: mirror, in: window)
            await settle(seconds: 0.2)
            #expect(model.islandTabOrder.first == .music && model.islandActiveTab == .agents && model.isArrangingNotch)
            await click(window, at: CGPoint(x: Self.barSize.width - 12, y: Self.barSize.height / 2))
            await settle(seconds: 0.4)
            #expect(!model.isEditingNotch)
        }
    }

    /// The tabs' frames as the bar last laid them out (its own preference),
    /// in window coordinates (bottom-left origin, like `tabFrames`).
    private static func liveTabFrames(_ box: FramesBox) -> [IslandTab: CGRect] {
        box.frames.mapValues { frame in
            CGRect(x: frame.minX, y: barSize.height - frame.maxY, width: frame.width, height: frame.height)
        }
    }

    // MARK: - Hosting

    private func withHostedBar(
        layout: IslandTabBarLayout = .leading,
        usesGlass: Bool = false,
        _ body: (AppModel, NSWindow, [IslandTab: CGRect]) async throws -> Void
    ) async throws {
        try await OffscreenGestureLock.shared.run {
            try await hostBar(layout: layout, usesGlass: usesGlass, body)
        }
    }

    private func hostBar(
        layout: IslandTabBarLayout,
        usesGlass: Bool,
        _ body: (AppModel, NSWindow, [IslandTab: CGRect]) async throws -> Void
    ) async throws {
        let keys = ["island.tabOrder", "island.hiddenTabs", "island.hiddenTabs.v2", "island.addedTabs", "island.tabBarLayout"]
        let defaults = UserDefaults.standard
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        keys.forEach(defaults.removeObject(forKey:))

        let model = AppModel()
        // A fixed order (not the default) so the drags' expectations hold.
        model.islandTabOrder = [.agents, .music, .shelf, .gadgets, .mirror, .system]
        model.islandTabBarLayout = layout
        model.notchStatus = .opened
        model.notchOpenReason = .click
        model.islandActiveTab = .agents

        // The panel's 10pt over the bar, where the badges overhang.
        let windowSize = CGSize(width: Self.barSize.width, height: Self.barSize.height + 10)
        let box = framesBox
        let host = NSHostingView(rootView: IslandTabBar(model: model, usesGlass: usesGlass)
            .onPreferenceChange(FramesKey<IslandTab>.self) { frames in
                MainActor.assumeIsolated { box.frames = frames }
            }
            .frame(width: Self.barSize.width, height: Self.barSize.height)
            .padding(.top, 10))
        host.frame = CGRect(origin: .zero, size: windowSize)
        // Parked far beyond every display, like the harness's headless panel.
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: HarnessHeadless.offscreenOffsetX, y: 0), size: windowSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            model.notchStatus = .closed
        }
        await settle(seconds: 0.15)

        try await body(model, window, Self.tabFrames(model: model))
    }

    /// Where each shown tab sits in the window (bottom-left origin), from the
    /// same widths the bar lays out with.
    private static func tabFrames(model: AppModel) -> [IslandTab: CGRect] {
        var frames: [IslandTab: CGRect] = [:]
        var x: CGFloat = 0
        let crowded = model.islandTabArrangement.bar.count >= IslandTabBar.crowdedCount
        for tab in model.islandVisibleTabs {
            let width = pillWidth(tab, crowded: crowded)
            frames[tab] = CGRect(x: x, y: 0, width: width, height: barSize.height)
            x += width + IslandTabBar.spacing
        }
        return frames
    }

    private static func pillWidth(_ tab: IslandTab, crowded: Bool) -> CGFloat {
        let pill = HStack(spacing: IslandTabBar.iconGap(crowded: crowded)) {
            Image(systemName: tab.systemImage).font(.system(size: 10, weight: .semibold))
            Text(tab.title).font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, IslandTabBar.pillPadding(crowded: crowded))
        return NSHostingView(rootView: pill).fittingSize.width
    }

    private func click(_ window: NSWindow, at point: CGPoint) async {
        send(.leftMouseDown, at: point, in: window)
        await settle(seconds: 0.05)
        send(.leftMouseUp, at: point, in: window)
        await settle(seconds: 0.15)
    }

    private func send(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) {
        guard let event = NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1
        ) else { return }
        window.sendEvent(event)
    }
}
