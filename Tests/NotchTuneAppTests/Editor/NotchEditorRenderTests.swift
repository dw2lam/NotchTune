import SwiftUI
import Testing
@testable import NotchTuneApp

/// Every page of the editor in the whole open panel, drawn offscreen at the
/// size the controller gives it: nothing scrolls that needn't, nothing is
/// cut off. `NOTCHTUNE_PANEL_RENDER_DIR` writes the pictures.
@MainActor
@Suite(.serialized)
struct NotchEditorRenderTests {
    private func withModel(on tab: IslandTab, _ body: (AppModel) async throws -> Void) async throws {
        let (model, _) = NotchLibraryTests.model(on: tab)
        // Liquid Glass can't be drawn offscreen.
        let glass = model.glassSettings
        model.glassSettings.isEnabled = false
        defer {
            model.glassSettings = glass
            model.notchStatus = .closed
        }
        model.systemMetrics = SystemPanelRenderTests.siteSampler()
        for id in [ToolFeatureID.timers, .keepAwake, .notes, .fileShelf, .agentUsage, .volumeMixer] {
            model.tools.store.setEnabled(id, true)
        }
        try await body(model)
    }

    @Test(arguments: [IslandTab.system, .tools, .shelf, .music, .agents, .mirror])
    func everyTabsCards(tab: IslandTab) async throws {
        try await withModel(on: tab) { model in
            let panel = try await PanelFitTests().open(model, on: tab, name: "edit-\(tab.rawValue)", steps: [
                { model.beginEditingNotch() },
            ])
            // While it's edited a tab gets up to 670 points, if the display
            // has them: a shorter one may hide what it's short of.
            let room = try #require(NSScreen.screens.first).visibleFrame.height - 120
            #expect(panel.hidden <= 0.5 + max(0, 670 - room), "\(panel.hidden) of \(panel.size.height)")
        }
    }

    @Test(arguments: VitalsWidget.allCases)
    func everyWidgetsOptions(widget: VitalsWidget) async throws {
        try await withModel(on: .system) { model in
            let panel = try await PanelFitTests().open(model, on: .system, name: "tune-\(widget.rawValue)", steps: [
                { model.beginEditingNotch() },
                { model.overlay.editorPage = .tune(widget) },
            ])
            #expect(panel.hidden <= 0.5 && !panel.showsScrollBar)
        }
    }

    /// On a Mac without fans or a battery those two have nothing to set, so
    /// the panel is shorter by their rows.
    @Test
    func aWidgetThisMacHasNothingForOffersNoOptions() async throws {
        try await withModel(on: .system) { model in
            func height(_ widget: VitalsWidget) async throws -> CGFloat {
                try await PanelFitTests().open(model, on: .system, name: "bare-\(widget.rawValue)", steps: [
                    { model.beginEditingNotch() }, { model.overlay.editorPage = .tune(widget) },
                ]).size.height
            }
            let fans = try await height(.fans), battery = try await height(.battery), memory = try await height(.memory)
            let sampler = model.systemMetrics
            #expect(sampler.thermal?.fans.isEmpty == true && sampler.battery == nil, "what the pictures' Mac has")
            #expect(fans < memory && battery < memory, "\(fans), \(battery), \(memory)")
        }
    }

    @Test
    func theLibrary() async throws {
        try await withModel(on: .system) { model in
            for (name, query) in [("vitals", ""), ("search", "clip"), ("none", "zzzz")] {
                _ = try await PanelFitTests().open(model, on: .system, name: "library-\(name)", steps: [{
                    model.openNotchLibrary()
                    model.overlay.library?.query = query
                }])
            }
        }
    }

    /// Someone who has Rectangle and Amphetamine, before and after a switch.
    @Test
    func theLibraryOffersToTakeOver() async throws {
        for (name, query, switches) in [("offer", "window layout", false), ("switched", "window layout", true), ("beyond", "keep awake", false)] {
            try await withModel(on: .tools) { model in
                let takeover = model.tools.takeover
                takeover.system = Takeover.System(
                    isInstalled: { ["com.knollsoft.Rectangle", "com.if.Amphetamine"].contains($0) },
                    isRunning: { $0 == "com.if.Amphetamine" },
                    quit: { _ in }, open: { _ in }, openURL: { _ in }, didReturn: { _ in SystemSignalToken {} }, patience: .zero
                )
                model.tools.permissions.requester = PermissionCenter.Requester(
                    control: { _, _ in }, screenRecording: {}, inputMonitoring: {}, open: { _ in }
                )
                takeover.refresh()
                if switches { await takeover.takeOver(.windowLayout) }
                _ = try await PanelFitTests().open(model, on: .tools, name: "library-\(name)", steps: [{
                    model.openNotchLibrary()
                    model.overlay.library?.query = query
                }])
            }
        }
    }

    /// The wheel by itself: the offscreen window above draws no 3D.
    @Test
    func theWheel() async throws {
        try await withModel(on: .system) { model in
            let library = NotchLibrary(model: model)
            for (name, page, steps, drag) in [
                ("vitals", SettingsTab.vitals, 3, 0.0), ("rolling", .vitals, 3, 62), ("shelf", .shelf, 3, 0),
                ("tools", .tools, 4, 0), ("windows", .windows, 2, 0), ("first", .agents, 0, 0),
            ] {
                // Drawing it reads Reduce Motion again.
                library.wheel.skipsMotion = true
                library.roll(to: page)
                library.wheel.step(by: steps)
                if drag > 0 { library.wheel.drag(by: drag) }
                let wheel = DrumWheel(wheel: library.wheel, ids: library.items, cardSize: NotchLibraryView.cardSize) { item in
                    NotchLibraryCard(
                        model: model, item: item, title: item.title(model.lang),
                        isOn: library.isOn(item), isMatch: true, flashes: 0
                    )
                }
                let renderer = ImageRenderer(content: wheel.frame(width: 620).padding(.vertical, 20)
                    .background(Color(white: 0.035)).environment(\.colorScheme, .dark))
                renderer.scale = 2
                let image = try #require(renderer.nsImage)
                #expect(image.size.height == NotchLibraryView.cardSize.height + 40)
                if let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_PANEL_RENDER_DIR"],
                   let png = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("wheel-\(name).png"))
                }
            }
        }
    }
}
