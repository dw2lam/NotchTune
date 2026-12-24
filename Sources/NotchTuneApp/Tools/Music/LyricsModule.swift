import Observation
import SwiftUI

enum LyricsTextSize: String, CaseIterable, Sendable {
    case small, medium, large

    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }

    var points: CGFloat {
        switch self {
        case .small: 13
        case .medium: 15.5
        case .large: 19
        }
    }

    var spacing: CGFloat { (points * 0.52).rounded() }

    /// The line before, the one sung and the next, whatever the track: the
    /// notch doesn't resize as it plays.
    var viewportHeight: CGFloat { ((points * 1.2 + spacing) * 3 - spacing).rounded(.up) }
}

struct LyricsOptions: Equatable, Sendable {
    var looksOnline = true
    var textSize = LyricsTextSize.medium
    var showsPlain = true
    var hidesWhenNone = false
    var showsClosedLine = false

    init() {}

    @MainActor
    init(_ defaults: UserDefaults) {
        func flag(_ name: String, _ fallback: Bool) -> Bool { defaults.object(forKey: Self.key(name)) as? Bool ?? fallback }
        looksOnline = flag("online", looksOnline)
        textSize = defaults.string(forKey: Self.key("textSize")).flatMap(LyricsTextSize.init) ?? textSize
        showsPlain = flag("plain", showsPlain)
        hidesWhenNone = flag("hideNone", hidesWhenNone)
        showsClosedLine = flag("closedNotch", showsClosedLine)
    }

    @MainActor
    func save(to defaults: UserDefaults) {
        defaults.set(looksOnline, forKey: Self.key("online"))
        defaults.set(textSize.rawValue, forKey: Self.key("textSize"))
        defaults.set(showsPlain, forKey: Self.key("plain"))
        defaults.set(hidesWhenNone, forKey: Self.key("hideNone"))
        defaults.set(showsClosedLine, forKey: Self.key("closedNotch"))
    }

    static func key(_ name: String) -> String { ToolFeatureID.lyrics.defaultsPrefix + name }
}

/// How much earlier or later each track's lyrics run, for the last few
/// hundred tracks that needed it. Tracks are kept as hashes.
struct LyricsOffsets: Equatable, Sendable {
    static let step = 0.25
    static let limit = 10.0
    static let maximumTracks = 200
    static let key = LyricsOptions.key("offsets")

    /// "hash=0.25", the most recently changed last.
    private(set) var entries: [String]

    init(entries: [String] = []) { self.entries = entries.suffix(Self.maximumTracks) }

    subscript(track: MusicToolsTrack) -> Double {
        get {
            let prefix = LyricsCache.key(for: track) + "="
            guard let entry = entries.last(where: { $0.hasPrefix(prefix) }),
                  let value = Double(entry.dropFirst(prefix.count)) else { return 0 }
            return Self.clamped(value)
        }
        set {
            let prefix = LyricsCache.key(for: track) + "=", value = Self.clamped(newValue)
            entries.removeAll { $0.hasPrefix(prefix) }
            if value != 0 { entries.append(prefix + String(value)) }
            entries = entries.suffix(Self.maximumTracks)
        }
    }

    static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(limit, max(-limit, (value / step).rounded() * step))
    }
}

/// The playing track's lyrics: in the Music tab, and as one line in the
/// closed notch.
///
/// While neither shows them it follows nothing and has no timer. While one
/// does, it follows the player's own observable state, and one timer waits
/// for the next line.
@MainActor
@Observable
final class LyricsModule: ToolModule {
    enum Phase: Equatable {
        case idle, loading, ready(LyricsSheet), missing, failed
        /// Nothing on this Mac, and looking online is off.
        case offline
    }

    /// What the Music tab's card draws.
    enum Display: Equatable {
        case hidden, loading, synced(LyricsSheet), plain(String), instrumental, none, failed, offline
    }

    let id = ToolFeatureID.lyrics
    private(set) var phase = Phase.idle
    private(set) var track: MusicToolsTrack?
    /// The line being sung.
    private(set) var current: Int?
    private(set) var isPlaying = false
    private(set) var offset = 0.0
    private(set) var cacheUsage: LyricsCache.Usage?
    var options: LyricsOptions {
        didSet {
            guard options != oldValue else { return }
            options.save(to: context.defaults)
            optionsChanged(from: oldValue)
        }
    }

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let player: any MusicToolsPlayer
    @ObservationIgnored private let finder: LyricsFinder
    @ObservationIgnored private let clock: MusicToolsClock
    @ObservationIgnored private let screen: MusicToolsScreen
    @ObservationIgnored private let follower = MusicToolsFollower()
    @ObservationIgnored private(set) var isStarted = false
    @ObservationIgnored private var isTabShowing = false
    @ObservationIgnored private var isPillShowing = false
    @ObservationIgnored private var lastReading: Reading?
    @ObservationIgnored private var playhead = LyricsPosition()
    @ObservationIgnored private(set) var search: Task<Void, Never>?
    @ObservationIgnored private var failedAt: TimeInterval?
    @ObservationIgnored private var cancelTimer: MusicToolsCancel?

    /// How far the player may drift from the timeline before it's believed.
    static let tolerance = 0.3
    /// A position older than this is asked for again at the next line: a
    /// seek made in the player itself sends no notice.
    static let staleAfter: TimeInterval = 8
    static let retryAfter: TimeInterval = 60

    init(
        context: ToolContext, player: any MusicToolsPlayer, finder: LyricsFinder = .live,
        clock: MusicToolsClock = .live, screen: MusicToolsScreen = MusicToolsScreen()
    ) {
        self.context = context
        self.player = player
        self.finder = finder
        self.clock = clock
        self.screen = screen
        options = LyricsOptions(context.defaults)
    }

    // MARK: Lifecycle

    func start() {
        guard !isStarted else { return }
        isStarted = true
        screen.start { [weak self] in self?.follow() }
        follow()
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        screen.stop()
        follow()
        search?.cancel()
        search = nil
        forget()
        track = nil
        isPlaying = false
    }

    /// The Music tab came on or went off screen.
    func setTabShowing(_ showing: Bool) {
        guard isTabShowing != showing else { return }
        isTabShowing = showing
        follow()
    }

    /// The one-shot timer is waiting (for tests).
    var isWaiting: Bool { cancelTimer != nil }
    var isFollowing: Bool { follower.isFollowing }

    private var wantsClosedLine: Bool { options.showsClosedLine }
    private var isShowing: Bool { isTabShowing || (wantsClosedLine && isPillShowing) }

    // MARK: Following the player

    private struct Reading {
        var track: MusicToolsTrack?
        var isPlaying: Bool
        /// Followed only while the Music tab keeps it fresh.
        var position: Double?
        var showsPill: Bool
    }

    private func follow() {
        guard isStarted, screen.isAwake, isTabShowing || wantsClosedLine else {
            follower.stop()
            lastReading = nil
            isPillShowing = false
            stopTimer()
            return
        }
        let followsPosition = isTabShowing, followsPill = wantsClosedLine
        lastReading = nil
        follower.start { [player] in
            Reading(
                track: player.track, isPlaying: player.isPlaying,
                position: followsPosition && !player.isScrubbing ? player.position : nil,
                showsPill: followsPill && player.showsClosedPill
            )
        } apply: { [weak self] in
            self?.apply($0)
        }
    }

    private func apply(_ reading: Reading) {
        let last = lastReading
        lastReading = reading
        isPillShowing = reading.showsPill
        let isNewTrack = reading.track != track
        if isNewTrack {
            search?.cancel()
            search = nil
            forget()
            track = reading.track
            offset = reading.track.map { offsets[$0] } ?? 0
        } else if track?.uri != reading.track?.uri {
            track = reading.track
        }
        if isPlaying != reading.isPlaying { isPlaying = reading.isPlaying }
        guard track != nil, isShowing else { return stopTimer() }

        let now = clock.now()
        let cameOnScreen = last == nil || (!isTabShowing && last?.showsPill == false)
        if isNewTrack || cameOnScreen || last?.isPlaying != reading.isPlaying {
            samplePosition()
        } else if let position = reading.position, position != last?.position {
            let drift = abs(playhead.position(at: now) - position)
            playhead = LyricsPosition(position: position, sampledAt: now, isPlaying: isPlaying)
            // On time already: the timer for the next line still stands.
            if drift < Self.tolerance, cancelTimer != nil { return }
        }
        findIfNeeded()
        advance()
    }

    private func samplePosition() {
        playhead = LyricsPosition(position: player.samplePosition(), sampledAt: clock.now(), isPlaying: isPlaying)
    }

    // MARK: Lines

    /// Shows the line being sung and waits for the next. Nothing waits while
    /// paused or off screen, nor after the last line in the Music tab. The
    /// closed notch isn't told when the song repeats or is moved back, so it
    /// looks again once its position is stale.
    private func advance() {
        stopTimer()
        guard isShowing, case .ready(let sheet) = phase, sheet.isSynced else { return }
        var now = clock.now()
        if isPlaying, now - playhead.sampledAt > Self.staleAfter {
            samplePosition()
            now = clock.now()
        }
        let time = playhead.position(at: now) - offset
        let index = sheet.index(at: time)
        if current != index { current = index }
        guard isPlaying else { return }
        // A hair past the line's start, so rounding can't leave it unsung.
        var wait = sheet.nextTime(after: index).map { $0 - time + 0.01 }
        if !isTabShowing { wait = min(wait ?? .infinity, playhead.sampledAt + Self.staleAfter + 0.1 - now) }
        guard let wait else { return }
        cancelTimer = clock.after(wait) { [weak self] in
            self?.cancelTimer = nil
            self?.advance()
        }
    }

    private func stopTimer() {
        cancelTimer?()
        cancelTimer = nil
    }

    func nudge(by amount: Double) {
        setOffset(offset + amount)
    }

    func resetOffset() { setOffset(0) }

    private func setOffset(_ value: Double) {
        guard let track else { return }
        var saved = offsets
        saved[track] = value
        offset = saved[track]
        context.defaults.set(saved.entries, forKey: LyricsOffsets.key)
        advance()
    }

    private var offsets: LyricsOffsets {
        LyricsOffsets(entries: context.defaults.stringArray(forKey: LyricsOffsets.key) ?? [])
    }

    // MARK: Finding

    private func findIfNeeded() {
        switch phase {
        case .idle:
            find()
        case .failed:
            // Shown again a while later: perhaps the network is back.
            if let failedAt, clock.now() - failedAt > Self.retryAfter { find() }
        case .loading, .ready, .missing, .offline:
            break
        }
    }

    func retry() {
        guard phase == .failed else { return }
        find()
    }

    /// Turns the lookup on, from the card.
    func lookOnline() { options.looksOnline = true }

    private func find() {
        guard isStarted, let track else { return }
        phase = .loading
        failedAt = nil
        search?.cancel()
        let online = options.looksOnline, allowsPlain = options.showsPlain
        // Left to finish if the notch closes: it's one short request, and
        // the answer is kept for next time.
        search = Task { [weak self, finder] in
            let outcome = await finder.find(track, online: online, allowsPlain: allowsPlain)
            guard !Task.isCancelled else { return }
            self?.finish(outcome, for: track)
        }
    }

    private func finish(_ outcome: LyricsFinder.Outcome, for wanted: MusicToolsTrack) {
        guard isStarted, track == wanted else { return }
        search = nil
        switch outcome {
        case .found(let sheet): phase = .ready(sheet)
        case .missing: phase = .missing
        case .offline: phase = .offline
        case .failed:
            phase = .failed
            failedAt = clock.now()
        }
        advance()
    }

    private func forget() {
        phase = .idle
        current = nil
        offset = 0
        failedAt = nil
        stopTimer()
    }

    private func optionsChanged(from old: LyricsOptions) {
        guard isStarted else { return }
        if options.showsClosedLine != old.showsClosedLine { follow() }
        let wantsMore = options.looksOnline && !old.looksOnline && phase == .offline
        // Plain lyrics stored in Music kept the catalog from being asked.
        var hasOnlyPlain = false
        if case .ready(let sheet) = phase { hasOnlyPlain = !sheet.isSynced && !sheet.isInstrumental }
        let wantsTimed = old.showsPlain && !options.showsPlain && hasOnlyPlain
        // A lookup under way must send nothing more.
        let mustStop = !options.looksOnline && old.looksOnline && phase == .loading
        guard wantsMore || wantsTimed || mustStop else { return }
        search?.cancel()
        search = nil
        // Off screen, it's looked up when the lyrics next show.
        if isShowing { find() } else { phase = .idle }
    }

    // MARK: The cache

    func readCacheUsage() async { cacheUsage = await finder.cache.usage() }

    func clearCache() async {
        await finder.cache.clear()
        await readCacheUsage()
    }

    // MARK: What shows

    var display: Display {
        guard track != nil else { return .hidden }
        let nothing: Display
        switch phase {
        case .idle: return .hidden
        case .loading: nothing = .loading
        case .ready(let sheet) where sheet.isSynced: return .synced(sheet)
        case .ready(let sheet) where !sheet.plain.isEmpty && options.showsPlain: return .plain(sheet.plain)
        case .ready(let sheet): nothing = sheet.isInstrumental ? .instrumental : .none
        case .missing: nothing = .none
        case .offline: nothing = .offline
        case .failed: nothing = .failed
        }
        return options.hidesWhenNone ? .hidden : nothing
    }

    /// The line for the closed notch. Nil unless timed lyrics are playing; a
    /// note where nothing is sung, so the pill keeps its width.
    var closedLine: String? {
        guard wantsClosedLine, isPlaying, case .ready(let sheet) = phase, sheet.isSynced else { return nil }
        guard let current, sheet.lines.indices.contains(current), !sheet.lines[current].text.isEmpty else { return "♪" }
        return sheet.lines[current].text.replacingOccurrences(of: "\n", with: " ")
    }

    var closedActivity: ToolClosedActivity? {
        closedLine.map { ToolClosedActivity(feature: id, symbol: "quote.bubble", text: $0, priority: .ambient) }
    }

    func notchSection(isLive: Bool) -> AnyView? {
        player.track == nil ? nil : AnyView(LyricsSection(module: self, isLive: isLive))
    }

    var settingsView: AnyView? { AnyView(LyricsSettings(module: self)) }
}
