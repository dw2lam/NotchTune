import AppKit
import NotchTuneCore
import SwiftUI
import Testing
@testable import NotchTuneApp

/// The opened notch, drawn offscreen at the size the panel controller gives
/// it, with more in a tab than fits and with exactly as much. Set
/// `NOTCHTUNE_PANEL_RENDER_DIR` to also write the PNGs.
@MainActor
@Suite(.serialized)
struct PanelFitTests {
    /// A feature whose card is as tall as the test wants.
    private final class Card: ToolModule {
        let id: ToolFeatureID
        let height: CGFloat
        init(_ id: ToolFeatureID, height: CGFloat) { (self.id, self.height) = (id, height) }
        func start() {}
        func stop() {}
        func notchSection(isLive: Bool) -> AnyView? {
            AnyView(RoundedRectangle(cornerRadius: 12).fill(.gray).frame(height: height))
        }
    }

    struct Panel {
        let size: CGSize
        /// The tab's scroll view, if it has one.
        let scroll: NSScrollView?
        /// From the lowest thing in it to the notch's lower edge, and from the
        /// leftmost to its left one.
        var below: CGFloat = 0
        var beside: CGFloat = 0
        /// What can't be seen without scrolling.
        var hidden: CGFloat { (scroll?.documentView?.frame.height ?? 0) - (scroll?.contentView.bounds.height ?? 0) }
        var showsScrollBar: Bool { scroll?.verticalScroller.map { !$0.isHidden && $0.alphaValue > 0 } ?? false }
    }

    /// Opens it on `tab`, takes each of `steps`, and looks.
    func open(
        _ model: AppModel, on tab: IslandTab, name: String, screen: NSScreen? = nil, steps: [@MainActor () -> Void] = [],
        measures: Bool = true
    ) async throws -> Panel {
        let screen = try #require(screen ?? NSScreen.screens.first)
        let controller = OverlayPanelController()
        controller.model = model
        pin(model, to: screen)
        // Glass has a bright rim, which isn't what's in the panel. Other tests
        // may have left it on.
        if model.glassSettings.isEnabled { model.glassSettings.isEnabled = false }
        model.islandActiveTab = tab
        model.notchStatus = .opened
        model.notchOpenReason = .click
        let hosting = NSHostingView(rootView: IslandPanelView(model: model))
        let window = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: controller.openedPanelSizeForTests(on: screen)),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        defer { window.close() }
        // Drawn, measured, sized to what was measured, and drawn again.
        await settle(seconds: 0.3)
        for step in steps {
            step()
            await settle(seconds: 0.5)
        }
        window.setContentSize(controller.openedPanelSizeForTests(on: screen))
        await settle(seconds: 0.6)
        let size = controller.openedPanelSizeForTests(on: screen)
        // The window rounds to whole points.
        #expect(abs(size.height - hosting.frame.height) < 1 && size.width == hosting.frame.width, "the size settled")

        if let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_PANEL_RENDER_DIR"],
           let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        func scrollView(in view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap(scrollView).first
        }
        let gaps = measures ? try gaps(in: hosting) : (below: 0, beside: 0)
        return Panel(size: size, scroll: scrollView(in: hosting), below: gaps.below, beside: gaps.beside)
    }

    /// The view and the controller size for the same display, whichever one
    /// the user is working on: it's placed again as what's in it is measured.
    private func pin(_ model: AppModel, to screen: NSScreen) {
        model.overlay.appModel = nil
        model.overlay.overlayDisplaySelectionID = screen.placementID
        model.overlay.overlayPlacementDiagnostics = OverlayDisplayResolver.diagnostics(
            preferredScreenID: screen.placementID, panelSize: .zero
        )
    }

    /// Everything on the notch is lighter than the notch, if only a little.
    private func gaps(in view: NSView) throws -> (below: CGFloat, beside: CGFloat) {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width, left = IslandChromeMetrics.openedShadowHorizontalInset
        let bottom = view.bounds.height - IslandChromeMetrics.openedShadowBottomInset
        func isLit(_ x: CGFloat, _ y: CGFloat) -> Bool {
            guard let color = bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB) else { return false }
            return color.alphaComponent > 0.9 && max(color.redComponent, color.greenComponent, color.blueComponent) > 0.03
        }
        let columns = Array(stride(from: left + 30, to: view.bounds.width - left - 30, by: 3))
        let below = stride(from: CGFloat(1.5), to: 120, by: 0.5).first { up in columns.count { isLit($0, bottom - up) } > 3 } ?? 120
        let rows = Array(stride(from: bottom - below - 60, to: bottom - below - 4, by: 1))
        let beside = stride(from: CGFloat(2), to: 120, by: 0.5).first { across in rows.count { isLit(left + across, $0) } > 6 } ?? 120
        return (below, beside)
    }

    /// The search is one size whatever's found, so typing never moves the
    /// notch.
    @Test
    func theSearchHoldsStill() async throws {
        let (model, defaults) = NotchLibraryTests.model()
        model.overlay.defaults = defaults
        var sizes: Set<CGFloat> = []
        for query in ["", "screen", "keep awake", "xqzzy"] {
            let panel = try await open(model, on: .tools, name: "search-\(query.isEmpty ? "empty" : query)", steps: [
                { model.toggleNotchSearch(); model.overlay.search?.query = query },
            ])
            #expect(model.overlay.search != nil)
            sizes.insert(panel.size.height)
            if query != "xqzzy" { #expect(abs(panel.below - NotchCardMetrics.edge) <= 5, "\(panel)") }
            model.closeNotchSearch()
        }
        #expect(sizes.count == 1, "\(sizes)")
    }

    /// The pencil beside the gear starts the editing, and isn't there while
    /// it goes on: the check mark ends it.
    @Test
    func thePencilEditsTheNotch() async throws {
        try await withModel { model in
            _ = try await open(model, on: .agents, name: "panel-pencil")
            model.notchStatus = .opened
            let view = IslandPanelView(model: model)
            #expect(view.showsEditButton)
            model.beginEditingNotch()
            #expect(!view.showsEditButton)
            _ = try await open(model, on: .agents, name: "panel-pencil-editing", steps: [{ model.beginEditingNotch() }])
            model.endEditingNotch()
            #expect(view.showsEditButton)
            model.notchStatus = .closed
        }
    }

    /// A pointer that rests on the notch has it laid out before it opens.
    /// The buttons at the top were missing then until something resized it.
    @Test
    func theTopRowIsThereHoweverItOpened() async throws {
        try await withModel { model in
            let screen = try #require(NSScreen.screens.first)
            let controller = OverlayPanelController()
            controller.model = model
            pin(model, to: screen)
            model.islandActiveTab = .agents
            /// How many points of the three buttons are lit.
            @MainActor func lit(rests: Bool) async throws -> Int {
                model.notchStatus = .closed
                let hosting = NSHostingView(rootView: IslandPanelView(model: model))
                let window = NSWindow(
                    contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: controller.openedPanelSizeForTests(on: screen)),
                    styleMask: [.borderless], backing: .buffered, defer: false
                )
                window.isReleasedWhenClosed = false
                window.contentView = hosting
                window.orderFrontRegardless()
                defer { window.close() }
                await settle(seconds: 0.2)
                if rests {
                    model.isNotchAboutToOpen = true
                    await settle(seconds: 0.2)
                }
                model.notchOpenReason = .hover
                model.notchStatus = .opened
                model.isNotchAboutToOpen = false
                await settle(seconds: 0.9)
                let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsWide) / hosting.bounds.width, right = hosting.bounds.width - IslandChromeMetrics.openedShadowHorizontalInset
                return (0..<30).reduce(0) { sum, y in
                    sum + stride(from: right - 110, to: right - 10, by: 1).count { x in
                        (bitmap.colorAt(x: Int(x * scale), y: Int((CGFloat(y) + 4) * scale))?.brightnessComponent ?? 0) > 0.35
                    }
                }
            }
            let plain = try await lit(rests: false), rested = try await lit(rests: true)
            #expect(plain > 60, "the pencil, the gear and the power button")
            #expect(rested == plain)
            model.notchStatus = .closed
        }
    }

    private func withModel(_ modules: [Card] = [], _ body: (AppModel) async throws -> Void) async throws {
        let name = scratchSuite("notchtune.tests.\(UUID().uuidString)")
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let model = AppModel()
        // The tests that run beside these keep their own display.
        model.overlay.defaults = defaults
        model.tools = ToolHost(defaults: defaults, permissions: PermissionCenter(probe: PermissionProbe(
            status: { _ in .allowed }, notifications: { .allowed }
        ))) { _ in modules }
        for module in modules { model.tools.store.setEnabled(module.id, true) }
        model.tools.activate(model: model)
        defer { model.tools.shutdown() }
        try await body(model)
    }

    private func audio(devices count: Int) -> GadgetsFeature {
        let reader = FakeGadgetsReader()
        reader.snapshot = BluetoothSnapshot(connected: (0..<count).map {
            GadgetDevice(id: "\($0)", name: "Speaker \($0)", kind: .speaker, battery: GadgetBattery(percent: 50))
        })
        let name = scratchSuite("notchtune.tests.\(UUID().uuidString)")
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        return GadgetsFeature(
            monitor: GadgetsMonitor(reader: reader),
            highStereo: .preview(state: .off, enabled: false, instantMic: false, headset: nil),
            defaults: defaults
        )
    }

    @Test
    func theAudioTabScrollsOnlyWhenItIsTooTall() async throws {
        try await withModel { model in
            model.gadgets = audio(devices: 5)
            let short = try await open(model, on: .gadgets, name: "audio-short")
            #expect(short.hidden <= 0.5 && !short.showsScrollBar)

            model.gadgets = audio(devices: 40)
            let tall = try await open(model, on: .gadgets, name: "audio-tall")
            #expect(tall.size.height > short.size.height)
            #expect(tall.hidden > 100, "the last devices can be scrolled to")
        }
    }

    /// A few points too many show a scroll bar for good while a mouse is
    /// connected, and squeeze the cards beside it.
    @Test
    func theToolsAndShelfTabsFitTheirPanel() async throws {
        try await withModel([Card(.timers, height: 200), Card(.notes, height: 200)]) { model in
            for tab in [IslandTab.tools, .shelf] {
                let panel = try await open(model, on: tab, name: "fits-\(tab.rawValue)")
                #expect(panel.hidden <= 0.5 && !panel.showsScrollBar, "\(tab)")
            }
        }
    }

    @Test
    func aTallCardUnderAnEmptyAgentsTabScrolls() async throws {
        try await withModel([Card(.agentUsage, height: 150)]) { model in
            let short = try await open(model, on: .agents, name: "agents-short")
            #expect(short.hidden <= 0.5 && !short.showsScrollBar)
        }
        try await withModel([Card(.agentUsage, height: 3000)]) { model in
            let tall = try await open(model, on: .agents, name: "agents-tall")
            #expect(tall.hidden > 1000, "the card's end can be scrolled to")
        }
    }

    @Test
    func turningTheLastFeatureOffGivesItsRoomBack() async throws {
        try await withModel { model in
            _ = try await open(model, on: .agents, name: "agents-empty")
            #expect(model.measuredAgentsSlotHeight == 0)
        }
        try await withModel([Card(.agentUsage, height: 150)]) { model in
            _ = try await open(model, on: .agents, name: "agents-off", steps: [
                { #expect(model.measuredAgentsSlotHeight == 172) },
                { model.islandActiveTab = .tools },
                { model.tools.store.setEnabled(.agentUsage, false) },
                { model.islandActiveTab = .agents },
            ])
            #expect(model.measuredAgentsSlotHeight == 0)
        }
    }

    /// On the other displays too, with no notch and a lower bar. (Here, with
    /// whichever are connected.)
    @Test
    func soDoTheyOnEveryDisplay() async throws {
        for screen in NSScreen.screens.dropFirst() {
            try await withModel([Card(.timers, height: 120), Card(.notes, height: 120), Card(.agentUsage, height: 90)]) { model in
                for tab in [IslandTab.agents, .music, .system, .tools] {
                    let panel = try await open(model, on: tab, name: "space-\(tab.rawValue)-\(screen.placementID)", screen: screen)
                    #expect(abs(panel.below - NotchCardMetrics.edge) <= 1.5 && abs(panel.beside - NotchCardMetrics.edge) <= 1.5, "\(tab) on \(screen.localizedName): \(panel)")
                }
            }
        }
    }

    /// Every tab ends as far above the notch's lower edge as it is from its
    /// sides.
    @Test
    func everyTabHasTheSameSpaceUnderIt() async throws {
        try await withModel([Card(.timers, height: 120), Card(.notes, height: 120), Card(.agentUsage, height: 90)]) { model in
            model.gadgets = audio(devices: 4)
            for tab in IslandTab.allCases {
                let panel = try await open(model, on: tab, name: "space-\(tab.rawValue)")
                // Hairlines and round corners take a point.
                #expect(abs(panel.below - NotchCardMetrics.edge) <= 1.5 && abs(panel.beside - NotchCardMetrics.edge) <= 1.5, "\(tab): \(panel)")
            }
            // With one card fewer, or a page or the library over them, too.
            model.tools.store.setEnabled(.notes, false)
            let one = try await open(model, on: .tools, name: "space-one")
            #expect(abs(one.below - NotchCardMetrics.edge) <= 1.5, "\(one)")
            let editing = try await open(model, on: .tools, name: "space-editing", steps: [{ model.beginEditingNotch() }])
            #expect(abs(editing.below - NotchCardMetrics.edge) <= 1.5, "\(editing)")
            let library = try await open(model, on: .tools, name: "space-library", steps: [{ model.openNotchLibrary() }])
            #expect(abs(library.below - NotchCardMetrics.edge) <= 2, "\(library)")
            model.endEditingNotch()
        }
        try await withModel([Card(.agentUsage, height: 90)]) { model in
            // Sessions, and a card under them.
            var session = AgentSession(
                id: "s", title: "Fix the build", tool: .claudeCode, origin: .live, attachmentState: .attached, phase: .running,
                summary: "Working", updatedAt: .now
            )
            session.isProcessAlive = true
            model.state = SessionState(sessions: [session])
            let panel = try await open(model, on: .agents, name: "space-sessions")
            #expect(abs(panel.below - NotchCardMetrics.edge) <= 1.5, "\(panel)")
            // The idle ones fold into one line under it.
            let idle = ["api", "website", "notes"].map { name in
                var one = session
                one.id = name
                one.title = "Claude · \(name)"
                one.phase = .completed
                one.updatedAt = .now.addingTimeInterval(-3600)
                return one
            }
            model.state = SessionState(sessions: [session] + idle)
            let folded = try await open(model, on: .agents, name: "space-idle")
            #expect(abs(folded.below - NotchCardMetrics.edge) <= 1.5, "\(folded)")
            model.chat.drafts["s"] = "Continue with the next task"
            model.chat.selectedID = "s"
            let chat = try await open(model, on: .agents, name: "space-chat")
            #expect(abs(chat.below - NotchCardMetrics.edge) <= 1.5, "\(chat)")
        }
        try await withModel([]) { model in
            var session = AgentSession(
                id: "s", title: "Fix the build", tool: .claudeCode, origin: .live, attachmentState: .attached, phase: .running,
                summary: "Working", updatedAt: .now,
                jumpTarget: JumpTarget(terminalApp: "Rex", workspaceName: "build", paneTitle: "", terminalTTY: "/dev/ttys004")
            )
            session.isProcessAlive = true
            model.state = SessionState(sessions: [session])
            model.chat.drafts["s"] = "Continue with the next task"
            model.chat.selectedID = "s"
            let chat = try await open(model, on: .agents, name: "space-chat-alone")
            // Snug under the message, never more than at its sides.
            #expect(chat.below >= 8 && chat.below <= NotchCardMetrics.edge, "\(chat)")
            // The new year's show has all of it, as wide as the tabs.
            let show = try await open(model, on: .agents, name: "new-year", steps: [{ model.overlay.islandSurface = .newYear(2027) }], measures: false)
            #expect(show.size.width == chat.size.width && show.size.height > 330)
        }
    }
}
