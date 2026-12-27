import AppKit
import NotchTuneCore
import Observation

/// What the Usage & Limits page and its settings show, and when the logs are
/// looked at again.
@MainActor
@Observable
final class AgentUsageModel {
    enum Breakdown: String, CaseIterable, Identifiable {
        case models, projects, agents
        var id: String { rawValue }
        var title: String {
            switch self {
            case .models: "Models"
            case .projects: "Projects"
            case .agents: "Agents"
            }
        }
    }

    /// While the card is on screen. Otherwise nothing is read at all, unless
    /// a day's value is being watched.
    static let liveInterval: TimeInterval = 30
    /// While a day's value is being watched and an agent is running.
    static let watchInterval: TimeInterval = 10 * 60

    private(set) var snapshot: UsageSnapshot?
    /// 0…1 during a first, long read of the logs.
    private(set) var progress: Double?
    private(set) var isRunning = false

    var options: UsageOptions {
        didSet {
            guard options != oldValue else { return }
            options.save(defaults)
            optionsChanged(from: oldValue)
        }
    }

    // Kept while the app runs, so the page reopens as it was left.
    var period: UsagePeriod
    var breakdown = Breakdown.models
    var showsAllRows = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let claudeFolder: () -> URL?
    @ObservationIgnored private let readings: () -> UsageLimitReadings
    @ObservationIgnored private let isAgentRunning: () -> Bool
    @ObservationIgnored private let notify: (String) -> Void
    @ObservationIgnored let openPermissions: () -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored let scanner: UsageScanner
    @ObservationIgnored private var valueLoop: Task<Void, Never>?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var wantsAnother = false
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var lastUsed: [String: Double] = [:]
    @ObservationIgnored private var limitWatch = 0
    @ObservationIgnored private var valueWatch = 0

    init(defaults: UserDefaults, home: URL, cacheURL: URL?, claudeFolder: @escaping () -> URL? = { nil },
         readings: @escaping () -> UsageLimitReadings = { UsageLimitReadings() }, isAgentRunning: @escaping () -> Bool = { false },
         notify: @escaping (String) -> Void = { _ in }, openPermissions: @escaping () -> Void = {},
         now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.home = home
        self.claudeFolder = claudeFolder
        self.readings = readings
        self.isAgentRunning = isAgentRunning
        self.notify = notify
        self.openPermissions = openPermissions
        self.now = now
        scanner = UsageScanner(cacheURL: cacheURL)
        let options = UsageOptions(defaults: defaults)
        self.options = options
        period = options.period
    }

    // MARK: Running

    /// Starts no timer and reads nothing: the first look at the logs waits
    /// until the card is on screen.
    /// Why Claude has no limits here, and what sets them up.
    @ObservationIgnored var claudeSetup: () -> HookInstallationCoordinator.ClaudeUsageSetup? = { nil }
    @ObservationIgnored var setUpClaude: () -> Void = {}

    func start() {
        guard !isRunning else { return }
        isRunning = true
        watchLimits()
        watchValue()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        valueLoop?.cancel()
        valueLoop = nil
        valueWatch += 1
        refreshing?.cancel()
        refreshing = nil
        wantsAnother = false
        limitWatch += 1
        lastUsed = [:]
        lastRefresh = .distantPast
        progress = nil
        snapshot = nil
        scanner.stop()
    }

    /// Runs while the card is on screen; ends with the task it runs in.
    func follow() async {
        guard isRunning else { return }
        if Date().timeIntervalSince(lastRefresh) > 10 { refresh() }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Self.liveInterval), tolerance: .seconds(3))
            guard !Task.isCancelled, isRunning else { return }
            refresh()
        }
    }

    private var sources: UsageScanner.Sources {
        UsageScanner.Sources(home: home, claudeFolder: claudeFolder(), codexHomes: options.codexHomes,
                             agents: options.agents.filter(\.hasLogs))
    }

    func refresh() {
        guard isRunning else { return }
        guard refreshing == nil else { return }
        let sources = sources
        refreshing = Task { [weak self, scanner] in
            let result = await scanner.refresh(sources) { report in
                Task { @MainActor in self?.took(report) }
            }
            guard !Task.isCancelled, let self else { return }
            self.refreshing = nil
            self.lastRefresh = Date()
            self.progress = nil
            if let result, self.isRunning {
                self.snapshot = result
                self.checkValue(result)
            }
            if self.wantsAnother {
                self.wantsAnother = false
                self.refresh()
            }
        }
    }

    /// Waits for the read in progress, for tests.
    func finishRefresh() async { await refreshing?.value }

    private func took(_ report: UsageScanner.Progress) {
        guard isRunning, refreshing != nil else { return }
        progress = report.fraction
        if let partial = report.snapshot { snapshot = partial }
    }

    /// Counts everything again from the logs.
    func readAgain() {
        scanner.forget()
        snapshot = nil
        refreshSoon()
    }

    private func refreshSoon() {
        if refreshing == nil { refresh() } else { wantsAnother = true }
    }

    private func optionsChanged(from old: UsageOptions) {
        if options.period != old.period { period = options.period }
        if options.warnAt != old.warnAt || options.agents != old.agents { lastUsed = [:] }
        guard isRunning else { return }
        if options.notifiesLimits != old.notifiesLimits || options.warnAt != old.warnAt { watchLimits() }
        // Before the card was ever opened there is nothing to bring up to date.
        if options.agents != old.agents || options.codexHomes != old.codexHomes, snapshot != nil || refreshing != nil { refreshSoon() }
        if options.valueAlert != old.valueAlert {
            watchValue()
            if let snapshot { checkValue(snapshot) }
        }
    }

    // MARK: Limits

    func limitGroups(at now: Date) -> [UsageLimitGroup] {
        UsageLimits.groups(readings(), extraCodex: snapshot?.codexLimits ?? [:], options: options, now: now)
    }

    /// Follows the readings NotchTune already keeps, without polling: runs
    /// again only when one of them changes.
    private func watchLimits() {
        limitWatch += 1
        guard isRunning, options.notifiesLimits, options.warnAt > 0 else { return }
        observeLimits(limitWatch)
    }

    private func observeLimits(_ watch: Int) {
        let groups = withObservationTracking {
            limitGroups(at: now())
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.limitWatch == watch else { return }
                self.observeLimits(watch)
            }
        }
        for (group, limit) in UsageLimits.crossings(from: lastUsed, to: groups, threshold: options.warnAt) {
            let reset = limit.resetsAt.flatMap { UsageFormat.remaining(until: $0, from: now()) }.map { " It resets in \($0)." } ?? ""
            notify("\(group.title) \(limit.label) limit is \(UsageFormat.percent(limit.used)) used.\(reset)")
        }
        for limit in groups.flatMap(\.limits) { lastUsed[limit.id] = limit.used }
    }

    // MARK: Value alert

    var isWatchingValue: Bool { valueLoop != nil }

    /// A day's value only grows while an agent runs, so there is a timer only
    /// then, and one last look when the last of them stops.
    private func watchValue() {
        valueWatch += 1
        guard isRunning, options.valueAlert > 0 else {
            valueLoop?.cancel()
            valueLoop = nil
            return
        }
        observeAgents(valueWatch)
    }

    private func observeAgents(_ watch: Int) {
        let isBusy = withObservationTracking {
            isAgentRunning()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.valueWatch == watch else { return }
                self.observeAgents(watch)
            }
        }
        if isBusy, valueLoop == nil {
            valueLoop = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Self.watchInterval), tolerance: .seconds(Self.watchInterval / 5))
                    guard !Task.isCancelled, let self else { return }
                    self.refresh()
                }
            }
        } else if !isBusy, let loop = valueLoop {
            loop.cancel()
            valueLoop = nil
            refresh()
        }
    }

    /// One notice a day, when today's value passes the chosen amount.
    private func checkValue(_ snapshot: UsageSnapshot) {
        guard options.valueAlert > 0, snapshot.summary(.today).total.cost >= Double(options.valueAlert) else { return }
        let key = ToolFeatureID.agentUsage.defaultsPrefix + "valueAlertSent"
        let day = Calendar.current.dateComponents([.year, .month, .day], from: snapshot.date)
        let stamp = "\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0) \(options.valueAlert)"
        guard defaults.string(forKey: key) != stamp else { return }
        defaults.set(stamp, forKey: key)
        notify("Today's agent use passed $\(options.valueAlert) at API prices.")
    }

    // MARK: Extra Codex folders

    enum FolderProblem: Error, Equatable {
        case notCodex, known, tooMany

        var message: String {
            switch self {
            case .notCodex: "That folder has no Codex sessions in it."
            case .known: "That folder is already followed."
            case .tooMany: "Up to \(UsageOptions.maximumCodexHomes) extra folders can be followed."
            }
        }
    }

    func addCodexHome(_ url: URL) throws(FolderProblem) {
        let folder = UsageLogRoot.canonical(url)
        // Not resolved: when ~/.codex is a link it isn't read, so the folder
        // it leads to may be added.
        let standard = UsageLogRoot.canonical(home).appendingPathComponent(".codex", isDirectory: true)
        guard folder.path != standard.path, !options.codexHomes.contains(folder.path) else { throw .known }
        guard options.codexHomes.count < UsageOptions.maximumCodexHomes else { throw .tooMany }
        guard ["sessions", "archived_sessions"].contains(where: {
            UsageLogFile.isDirectory(folder.appendingPathComponent($0).path)
        }) else { throw .notCodex }
        options.codexHomes.append(folder.path)
    }

    func removeCodexHome(_ path: String) {
        options.codexHomes.removeAll { $0 == path }
    }
}
