import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct QuickPanelTests {
    func module(
        _ defaults: UserDefaults, _ recorder: LaunchRecorder = LaunchRecorder(), _ shortcuts: FakeShortcuts = FakeShortcuts(),
        exists: @escaping @Sendable (String) -> Bool = { _ in true }, watch: @escaping (@escaping @MainActor (String) -> Void) -> () -> Void = { _ in {} }
    ) -> QuickPanelModule {
        QuickPanelModule(launchContext(defaults), environment: .init(
            shortcuts: shortcuts.center, system: recorder.system, watchApps: watch, exists: exists
        ))
    }

    @Test
    func pinsAreAddedMovedAndKept() async {
        await withLaunchDefaults { defaults in
            let store = QuickPanelStore(defaults: defaults)
            store.load()
            let a = LaunchTarget.path("/Applications/A.app"), b = LaunchTarget.path("/tmp/b"), c = LaunchTarget(kind: .url, value: "https://c.com")
            #expect(store.add([a, b, a]) == 2)
            #expect(store.add([a]) == 0)
            #expect(store.add([LaunchTarget(kind: .media, value: "next"), LaunchTarget(kind: .url, value: "no way")]) == 0)
            store.add([c], before: store.pins[0].id)
            #expect(store.pins.map(\.target) == [c, a, b])
            store.move(store.pins[0].id, to: store.pins[2].id)
            #expect(store.pins.map(\.target) == [a, b, c])
            store.move(store.pins[2].id, to: store.pins[0].id)
            store.move(store.pins[0].id, by: -1)
            #expect(store.pins.map(\.target) == [c, a, b])
            store.rename(store.pins[1].id, to: " Mine ")
            store.remove(store.pins[2].id)
            store.setColumns(6)
            store.setColumns(99)
            let again = QuickPanelStore(defaults: defaults)
            again.load()
            #expect(again.pins == store.pins && again.pins[1].name == "Mine" && again.columns == 6)
            defaults.set(Data("junk".utf8), forKey: "tools.quickPanel.pins")
            defaults.set("junk", forKey: "tools.quickPanel.columns")
            let fallen = QuickPanelStore(defaults: defaults)
            fallen.load()
            #expect(fallen.pins.isEmpty && fallen.columns == 5)
        }
    }

    @Test
    func droppedThingsBecomePins() async {
        #expect(LaunchTarget.url(URL(fileURLWithPath: "/Applications/A.app"))?.kind == .app)
        #expect(LaunchTarget.url(URL(fileURLWithPath: "/tmp/a.txt"))?.kind == .file)
        #expect(LaunchTarget.url(URL(string: "https://a.com/b")!) == LaunchTarget(kind: .url, value: "https://a.com/b"))
        let targets: [LaunchTarget] = await withCheckedContinuation { continuation in
            QuickPanelGrid.load([NSItemProvider(object: URL(string: "https://a.com")! as NSURL), NSItemProvider(object: "text" as NSString)]) {
                continuation.resume(returning: $0)
            }
        }
        #expect(targets.first == LaunchTarget(kind: .url, value: "https://a.com"))
    }

    @Test
    func recentsAreWatchedOnlyWhenWanted() async {
        await withLaunchDefaults { defaults in
            var watchers = 0
            var report: (@MainActor (String) -> Void)?
            let module = module(defaults, watch: { onApp in
                watchers += 1
                report = onApp
                return { watchers -= 1 }
            })
            module.start()
            #expect(watchers == 0)
            module.store.setShowsRecents(true)
            #expect(watchers == 1)
            for app in ["A", "B", "A", "C", "D", "E", "F", "G"] { report?("/Applications/\(app).app") }
            #expect(module.store.recents.count == QuickPanelStore.maxRecents && module.recent.first?.title == "G")
            module.store.add([.path("/Applications/G.app")])
            #expect(module.recent.first?.title == "F")
            module.stop()
            #expect(watchers == 0)
            let again = self.module(defaults)
            again.start()
            #expect(again.recent.first?.title == "F")
            again.store.setShowsRecents(false)
            #expect(again.recent.isEmpty && defaults.object(forKey: "tools.quickPanel.recents") == nil)
            again.stop()
        }
    }

    @Test
    func tilesRunAndMissingOnesSaySo() async {
        await withLaunchDefaults { defaults in
            let recorder = LaunchRecorder(), shortcuts = FakeShortcuts()
            let module = module(defaults, recorder, shortcuts, exists: { !$0.contains("Gone") })
            module.start()
            #expect(shortcuts.held.isEmpty, "no shortcut until one is picked")
            module.setShortcut(ToolShortcut(keyCode: 12, modifiers: [.control, .option]))
            #expect(shortcuts.held.count == 1)
            module.store.add([.path("/Applications/A.app"), .path("/Applications/Gone.app"), LaunchTarget(kind: .tile, value: "off.tile"),
                              LaunchTarget(kind: .url, value: "a.com")])
            #expect(module.pinned.map(\.isMissing) == [false, false, true, false], "there until known otherwise")
            await module.checkFiles()
            #expect(module.pinned.map(\.isMissing) == [false, true, true, false])
            #expect(module.pinned.map(\.title) == ["A", "Gone", "Turned off", "a.com"])
            module.run(module.pinned[0])
            module.run(module.pinned[3])
            module.reveal(module.pinned[0])
            #expect(recorder.log == ["open /Applications/A.app", "url https://a.com", "reveal /Applications/A.app"])
            module.stop()
            #expect(shortcuts.held.isEmpty && module.panel == nil)
        }
    }

    /// Asking a share that has gone away can take a minute.
    @Test
    func filesAreNeverLookedForWhileDrawing() async throws {
        try await withLaunchDefaults { defaults in
            let asked = Asked()
            let module = module(defaults, exists: { asked.note($0) })
            module.start()
            module.store.setShowsRecents(true)
            module.store.add([.path("/Volumes/Gone/Plan.pdf"), .path("/Volumes/Gone/Tool.app")])
            module.store.noteApp("/Volumes/Gone/Other.app")
            _ = module.pinned + module.recent
            _ = try renderToolView(
                QuickPanelFloatingView(module: module, store: module.store).frame(height: module.size.height),
                name: "quickpanel-gone", width: module.size.width)
            #expect(asked.paths.isEmpty)
            await module.checkFiles()
            #expect(asked.paths == ["/Volumes/Gone/Plan.pdf", "/Volumes/Gone/Tool.app", "/Volumes/Gone/Other.app"] && !asked.onMain)
            #expect(module.pinned.allSatisfy(\.isMissing) && module.recent.allSatisfy(\.isMissing))
            // The same answer again is no reason to draw again.
            let redraws = Redraws()
            redraws.watch { _ = module.pinned }
            await module.checkFiles()
            #expect(redraws.count == 0)
            module.stop()
        }
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var _paths: [String] = [], _onMain = false
        var paths: [String] { lock.withLock { _paths } }
        var onMain: Bool { lock.withLock { _onMain } }
        func note(_ path: String) -> Bool {
            lock.withLock { _paths.append(path); _onMain = _onMain || Thread.isMainThread }
            return false
        }
    }

    @Test
    func thePanelFitsItsScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        for pointer in [CGPoint.zero, CGPoint(x: 1440, y: 900), CGPoint(x: 700, y: 450)] {
            for pins in [0, 1, 11, 48] {
                let size = QuickPanelLayout.size(pins: pins, recents: 6, columns: 5)
                #expect(screen.contains(QuickPanelLayout.frame(size: size, pointer: pointer, screen: screen)))
            }
        }
    }

    @Test
    func renders() async throws {
        try await withLaunchDefaults { defaults in
            let module = module(defaults, exists: { !$0.contains("Gone") })
            module.start()
            @MainActor func draw(_ name: String) throws {
                _ = try renderToolView(
                    QuickPanelFloatingView(module: module, store: module.store).frame(height: module.size.height),
                    name: name, width: module.size.width)
            }
            try draw("quickpanel-empty")
            module.store.add([
                .path("/System/Applications/Notes.app"), .path("/System/Applications/Calendar.app"),
                .path("/System/Applications/Music.app"), .path("/Applications"), LaunchTarget(kind: .url, value: "https://example.com"),
                .path("/System/Applications/Mail.app"), .path("/Applications/Gone.app"),
            ])
            await module.checkFiles()
            try draw("quickpanel-pins")
            module.store.setShowsRecents(true)
            for app in ["Maps", "Photos", "Reminders"] { module.store.noteApp("/System/Applications/\(app).app") }
            try draw("quickpanel-recents")
            if let card = module.notchSection(isLive: true) { _ = try renderToolView(card, name: "quickpanel-card") }
            _ = try renderToolView(VStack(spacing: 0) {
                QuickPanelSettingsView(module: module, store: module.store)
            }.settingsTheme(), name: "quickpanel-settings", width: 560)
            module.stop()
        }
    }
}
