import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Draws everything these features show, offscreen.
@MainActor
struct WindowRenderTests {
    private func settings(_ view: some View, _ name: String) throws {
        let size = try renderToolView(VStack(alignment: .leading, spacing: 0) { view }, name: "window-\(name)", width: 560)
        #expect(size.height > 40)
    }

    @Test
    func settingsViews() async throws {
        try await withFakeDesktop { desktop, context in
            let hub = desktop.hub()
            @MainActor func box<Options: WindowOptionSet>(_ feature: ToolFeatureID, _ change: (inout Options) -> Void) -> OptionBox<Options> {
                let box = OptionBox<Options>(feature) { context.defaults }
                box.load()
                change(&box.value)
                return box
            }

            let layout = WindowLayoutModule(context: context, hub: hub, preview: FakeSnapPreview(), picker: FakePicker())
            layout.options.load()
            layout.useSuggestedShortcuts()
            try settings(WindowLayoutSettings(module: layout, options: layout.options), "settings-layout")
            layout.options.value.gesture = true
            layout.options.value.gaps.inner = 8
            try settings(
                WindowLayoutSettings(module: layout, options: layout.options, systemAlsoSnaps: true, showsShortcuts: true),
                "settings-layout-open"
            )

            let switcher = AppSwitcherModule(context: context, hub: hub, presenter: FakeSwitcherPanel(), system: FakeSystemShortcuts().shortcuts)
            #expect(switcher.settingsView != nil)
            try settings(AppSwitcherSettings(module: switcher, options: switcher.options), "settings-switcher")
            try settings(DockPreviewSettings(options: box(.dockPreview) { _ in }), "settings-dock-preview")
            try settings(DockClicksSettings(options: box(.dockClicks) { _ in }), "settings-dock-clicks")
            try settings(MaximizeSettings(options: box(.maximizeWindows) { _ in }), "settings-maximize")
            try settings(QuitOnCloseSettings(options: box(.quitOnClose) { $0.apps = ["com.apple.Preview", "com.apple.TextEdit"] }), "settings-quit-on-close")
            try settings(QuitProtectionSettings(options: box(.quitProtection) { _ in }), "settings-quit-protection")
            try settings(FocusFollowsMouseSettings(options: box(.focusFollowsMouse) { _ in }), "settings-focus")
        }
    }

    private func sampleWindows() -> [AppWindow] {
        let apps = [
            RunningApp(pid: 20, bundleID: "com.apple.Safari", name: "Safari", bundlePath: "/Applications/Safari.app"),
            RunningApp(pid: 21, bundleID: "com.apple.Notes", name: "Notes", bundlePath: "/System/Applications/Notes.app"),
            RunningApp(pid: 22, bundleID: "com.apple.mail", name: "Mail", bundlePath: "/System/Applications/Mail.app"),
            RunningApp(pid: 23, bundleID: "com.apple.iCal", name: "Calendar", isHidden: true, bundlePath: "/System/Applications/Calendar.app"),
        ]
        let list: [(Int, String)] = [
            (0, "Train times to Montréal and back"), (1, "Shopping"), (2, "Inbox"), (0, "A long page title that will not fit on one line"),
            (1, "Recipes"), (2, "Re: Saturday"), (3, "December"),
        ]
        return list.enumerated().map { index, entry in
            AppWindow(
                app: apps[entry.0], handle: WindowHandle(pid: apps[entry.0].pid, id: CGWindowID(index + 1)), title: entry.1,
                frame: CGRect(x: 0, y: 0, width: 960, height: 600), isMinimized: index == 4, isElsewhere: index == 5
            )
        }
    }

    private func pictures(_ windows: [AppWindow], leavingOut: Set<CGWindowID> = []) async -> WindowThumbnails {
        let desktop = FakeDesktop()
        desktop.canCapture = true
        let thumbnails = WindowThumbnails(system: desktop.system())
        let task = thumbnails.keepFresh(windows.filter { !leavingOut.contains($0.windowID ?? 0) }, maxPixels: 500)
        let wanted = windows.filter { !$0.isMinimized && !$0.isHidden && !leavingOut.contains($0.windowID ?? 0) }.count
        await eventually { thumbnails.images.count == wanted }
        task?.cancel()
        return thumbnails
    }

    /// On something other than black, since these panels float over windows.
    private func onDesktop(_ view: some View) -> some View {
        view.padding(28).frame(maxWidth: .infinity)
            .background(LinearGradient(colors: [Color(white: 0.45), Color(white: 0.25)], startPoint: .top, endPoint: .bottom))
    }

    @Test
    func switcherPanels() async throws {
        let windows = sampleWindows(), area = CGSize(width: 1440, height: 860)
        let thumbnails = await pictures(windows)
        func render(_ look: SwitcherLook, _ size: PreviewSize, _ thumbnails: WindowThumbnails?, _ name: String, query: String? = nil) throws {
            var session = SwitcherSession(windows, current: 20, steps: 1)
            if let query {
                session.startSearch()
                session.type(query)
            }
            let layout = SwitcherLayout(look: look, size: size, count: windows.count, on: area)
            let model = SwitcherModel(session: session, layout: layout, thumbnails: thumbnails)
            try renderToolView(onDesktop(SwitcherView(model: model)), name: "window-switcher-\(name)", width: layout.size.width + 60)
        }
        try render(.pictures, .medium, thumbnails, "pictures")
        try render(.pictures, .small, nil, "icons")
        try render(.list, .medium, nil, "list")
        try render(.pictures, .medium, thumbnails, "search", query: "re")
        try render(.list, .medium, nil, "nothing", query: "zzz")
    }

    @Test
    func dockPreviewPanels() async throws {
        let windows = Array(sampleWindows().filter { $0.app.pid == 21 || $0.app.pid == 20 })
        let thumbnails = await pictures(windows)
        func render(_ shows: Bool, _ name: String, width: CGFloat) throws {
            let model = DockPreviewModel(
                app: windows[0].app, edge: .bottom, size: .medium, showsPictures: shows, windows: windows, thumbnails: thumbnails
            )
            model.hovered = windows[1].id
            try renderToolView(onDesktop(DockPreviewView(model: model)), name: "window-dock-\(name)", width: width)
        }
        try render(true, "pictures", width: 1040)
        try render(false, "list", width: 400)
    }

    @Test
    func smallPanels() throws {
        try renderToolView(onDesktop(LayoutPickerView(
            appName: "Safari", icon: NSWorkspace.shared.icon(forFile: "/Applications/Safari.app"), hasDisplays: true, canRestore: true
        ) { _ in }), name: "window-layout-picker", width: 460)
        try renderToolView(onDesktop(SnapPreviewView().frame(width: 300, height: 200)), name: "window-snap-preview", width: 400)
        var twice = QuitGuardRule(isOn: true)
        twice.method = .doublePress
        try renderToolView(onDesktop(VStack(spacing: 20) {
            QuitPromptView(prompt: QuitPrompt(key: .quit, rule: QuitGuardRule(isOn: true), appName: "Safari", startedAt: Date()), progress: 0.6)
            QuitPromptView(prompt: QuitPrompt(key: .close, rule: twice, appName: "Safari", startedAt: Date()), progress: 0.3)
        }), name: "window-quit-prompt", width: 400)
    }
}
