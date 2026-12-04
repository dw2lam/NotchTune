import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Renders the Personalization pane's tab chips offscreen, with Myspace
/// turned off, so the on/off look can be checked without opening Settings.
/// Drag and context-menu views render as placeholder marks here.
/// Set `NOTCHTUNE_SETTINGS_RENDER_DIR` to also write the PNG for a look.
@MainActor
struct NotchTabOrderRenderTests {
    @Test
    func theChipsWrapInsteadOfBreakingTheirLabels() throws {
        var order = IslandTab.allCases
        var hidden: Set<IslandTab> = [.myspace]
        let row = NotchTabOrderRow(
            order: Binding(get: { order }, set: { order = $0 }),
            hidden: Binding(get: { hidden }, set: { hidden = $0 }),
            lang: LanguageManager.shared
        )
        // The settings card's content width at the window's 780pt minimum.
        let view = row
            .frame(width: 520, alignment: .leading)
            .padding(16)
            .background(Color(red: 0.08, green: 0.08, blue: 0.09))
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        if let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_SETTINGS_RENDER_DIR"],
           let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("tab-chips.png"))
        }
        // Two lines of 30pt chips at most, never a label broken mid-word
        // (which would make a chip taller than 30pt).
        #expect(image.size.height <= 30 * 2 + 6 + 32 + 1)
    }
}
