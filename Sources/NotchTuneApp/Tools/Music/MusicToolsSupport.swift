import AppKit
import Observation
import SwiftUI

/// The playing track, as the lyrics and the equalizer need it.
struct MusicToolsTrack: Hashable, Sendable {
    var title: String
    var artist: String
    var album: String
    /// Whole seconds: players report the same track a few milliseconds apart.
    var duration: Double
    var player: MusicPlayerKind
    /// `spotify:track:…`, when the player gives one.
    var uri: String?

    init(title: String, artist: String, album: String, duration: Double, player: MusicPlayerKind, uri: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration.isFinite ? duration.rounded() : 0
        self.player = player
        self.uri = uri
    }

    /// The uri arrives a moment after the rest of the track.
    static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.artist == b.artist && a.album == b.album && a.duration == b.duration && a.player == b.player
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(title)
        hasher.combine(artist)
        hasher.combine(album)
        hasher.combine(duration)
    }

    /// Spoken episodes and adverts have no lyrics to look up.
    var isSong: Bool {
        guard let uri else { return true }
        return !["spotify:episode:", "spotify:show:", "spotify:ad:"].contains { uri.hasPrefix($0) }
    }
}

/// What the Music tab's player is doing. Every property is observable, so
/// following it costs nothing until something changes.
@MainActor
protocol MusicToolsPlayer: AnyObject {
    var track: MusicToolsTrack? { get }
    var isPlaying: Bool { get }
    /// The last position the player reported. The Music tab's own controls
    /// keep it current while they're on screen.
    var position: Double { get }
    var isScrubbing: Bool { get }
    /// The cover's average colour; nil until there's a cover.
    var artworkColor: NSColor? { get }
    /// The notch is closed, on screen, and free to show the music pill.
    var showsClosedPill: Bool { get }
    /// Asks the player where it is now.
    func samplePosition() -> Double
}

@MainActor
final class LiveMusicToolsPlayer: MusicToolsPlayer {
    private let model: () -> AppModel?
    private var manager: MusicPlayerManager? { model()?.playerManager }

    init(model: @escaping () -> AppModel?) { self.model = model }

    var track: MusicToolsTrack? {
        guard let manager, let kind = manager.playerKind, !manager.track.isEmpty() else { return nil }
        let track = manager.track
        return MusicToolsTrack(
            title: track.title, artist: track.artist, album: track.album,
            duration: Double(track.duration), player: kind, uri: track.playbackURI
        )
    }

    var isPlaying: Bool { manager?.isPlaying ?? false }
    var position: Double { Double(manager?.seekerPosition ?? 0) }
    var isScrubbing: Bool { manager?.isDraggingPlaybackPositionView ?? false }

    var artworkColor: NSColor? {
        guard let manager, manager.hasAlbumArt else { return nil }
        return NSColor(manager.track.avgAlbumColor)
    }

    var showsClosedPill: Bool {
        guard let model = model() else { return false }
        return model.notchStatus != .opened && !model.isOverlayDisplayFullscreen && model.agentsAreIdle
            && model.hasClosedMusicPresence
    }

    func samplePosition() -> Double {
        manager?.getCurrentSeekerPosition()
        return position
    }
}

/// Reads observable values now and again each time one of them changes.
/// There's no polling and, once stopped, nothing left behind.
@MainActor
final class MusicToolsFollower {
    private var generation = 0
    private(set) var isFollowing = false

    /// `apply` runs outside the tracking, so it may read (and change)
    /// anything without following it.
    func start<Reading>(_ read: @escaping @MainActor () -> Reading, apply: @escaping @MainActor (Reading) -> Void) {
        generation += 1
        isFollowing = true
        follow(generation, read, apply)
    }

    func stop() {
        generation += 1
        isFollowing = false
    }

    private func follow<Reading>(
        _ mine: Int, _ read: @escaping @MainActor () -> Reading, _ apply: @escaping @MainActor (Reading) -> Void
    ) {
        let reading = withObservationTracking(read) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == mine else { return }
                self.follow(mine, read, apply)
            }
        }
        apply(reading)
    }
}

typealias MusicToolsCancel = @MainActor () -> Void

/// One-shot timers and the clock, replaceable in tests.
struct MusicToolsClock {
    /// Seconds on a clock that never jumps.
    var now: @MainActor () -> TimeInterval
    var after: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> MusicToolsCancel

    @MainActor static let live = MusicToolsClock(
        now: { ProcessInfo.processInfo.systemUptime },
        after: { delay, action in
            let timer = Timer(timeInterval: max(0, delay), repeats: false) { _ in
                MainActor.assumeIsolated(action)
            }
            timer.tolerance = min(0.05, max(0.01, delay * 0.05))
            RunLoop.main.add(timer, forMode: .common)
            return { timer.invalidate() }
        }
    )
}

/// Whether anyone could be looking at the notch: false while the displays
/// sleep, the screen is locked or another user is in front.
@MainActor
final class MusicToolsScreen {
    private let workspace: NotificationCenter
    private let session: NotificationCenter
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var isAsleep = false, isLocked = false, isAway = false

    var isAwake: Bool { !isAsleep && !isLocked && !isAway }

    init(
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        session: NotificationCenter = DistributedNotificationCenter.default()
    ) {
        self.workspace = workspace
        self.session = session
    }

    func start(_ onChange: @escaping @MainActor () -> Void) {
        guard observers.isEmpty else { return }
        observe(workspace, NSWorkspace.screensDidSleepNotification, onChange) { $0.isAsleep = true }
        observe(workspace, NSWorkspace.screensDidWakeNotification, onChange) { $0.isAsleep = false }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification, onChange) { $0.isAway = true }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification, onChange) { $0.isAway = false }
        observe(session, Notification.Name("com.apple.screenIsLocked"), onChange) { $0.isLocked = true }
        observe(session, Notification.Name("com.apple.screenIsUnlocked"), onChange) { $0.isLocked = false }
    }

    func stop() {
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        isAsleep = false
        isLocked = false
        isAway = false
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name,
        _ onChange: @escaping @MainActor () -> Void, _ note: @escaping @MainActor (MusicToolsScreen) -> Void
    ) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let before = self.isAwake
                note(self)
                if self.isAwake != before { onChange() }
            }
        }))
    }
}
