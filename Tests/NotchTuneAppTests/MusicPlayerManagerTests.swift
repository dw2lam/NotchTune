import AppKit
import Combine
import Testing
@testable import NotchTuneApp

/// A player the tests can quit, relaunch and silence.
private final class ScriptedPlayer: MusicPlayerProtocol {
    var notificationSubject = PassthroughSubject<MusicAlertItem, Never>()
    var running = true
    /// Hung: like the real ones, every answer is then empty.
    var responding = true
    /// Stops answering at the next question about the track.
    var hangsOnNextTrackQuestion = false
    var playing = true
    var title = "Still Water"
    var duration: CGFloat = 236
    var position = 81.0
    private(set) var seeks: [CGFloat] = []

    var appName: String { "Apple Music" }
    var appPath: URL { URL(fileURLWithPath: "/dev/null") }
    var appNotification: String { "app.notchtune.tests.scripted-player" }
    var bundleId: String { "app.notchtune.tests.scripted-player" }
    var defaultAlbumArt: NSImage { NSImage() }
    var playerPosition: Double? { responding ? position : nil }
    var isResponding: Bool { responding }
    var isPlaying: Bool { responding && playing }
    var volume: CGFloat { 50 }
    var isLikeAuthorized: Bool { false }
    var shuffleIsOn: Bool { false }
    var shuffleContextEnabled: Bool { true }
    var repeating = false
    var repeatIsOn: Bool { responding && repeating }
    var repeatContextEnabled: Bool { true }
    var playbackSeekerEnabled: Bool { true }

    func getTrackInfo() -> PlayerTrack {
        if hangsOnNextTrackQuestion { responding = false }
        var track = PlayerTrack()
        guard responding else { return track }
        track.title = title
        track.artist = "Juniper Coast"
        track.album = "Night Swims"
        track.duration = duration
        return track
    }

    func getAlbumArt(completion: @escaping @Sendable (MusicFetchedAlbumArt?) -> Void) {}
    func playPause() {}
    func previousTrack() {}
    func nextTrack() {}
    func toggleLoveTrack() -> Bool { false }
    func setShuffle(shuffleIsOn: Bool) -> Bool { shuffleIsOn }
    func setRepeat(repeatIsOn: Bool) -> Bool {
        repeating = !repeatIsOn
        return repeating
    }
    func getCurrentSeekerPosition() -> Double { responding ? position : 0 }
    func seekTrack(seekerPosition: CGFloat) {
        seeks.append(seekerPosition)
        position = seekerPosition
    }
    func setVolume(volume: Int) {}
    func isRunning() -> Bool { running }
}

private final class ScriptedProvider: MusicPlayerAppProvider {
    let player: ScriptedPlayer

    init(_ player: ScriptedPlayer) {
        self.player = player
        super.init(notificationSubject: player.notificationSubject)
    }

    override func getPlayerApp() -> any MusicPlayerProtocol { player }
}

struct PlayerTrackTests {
    private func isPodcast(_ uri: String?, minutes: CGFloat) -> Bool {
        var track = PlayerTrack()
        track.playbackURI = uri
        track.duration = minutes * 60
        return track.isPodcast
    }

    /// A long movement or a live recording lost its next and previous buttons.
    @Test
    func spotifySaysWhatIsAnEpisode() {
        #expect(!isPodcast("spotify:track:6GyFP1nfCDB8lbD2bG0Hq9", minutes: 20))
        #expect(isPodcast("spotify:episode:512ojhOuo1ktJprKbVcKyQ", minutes: 10))
        #expect(isPodcast("spotify:local:Show:Season+1:Pilot:2400", minutes: 40))
        #expect(isPodcast(nil, minutes: 40) && !isPodcast(nil, minutes: 4))
    }
}

@MainActor
struct MusicPlayerManagerTests {
    private let player = ScriptedPlayer()
    private let workspace = NotificationCenter()

    private func makeManager() throws -> MusicPlayerManager {
        let harness = try #require(MusicHarnessOverride(environment: ["NOTCHTUNE_HARNESS_SCENARIO": "unit-tests"]))
        return MusicPlayerManager(
            harness: harness,
            provider: ScriptedProvider(player),
            workspaceNotifications: workspace
        )
    }

    private func someAppQuit() async {
        workspace.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        for _ in 0..<20 { await Task.yield() }
    }

    /// A player that crashes or is force quit says nothing itself, and the
    /// closed notch kept its cover and bars.
    @Test
    func aCrashedPlayerLeavesTheNotch() async throws {
        let manager = try makeManager()
        #expect(manager.track.title == "Still Water")
        player.running = false
        await someAppQuit()
        #expect(manager.track.isEmpty())
    }

    @Test
    func anotherAppQuittingChangesNothing() async throws {
        let manager = try makeManager()
        await someAppQuit()
        #expect(manager.track.title == "Still Water")
        #expect(manager.isPlaying)
    }

    /// A hung player's empty answers aren't "nothing playing".
    @Test
    func aHungPlayerKeepsWhatWasPlaying() throws {
        let manager = try makeManager()
        manager.getCurrentSeekerPosition()
        player.responding = false
        manager.playStateOrTrackDidChange(nil)
        manager.getCurrentSeekerPosition()
        #expect(manager.track.title == "Still Water")
        #expect(manager.isPlaying)
        #expect(manager.seekerPosition == 81)

        player.responding = true
        player.title = "Low Tide"
        manager.playStateOrTrackDidChange(nil)
        #expect(manager.track.title == "Low Tide")
    }

    /// Repeat already on in the player: one click turns it off.
    @Test
    func repeatShowsWhatThePlayerIsSetTo() throws {
        player.repeating = true
        let manager = try makeManager()
        #expect(manager.repeatIsOn)
        manager.setRepeat()
        #expect(!player.repeating && !manager.repeatIsOn)

        // Changed in the player while the controls were off screen.
        player.repeating = true
        manager.beginPositionUpdates()
        #expect(manager.repeatIsOn)
        manager.endPositionUpdates()
        player.responding = false
        manager.beginPositionUpdates()
        #expect(manager.repeatIsOn)
        manager.endPositionUpdates()
    }

    /// A swipe on the closed notch: nothing has followed the position since
    /// the controls were last on screen.
    @Test
    func aSwipeSkipsFromWhereTheEpisodeIsNow() throws {
        player.duration = 3600
        player.position = 60
        let manager = try makeManager()
        manager.beginPositionUpdates()
        manager.endPositionUpdates()

        player.position = 600
        manager.nextTrack()
        #expect(player.seeks == [615])
        player.position = 5
        manager.previousTrack()
        #expect(player.seeks.last == 0)
        player.position = 3595
        manager.nextTrack()
        #expect(player.seeks.last == 3600)

        // A hung player can't say where it is.
        player.responding = false
        manager.nextTrack()
        #expect(player.seeks.count == 3)
    }

    @Test
    func aPlayerThatHangsHalfwayKeepsWhatWasPlaying() throws {
        let manager = try makeManager()
        player.playing = false
        player.hangsOnNextTrackQuestion = true
        manager.playStateOrTrackDidChange(nil)
        #expect(manager.track.title == "Still Water")
        #expect(manager.isPlaying)
    }
}
