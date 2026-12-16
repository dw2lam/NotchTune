import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// The Settings card renders standalone, and the notch's arrange mode is
/// wired to the overlay (no collapse, one arrange mode at a time).
@MainActor
struct VitalsWidgetsSettingsTests {
    @Test
    func theSettingsCardRendersStandalone() throws {
        var layout = VitalsLayout(order: [.cpu, .memory, .gpu, .fans, .battery, .storage, .network], hidden: [.gpu, .battery])
        layout.storageVolumes = .hideEjectable
        layout.setNetworkRow(.ipv6, shown: false)
        layout.setNetworkRow(.publicIP, shown: false)
        let store = VitalsLayoutStore(layout: layout)
        let height = try render(VitalsWidgetsSettingsCard(store: store, showsNetworkLines: true), name: "vitals-settings-card")
        #expect(height > 400)

        // The default layout has nothing to reset.
        _ = try render(VitalsWidgetsSettingsCard(store: VitalsLayoutStore(layout: .default)), name: "vitals-settings-card-default")
    }

    @Test
    func theFiguresCardRendersStandalone() throws {
        let untouched = try render(VitalsFiguresSettingsCard(store: VitalsLayoutStore(layout: .default)), name: "vitals-figures-card-default")
        // One row per widget with the choice (five), in the tab's order.
        #expect(untouched > 300)

        var layout = VitalsLayout(order: [.memory, .cpu, .gpu, .fans, .battery, .storage, .network])
        layout.setFigureStyle(.percent, for: .memory)
        layout.setFigureStyle(.value, for: .cpu)
        let changed = try render(VitalsFiguresSettingsCard(store: VitalsLayoutStore(layout: layout)), name: "vitals-figures-card-changed")
        #expect(changed >= untouched)
    }

    @Test
    func theCardBuildsFromTheAppModel() {
        let model = AppModel()
        _ = VitalsWidgetsSettingsCard(model: model).body
        _ = VitalsFiguresSettingsCard(model: model).body
    }

    @Test
    func arrangeModeNeedsTheOpenVitalsTabAndEndsWithTheNotch() {
        let model = AppModel()
        model.islandActiveTab = .system
        model.beginArrangingVitals()
        #expect(!model.isArrangingVitals)

        model.notchStatus = .opened
        model.notchOpenReason = .click
        model.beginArrangingVitals()
        #expect(model.isArrangingVitals)
        #expect(!model.overlay.shouldAutoCollapseOnMouseLeave)

        // One arrange mode at a time.
        model.beginArrangingIslandTabs()
        #expect(model.isArrangingIslandTabs)
        #expect(!model.isArrangingVitals)
        model.endArrangingIslandTabs()

        model.beginArrangingVitals()
        #expect(model.isArrangingVitals)
        model.notchStatus = .closed
        #expect(!model.isArrangingVitals)
    }

    @Test
    func theArrangeControlDrivesTheOverlay() {
        let model = AppModel()
        model.islandActiveTab = .system
        model.notchStatus = .opened
        model.notchOpenReason = .click
        model.vitalsArrangeControl.setArranging(true)
        #expect(model.vitalsArrangeControl.isArranging)
        model.vitalsArrangeControl.setArranging(false)
        #expect(!model.isArrangingVitals)
        model.notchStatus = .closed
    }

    /// ImageRenderer draws drag sources and pop-up menus as placeholders, so
    /// the card is drawn by an offscreen window's own view instead (nothing
    /// on screen is captured).
    private func render<V: View>(_ view: V, name: String) throws -> CGFloat {
        let content = view
            .foregroundStyle(SettingsTheme.paper)
            .tint(SettingsTheme.accent)
            .frame(width: 640)
            .padding(24)
            .background(SettingsTheme.window)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: content)
        host.appearance = NSAppearance(named: .darkAqua)
        let size = host.fittingSize
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: HarnessHeadless.offscreenOffsetX, y: 0), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { window.close() }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_SYSTEM_RENDER_DIR"],
           let png = bitmap.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        return size.height
    }
}
