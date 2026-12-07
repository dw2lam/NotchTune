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
    func arrangeModeKeepsTheBarsHeightAndFitsOneLine() throws {
        try withTabDefaults {
            let model = AppModel()
            model.notchStatus = .opened
            model.notchOpenReason = .click
            model.islandActiveTab = .music

            let normal = try render(model, name: "tab-bar-normal")
            let normalWidth = try fittingWidth(model)

            model.beginArrangingIslandTabs()
            #expect(model.isArrangingIslandTabs)
            model.arrangeIslandTabs { $0.hide(.myspace) }
            let arranging = try render(model, name: "tab-bar-arranging")
            let arrangingWidth = try fittingWidth(model)

            // Hiding the tab on screen falls back, mid-arrange.
            model.arrangeIslandTabs { $0.hide(.music) }
            #expect(model.islandActiveTab == .agents)
            let fallback = try render(model, name: "tab-bar-arranging-fallback")

            #expect(abs(arranging.height - normal.height) < 0.5)
            #expect(abs(fallback.height - normal.height) < 0.5)
            #expect(normalWidth <= Self.barWidth)
            // All seven tabs plus Done.
            #expect(arrangingWidth <= Self.barWidth)

            model.endArrangingIslandTabs()
            model.notchStatus = .closed
        }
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
        let keys = ["island.tabOrder", "island.hiddenTabs", "island.hiddenTabs.v2"]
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
