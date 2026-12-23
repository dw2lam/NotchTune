import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Renders whole Settings pages offscreen (a window parked far off any
/// screen, drawn into a bitmap), so the sidebar layout can be checked
/// without opening Settings on the real screen. Set
/// `NOTCHTUNE_SETTINGS_RENDER_DIR` to write `settings-<page>.png` files.
///
/// One at a time, with `SettingsWindowSizeTests`: every Settings window hears
/// `.notchTuneSelectSettingsTab`, so another test's would change the page.
@MainActor
@Suite(.serialized)
struct SettingsRenderTests {
    private static let orderKey = "island.tabOrder"
    private static let hiddenKey = "island.hiddenTabs.v2"

    @Test
    func everyPageRendersBesideTheSidebar() async throws {
        let model = AppModel()
        // Shelf off, so its row shows dimmed and its page shows the
        // switch off. The model saves that to the tab defaults; put them
        // back at once (no await in between), so tests running alongside
        // never build a model that reads it.
        let defaults = UserDefaults.standard
        let savedOrder = defaults.object(forKey: Self.orderKey)
        let savedHidden = defaults.object(forKey: Self.hiddenKey)
        model.islandHiddenTabs.insert(.shelf)
        // A pretend DotStudio, so its page is there.
        let mac = DotStudioTests.Mac()
        model.dotStudio = DotStudioLink(system: mac.system())
        model.dotStudio.start(isOn: false)
        defer { model.dotStudio.stop() }
        for (key, saved) in [(Self.orderKey, savedOrder), (Self.hiddenKey, savedHidden)] {
            if let saved { defaults.set(saved, forKey: key) } else { defaults.removeObject(forKey: key) }
        }

        // The usual size, the window's minimum (nothing may clip or
        // squeeze there), and tall enough to see the long pages whole.
        let passes: [(name: String, size: CGSize, targets: [String])] = [
            ("", SettingsView.idealSize,
             ["general", "sound", "agents", "music", "vitals", "vitals#fans", "shelf", "gadgets", "appearance", "tabBar",
              "features", "permissions", "tools", "windows", "input", "capture", "apps", "input#superKey", "dotstudio"]),
            ("min-", SettingsView.minimumSize, ["agents", "vitals", "appearance", "display", "tabBar", "features", "capture"]),
            ("tall-", CGSize(width: SettingsView.idealSize.width, height: 2600), ["agents", "vitals", "gadgets", "appearance", "features", "permissions", "tools", "shelf", "music", "windows"]),
        ]
        for pass in passes {
            try await render(model: model, size: pass.size, prefix: pass.name, targets: pass.targets)
        }
        for (name, query) in [("search-screen", "screen"), ("search-airpods", "airpods"), ("search-none", "zebra")] {
            try await render(model: model, query: query, size: SettingsView.idealSize, prefix: "", targets: [name])
        }
    }

    /// The window isn't made until it's first opened, so it can't hear which
    /// page was asked for.
    @Test
    func settingsOpensOnThePageAskedForBeforeItExisted() async throws {
        let model = AppModel()
        let general = try await picture(of: model)
        model.pendingSettingsTarget = "permissions"
        let asked = try await picture(of: model)
        #expect(model.pendingSettingsTarget == nil)
        let told = try await picture(of: model, telling: "permissions")
        let changed = { (a: [UInt8], b: [UInt8]) in zip(a, b).count { abs(Int($0) - Int($1)) > 24 } }
        #expect(changed(general, told) > 1_000)
        #expect(changed(asked, told) < changed(general, told) / 5)
    }

    private func picture(of model: AppModel, telling target: String? = nil) async throws -> [UInt8] {
        let size = SettingsView.idealSize
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: SettingsView(model: model))
        window.contentView = view
        window.setContentSize(size)
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        if let target { NotificationCenter.default.post(name: .notchTuneSelectSettingsTab, object: target) }
        try await Task.sleep(for: .milliseconds(900))
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try #require(rep.bitmapData)
        return stride(from: 0, to: rep.bytesPerRow * rep.pixelsHigh, by: 16).map { data[$0 + 1] }
    }

    /// With a `query`, the search's results; else each target's page.
    private func render(
        model: AppModel, query: String = "", size: CGSize, prefix: String, targets: [String]
    ) async throws {
        let controller = NSHostingController(rootView: SettingsView(model: model, query: query))
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(size)
        defer { window.close() }

        let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_SETTINGS_RENDER_DIR"]
        for target in targets {
            if query.isEmpty { NotificationCenter.default.post(name: .notchTuneSelectSettingsTab, object: target) }
            try? await Task.sleep(for: .milliseconds(700))
            let view = controller.view
            view.layoutSubtreeIfNeeded()
            let bounds = view.bounds
            #expect(bounds.width >= SettingsView.minimumSize.width - 0.5)
            guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
                Issue.record("no bitmap for \(target)")
                continue
            }
            view.cacheDisplay(in: bounds, to: rep)
            if let directory, let png = rep.representation(using: .png, properties: [:]) {
                let name = target.replacingOccurrences(of: "#", with: "-")
                try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("settings-\(prefix)\(name).png"))
            }
        }
    }
}
