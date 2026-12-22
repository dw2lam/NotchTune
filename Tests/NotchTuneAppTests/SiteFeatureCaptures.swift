import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// The website's list of features: each one's own screen, on made-up data.
/// Written to `NOTCHTUNE_SITE_RENDER_DIR` like the rest of the site's
/// pictures; most of the list uses what the tools' own render tests write to
/// `NOTCHTUNE_TOOLS_RENDER_DIR`, and these are the ones that needed tidier
/// data than a test does.
extension SiteCaptureTests {
    /// Something floating over windows: no backdrop, so the page's shows.
    private func panel(_ view: some View, _ name: String, width: CGFloat? = nil) throws {
        try still(view.frame(width: width).fixedSize(), "feature-\(name)")
    }

    /// A card from the notch or a tool's window.
    func card(_ view: some View, _ name: String, width: CGFloat = 588, height: CGFloat? = nil) throws {
        try still(
            view.frame(width: width, height: height).fixedSize(horizontal: false, vertical: true)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)),
            "feature-\(name)"
        )
    }

    private func icon(_ symbol: String, _ color: NSColor) -> NSImage {
        let view = RoundedRectangle(cornerRadius: 58, style: .continuous)
            .fill(LinearGradient(colors: [Color(nsColor: color).opacity(0.95), Color(nsColor: color).opacity(0.6)], startPoint: .top, endPoint: .bottom))
            .overlay(Image(systemName: symbol).font(.system(size: 118, weight: .medium)).foregroundStyle(.white))
            .padding(26).frame(width: 256, height: 256)
        return ImageRenderer(content: view).nsImage ?? NSImage()
    }

    /// Where Safari really is: /Applications has a link, whose icon wears an arrow.
    private static let safari = "/System/Cryptexes/App/System/Applications/Safari.app"

    // MARK: Windows

    @Test func windowPanels() async throws {
        let apps = [
            RunningApp(pid: 20, bundleID: "com.apple.Safari", name: "Safari", bundlePath: "/Applications/Safari.app"),
            RunningApp(pid: 21, bundleID: "com.apple.Notes", name: "Notes", bundlePath: "/System/Applications/Notes.app"),
            RunningApp(pid: 22, bundleID: "com.apple.mail", name: "Mail", bundlePath: "/System/Applications/Mail.app"),
        ]
        let list = [(0, "Train times"), (1, "Shopping"), (2, "Inbox"), (0, "Cabin photos"), (1, "Recipes"), (2, "Re: Saturday")]
        let windows = list.enumerated().map { index, entry in
            AppWindow(app: apps[entry.0], handle: WindowHandle(pid: apps[entry.0].pid, id: CGWindowID(index + 1)), title: entry.1,
                      frame: CGRect(x: 0, y: 0, width: 960, height: 600), isMinimized: false, isElsewhere: false)
        }
        let desktop = FakeDesktop()
        desktop.canCapture = true
        let thumbnails = WindowThumbnails(system: desktop.system())
        let task = thumbnails.keepFresh(windows, maxPixels: 500)
        await eventually { thumbnails.images.count == windows.count }
        task?.cancel()

        let layout = SwitcherLayout(look: .pictures, size: .medium, count: windows.count, on: CGSize(width: 900, height: 860))
        try panel(SwitcherView(model: SwitcherModel(session: SwitcherSession(windows, current: 20, steps: 1), layout: layout, thumbnails: thumbnails)),
                  "appSwitcher", width: layout.size.width)
        let dock = DockPreviewModel(app: apps[0], edge: .bottom, size: .medium, showsPictures: true,
                                    windows: windows.filter { $0.app.pid == 20 }, thumbnails: thumbnails)
        dock.hovered = dock.windows[1].id
        try panel(DockPreviewView(model: dock), "dockPreview")
        try panel(LayoutPickerView(appName: "Safari", icon: NSWorkspace.shared.icon(forFile: Self.safari), hasDisplays: true, canRestore: true) { _ in },
                  "windowLayout")
        try panel(QuitPromptView(prompt: QuitPrompt(key: .quit, rule: QuitGuardRule(isOn: true), appName: "Safari", startedAt: Date()), progress: 0.6),
                  "quitProtection")
    }

    // MARK: Notch cards

    @Test func notchCards() async throws {
        try await withShelfRig { rig in
            let notes = NotesModule(context: rig.context, services: rig.services, alerts: NoteAlerts(schedule: { _ in }, cancel: { _ in }))
            notes.start()
            await notes.waitUntilLoaded()
            let hour: TimeInterval = 3600
            notes.add("Send the invoice", isReminder: true, now: Date(timeIntervalSinceNow: -50 * hour))
            notes.setDone(notes.due[0], true)
            notes.add("Dentist", isReminder: true, at: tomorrow(9))
            notes.add("Check the staging deploy before standup", isReminder: true, at: tomorrow(10))
            notes.add("Packing list\nPassport, charger, the blue jacket", now: Date(timeIntervalSinceNow: -30 * hour))
            notes.add("Try lazy images on the product grid", now: Date(timeIntervalSinceNow: -hour))
            try card(NotesSection(module: notes, isLive: false, draft: "Water the plants", isReminder: true), "notes")
            notes.stop()
        }
        try await withLaunchDefaults { defaults in
            let module = QuickPanelTests().module(defaults, exists: { _ in true })
            module.start()
            module.store.add([
                .path("/System/Applications/Notes.app"), .path("/System/Applications/Calendar.app"), .path("/System/Applications/Music.app"),
                .path("/Applications"), LaunchTarget(kind: .url, value: "https://example.com"),
            ])
            module.store.setShowsRecents(true)
            for app in ["Maps", "Photos", "Reminders", "Mail"] { module.store.noteApp("/System/Applications/\(app).app") }
            try panel(QuickPanelFloatingView(module: module, store: module.store).frame(height: module.size.height), "quickPanel", width: module.size.width)
            module.stop()
        }
        try await QuitAppsTests().withRig { rig, _ in
            let paths = ["Safari": Self.safari, "Xcode": "/Applications/Xcode.app", "Terminal": "/System/Applications/Utilities/Terminal.app"]
            rig.apps = ["Safari", "Notes", "Xcode", "Mail", "Music", "Calendar", "TextEdit", "Preview", "Terminal"].enumerated().map { index, name in
                QuitApp(pid: Int32(index + 1), bundleID: "com.apple.\(name)", name: name, bundlePath: paths[name] ?? "/System/Applications/\(name).app")
            }
            rig.front = 1
            let apps = rig.apps
            rig.icon = { pid in apps.first { $0.pid == pid }?.bundlePath.map { NSWorkspace.shared.icon(forFile: $0) } }
            rig.store.setKept(true, "com.apple.Music")
            rig.store.appear()
            await rig.store.measure()
            try card(QuitAppsCard(store: rig.store, isLive: true), "quitApps")
            rig.store.disappear()
        }
        try await withSystemContext { context in
            let world = DisplaysModuleTests.World([DisplaysModuleTests.panel, DisplaysModuleTests.monitor])
            let module = DisplaysModuleTests().make(context, world)
            module.start()
            await module.setLive(true)
            try card(DisplaysCard(module: module, isLive: false), "displays")
            module.stop()
        }
        // The two with nothing to set show their switch.
        try withScratchDefaults { defaults in
            let ids: [ToolFeatureID] = [.spacesOrder, .pointerAcceleration]
            let host = ToolHost(defaults: defaults, permissions: PermissionCenter(probe: PermissionProbe(status: { _ in .allowed }, notifications: { .allowed }))) { _ in
                ids.map { FakeToolModule($0) }
            }
            for id in ids {
                host.store.setEnabled(id, true)
                try card(SettingsCard { ToolFeatureRow(host: host, id: id) }
                    .toggleStyle(SettingsSwitchToggleStyle()).tint(SettingsTheme.accent).foregroundStyle(SettingsTheme.paper), id.rawValue, width: 560)
            }
        }
    }

    // MARK: Tool windows

    @Test func toolWindows() async throws {
        let rig = CaptureRig()
        let media = MediaToolsModel(saved: rig.saved(.mediaTools), outlet: rig.outlet)
        media.add(try ["Harbor at dusk", "Cabin porch", "Morning ferry"].map { try MediaToolsTests().photo(rig, name: $0) })
        media.image.watermark = "© 2026"
        media.image.format = .heic
        try card(MediaToolsView(model: media), "mediaTools", width: MediaToolsView.size.width, height: MediaToolsView.size.height)

        func window(_ view: some View, _ name: String, height: CGFloat) throws { try card(view, name, width: 640, height: height) }
        func dress(_ path: String, _ symbol: String, _ color: NSColor) { NSWorkspace.shared.setIcon(icon(symbol, color), forFile: path) }

        let recording = RecordingTests().module(CaptureRig())
        recording.record(.area)
        await recording.settle()
        recording.tick()
        try panel(RecordingControls(module: recording), "screenRecording")
        recording.finish()
        await recording.settle()

        let disk = try DiskImageInstallerTests().lab {
            dress(try $0.app("volume/Sketchy.app", id: "com.maker.Sketchy", version: "3.2"), "scribble.variable", .systemPurple)
        }
        let image = DiskImageModel(services: disk.services, options: disk.options(.diskImageInstaller))
        image.receive([disk.home + "/Downloads/Tool.dmg"])
        await waitUntil("opened") { image.phase == .choosing }
        try window(DiskImageView(model: image), "diskImageInstaller", height: 230)

        let chats = try AppToolLab()
        for (name, app, days) in [("WhatsApp Image 2026-11-02.jpeg", "WhatsApp", 40.0), ("Clip from Sunday.mp4", "Telegram", 21), ("Voice note.m4a", "WhatsApp", 12),
                                  ("Lease agreement.pdf", "Signal", 9), ("Whiteboard.heic", "Slack", 1)] {
            try MessagingDownloadsTests().chatFile(chats, name, app: app, daysAgo: days, text: String(repeating: "x", count: 1_200_000))
        }
        let messages = MessagingDownloadsModel(services: chats.services, options: chats.options(.messagingDownloads))
        messages.load()
        await waitUntil("listed") { messages.files.count == 5 }
        messages.toggleKept(messages.files[4])
        try window(MessagingDownloadsView(model: messages), "messagingDownloads", height: 380)

        let lab = try AppToolLab()
        try lab.installBrew()
        lab.respond = { command in
            guard command.arguments.first == "info" else { return BrewSample.respond(command) }
            // Without the odd ones the tests are about.
            let casks = String(decoding: BrewSample.installed, as: UTF8.self).components(separatedBy: "\n").filter { !$0.contains("Renamed") }
            return AppToolOutput(status: 0, output: Data(casks.joined(separator: "\n").utf8))
        }
        dress(try lab.app("Applications/Harbor.app", id: "com.harbor.App", version: "4.12.1"), "shippingbox.fill", .systemTeal)
        dress(try lab.app("Applications/Notebook.app", id: "com.notebook.App", version: "2026.3", info: ["SUFeedURL": "https://x.example.com/appcast.xml"]), "book.closed.fill", .systemOrange)
        dress(try lab.app("Applications/Sketchy.app", id: "com.maker.Sketchy", version: "3.2"), "scribble.variable", .systemPurple)
        lab.answer = { _ in .data(Data("""
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item><sparkle:version>2026.4</sparkle:version>\
        <link>https://x.example.com/notes</link><enclosure url="https://x.example.com/2.zip"/></item></channel></rss>
        """.utf8)) }
        let updates = AppUpdatesModel(services: lab.services, options: lab.options(.appUpdates))
        updates.check()
        await waitUntil("checked") { !updates.isChecking }
        try window(AppUpdatesView(model: updates), "appUpdates", height: 250)

        for (path, size) in [("Application Support/com.maker.Sketchy/a", 21), ("Caches/com.maker.Sketchy/a", 48), ("Preferences/com.maker.Sketchy.plist", 1),
                             ("Saved Application State/com.maker.Sketchy.savedState/a", 3)] {
            try lab.file("home/Library/" + path, bytes: size * 1_000_000)
        }
        let uninstaller = UninstallerModel(services: lab.services)
        uninstaller.load()
        await waitUntil("listed") { !uninstaller.isLoading }
        uninstaller.choose(lab.applications + "/Sketchy.app")
        await waitUntil("planned") { if case .plan = uninstaller.phase { true } else { false } }
        try window(UninstallerView(model: uninstaller), "uninstaller", height: 450)

        let brew = HomebrewModel(services: lab.services, options: lab.options(.homebrew))
        brew.load()
        await waitUntil("listed") { !brew.updates.isEmpty }
        try window(HomebrewView(model: brew), "homebrew", height: 340)

        let messy = try AppToolLab()
        for (name, size) in [("com.figma.Desktop", 48), ("com.tinyspeck.slackmacgap", 31), ("com.microsoft.VSCode", 22), ("Homebrew", 60), ("pip", 9)] {
            try messy.file("home/Library/Caches/\(name)/data", bytes: size * 1_000_000)
        }
        try messy.file("home/Library/Logs/DiagnosticReports/x.ips", bytes: 3_000_000)
        try messy.file("home/Library/Developer/Xcode/DerivedData/App/x", bytes: 90_000_000)
        try messy.file("home/Downloads/Installer.dmg", bytes: 40_000_000)
        messy.now = Date().addingTimeInterval(200 * 86_400)
        let cleaner = CleanerModel(services: messy.services, options: messy.options(.cleaner))
        cleaner.developerFolder = { nil }
        cleaner.scan()
        await waitUntil("scanned") { cleaner.phase == .results }
        cleaner.expanded = [.caches]
        try window(CleanerView(model: cleaner), "cleaner", height: 560)
    }
}
