import os
import SwiftUI
import Combine
import Observation

let musicConnectedAppDefaultsKey = "music.connectedApp"

@MainActor
@Observable
final class MusicPlayerManager {
    static let connectedAppKey = musicConnectedAppDefaultsKey
    static let noPlaybackPositionPlaceholder = "--:--"

    private var musicApp: (any MusicPlayerProtocol)!
    private var playerAppProvider: MusicPlayerAppProvider!
    @ObservationIgnored private let harness: MusicHarnessOverride?

    /// What the empty state offers to play from the selected player.
    let library: MusicLibraryBrowser

    var name: String { musicApp.appName }
    var isRunning: Bool { musicApp.isRunning() }

    let notificationSubject = PassthroughSubject<MusicAlertItem, Never>()

    // Track state
    var track = PlayerTrack()
    var isPlaying = false
    var isLoved = false

    // Seeker
    var seekerPosition: CGFloat = 0
    var isDraggingPlaybackPositionView = false

    // Playback settings
    var shuffleIsOn = false
    var shuffleContextEnabled = false
    var repeatIsOn = false
    var repeatContextEnabled = false

    // Playback time
    var formattedDuration = MusicPlayerManager.noPlaybackPositionPlaceholder
    var formattedPlaybackPosition = MusicPlayerManager.noPlaybackPositionPlaceholder

    // Connected app name for display
    var connectedAppName: String { musicApp.appName }

    var onTrackChange: ((PlayerTrack) -> Void)?
    var onPlaybackStateChange: ((Bool) -> Void)?
    var onAlbumArtUpdated: ((PlayerTrack) -> Void)?

    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var timerCancellable: AnyCancellable?
    @ObservationIgnored private var userDefaultsObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var appQuitObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var albumArtFetchGeneration: UInt64 = 0

    init(
        harness: MusicHarnessOverride? = .current,
        provider: MusicPlayerAppProvider? = nil,
        workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.harness = harness
        let store: MusicLibraryStore
        let makeBackend: (MusicPlayerKind) -> any MusicLibraryBackend
        if let harness {
            store = MusicLibraryStore(fileURL: nil, seed: harness.seedArchive)
            makeBackend = { MusicHarnessLibraryBackend(kind: $0, override: harness) }
        } else {
            store = MusicLibraryStore(fileURL: MusicLibraryStore.defaultFileURL())
            makeBackend = MusicLibraryBrowser.liveBackend
        }
        library = MusicLibraryBrowser(
            player: harness?.player ?? MusicPlayerKind.selected(),
            store: store,
            metadataResolver: harness == nil ? SpotifyOEmbedResolver() : nil,
            makeBackend: makeBackend
        )
        if let harness {
            if let section = harness.section { library.section = section }
            if let anchor = harness.scrollAnchor { library.scrollAnchors[library.section] = anchor }
            if let query = harness.query {
                library.beginSearch()
                library.updateQuery(query)
            }
        }
        playerAppProvider = provider
            ?? MusicPlayerAppProvider(notificationSubject: notificationSubject, harness: harness)
        setupMusicApp()
        // A player that crashes or is force quit never says "Stopped".
        appQuitObserver = workspaceNotifications.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dropTrackIfThePlayerQuit()
            }
        }
        playStateOrTrackDidChange(nil)
    }

    // MARK: - Setup

    private func setupMusicApp() {
        musicApp = playerAppProvider.getPlayerApp()
        setupObservers()
        // The player sends nothing when it's allowed in System Settings, so
        // what it's playing would stay unread until the next track change.
        library.onAutomationRestored = { [weak self] in
            self?.playStateOrTrackDidChange(nil)
        }
    }

    func setupObservers() {
        cleanupObservers()

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(playStateOrTrackDidChange),
            name: NSNotification.Name(rawValue: musicApp.appNotification),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        userDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleConnectedAppChange()
            }
        }
    }

    private func cleanupObservers() {
        DistributedNotificationCenter.default().removeObserver(self)
        cancellables.removeAll()
        if let userDefaultsObserver {
            NotificationCenter.default.removeObserver(userDefaultsObserver)
        }
        userDefaultsObserver = nil
    }

    private func handleConnectedAppChange() {
        // Harness runs pin a fake player; Settings changes don't apply.
        guard harness == nil else { return }
        let currentApp = UserDefaults.standard.string(forKey: musicConnectedAppDefaultsKey) ?? "none"
        let newAppName: String
        switch currentApp {
        case "spotify":    newAppName = "Spotify"
        case "appleMusic": newAppName = "Apple Music"
        default:           newAppName = "None"
        }
        guard newAppName != connectedAppName else { return }
        setupMusicApp()
        library.setPlayer(MusicPlayerKind(appName: connectedAppName))
        playStateOrTrackDidChange(nil)
    }

    // MARK: - Notification handlers

    private func dropTrackIfThePlayerQuit() {
        guard !track.isEmpty(), !musicApp.isRunning() else { return }
        playStateOrTrackDidChange(nil)
    }

    @objc func playStateOrTrackDidChange(_ sender: NSNotification?) {
        let musicAppKilled = sender?.userInfo?["Player State"] as? String == "Stopped"
        let isRunningFromNotification = !musicAppKilled && isRunning

        if musicAppKilled || !musicApp.isRunning() {
            track = PlayerTrack()
            timerCancellable?.cancel()
            timerCancellable = nil
            unansweredRetry = nil
            return
        }

        guard let notificationTrack = readPlayer() else {
            readAgainOnceThePlayerAnswers()
            return
        }
        updateFormattedDuration()

        if track == notificationTrack { return }

        getPlaybackSettingInfo()
        getRepeatState()
        getNewSongInfo(notificationTrack)
        noteObservedTrack()
        onTrackChange?(track)
        _ = isRunningFromNotification
    }

    /// The play state (applied) and the track, or `nil` from a player that
    /// isn't answering: what the notch shows then stays as it is.
    private func readPlayer() -> PlayerTrack? {
        guard musicApp.isResponding else { return nil }
        let polledState = musicApp.isPlaying
        let polledTrack = musicApp.getTrackInfo()
        guard musicApp.isResponding else { return nil }
        unansweredRetry = nil
        applyPolledPlayState(polledState)
        return polledTrack
    }

    @ObservationIgnored private var unansweredRetry: Task<Void, Never>?

    /// Once, not until it works: each try can hold the notch up for seconds.
    /// The player's own next notification reads it anyway.
    private func readAgainOnceThePlayerAnswers() {
        guard unansweredRetry == nil else { return }
        unansweredRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MusicResponseWatch.quietPeriod + 1))
            self?.playStateOrTrackDidChange(nil)
        }
    }

    /// A new track started: remember it for the empty state's "Recent" list
    /// (Spotify only; one extra Apple Event per track change, never per poll).
    private func noteObservedTrack() {
        guard !track.isEmpty(), library.player == .spotify,
              let identity = musicApp.currentTrackIdentity() else { return }
        track.playbackURI = identity.playbackURI
        track.artworkURL = identity.artworkURL
        library.recordNowPlaying(track)
    }

    // MARK: - Media & Playback

    /// The state the play/pause button just asked for, until the player
    /// reports it (or `PendingPlayState.window` passes).
    @ObservationIgnored private var pendingPlayState: PendingPlayState?

    struct PendingPlayState: Equatable {
        /// How long a poll may disagree before the player is believed: Spotify
        /// and Music take a moment to act on the command.
        static let window: TimeInterval = 1.5

        var isPlaying: Bool
        var until: Date
    }

    /// What a poll does to `isPlaying`. Right after a toggle, the player can
    /// still report the old state for a poll or two, which flipped the icon
    /// back and then forward again; that stale answer is ignored until the
    /// player agrees or the window runs out.
    static func resolvePolledPlayState(
        polled: Bool,
        current: Bool,
        pending: PendingPlayState?,
        now: Date
    ) -> (isPlaying: Bool, pending: PendingPlayState?) {
        guard let pending, now < pending.until else {
            return (polled, nil)
        }
        if polled == pending.isPlaying {
            return (polled, nil)
        }
        return (current, pending)
    }

    private func applyPolledPlayState(_ polled: Bool) {
        let resolved = Self.resolvePolledPlayState(
            polled: polled,
            current: isPlaying,
            pending: pendingPlayState,
            now: Date()
        )
        pendingPlayState = resolved.pending
        if resolved.isPlaying != isPlaying {
            isPlaying = resolved.isPlaying
            onPlaybackStateChange?(isPlaying)
        }
    }

    func getPlaybackSettingInfo() {
        let shuffle = musicApp.shuffleIsOn
        let canShuffle = musicApp.shuffleContextEnabled
        let canRepeat = musicApp.repeatContextEnabled
        guard musicApp.isResponding else { return }
        shuffleIsOn = shuffle
        shuffleContextEnabled = canShuffle
        repeatContextEnabled = canRepeat
    }

    /// Asked for with each new track and when the controls come on screen,
    /// not on every poll: it rarely changes.
    private func getRepeatState() {
        let isOn = musicApp.repeatIsOn
        guard musicApp.isResponding else { return }
        repeatIsOn = isOn
    }

    func getNewSongInfo(_ polled: PlayerTrack) {
        var updatedPolled = polled
        updatedPolled.clearAlbumArt()

        withAnimation(MusicConstants.mainAnimation) {
            getCurrentSeekerPosition()
            track = updatedPolled
        }
        if !updatedPolled.isEmpty() {
            fetchAlbumArt(for: updatedPolled)
        }
        updateFormattedDuration()
    }

    func fetchAlbumArt(for expectedTrack: PlayerTrack? = nil, retryCount: Int = 5) {
        albumArtFetchGeneration &+= 1
        let generation = albumArtFetchGeneration
        let expected = expectedTrack ?? track

        musicApp.getAlbumArt { result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard generation == self.albumArtFetchGeneration else { return }
                guard self.track.matchesMetadata(expected) else { return }

                if let result {
                    self.updateAlbumArt(newAlbumArt: result)
                } else if retryCount > 0 {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard generation == self.albumArtFetchGeneration else { return }
                    guard self.track.matchesMetadata(expected) else { return }
                    self.fetchAlbumArt(for: expected, retryCount: retryCount - 1)
                }
            }
        }
    }

    /// Twice the widest cover the notch shows (`NotchCardMetrics.cover`) and some to spare.
    /// A cover from a music library can be 3000 pixels wide, 36 MB decoded.
    static let albumArtMaxPixels = 640

    func updateAlbumArt(newAlbumArt: MusicFetchedAlbumArt) {
        let cover = newAlbumArt.nsImage.musicScaled(toFit: Self.albumArtMaxPixels)
        withAnimation {
            track.avgAlbumColor = Color(nsColor: cover.musicAverageColor ?? .gray)
            track.nsAlbumArt = cover
            track.albumArt = cover === newAlbumArt.nsImage ? newAlbumArt.image : Image(nsImage: cover)
            track.artworkVersion &+= 1
        }
        onAlbumArtUpdated?(track)
    }

    // MARK: - Controls

    func togglePlayPause() {
        isPlaying = !isPlaying
        pendingPlayState = PendingPlayState(
            isPlaying: isPlaying,
            until: Date().addingTimeInterval(PendingPlayState.window)
        )
        musicApp.playPause()
        onPlaybackStateChange?(isPlaying)
    }

    func previousTrack() {
        if track.isPodcast {
            skip(by: -MusicConstants.podcastRewindDurationSec)
        } else {
            musicApp.previousTrack()
        }
    }

    func nextTrack() {
        if track.isPodcast {
            skip(by: MusicConstants.podcastRewindDurationSec)
        } else {
            musicApp.nextTrack()
        }
    }

    private func skip(by seconds: Double) {
        // With no controls on screen nothing follows the position, and the
        // last one known can be minutes old.
        if timerCancellable == nil {
            getCurrentSeekerPosition()
            guard musicApp.isResponding else { return }
        }
        let end = track.duration > 0 ? track.duration : .infinity
        seekerPosition = min(max(seekerPosition + seconds, 0), end)
        seekTrack()
    }

    func toggleLoveTrack() { isLoved = musicApp.toggleLoveTrack() }
    func setShuffle() { shuffleIsOn = musicApp.setShuffle(shuffleIsOn: shuffleIsOn) }
    func setRepeat() { repeatIsOn = musicApp.setRepeat(repeatIsOn: repeatIsOn) }

    // MARK: - Seeker

    func getCurrentSeekerPosition() {
        guard musicApp.isRunning(), !isDraggingPlaybackPositionView else { return }
        let position = musicApp.getCurrentSeekerPosition()
        guard musicApp.isResponding else { return }
        seekerPosition = position
        updateFormattedPlaybackPosition()
    }

    func seekTrack() { musicApp.seekTrack(seekerPosition: seekerPosition) }

    func updateFormattedPlaybackPosition() {
        guard musicApp.playerPosition != nil, !isDraggingPlaybackPositionView else { return }
        formattedPlaybackPosition = formattedTimestamp(seekerPosition)
    }

    func updateFormattedDuration() { formattedDuration = formattedTimestamp(track.duration) }

    func draggingPlaybackPosition() { formattedPlaybackPosition = formattedTimestamp(seekerPosition) }

    // MARK: - Timer

    /// Views that show the playback position (the full controls, the
    /// library's mini controls). Counted, not on/off: during a cross-fade
    /// the outgoing view's end lands after the incoming view's begin.
    private var positionUpdateClients = 0

    func beginPositionUpdates() {
        positionUpdateClients += 1
        guard positionUpdateClients == 1 else { return }
        getCurrentSeekerPosition()
        if musicApp.isRunning() { getRepeatState() }
        startTimer()
    }

    func endPositionUpdates() {
        guard positionUpdateClients > 0 else { return }
        positionUpdateClients -= 1
        if positionUpdateClients == 0 { stopTimer() }
    }

    private func startTimer() {
        guard musicApp.isRunning() else { return }
        timerCancellable?.cancel()
        timerCancellable = Timer.publish(every: 1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self else { return }
                // Always poll track / play-state (drives resume + the album-art
                // flip). While paused the seeker/volume/settings are frozen, so
                // skip those Apple Events — they'd return identical values.
                self.pollForTrackChanges()
                guard self.isPlaying else { return }
                self.getCurrentSeekerPosition()
                self.getPlaybackSettingInfo()
            }
    }

    private func stopTimer() {
        timerCancellable?.cancel()
        timerCancellable = nil
    }

    private func pollForTrackChanges() {
        guard musicApp.isRunning(), let polled = readPlayer() else { return }
        guard polled.title != track.title || polled.artist != track.artist ||
              polled.album != track.album || polled.duration != track.duration else { return }
        
        var updatedPolled = polled
        updatedPolled.clearAlbumArt()

        withAnimation(MusicConstants.mainAnimation) {
            track = updatedPolled
        }
        noteObservedTrack()
        onTrackChange?(updatedPolled)
        updateFormattedDuration()
        if !updatedPolled.isEmpty() {
            fetchAlbumArt(for: updatedPolled)
        }
    }

    // MARK: - Open music app

    func openMusicApp() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: musicApp.appPath, configuration: configuration)
    }

    // MARK: - Connected app

    func switchToAppleMusic() {
        UserDefaults.standard.set("appleMusic", forKey: Self.connectedAppKey)
    }

    func switchToSpotify() {
        UserDefaults.standard.set("spotify", forKey: Self.connectedAppKey)
    }

    func switchToNone() {
        UserDefaults.standard.set("none", forKey: Self.connectedAppKey)
    }

    var isMusicEnabled: Bool { connectedAppName != "None" }

    /// The selected player, `nil` for None.
    var playerKind: MusicPlayerKind? { MusicPlayerKind(appName: connectedAppName) }

    /// A real track is loaded in a running player. When false the Music tab
    /// shows the "Nothing playing" chooser instead of transport controls.
    var hasNowPlaying: Bool {
        isMusicEnabled && !track.isEmpty() && isRunning
    }

    /// Whether the current track's real cover has arrived.
    var hasAlbumArt: Bool {
        track.nsAlbumArt.size.width > 0 && track.nsAlbumArt.size.height > 0
    }

    var isSpotifyAvailable: Bool {
        FileManager.default.fileExists(atPath: "/Applications/Spotify.app")
    }

    // MARK: - Helpers

    func isLikeAuthorized() -> Bool { musicApp.isLikeAuthorized }

    private func formattedTimestamp(_ number: CGFloat) -> String {
        let formatter: DateComponentsFormatter = number >= 3600
            ? .musicPlaybackTimeWithHours : .musicPlaybackTime
        return formatter.string(from: Double(number)) ?? Self.noPlaybackPositionPlaceholder
    }
}

