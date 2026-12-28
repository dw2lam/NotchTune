import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Renders the open notch's tab bar offscreen, as it normally looks and in
/// arrange mode with one tab turned off, at the opened notch's width. Checks
/// arrange mode keeps the bar's height (so the panel doesn't jump) and that
/// everything, Done included, fits on one line. Set
/// `NOTCHTUNE_TABBAR_RENDER_DIR` to also write the PNGs for a look.
@MainActor
struct IslandTabBarRenderTests {
    /// The bar's width inside the opened notch panel (16pt side insets).
    private static let barWidth = OverlayPanelController.preferredNotchOpenedPanelWidth - 2 * 16

    @Test
    func slidingAcrossUnequalTabsSplitsTheGapAndCancelsOffTheRow() {
        let frames: [IslandTab: CGRect] = [
            .music: CGRect(x: 80, y: 0, width: 60, height: 30),
            .agents: CGRect(x: 144, y: 0, width: 90, height: 30)
        ]
        func target(_ x: CGFloat, _ y: CGFloat = 15) -> IslandTab? {
            IslandTabBar.slideTarget(at: CGPoint(x: x, y: y), travel: CGSize(width: x - 110, height: y - 15), frames: frames)
        }
        #expect(target(112) == nil)
        #expect(target(141) == .music)
        #expect(target(143) == .agents)
        #expect(target(210) == .agents)
        #expect(target(210, 55) == nil)
        #expect(target(280) == nil)
    }

    @Test
    func glassMagnifiesAboutItsMovingCenterAndReturnsToActualSize() {
        for width in [CGFloat(58), 83, 144] {
            let slot = CGRect(x: 140, y: 0, width: width, height: 30)
            let center = CGPoint(x: slot.midX, y: slot.midY)
            let edge = CGPoint(x: slot.midX + 15, y: slot.midY)
            let flat = TabLens(slot: slot, lift: 0)
            #expect(flat.frame == slot)
            #expect(edge.applying(flat.transform) == edge)
            let up = TabLens(slot: slot, lift: 1)
            #expect(up.frame.width > width)
            #expect(up.frame.midY < slot.midY)
            #expect(abs(center.applying(up.transform).x - up.frame.midX) < 0.001)
            #expect(abs(center.applying(up.transform).y - up.frame.midY) < 0.001)
            #expect(edge.applying(up.transform).x - up.frame.midX > 17)
        }
    }

    @Test
    func selectionLiftsHoldsAndSettlesWithoutOvershooting() {
        let click = KeyframeTimeline(initialValue: CGFloat.zero) { IslandTabSelection.lift(held: false) }
        let hold = KeyframeTimeline(initialValue: CGFloat.zero) { IslandTabSelection.lift(held: true) }
        #expect(abs(click.duration - 0.35) < 0.001)
        #expect(click.value(time: 0) == 0)
        #expect(click.value(time: 0.05) > 0.5)
        #expect(click.value(time: 0.12) == 1)
        #expect(hold.value(progress: 1) == 1)
        #expect(abs(click.value(progress: 1)) < 0.001)
        for step in 0...100 {
            #expect((0...1).contains(click.value(progress: Double(step) / 100)))
        }
    }

    @Test
    func aSecondSwitchCanLiftFromPartwayThroughLanding() {
        let motion = KeyframeTimeline(initialValue: CGFloat(0.4)) { IslandTabSelection.lift(held: false) }
        #expect(abs(motion.value(time: 0) - 0.4) < 0.001)
        #expect(motion.value(time: 0.04) > 0.4)
        #expect(abs(motion.value(progress: 1)) < 0.001)
    }

    @Test
    func arrangeModeKeepsTheBarsHeightAndFitsOneLine() throws {
        try withTabDefaults {
            let model = AppModel()
            model.notchStatus = .opened
            model.notchOpenReason = .click
            model.islandActiveTab = .music

            let normal = try render(model, name: "tab-bar-normal")
            let normalWidth = try fittingWidth(model)

            model.beginEditingNotch()
            #expect(model.isArrangingNotch)
            model.arrangeIslandTabs { $0.hide(.shelf) }
            let arranging = try render(model, name: "tab-bar-arranging")
            let arrangingWidth = try fittingWidth(model)

            // Hiding the tab on screen falls back, mid-arrange.
            model.arrangeIslandTabs { $0.hide(.music) }
            #expect(model.islandActiveTab == .agents)
            let fallback = try render(model, name: "tab-bar-arranging-fallback")

            #expect(abs(arranging.height - normal.height) < 0.5)
            #expect(abs(fallback.height - normal.height) < 0.5)
            #expect(normalWidth <= Self.barWidth)
            // Every tab plus Done.
            #expect(arrangingWidth <= Self.barWidth, "\(arrangingWidth) > \(Self.barWidth)")

            model.endEditingNotch()
            model.notchStatus = .closed
        }
    }

    /// With DotStudio's too, the most tabs there can be: the plus and the
    /// check mark are still on the bar.
    @Test
    func everyTabAtOnceStillFits() throws {
        try withTabDefaults {
            let model = AppModel()
            var system = DotStudioLink.System()
            system.installed = { .init(url: URL(fileURLWithPath: "/System/Applications/Clock.app"), remote: 1) }
            system.isRunning = { false }
            system.cameOrWent = { _ in SystemSignalToken {} }
            model.dotStudio = DotStudioLink(system: system)
            model.dotStudio.start(isOn: false)
            defer { model.dotStudio.stop() }
            model.notchStatus = .opened
            model.notchOpenReason = .click
            model.islandHiddenTabs = []
            #expect(model.islandVisibleTabs.count == IslandTab.allCases.count)
            for layout in IslandTabBarLayout.allCases {
                model.islandTabBarLayout = layout
                _ = try render(model, name: "tab-bar-\(layout.rawValue)-every")
                model.beginEditingNotch()
                _ = try render(model, name: "tab-bar-\(layout.rawValue)-every-arranging")
                let width = try fittingWidth(model)
                model.endEditingNotch()
                #expect(width <= Self.barWidth, "\(layout.rawValue): \(width) > \(Self.barWidth)")
            }
            model.notchStatus = .closed
        }
    }

    /// Every tab bar layout (leading, centred, full width) with all six tabs
    /// and with three, normal and in arrange mode. Arrange mode keeps the
    /// bar's height in each, and nothing outgrows the bar.
    @Test
    func everyLayoutRendersWithSixAndThreeTabs() throws {
        try withTabDefaults {
            let model = AppModel()
            #expect(model.islandTabBarLayout == .leading)
            model.notchStatus = .opened
            model.notchOpenReason = .click
            model.islandActiveTab = .music

            for layout in IslandTabBarLayout.allCases {
                model.islandTabBarLayout = layout
                for hidden in [Set<IslandTab>(), [.mirror, .system, .gadgets]] {
                    model.islandHiddenTabs = hidden
                    model.islandActiveTab = .music
                    let count = model.islandVisibleTabs.count
                    let name = "tab-bar-\(layout.rawValue)-\(count)"

                    let normal = try render(model, name: name)
                    model.beginEditingNotch()
                    let arranging = try render(model, name: "\(name)-arranging")
                    let arrangingWidth = try fittingWidth(model)
                    model.endEditingNotch()

                    #expect(abs(arranging.height - normal.height) < 0.5, "\(name)")
                    #expect(abs(normal.width - (Self.barWidth + 32)) < 0.5, "\(name)")
                    #expect(arrangingWidth <= Self.barWidth, "\(name)")
                }
            }
            model.notchStatus = .closed
        }
    }

    /// Centred, the group sits on the bar's middle, and stays there when
    /// Done appears (if it has room), so a long press doesn't slide it.
    @Test
    func theCentredRowStaysCentredWhenDoneAppears() {
        func minX(_ row: CGFloat, done: CGFloat?) -> CGFloat {
            IslandCenteredTabRowLayout.rowMinX(rowWidth: row, barWidth: 400, trailingWidth: done, spacing: 4)
        }
        #expect(minX(200, done: nil) == 100)
        // Done (60pt) starts at 340, clear of a centred 100...300 row.
        #expect(minX(200, done: 60) == 100)
        // A 300pt row centred would reach 350, past Done's 336 limit: it
        // moves left just enough.
        #expect(minX(300, done: 60) == 36)
        // A row wider than the room left of Done starts at the edge.
        #expect(minX(380, done: 60) == 0)
    }

    // MARK: - Rendering

    private func bar(_ model: AppModel) -> some View {
        IslandTabBar(model: model, usesGlass: false)
            .environment(\.colorScheme, .dark)
    }

    /// The bar as the panel lays it out: full width, with its top and
    /// bottom padding, on the ink background.
    private func render(_ model: AppModel, name: String) throws -> CGSize {
        let view = bar(model)
            .frame(width: Self.barWidth)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(Color(red: 0.035, green: 0.035, blue: 0.04))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        if let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_TABBAR_RENDER_DIR"],
           let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        return image.size
    }

    /// The bar's natural width: pills, spacing and Done with nothing spare.
    private func fittingWidth(_ model: AppModel) throws -> CGFloat {
        let renderer = ImageRenderer(content: bar(model).fixedSize())
        return try #require(renderer.nsImage).size.width
    }

    private func withTabDefaults(_ body: () throws -> Void) throws {
        let keys = ["island.tabOrder", "island.hiddenTabs", "island.hiddenTabs.v2", "island.addedTabs", "island.tabBarLayout"]
        let defaults = UserDefaults.standard
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        keys.forEach(defaults.removeObject(forKey:))
        try body()
    }
}
