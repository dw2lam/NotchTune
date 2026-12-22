import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp
import NotchTuneCore

/// The website's pictures of tabs that show something about this Mac: the
/// real panel, opened off screen, over made-up data. Run with
/// `NOTCHTUNE_SITE_RENDER_DIR=<folder> NOTCHTUNE_HARNESS_SHOWCASE=1
/// swift test --filter SiteCaptureTests`. (The rest come from the harness;
/// see `docs/quality.md`.)
@MainActor
@Suite(.serialized, .enabled(if: SiteCapture.folder != nil))
struct SiteCaptureTests {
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
            let downloads = DownloadsModule(context: rig.context, feed: .init(subscribe: { _, _ in nil }, unsubscribe: { _ in }))
            history.start()
            files.start()
            await history.waitUntilLoaded()
            await files.waitUntilLoaded()
            @MainActor func copied(_ kind: ClipboardEntry.Kind, _ text: String?, _ age: TimeInterval, _ source: String?, paths: [String] = []) {
                history.add(.init(entry: ClipboardEntry(
                    kind: kind, text: text, paths: paths, byteCount: 10, copiedAt: Date(timeIntervalSinceNow: -age), source: source
                )))
            }
            copied(.text, "npm run build -- --watch", 7200, "com.apple.Terminal")
            copied(.color, "#5E8BFF", 2400, "com.apple.TextEdit")
            copied(.link, "https://developer.apple.com/documentation/swiftui", 660, "com.apple.Safari")
            copied(.text, "Thanks for the notes!\nI’ll have a new version for you by Thursday,\nwith the changes we talked about.", 20, "com.apple.mail")
            files.add(urls: [try rig.file("Contract.pdf"), try rig.file("Photo.png"), try rig.file("Notes.md")])
            files.add(urls: [try rig.file("Launch plan.key")])
            files.add([.link("https://www.example.com/article")])
            files.add([.text("Pick up the parcel before six, and ask about the second one.")])
            downloads.start()
            let folder = rig.folder.appendingPathComponent("Downloads", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            downloads.follow(folder)
            @MainActor func item(_ name: String, _ bytes: Int64, _ total: Int64?, _ age: TimeInterval) -> DownloadItem {
                DownloadItem(url: URL(fileURLWithPath: "/tmp/Downloads/\(name)"), name: name, bytes: bytes, totalBytes: total,
                             date: Date(timeIntervalSinceNow: -age), fileNumber: 0)
            }
            let done = [item("invoice-december.pdf", 184_000, nil, 700)]
            for id in [ToolFeatureID.clipboardHistory, .fileShelf, .downloads] { rig.context.store.setEnabled(id, true) }
            try await capture("shelf", tab: .shelf, [history, files, downloads], rig.defaults) { _ in
                downloads.apply(.init(active: [item("footage.zip", 1_200_000_000, 1_900_000_000, 2)], finished: done), now: Date(timeIntervalSinceNow: -2))
                downloads.apply(.init(active: [item("footage.zip", 1_240_000_000, 1_900_000_000, 0)], finished: done), now: Date())
            }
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
            try await capture("usage", tab: .agents, [Shown(.agentUsage, AgentUsageCard(usage: usage, isLive: false))], defaults, sessions: 2)
        }
    }

    @Test func vitals() async throws {
        try await withScratchDefaults { defaults in
            try await capture("vitals", tab: .system, [], defaults) { model in
                model.systemMetrics = SystemPanelRenderTests.siteSampler()
            }
        }
    }

    /// The fakes' clock starts at midnight here.
    private static let untilMorning: TimeInterval = 9 * 3600 + 32 * 60

    // MARK: -

    private func capture(
        _ name: String, tab: IslandTab, _ modules: [any ToolModule], _ defaults: UserDefaults, sessions: Int = 4,
        onceOpen: (AppModel) -> Void = { _ in }
    ) async throws {
        let model = AppModel()
        let glass = model.glassSettings
        defer { model.glassSettings = glass }
        // Drawing a view to a picture can't draw Liquid Glass.
        model.glassSettings.isEnabled = false
        model.disablesOverlayEventMonitoringDuringHarness = true
        model.ignoresPointerExitDuringHarness = true
        model.islandTabOrder = IslandTab.allCases
        model.tools = ToolHost(defaults: defaults, permissions: PermissionCenter(probe: PermissionProbe(status: { _ in .allowed }, notifications: { .allowed }))) { _ in modules }
        for module in modules { model.tools.store.setEnabled(module.id, true) }
        model.loadDebugSnapshot(IslandDebugScenario.sessionList.snapshot(), presentOverlay: true)
        model.state = SessionState(sessions: Array(model.state.sessions.prefix(sessions)))
        model.islandActiveTab = tab
        await settle(seconds: 2)
        // Over whatever the tab found when it opened.
        onceOpen(model)
        await settle(seconds: 1)
        let panel = try #require(NSApp.windows.first { $0 is NSPanel && $0.isVisible && $0.frame.width > 500 })
        defer { panel.orderOut(nil) }
        let view = try #require(panel.contentView)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let folder = try #require(SiteCapture.folder)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name).png"))
    }
}

enum SiteCapture {
    static let folder = ProcessInfo.processInfo.environment["NOTCHTUNE_SITE_RENDER_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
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
