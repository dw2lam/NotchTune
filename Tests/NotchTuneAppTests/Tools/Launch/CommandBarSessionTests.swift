import AppKit
import os
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct CommandBarSessionTests {
    @MainActor
    final class Bar {
        let recorder = LaunchRecorder()
        let options: CommandBarOptions
        private(set) var session: CommandBarSession!
        var canControl = false
        var files: [FoundFile] = []
        var windows: [OpenWindow] = []
        var closes = 0, fileSearches = 0
        var ran: [String] = []

        init(_ defaults: UserDefaults) {
            options = CommandBarOptions(defaults: defaults)
            options.load()
            func tile(_ id: String, _ title: String, _ symbol: String, _ feature: ToolFeatureID = .quickToggles) -> ToolTile {
                ToolTile(id: id, feature: feature, title: title, symbol: symbol) { [weak self] in self?.ran.append(id) }
            }
            let tiles = [
                tile("quickToggles.lock", "Lock Screen", "lock"), tile("quickToggles.emptyTrash", "Empty Trash", "trash"),
                tile("timers.new", "New Timer", "timer", .timers),
            ]
            session = CommandBarSession(options: options, host: CommandBarHost(
                tiles: { tiles }, runTile: { $0.action() },
                openTab: { [weak self] in self?.ran.append("tab \($0.rawValue)") },
                openSettings: { [weak self] in self?.ran.append("settings \($0.rawValue)") },
                canControl: { [weak self] in self?.canControl ?? false },
                notice: { [weak self] in self?.recorder.log.append("notice \($0)") },
                windows: { [weak self] in self?.windows ?? [] },
                files: { [weak self] _, _, _ in
                    self?.fileSearches += 1
                    return self?.files ?? []
                },
                cancelFiles: {}
            ), system: recorder.system)
            session.onClose = { [weak self] in self?.closes += 1; self?.session.end() }
            index(["Safari", "Slack", "System Settings", "Notes", "Mail"])
        }

        func index(_ names: [String]) {
            session.setInstalled(CommandBarSession.installedEntries(
                apps: names.map { LaunchableApp(path: "/System/Applications/\($0).app", name: $0) },
                pages: [.init(bundleID: "com.apple.Displays", name: "Displays", keywords: "resolution")],
                saved: options.saved, aliases: options.aliases, disabled: options.disabled
            ))
        }

        func type(_ text: String) async {
            session.query = text
            await session.settle()
        }

        var titles: [String] { session.rows.map(\.title) }
    }

    @Test
    func typingFindsAnAppAndReturnOpensIt() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.session.begin()
            await bar.type("saf")
            #expect(bar.titles.first == "Safari" && bar.titles.last == "Search Google for “saf”")
            bar.session.runSelected()
            #expect(bar.recorder.log == ["open /System/Applications/Safari.app"])
            #expect(bar.closes == 1 && !bar.session.isOpen && bar.session.rows.isEmpty)
            bar.session.begin()
            #expect(bar.titles == ["Safari"], "what was run is offered next time")
        }
    }

    @Test
    func arrowsWrapAndNumbersRun() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.session.begin()
            await bar.type("s")
            let first = bar.session.selectedID
            bar.session.move(-1)
            #expect(bar.session.selected?.source == .web)
            bar.session.move(1)
            #expect(bar.session.selectedID == first)
            let second = bar.session.rows[1]
            bar.session.run(at: 1)
            #expect(bar.closes == 1 && !bar.recorder.log.isEmpty || !bar.ran.isEmpty, "\(second.title)")
            bar.session.run(at: 40)
        }
    }

    @Test
    func losingSomethingTakesTwoReturns() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.session.begin()
            await bar.type("empty trash")
            bar.session.runSelected()
            #expect(bar.ran.isEmpty && bar.session.confirmingID == bar.session.selectedID && bar.closes == 0)
            bar.session.cancel()
            #expect(bar.session.confirmingID == nil && bar.closes == 0)
            bar.session.runSelected()
            bar.session.runSelected()
            #expect(bar.ran == ["quickToggles.emptyTrash"])
            bar.session.begin()
            await bar.type("lock")
            bar.session.runSelected()
            #expect(bar.ran.last == "quickToggles.lock")
        }
    }

    @Test
    func answersComeFirstAndAreCopied() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.session.begin()
            await bar.type("12*4")
            #expect(bar.titles.first == "48")
            bar.session.runSelected()
            #expect(bar.recorder.log.first == "copy 48")
            #expect(bar.options.usage.isEmpty)
        }
    }

    @Test
    func filesArriveWithoutMovingTheSelection() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.files = [FoundFile(path: "/tmp/Notes.txt", type: "public.plain-text")]
            bar.session.begin()
            bar.session.query = "not"
            bar.session.move(1)
            let chosen = bar.session.selectedID
            await bar.session.settle()
            #expect(bar.titles.contains("Notes.txt") && bar.session.selectedID == chosen)
            // Quick typing asks Spotlight once.
            let before = bar.fileSearches
            for text in ["r", "re", "rep", "repo"] { bar.session.query = text }
            await bar.session.settle()
            #expect(bar.fileSearches == before + 1)
        }
    }

    /// Past the inline limit rows come from another thread; a Return typed
    /// before they land runs the right one, not what was on screen.
    @Test
    func aFastReturnWaitsForItsRows() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.index((0..<2000).map { "Filler \($0)" } + ["Target"])
            bar.session.begin()
            bar.session.query = "target"
            bar.session.runSelected()
            #expect(bar.recorder.log.isEmpty)
            await bar.session.settle()
            #expect(bar.recorder.log == ["open /System/Applications/Target.app"])
        }
    }

    /// The same for ⌘1 to ⌘9, with an earlier search still on screen.
    @Test
    func aFastNumberWaitsForItsRowsToo() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.index((0..<2000).map { "Filler \($0)" } + ["Mail", "Target"])
            bar.session.begin()
            bar.session.query = "mail"
            await bar.session.settle()
            #expect(bar.session.rows.first?.title == "Mail")
            bar.session.query = "target"
            bar.session.run(at: 0)
            #expect(bar.recorder.log.isEmpty)
            await bar.session.settle()
            #expect(bar.recorder.log == ["open /System/Applications/Target.app"])
            // Typing on takes it back.
            bar.session.end()
            bar.session.begin()
            bar.session.query = "target"
            bar.session.run(at: 0)
            bar.session.query = "mail"
            await bar.session.settle()
            #expect(bar.recorder.log.count == 1)
        }
    }

    @Test
    func sourcesCanBeTurnedOff() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            for source in [CommandBarSource.web, .calculator, .files, .actions, .notch, .apps, .macSettings] {
                bar.options.set(source, on: false)
            }
            bar.index(["Safari"])
            bar.session.begin()
            await bar.type("saf")
            #expect(bar.session.rows.isEmpty && bar.fileSearches == 0)
            #expect(bar.session.message == "Nothing matches “saf”")
            await bar.type("1+1")
            #expect(bar.session.rows.isEmpty)
        }
    }

    @Test
    func emojiAreTypedOnlyWithPermission() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.session.begin()
            await bar.type(":fire")
            #expect(bar.session.rows.contains { $0.action == .emoji("🔥") })
            guard let fire = bar.session.rows.first(where: { $0.action == .emoji("🔥") }) else { return }
            bar.session.run(fire)
            #expect(bar.recorder.log.first == "copy 🔥")
            bar.canControl = true
            bar.session.begin()
            await bar.type(":fire")
            bar.session.run(fire)
            #expect(bar.recorder.log.last == "type 🔥")
        }
    }

    @Test
    func windowsNeedPermission() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.windows = [OpenWindow(pid: 7, app: "Notes", appPath: "/System/Applications/Notes.app", title: "Groceries", index: 0)]
            bar.session.begin()
            await bar.type("grocer")
            #expect(!bar.titles.contains("Groceries"))
            bar.session.end()
            bar.canControl = true
            bar.session.begin()
            await bar.type("grocer")
            bar.session.runSelected()
            #expect(bar.recorder.log == ["raise 7 Groceries 0"])
        }
    }

    @Test
    func savedShortcutsTakeTextAndScriptsShowTheirOutput() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.options.setSaved([
                CommandBarSaved(name: "gh", destination: "https://github.com/search?q={query}"),
                CommandBarSaved(name: "ship", kind: .script, destination: "/bin/ship.sh"),
            ])
            bar.index([])
            bar.session.begin()
            await bar.type("gh swift ui")
            bar.session.runSelected()
            #expect(bar.recorder.log == ["url https://github.com/search?q=swift%20ui"])
            bar.session.begin()
            await bar.type("ship")
            bar.session.runSelected()
            await bar.session.settle()
            #expect(bar.session.isOpen && bar.session.output?.result?.output == "Deployed")
            bar.session.runSelected()
            #expect(bar.recorder.log.last == "copy Deployed" && !bar.session.isOpen)
        }
    }

    /// What a script was doing is worth more than the bar that started it.
    @Test
    func aScriptOutlivesTheBar() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.options.setSaved([CommandBarSaved(name: "ship", kind: .script, destination: "/bin/ship.sh")])
            bar.index([])
            @MainActor func run() async -> AsyncStream<LaunchScriptResult>.Continuation {
                let (stream, script) = AsyncStream<LaunchScriptResult>.makeStream()
                bar.recorder.runningScript = stream
                bar.recorder.log = []
                bar.session.begin()
                bar.session.query = "ship"
                bar.session.runSelected()
                await turns()
                #expect(bar.recorder.log == ["script /bin/ship.sh []"] && bar.session.output?.result == nil)
                return script
            }
            // Closed, it goes on; done well, there's nothing to say.
            var script = await run()
            bar.session.cancel()
            await turns()
            #expect(!bar.session.isOpen && !bar.recorder.log.contains("script stopped"))
            script.yield(LaunchScriptResult(output: "Shipped", succeeded: true))
            await bar.session.settle()
            #expect(bar.recorder.log.count == 1 && bar.session.output == nil)

            // Typing puts its output away, not the script.
            script = await run()
            bar.session.query = "ships"
            await turns()
            #expect(bar.session.output == nil && !bar.recorder.log.contains("script stopped"))
            script.yield(LaunchScriptResult(output: "No network", succeeded: false))
            await bar.session.settle()
            #expect(bar.recorder.log.last == "notice ship failed." && bar.session.output == nil)
            bar.session.end()

            script = await run()
            bar.session.cancel()
            script.yield(LaunchScriptResult(output: "Building", succeeded: false, timedOut: true))
            await bar.session.settle()
            #expect(bar.recorder.log.last == "notice ship was stopped: it took too long.")

            // Turning the feature off, or quitting, stops it without a word.
            script = await run()
            bar.session.cancel()
            bar.session.clear()
            await turns(10)
            #expect(bar.recorder.log.last == "script stopped")
            script.finish()
        }
    }

    @Test
    func tabCompletes() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.session.begin()
            await bar.type("saf")
            bar.session.complete()
            #expect(bar.session.query == "Safari")
        }
    }

    @Test
    func optionsSurviveAndBadOnesFallBack() async {
        await withLaunchDefaults { defaults in
            let options = CommandBarOptions(defaults: defaults)
            options.load()
            options.setLimit(12)
            options.setEngine(.kagi)
            options.setAlias("ps", for: "app.x")
            options.recordUse(of: "a", now: 5)
            options.setFolders(["~", "~", "/tmp"])
            let again = CommandBarOptions(defaults: defaults)
            again.load()
            #expect(again.limit == 12 && again.engine == .kagi && again.aliases == ["app.x": "ps"])
            #expect(again.usage["a"]?.count == 1 && again.folders.count == 2)
            for key in ["limit", "engine", "saved", "usage", "skinTone", "suggests"] {
                defaults.set("junk", forKey: "tools.commandBar.\(key)")
            }
            defaults.set(["gone", "files"], forKey: "tools.commandBar.disabledSources")
            let fallen = CommandBarOptions(defaults: defaults)
            fallen.load()
            #expect(fallen.limit == 8 && fallen.engine == .google && fallen.saved.isEmpty && fallen.usage.isEmpty)
            #expect(fallen.disabled == [.files])
        }
    }

    @Test
    func theBarStaysOnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let small = CommandBarLayout.frame(height: 58, on: screen), tall = CommandBarLayout.frame(height: 460, on: screen)
        #expect(small.maxY == tall.maxY && small.midX == screen.midX && screen.contains(tall))
        #expect(CommandBarLayout.height(rows: 20, hasOutput: false, hasMessage: false)
            == CommandBarLayout.height(rows: 8, hasOutput: false, hasMessage: false))
    }

    // MARK: Module

    @MainActor
    final class FakePresenter: CommandBarPresenting {
        var log: [String] = []
        func prepare() { log.append("prepare") }
        func show() { log.append("show") }
        func fit() { log.append("fit") }
        func hide() { log.append("hide") }
        func close() { log.append("close") }
    }

    @Test
    func theModuleOpensOnItsShortcutAndLeavesNothingBehind() async {
        await withLaunchDefaults { defaults in
            let shortcuts = FakeShortcuts(), presenter = FakePresenter()
            var watching = 0
            var changed: (@Sendable () -> Void)?
            let module = CommandBarModule(launchContext(defaults), environment: .init(
                shortcuts: shortcuts.center, system: LaunchRecorder().system,
                scanApps: { [LaunchableApp(path: "/Applications/One.app", name: "One")] }, scanPages: { [] },
                watchApps: { onChange in
                    watching += 1
                    changed = onChange
                    return { watching -= 1 }
                },
                makePresenter: { _ in presenter }, windows: { [] }, files: { _, _, _ in [] }, cancelFiles: {}
            ))
            #expect(shortcuts.held.isEmpty && watching == 0)
            module.start()
            module.start()
            await module.settle()
            #expect(module.apps.map(\.name) == ["One"] && watching == 1 && presenter.log == ["prepare"])
            shortcuts.press(CommandBarModule.defaultShortcut)
            #expect(module.session?.isOpen == true && presenter.log.last == "show")
            module.session?.query = "one"
            await module.session?.settle()
            await turns()
            #expect(presenter.log.last == "fit" && module.session?.rows.first?.title == "One")
            shortcuts.press(CommandBarModule.defaultShortcut)
            #expect(module.session?.isOpen == false && presenter.log.last == "hide")
            changed?()
            await turns()
            await module.settle()
            #expect(module.apps.count == 1)
            let session = module.session
            module.stop()
            #expect(shortcuts.held.isEmpty && watching == 0 && module.session == nil && presenter.log.last == "close")
            session?.begin()
            session?.query = "one"
            #expect(session?.rows.contains { $0.title == "One" } == false, "the index is let go")
            module.setShortcut(nil)
            module.start()
            #expect(shortcuts.held.isEmpty && module.shortcut == nil)
            module.stop()
        }
    }

    /// Settings opens on a feature that was just turned on.
    @Test
    func shortNamesFollowTheIndex() async {
        await withLaunchDefaults { defaults in
            let module = CommandBarModule(launchContext(defaults), environment: .init(
                shortcuts: FakeShortcuts().center, system: LaunchRecorder().system,
                scanApps: { [LaunchableApp(path: "/Applications/One.app", name: "One")] }, scanPages: { [] },
                watchApps: { _ in {} }, makePresenter: { _ in FakePresenter() }, windows: { [] }, files: { _, _, _ in [] }, cancelFiles: {}
            ))
            module.start()
            let redraws = Redraws()
            redraws.watch { _ = module.aliasTargets }
            await module.settle()
            #expect(redraws.count == 1 && module.aliasTargets.first?.items.map(\.title) == ["One"])
            // Reading them must never be a reason to read them again.
            redraws.watch { _ = module.aliasTargets }
            _ = module.aliasTargets
            await turns()
            #expect(redraws.count == 1)
            module.stop()
        }
    }

    /// An app was just installed, and a short name typed before the folders
    /// had been read again.
    @Test
    func aChangedOptionKeepsAScanThatIsRunning() async {
        await withLaunchDefaults { defaults in
            let isInstalled = OSAllocatedUnfairLock(initialState: false), gate = DispatchSemaphore(value: 0)
            var changed: (@Sendable () -> Void)?
            let module = CommandBarModule(launchContext(defaults), environment: .init(
                shortcuts: FakeShortcuts().center, system: LaunchRecorder().system,
                scanApps: {
                    guard isInstalled.withLock({ $0 }) else { return [LaunchableApp(path: "/Applications/One.app", name: "One")] }
                    gate.wait()
                    return ["One", "Two"].map { LaunchableApp(path: "/Applications/\($0).app", name: $0) }
                }, scanPages: { [] },
                watchApps: { changed = $0; return {} }, makePresenter: { _ in FakePresenter() },
                windows: { [] }, files: { _, _, _ in [] }, cancelFiles: {}
            ))
            module.start()
            await module.settle()
            isInstalled.withLock { $0 = true }
            changed?()
            await turns()
            module.options.setAlias("o", for: "app./Applications/One.app")
            gate.signal()
            gate.signal()
            await module.settle()
            #expect(module.apps.map(\.name) == ["One", "Two"])
            module.stop()
        }
    }

    @Test
    func theWindowFitsAgainAfterOffAndOn() async {
        await withLaunchDefaults { defaults in
            let presenter = FakePresenter()
            let module = CommandBarModule(launchContext(defaults), environment: .init(
                shortcuts: FakeShortcuts().center, system: LaunchRecorder().system, scanApps: { [] }, scanPages: { [] },
                watchApps: { _ in {} }, makePresenter: { _ in presenter }, windows: { [] }, files: { _, _, _ in [] }, cancelFiles: {}
            ))
            module.options.setSuggests(false)
            for _ in 0..<2 {
                module.start()
                await module.settle()
                module.open()
                #expect(presenter.log.last == "show")
                module.stop()
            }
            module.start()
            await module.settle()
            module.open()
            module.session?.query = "one"
            await module.session?.settle()
            await turns()
            #expect(presenter.log.last == "fit")
            module.stop()
        }
    }

    /// ⌘1 on a French keyboard types "&".
    @Test
    func commandNumbersWorkOnEveryKeyboard() throws {
        func number(_ characters: String, _ keyCode: UInt16) throws -> Int? {
            CommandBarModule.rowNumber(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
            )))
        }
        #expect(try number("1", 18) == 1 && number("9", 25) == 9)
        #expect(try number("&", 18) == 1 && number("é", 19) == 2 && number("(", 23) == 5 && number("-", 22) == 6 && number("ç", 25) == 9)
        #expect(try number("7", 89) == 7, "the keypad")
        #expect(try number("0", 29) == nil && number("à", 29) == nil && number("c", 8) == nil)
    }

    /// Everything between the shortcut and the first frame, apart from the
    /// window server.
    @Test
    func openingIsInstant() async {
        await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.index((0..<600).map { "App \($0)" })
            for index in 0..<100 { bar.options.recordUse(of: "app./System/Applications/App \(index).app", now: 1) }
            let clock = ContinuousClock()
            let time = (0..<5).map { _ in
                bar.session.end()
                return clock.measure { bar.session.begin() }
            }.min()!
            print("commandBar.open \(time)")
            #expect(bar.session.rows.count == 8 && time < .milliseconds(100))
        }
    }

    // MARK: Looks

    private func draw(_ bar: Bar, _ name: String) throws {
        let height = bar.session.contentHeight
        _ = try renderToolView(CommandBarView(session: bar.session).frame(height: height), name: name, width: CommandBarLayout.width)
    }

    @Test
    func rendersEveryState() async throws {
        try await withLaunchDefaults { defaults in
            let bar = Bar(defaults)
            bar.files = [
                FoundFile(path: NSHomeDirectory() + "/Documents/Site plan.pdf", type: "com.adobe.pdf"),
                FoundFile(path: NSHomeDirectory() + "/Projects/Sketches", type: "public.folder"),
            ]
            bar.session.begin()
            try draw(bar, "commandbar-empty")
            for app in ["Safari", "Notes", "Mail"] { bar.options.recordUse(of: "app./System/Applications/\(app).app", now: 1) }
            bar.session.end()
            bar.session.begin()
            try draw(bar, "commandbar-suggestions")
            await bar.type("s")
            await bar.type("si")
            await bar.type("s")
            await bar.type("se")
            try draw(bar, "commandbar-results")
            await bar.type("5 ft in cm")
            try draw(bar, "commandbar-calculator")
            await bar.type("empty tr")
            bar.session.runSelected()
            try draw(bar, "commandbar-confirm")
            await bar.type(":smile")
            try draw(bar, "commandbar-emoji")
            bar.options.set(.web, on: false)
            await bar.type("qqzzx")
            try draw(bar, "commandbar-nothing")
            bar.recorder.scriptResult = LaunchScriptResult(output: "Building site\n42 pages written\nDeployed to preview", succeeded: true)
            bar.options.setSaved([CommandBarSaved(name: "ship", kind: .script, destination: "~/bin/ship.sh"),
                                  CommandBarSaved(name: "gh", destination: "https://github.com/search?q={query}")])
            bar.options.setAlias("sa", for: "app./System/Applications/Safari.app")
            bar.index(["Safari"])
            await bar.type("ship")
            bar.session.runSelected()
            await bar.session.settle()
            try draw(bar, "commandbar-script")
            let module = CommandBarModule(launchContext(defaults))
            _ = try renderToolView(VStack(spacing: 0) {
                CommandBarSettingsView(module: module, options: bar.options)
            }.settingsTheme(), name: "commandbar-settings", width: 560)
        }
    }
}
