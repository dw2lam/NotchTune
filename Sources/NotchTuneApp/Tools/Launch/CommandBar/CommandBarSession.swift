import AppKit
import Observation

/// What the bar asks of the rest of the app, replaceable in tests.
@MainActor
struct CommandBarHost {
    var tiles: () -> [ToolTile]
    var runTile: (ToolTile) -> Void
    var openTab: (IslandTab) -> Void
    var openSettings: (SettingsTab) -> Void
    /// DotStudio's tab and page aren't there without DotStudio.
    var hasTab: (IslandTab) -> Bool = { _ in true }
    /// Whether macOS lets us read windows and type in other apps.
    var canControl: () -> Bool
    var notice: (String) -> Void
    var windows: () async -> [OpenWindow]
    var files: (_ query: String, _ folders: [String], _ ignored: [String]) async -> [FoundFile]
    var cancelFiles: () -> Void
}

/// The command bar while it's open: the query, its rows and what Return does.
/// Between openings it holds only the index.
@MainActor
@Observable
final class CommandBarSession {
    struct Output: Equatable {
        /// Which run it belongs to.
        let id = UUID()
        let title: String
        /// Nil while the script runs.
        var result: LaunchScriptResult?
    }

    /// Up to this many rows are ranked in place, which takes well under a
    /// frame. More go to a background thread.
    static let inlineLimit = 600
    /// Typing is faster than this, so Spotlight is asked once per pause.
    static let fileDelay = Duration.milliseconds(120)

    private(set) var isOpen = false
    private(set) var rows: [CommandBarItem] = []
    private(set) var selectedID: String?
    /// The row waiting for a second Return.
    private(set) var confirmingID: String?
    private(set) var output: Output?
    /// Still looking: don't say there's nothing yet.
    private(set) var isSearching = false
    /// Bumped on opening, so the field takes the keyboard again.
    private(set) var openings = 0
    var query = "" { didSet { if query != oldValue { queryChanged() } } }

    let options: CommandBarOptions
    @ObservationIgnored private let host: CommandBarHost
    @ObservationIgnored private let system: LaunchSystem
    /// Closes the panel; the owner calls `end()`.
    @ObservationIgnored var onClose: (() -> Void)?

    @ObservationIgnored private var installed: [CommandBarEntry] = []
    @ObservationIgnored private var live: [CommandBarEntry] = []
    @ObservationIgnored private var windows: [CommandBarEntry] = []
    @ObservationIgnored private var files: [CommandBarEntry] = []
    @ObservationIgnored private var emoji: [CommandBarEntry] = []
    @ObservationIgnored private var tiles: [String: ToolTile] = [:]
    @ObservationIgnored private var rankTask: Task<Void, Never>?
    @ObservationIgnored private var fileTask: Task<Void, Never>?
    @ObservationIgnored private var windowTask: Task<Void, Never>?
    /// Scripts still running, by their output's id.
    @ObservationIgnored private var scripts: [UUID: Task<Void, Never>] = [:]
    private enum Run { case selected, row(Int) }
    /// Return, or ⌘1 to ⌘9, came before the rows for what was typed.
    @ObservationIgnored private var runsWhenRanked: Run?
    /// The rows on screen still answer the text before the last keystroke.
    @ObservationIgnored private var selectionIsStale = false
    /// The arrows or the pointer chose the row, for this text.
    @ObservationIgnored private var hasMoved = false
    /// Where the pointer was when rows last moved under it. Hover selects
    /// only after the pointer itself moves.
    @ObservationIgnored private var restingPointer = CGPoint.zero

    init(options: CommandBarOptions, host: CommandBarHost, system: LaunchSystem) {
        self.options = options
        self.host = host
        self.system = system
    }

    // MARK: Opening and closing

    /// The apps, System Settings pages and saved shortcuts, built in the
    /// background and kept while the feature is on.
    func setInstalled(_ entries: [CommandBarEntry]) {
        installed = entries
        if isOpen { refresh(keepingSelection: true) }
    }

    func begin() {
        guard !isOpen else { return }
        isOpen = true
        openings += 1
        output = nil
        confirmingID = nil
        loadLive()
        if query.isEmpty { refresh() } else { query = "" }
        if options.isOn(.windows), host.canControl() {
            windowTask = Task { [weak self, host] in
                let found = await host.windows()
                guard let self, !Task.isCancelled, self.isOpen else { return }
                self.windows = found.map { CommandBarEntry(CommandBarWindows.item($0)) }
                if !self.query.isEmpty { self.refresh(keepingSelection: true) }
            }
        }
    }

    /// Stops everything the open bar was doing, except a script, which goes on
    /// to its own end.
    func end() {
        isOpen = false
        for task in [rankTask, fileTask, windowTask] { task?.cancel() }
        rankTask = nil; fileTask = nil; windowTask = nil
        host.cancelFiles()
        query = ""
        rows = []
        live = []; windows = []; files = []; tiles = [:]
        selectedID = nil
        confirmingID = nil
        output = nil
        isSearching = false
        runsWhenRanked = nil
    }

    /// Lets go of the index and stops scripts too, for when the feature is
    /// turned off or the app quits.
    func clear() {
        end()
        scripts.values.forEach { $0.cancel() }
        scripts = [:]
        installed = []
        emoji = []
    }

    private func loadLive() {
        var entries: [CommandBarEntry] = []
        if options.isOn(.actions) {
            let all = host.tiles()
            tiles = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            entries += all.map { entry(Self.item(for: $0)) }
        }
        if options.isOn(.notch) { entries += Self.notchItems.filter(isHere).map(entry) }
        live = entries
    }

    private func entry(_ item: CommandBarItem) -> CommandBarEntry {
        CommandBarEntry(item, alias: options.aliases[item.id] ?? "")
    }

    // MARK: Rows

    private func queryChanged() {
        guard isOpen else { return }
        output = nil
        confirmingID = nil
        runsWhenRanked = nil
        selectionIsStale = true
        hasMoved = false
        refresh()
        searchFiles()
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    private var sections: [[CommandBarEntry]] { [live, installed, windows, files] }

    private func refresh(keepingSelection: Bool = false) {
        rankTask?.cancel()
        rankTask = nil
        guard !trimmed.isEmpty else {
            publish(options.suggests
                ? CommandBarRanker.suggestions([live, installed], usage: options.usage, now: system.now(), limit: options.limit)
                : [], keepingSelection: keepingSelection)
            return
        }
        if let text = CommandBarSearch.emojiQuery(from: query) {
            return showEmoji(text, keepingSelection: keepingSelection)
        }
        let sections = sections, query = trimmed, usage = options.usage, now = system.now(), limit = options.limit
        guard sections.reduce(0, { $0 + $1.count }) > Self.inlineLimit else {
            let ranked = CommandBarRanker.rank(sections, query: query, usage: usage, now: now, limit: limit)
            return publish(compose(ranked), keepingSelection: keepingSelection)
        }
        isSearching = true
        rankTask = Task { [weak self] in
            let ranked = await Self.rankInBackground(sections, query: query, usage: usage, now: now, limit: limit)
            guard let self, !Task.isCancelled else { return }
            self.rankTask = nil
            self.publish(self.compose(ranked), keepingSelection: keepingSelection)
        }
    }

    @concurrent
    private nonisolated static func rankInBackground(
        _ sections: [[CommandBarEntry]], query: String, usage: [String: CommandBarUse], now: Double, limit: Int
    ) async -> [CommandBarRanker.Ranked] {
        CommandBarRanker.rank(sections, query: query, usage: usage, now: now, limit: limit)
    }

    /// Answers first, then a shortcut called by name, then the matches, and
    /// the web last.
    private func compose(_ ranked: [CommandBarRanker.Ranked]) -> [CommandBarItem] {
        let query = trimmed
        var rows: [CommandBarItem] = []
        if options.isOn(.calculator), let answer = Self.answer(for: query) { rows.append(answer) }
        let address = LaunchURL.typed(query)
        if let address {
            rows.append(CommandBarItem(
                id: "url", source: .web, title: "Open \(address.host ?? query)", subtitle: address.absoluteString,
                icon: .symbol("safari"), action: .openURL(address.absoluteString)
            ))
        }
        if options.isOn(.saved) {
            rows += options.saved.filter { $0.isComplete && $0.takesQuery }.compactMap { saved in
                CommandBarSaved.argument(query: query, name: saved.name).map { saved.item(argument: $0) }
            }
        }
        let taken = Set(rows.map(\.id))
        rows += ranked.map(\.item).filter { !taken.contains($0.id) }
        rows = Array(rows.prefix(options.limit))
        if options.isOn(.web), address == nil { rows.append(webItem(query)) }
        return rows
    }

    private func webItem(_ query: String) -> CommandBarItem {
        CommandBarItem(
            id: "web", source: .web, title: "Search \(options.engine.title) for “\(query)”",
            icon: .symbol("magnifyingglass"), action: .openURL(options.engine.url(for: query))
        )
    }

    private func showEmoji(_ text: String, keepingSelection: Bool) {
        guard options.isOn(.emoji) else { return publish([], keepingSelection: false) }
        if emoji.isEmpty {
            // Naming every emoji takes a moment the first time.
            isSearching = true
            rankTask = Task { [weak self] in
                let entries = await Self.emojiEntries()
                guard let self, !Task.isCancelled else { return }
                self.rankTask = nil
                self.emoji = entries
                self.refresh(keepingSelection: keepingSelection)
            }
            return
        }
        let found = text.isEmpty
            ? emoji.prefix(options.limit).map(\.item)
            : CommandBarRanker.rank([emoji], query: text, usage: options.usage, now: system.now(), limit: options.limit).map(\.item)
        publish(found.map { item in
            guard case let .emoji(character) = item.action else { return item }
            let toned = CommandBarEmoji.applying(options.skinTone, to: character)
            return CommandBarItem(
                id: item.id, source: .emoji, title: item.title, icon: .text(toned), action: .emoji(toned)
            )
        }, keepingSelection: keepingSelection)
    }

    @concurrent
    private nonisolated static func emojiEntries() async -> [CommandBarEntry] {
        CommandBarEmoji.all().map { emoji in
            CommandBarEntry(CommandBarItem(
                id: "emoji.\(emoji.identity)", source: .emoji, title: emoji.name.prefix(1).uppercased() + emoji.name.dropFirst(),
                icon: .text(emoji.character), keywords: emoji.keywords, action: .emoji(emoji.character)
            ))
        }
    }

    private func publish(_ items: [CommandBarItem], keepingSelection: Bool) {
        restingPointer = NSEvent.mouseLocation
        isSearching = false
        // Late rows never move the selection, so Return runs what was
        // highlighted when it was pressed. Only the web row gives way, unless
        // the user went to it: it was there for want of anything better.
        let isFallback = selected?.source == .web && !hasMoved
        rows = items
        if !keepingSelection || selectionIsStale || isFallback || !items.contains(where: { $0.id == selectedID }) {
            selectedID = items.first?.id
            confirmingID = nil
        }
        selectionIsStale = false
        let run = runsWhenRanked
        runsWhenRanked = nil
        switch run {
        case .selected: runSelected()
        case let .row(index): self.run(at: index)
        case nil: break
        }
    }

    private func searchFiles() {
        fileTask?.cancel()
        host.cancelFiles()
        let query = trimmed
        guard options.isOn(.files), !options.folders.isEmpty, query.count >= 2, !query.hasPrefix(":") else {
            files = []
            return
        }
        // Until the new answer lands, the files already found stay as long as
        // they still match, so rows don't blink with every letter.
        fileTask = Task { [weak self, host, options] in
            try? await Task.sleep(for: Self.fileDelay)
            guard !Task.isCancelled else { return }
            let found = await host.files(query, options.folders, options.ignored)
            guard let self, !Task.isCancelled, self.isOpen else { return }
            self.files = found.map { CommandBarEntry(CommandBarFileSearch.item($0)) }
            self.refresh(keepingSelection: true)
        }
    }

    // MARK: Moving and running

    var selected: CommandBarItem? { rows.first { $0.id == selectedID } }

    func move(_ step: Int) {
        guard !rows.isEmpty else { return }
        confirmingID = nil
        hasMoved = true
        let at = rows.firstIndex { $0.id == selectedID } ?? (step > 0 ? -1 : 0)
        selectedID = rows[((at + step) % rows.count + rows.count) % rows.count].id
    }

    func hover(_ item: CommandBarItem, pointer: CGPoint = NSEvent.mouseLocation) {
        guard pointer != restingPointer, item.id != selectedID else { return }
        confirmingID = nil
        hasMoved = true
        selectedID = item.id
    }

    /// ⌘1 to ⌘9.
    func run(at index: Int) {
        guard !selectionIsStale else {
            runsWhenRanked = .row(index)
            return
        }
        guard rows.indices.contains(index) else { return }
        selectedID = rows[index].id
        run(rows[index])
    }

    func runSelected() {
        if rankTask != nil {
            runsWhenRanked = .selected
        } else if let output {
            if let text = output.result?.output { system.copy(text); close() }
        } else if let selected {
            run(selected)
        }
    }

    /// Esc: take back a pending confirmation, else close.
    func cancel() {
        if confirmingID != nil { confirmingID = nil } else { close() }
    }

    /// Tab: the field takes the selected row's name.
    func complete() {
        guard let selected else { return }
        switch selected.source {
        case .emoji: query = ":" + selected.title.lowercased()
        case .calculator:
            if case let .copy(answer) = selected.action { query = answer }
        case .web: break
        case .saved:
            let saved = options.saved.first { "saved.\($0.id.uuidString)" == selected.id }
            query = selected.title + (saved?.takesQuery == true ? " " : "")
        default: query = selected.title
        }
    }

    func revealSelected() {
        guard let path = selected?.revealPath else { return }
        close()
        system.reveal(path)
    }

    /// Copies the selected row's path, address or answer; false if it has none.
    func copySelected() -> Bool {
        guard let text = output?.result?.output ?? selected?.copyText else { return false }
        system.copy(text)
        close()
        host.notice("Copied.")
        return true
    }

    func run(_ item: CommandBarItem) {
        if item.confirmation != nil, confirmingID != item.id {
            selectedID = item.id
            confirmingID = item.id
            return
        }
        if item.source.remembersUse { options.recordUse(of: item.id, now: system.now()) }
        switch item.action {
        case let .complete(text):
            query = text
        case let .script(path, argument):
            runScript(path, argument: argument, title: item.title)
        case let .open(path):
            close()
            if !system.open(path) { host.notice("\(item.title) isn't there any more.") }
        case let .openURL(address):
            close()
            if let url = URL(string: address) { system.openURL(url) }
        case let .tile(id):
            let tile = tiles[id]
            close()
            if let tile { host.runTile(tile) }
        case let .notchTab(tab):
            close()
            host.openTab(tab)
        case let .settings(tab):
            close()
            host.openSettings(tab)
        case let .window(pid, title, index):
            close()
            system.raiseWindow(pid, title, index)
        case let .copy(text):
            close()
            system.copy(text)
            host.notice("Copied \(text)")
        case let .emoji(character):
            close()
            if options.typesEmoji, host.canControl() {
                system.type(character)
            } else {
                system.copy(character)
                host.notice("Copied \(character)")
            }
        }
    }

    private func runScript(_ path: String, argument: String, title: String) {
        let output = Output(title: title)
        self.output = output
        scripts[output.id] = Task { [weak self, system] in
            let result = await system.runScript(path, argument)
            guard let self, !Task.isCancelled else { return }
            self.scripts[output.id] = nil
            if self.output?.id == output.id {
                self.output?.result = result
            } else if !result.succeeded {
                // Its output is gone from the bar, so say it here.
                self.host.notice(result.timedOut ? "\(title) was stopped: it took too long." : "\(title) failed.")
            }
        }
    }

    private func close() { onClose?() }

    /// For tests: waits for ranking, files and scripts to land.
    func settle() async {
        while let task = windowTask ?? fileTask ?? scripts.values.first ?? rankTask {
            await task.value
            if windowTask == task { windowTask = nil }
            if fileTask == task { fileTask = nil }
            if rankTask == task { rankTask = nil }
        }
    }

    // MARK: Building rows

    static func item(for tile: ToolTile) -> CommandBarItem {
        CommandBarItem(
            id: "tile.\(tile.id)", source: .actions, title: tile.title,
            subtitle: tile.title == tile.feature.title ? "" : tile.feature.title,
            icon: .symbol(tile.symbol), keywords: tile.feature.title, action: .tile(id: tile.id),
            confirmation: confirmation(for: tile)
        )
    }

    /// Losing work to a search field would be unforgivable, so anything that
    /// deletes, quits or ends the session asks first.
    static func confirmation(for tile: ToolTile) -> String? {
        let text = CommandBarSearch.normalized("\(tile.id) \(tile.title)")
        let risky = [
            "empty trash", "emptytrash", "empty the trash", "quit all", "quitall", "restart", "shut down", "shutdown",
            "log out", "logout", "erase", "delete",
        ]
        return risky.contains(where: text.contains) ? "Press Return again to confirm" : nil
    }

    private func isHere(_ item: CommandBarItem) -> Bool {
        switch item.action {
        case let .notchTab(tab): host.hasTab(tab)
        case let .settings(page): page.islandTab.map(host.hasTab) ?? true
        default: true
        }
    }

    static var notchItems: [CommandBarItem] {
        IslandTab.allCases.map { tab in
            CommandBarItem(
                id: "tab.\(tab.rawValue)", source: .notch, title: tab.title, subtitle: "Notch tab",
                icon: .symbol(tab.systemImage), keywords: "notch tab open", action: .notchTab(tab)
            )
        } + SettingsTab.allCases.map { page in
            CommandBarItem(
                id: "settings.\(page.rawValue)", source: .notch, title: page.label(LanguageManager.shared),
                subtitle: "NotchTune settings", icon: .symbol(page.icon), keywords: "notchtune settings preferences",
                action: .settings(page)
            )
        }
    }

    /// A sum, a conversion, a date or the time somewhere else.
    static func answer(for query: String) -> CommandBarItem? {
        if let result = CommandBarCalculator.evaluate(query) {
            return CommandBarItem(
                id: "answer", source: .calculator, title: result.formatted, subtitle: query,
                icon: .symbol("equal"), action: .copy(result.formatted)
            )
        }
        if let result = CommandBarDates.evaluate(query) {
            return CommandBarItem(
                id: "answer", source: .calculator, title: result.formatted, subtitle: result.detail,
                icon: .symbol("calendar"), action: .copy(result.formatted)
            )
        }
        return nil
    }

    /// The rows that change only when an app is installed or an option does.
    nonisolated static func installedEntries(
        apps: [LaunchableApp], pages: [SystemSettingsPages.Page], saved: [CommandBarSaved],
        aliases: [String: String], disabled: Set<CommandBarSource>
    ) -> [CommandBarEntry] {
        var items: [CommandBarItem] = []
        if !disabled.contains(.saved) { items += saved.filter(\.isComplete).map { $0.item() } }
        if !disabled.contains(.apps) {
            items += apps.map { app in
                CommandBarItem(
                    id: "app.\(app.path)", source: .apps, title: app.name, icon: .app(path: app.path),
                    keywords: [app.otherName, CommandBarSearch.pinyinKeywords(app.name)]
                        .filter { !$0.isEmpty }.joined(separator: " "),
                    action: .open(path: app.path)
                )
            }
        }
        if !disabled.contains(.macSettings) {
            items += pages.map { page in
                CommandBarItem(
                    id: "mac.\(page.bundleID)", source: .macSettings, title: page.name, subtitle: "System Settings",
                    icon: .symbol("gearshape"), keywords: page.keywords, action: .openURL(page.url)
                )
            }
        }
        return items.map { CommandBarEntry($0, alias: aliases[$0.id] ?? "") }
    }
}
