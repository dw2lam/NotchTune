import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp
import NotchTuneCore

/// The website's pictures: the real panel, opened off screen, over made-up
/// data, so nothing of the Mac taking them shows. Run with
/// `NOTCHTUNE_SITE_RENDER_DIR=<folder> NOTCHTUNE_HARNESS_SCENARIO=sessionList
/// NOTCHTUNE_HARNESS_SHOWCASE=1 swift test --filter SiteCaptureTests`, plus
/// `NOTCHTUNE_HARNESS_MUSIC_STATE=playing`, `_MUSIC_ART` and `_MIRROR_STILL`
/// for the pictures shown inside.
@MainActor
@Suite(.serialized, .enabled(if: SiteCapture.folder != nil))
struct SiteCaptureTests {
    private let timeZone = NSTimeZone.default

    func tomorrow(_ hour: Int) -> Date {
        let day = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        return Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
    }

    /// Moves this process to where it's now this time of day, so the meeting
    /// agrees with the clock in the site's menu bar.
    private func moveClock(to hour: Int, _ minute: Int) {
        let utc = Int(Date().timeIntervalSince1970) % 86_400
        var offset = (hour * 60 + minute) * 60 - utc / 60 * 60
        if offset > 12 * 3600 { offset -= 86_400 } else if offset < -12 * 3600 { offset += 86_400 }
        NSTimeZone.default = TimeZone(secondsFromGMT: offset) ?? timeZone
    }

    @Test func tools() async throws {
        try await withScratchDefaults { defaults in
            let timers = TimersTests.Rig(defaults)
            timers.clock.advance(Self.untilMorning)
            timers.store.startCountdown(9 * 60, label: "Pasta")
            timers.store.startFocus()
            timers.clock.advance(100)
            let awake = KeepAwakeTests.Rig(defaults)
            awake.clock.advance(Self.untilMorning)
            awake.controller.start(minutes: 120)
            let toggles = QuickTogglesTests.Rig(defaults)
            toggles.isDark = true
            toggles.store.refresh()
            let modules: [any ToolModule] = [
                Shown(.timers, TimersCard(store: timers.store, isLive: false)),
                Shown(.keepAwake, KeepAwakeCard(controller: awake.controller, isLive: false)),
                Shown(.quickToggles, QuickTogglesCard(store: toggles.store, isLive: false)),
                Shown(.screenshot, tiles: [("Screenshot", "camera.viewfinder")]),
                Shown(.screenRecording, tiles: [("Record", "record.circle")]),
                Shown(.textRecognition, tiles: [("Copy Text", "text.viewfinder")]),
                Shown(.colorPicker, tiles: [("Pick Color", "eyedropper")]),
                Shown(.windowLayout, tiles: [("Windows", "rectangle.split.2x1")]),
                Shown(.mediaTools, tiles: [("Convert", "photo.stack")]),
            ]
            try await capture("tools", tab: .tools, modules, defaults)
        }
    }

    @Test func shelf() async throws {
        try await withShelfRig { rig in
            let history = ClipboardHistoryModule(context: rig.context, services: rig.services)
            let files = FileShelfModule(context: rig.context, services: rig.services, thumbnailer: { _ in nil }, discard: { _ in })
            let notes = NotesModule(context: rig.context, services: rig.services, alerts: NoteAlerts(schedule: { _ in }, cancel: { _ in }))
            notes.start()
            await notes.waitUntilLoaded()
            notes.add("Checkout feels fast now. Try lazy images next.", now: Date(timeIntervalSinceNow: -2400))
            notes.add("Check the staging deploy before standup", isReminder: true, at: tomorrow(10))
            history.start()
            files.start()
            await history.waitUntilLoaded()
            await files.waitUntilLoaded()
            @MainActor func copied(_ kind: ClipboardEntry.Kind, _ text: String?, _ age: TimeInterval, _ source: String?, paths: [String] = []) {
                history.add(.init(entry: ClipboardEntry(
                    kind: kind, text: text, paths: paths, byteCount: 10, copiedAt: Date(timeIntervalSinceNow: -age), source: source
                )))
            }
            copied(.color, "#5E8BFF", 2400, "com.apple.TextEdit")
            copied(.link, "https://developer.apple.com/documentation/swiftui", 660, "com.apple.Safari")
            copied(.text, "Thanks for the notes!\nI’ll have a new version for you by Thursday,\nwith the changes we talked about.", 20, "com.apple.mail")
            files.add(urls: [try rig.file("Contract.pdf"), try rig.file("Photo.png"), try rig.file("Notes.md")])
            files.add(urls: [try rig.file("Launch plan.key")])
            files.add([.link("https://www.example.com/article")])
            for id in [ToolFeatureID.notes, .clipboardHistory, .fileShelf] { rig.context.store.setEnabled(id, true) }
            try await capture("shelf", tab: .shelf, [notes, history, files], rig.defaults)
        }
    }

    @Test func usage() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let now = Date()
        var lines: [String: [String]] = [:], codex = [Lines.codexMeta("t", folder: "/w/web", at: now)]
        let projects = ["api", "web", "docs", "design-system"]
        for index in 0..<240 {
            let date = max(Calendar.current.startOfDay(for: now), now.addingTimeInterval(-Double(index % 11) * 3000))
            let project = projects[(index * index) % projects.count]
            lines[project, default: []].append(Lines.claude(
                "m\(index)", at: date, model: ["claude-opus-5-6", "claude-opus-5-6", "claude-sonnet-5-6"][index % 3], input: 900,
                output: 800 + index * 3, cacheRead: 40_000 + index * 60, cacheWrite: 2000, folder: "/w/\(project)"
            ))
            if index % 5 == 0 { codex.append(Lines.codexRecord("r\(index)", model: "gpt-6.2-sol", input: 60_000, cached: 50_000, output: 900, at: date)) }
        }
        for (project, lines) in lines { try home.write(".claude/projects/\(project)/s.jsonl", lines) }
        try home.write(".codex/sessions/a.jsonl", codex)
        let readings = UsageLimitReadings(
            claude: ClaudeUsageSnapshot(
                fiveHour: ClaudeUsageWindow(usedPercentage: 42, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60)),
                sevenDay: ClaudeUsageWindow(usedPercentage: 63, resetsAt: now.addingTimeInterval(3 * 86_400 + 4 * 3600)), cachedAt: now
            ),
            codex: CodexUsageSnapshot(sourceFilePath: "", capturedAt: now, planType: "plus", windows: [
                CodexUsageWindow(key: "primary", label: "5h", usedPercentage: 12, leftPercentage: 88, windowMinutes: 300, resetsAt: now.addingTimeInterval(4 * 3600)),
                CodexUsageWindow(key: "secondary", label: "7d", usedPercentage: 31, leftPercentage: 69, windowMinutes: 10080, resetsAt: now.addingTimeInterval(5 * 86_400)),
            ])
        )
        try await withScratchDefaults { defaults in
            let usage = AgentUsageModel(defaults: defaults, home: home.url, cacheURL: nil, readings: { readings })
            usage.start()
            defer { usage.stop() }
            usage.refresh()
            await usage.finishRefresh()
            usage.isExpanded = true
            try card(AgentUsageCard(usage: usage, isLive: false), "agentUsage")
            try await capture("usage", tab: .agents, [Shown(.agentUsage, AgentUsageCard(usage: usage, isLive: false))], defaults, sessions: 2)
        }
    }

    @Test func vitals() async throws {
        try await withScratchDefaults { defaults in
            // Once open, so the reading a panel takes as it opens isn't what's shown.
            try await capture("vitals", tab: .system, [], defaults, onceOpen: { model in
                model.systemMetrics = SystemPanelRenderTests.siteSampler()
                let sampler = model.systemMetrics
                model.fans.loadForPreview(helperState: .ready, reading: sampler.thermal, targets: [0: 2900, 1: 3130])
            })
        }
    }

    @Test func music() async throws {
        let track = MusicToolsTrack(title: "Still Water", artist: "Juniper Coast", album: "Night Swims", duration: 236, player: .appleMusic)
        // Made up, like the track.
        let lines = [
            (68, "Leave the porch light burning low"), (74, "I know the way by heart"),
            (80, "Still water, hold the moon for me"), (87, "I'm nearly at the shore"), (94, "Still water, hold it steady now"),
        ].map { "[\(String(format: "%02d:%02d", $0.0 / 60, $0.0 % 60)).00] \($0.1)" }.joined(separator: "\n")
        try await withScratchDefaults { defaults in
            let player = FakeMusicToolsPlayer(track: track)
            player.actualPosition = 81
            player.position = 81
            player.artworkColor = NSColor(srgbRed: 0.42, green: 0.55, blue: 0.62, alpha: 1)
            let folder = scratchMusicToolsFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let answer = LyricsCatalogTests.answer(title: track.title, artist: track.artist, album: track.album, duration: 236, synced: lines)
            let context = musicToolsContext(defaults)
            let lyrics = LyricsModule(
                context: context, player: player, finder: FakeLyricsServer([FakeLyricsServer.found(answer)]).finder(folder: folder),
                clock: FakeMusicToolsClock().clock, screen: isolatedMusicToolsScreen()
            )
            lyrics.options.showsClosedLine = true
            player.showsClosedPill = true
            lyrics.start()
            let equalizer = EqualizerModule(context: context, player: player, screen: isolatedMusicToolsScreen())
            lyrics.setTabShowing(true)
            await musicToolsSettle()
            await lyrics.search?.value
            await musicToolsSettle()
            try card(LyricsSection(module: lyrics, isLive: true), "lyrics")
            lyrics.setTabShowing(false)
            let pose = (0..<48).map { index -> Float in
                let place = Double(index)
                let wave = 0.55 + 0.45 * sin(place * 1.7)
                let falloff = 1 - 0.6 * place / 48
                return Float(max(0.06, wave * falloff))
            }
            let bars = EqualizerBars(module: equalizer, isActive: false, count: 48, color: equalizer.barColor, pose: pose)
                .frame(height: EqualizerSection.height)
            try await capture("music", tab: .music, [lyrics, Shown(.equalizer, ToolCard { bars })] + Self.otherTabs, defaults, closed: "pill-lyrics", closedSessions: 0)
            lyrics.stop()
        }
    }

    /// Agents, Mirror and a meeting: what the harness makes up.
    @Test func everyday() async throws {
        try await withScratchDefaults { defaults in
            try await capture("agents", tab: .agents, Self.otherTabs, defaults)
            try await capture("mirror", tab: .mirror, Self.otherTabs, defaults)
            setenv("NOTCHTUNE_HARNESS_CALENDAR_EVENT", "Design review|4|https://meet.google.com/abc-defg-hij", 1)
            defer { unsetenv("NOTCHTUNE_HARNESS_CALENDAR_EVENT") }
            moveClock(to: 9, 41)
            defer { NSTimeZone.default = timeZone }
            // The closed notch first, so both show the same times.
            try await capture("meeting", tab: .agents, Self.otherTabs, defaults, closed: "pill-meeting") { $0.calendar.start() }
        }
    }

    @Test func settings() async throws {
        let model = AppModel()
        let hosting = NSHostingView(rootView: SettingsView(model: model))
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 960, height: 690),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        window.setContentSize(NSSize(width: 960, height: 690))
        await settle(seconds: 1)
        NotificationCenter.default.post(name: .notchTuneSelectSettingsTab, object: "appearance")
        await settle(seconds: 1)
        try save(hosting, "settings")
    }

    /// The two launchers that open away from the notch.
    @Test func launchers() async throws {
        try await withLaunchDefaults { defaults in
            let bar = CommandBarSessionTests.Bar(defaults)
            bar.index(["Calendar", "Calculator", "Contacts", "Notes", "Mail"])
            bar.files = [FoundFile(path: NSHomeDirectory() + "/Documents/Cabin plans.pdf", type: "com.adobe.pdf")]
            for source in [CommandBarSource.notch, .macSettings, .emoji] { bar.options.set(source, on: false) }
            bar.session.begin()
            await bar.type("ca")
            try still(CommandBarView(session: bar.session).frame(width: CommandBarLayout.width, height: bar.session.contentHeight), "command-bar")

            let resolver = LaunchTargetResolver()
            let slices = [
                LaunchTarget(kind: .app, value: "/System/Applications/Notes.app"), LaunchTarget(kind: .media, value: "playPause"),
                LaunchTarget(kind: .file, value: "/Applications"), LaunchTarget(kind: .url, value: "example.com"),
                LaunchTarget(kind: .app, value: "/System/Applications/Calendar.app"), LaunchTarget(kind: .app, value: "/System/Applications/Mail.app"),
                LaunchTarget(kind: .media, value: "next"), LaunchTarget(kind: .app, value: "/System/Applications/Music.app"),
            ].map { RadialSlice(id: UUID(), title: resolver.title($0) ?? "", icon: resolver.icon($0), target: $0) }
            try still(RadialWheel(slices: slices, tint: .blue, highlighted: 1, title: "Main", isStill: true)
                .frame(width: RadialLayout.panelSize, height: RadialLayout.panelSize), "radial-menu")
        }
    }

    /// What the update films show: DotStudio's tab with one style on the
    /// desktop, then another, then that one paused, and Tools with a timer.
    /// Needs the real DotStudio, as `theRealOneUnderstandsAllOfIt` does, and
    /// two of its styles by name in NOTCHTUNE_FILM_STYLES ("Golden Hour,Meadow").
    @Test(.enabled(if: SiteCapture.filmStyles.count == 2)) func films() async throws {
        let keys = ["island.tabOrder", "island.hiddenTabs.v2", "island.addedTabs"], saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) } }
        var system = DotStudioLink.System()
        system.installed = { .init(url: URL(fileURLWithPath: "/System/Applications/Clock.app"), remote: 1) }
        system.isRunning = { true }
        system.cameOrWent = { _ in SystemSignalToken {} }
        system.socket = try #require(ProcessInfo.processInfo.environment["NOTCHTUNE_DOTSTUDIO_SOCKET"])
        let link = DotStudioLink(system: system)
        defer { link.stop() }
        func wait(until done: () -> Bool) async throws {
            let end = ContinuousClock.now + .seconds(30)
            while !done(), .now < end { try await Task.sleep(for: .milliseconds(20)) }
            try #require(done())
        }
        link.start(isOn: true)
        try await wait { link.phase == .connected }
        let styles = try #require(link.state).styles
        let shown = try SiteCapture.filmStyles.map { name in try #require(styles.first { $0.name == name }).id }
        for style in styles { link.stills.show(style.id) }
        try await wait { styles.allSatisfy { link.stills.still($0.id).large != nil } }
        func play(_ index: Int, isPaused: Bool = false) async throws {
            link.send(.setWallpaper(shown[index]))
            try await wait { link.state?.wallpaper.style == shown[index] && link.state?.wallpaper.isOn == true }
            link.send(.pauseWallpaper(isPaused))
            try await wait { link.state?.wallpaper.isPaused == isPaused }
        }
        try await play(0)
        try await withScratchDefaults { defaults in
            try await capture("film-0", tab: .dotStudio, Self.otherTabs, defaults, before: {
                $0.dotStudio = link
                $0.islandHiddenTabs = [.mirror, .gadgets, .agents]
            }, next: [("film-1", { try await play(1) }), ("film-1-paused", { try await play(1, isPaused: true) })])
            try await capture("film-tools", tab: .tools, [Shown(.timers, Color.clear.frame(height: 116))], defaults, before: {
                $0.dotStudio = link
                $0.islandHiddenTabs = [.mirror, .gadgets, .agents]
            })
        }
    }

    /// Enough to give Tools and Shelf their place in the tab bar.
    private static var otherTabs: [any ToolModule] { [Shown(.timers, tiles: []), Shown(.clipboardHistory, tiles: [])] }

    /// The fakes' clock starts at midnight here.
    private static let untilMorning: TimeInterval = 9 * 3600 + 32 * 60

    // MARK: -

    private func capture(
        _ name: String, tab: IslandTab, _ modules: [any ToolModule], _ defaults: UserDefaults, sessions: Int = 4,
        closed: String? = nil, closedSessions: Int? = nil, before: (AppModel) -> Void = { _ in }, onceOpen: (AppModel) -> Void = { _ in },
        next: [(name: String, change: () async throws -> Void)] = []
    ) async throws {
        let model = AppModel()
        let glass = model.glassSettings, usage = model.islandUsageDisplay
        defer {
            model.glassSettings = glass
            model.islandUsageDisplay = usage
        }
        // Its own card shows the limits; the header doesn't repeat them.
        model.islandUsageDisplay = name == "usage" || name.hasPrefix("film") ? .hidden : .compact
        // Drawing a view to a picture can't draw Liquid Glass.
        model.glassSettings.isEnabled = false
        model.disablesOverlayEventMonitoringDuringHarness = true
        model.ignoresPointerExitDuringHarness = true
        model.islandTabOrder = IslandTab.allCases
        model.tools = ToolHost(defaults: defaults, permissions: PermissionCenter(probe: PermissionProbe(status: { _ in .allowed }, notifications: { .allowed }))) { _ in modules }
        for module in modules { model.tools.store.setEnabled(module.id, true) }
        model.seedHarnessSampleUsage()
        model.loadDebugSnapshot(IslandDebugScenario.sessionList.snapshot(), presentOverlay: true)
        model.state = SessionState(sessions: Array(model.state.sessions.prefix(sessions)))
        before(model)
        model.islandActiveTab = tab
        await settle(seconds: 2)
        // Over whatever the tab found when it opened.
        onceOpen(model)
        await settle(seconds: 1)
        let panel = try #require(NSApp.windows.first { $0 is NSPanel && $0.isVisible && $0.frame.width > 500 })
        defer { panel.orderOut(nil) }
        let view = try #require(panel.contentView)
        if let closed {
            let all = model.state
            if let closedSessions { model.state = SessionState(sessions: Array(all.sessions.prefix(closedSessions))) }
            model.notchClose()
            await settle(seconds: 2)
            try save(view, closed)
            model.state = all
            model.notchOpen(reason: .click)
            model.islandActiveTab = tab
            await settle(seconds: 2)
        }
        try save(view, name)
        for (name, change) in next {
            try await change()
            await settle(seconds: 1)
            try save(view, name)
        }
    }

    /// A view on its own, on nothing.
    func still(_ content: some View, _ name: String) throws {
        let hosting = NSHostingView(rootView: content.environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = hosting
        defer { window.close() }
        window.setContentSize(hosting.fittingSize)
        try save(hosting, name)
    }

    private func save(_ view: NSView, _ name: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let folder = try #require(SiteCapture.folder)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name).png"))
    }
}

enum SiteCapture {
    static let folder = ProcessInfo.processInfo.environment["NOTCHTUNE_SITE_RENDER_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    static let filmStyles = (ProcessInfo.processInfo.environment["NOTCHTUNE_FILM_STYLES"] ?? "").split(separator: ",").map(String.init)
}

/// A feature that's only its card and buttons.
@MainActor
private final class Shown: ToolModule {
    let id: ToolFeatureID
    let tiles: [ToolTile]
    private let section: AnyView?

    init(_ id: ToolFeatureID, _ section: some View) {
        self.id = id
        self.section = AnyView(section)
        tiles = []
    }

    init(_ id: ToolFeatureID, tiles: [(title: String, symbol: String)]) {
        self.id = id
        section = nil
        self.tiles = tiles.map { ToolTile(id: "\(id.rawValue).\($0.title)", feature: id, title: $0.title, symbol: $0.symbol) {} }
    }

    func start() {}
    func stop() {}
    func notchSection(isLive: Bool) -> AnyView? { section }
}
