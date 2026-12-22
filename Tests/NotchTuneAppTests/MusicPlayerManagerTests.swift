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

    var appName: String { "Apple Music" }
    var appPath: URL { URL(fileURLWithPath: "/dev/null") }
    var appNotification: String { "app.notchtune.tests.scripted-player" }
    var bundleId: String { "app.notchtune.tests.scripted-player" }
    var defaultAlbumArt: NSImage { NSImage() }
    var playerPosition: Double? { responding ? 81 : nil }
    var isResponding: Bool { responding }
    var isPlaying: Bool { responding && playing }
    var volume: CGFloat { 50 }
    var isLikeAuthorized: Bool { false }
    var shuffleIsOn: Bool { false }
    var shuffleContextEnabled: Bool { true }
    var repeatContextEnabled: Bool { true }
    var playbackSeekerEnabled: Bool { true }

    func getTrackInfo() -> PlayerTrack {
        if hangsOnNextTrackQuestion { responding = false }
        var track = PlayerTrack()
        guard responding else { return track }
        track.title = title
        track.artist = "Juniper Coast"
        track.album = "Night Swims"
        track.duration = 236
        return track
    }

    func getAlbumArt(completion: @escaping @Sendable (MusicFetchedAlbumArt?) -> Void) {}
    func playPause() {}
    func previousTrack() {}
    func nextTrack() {}
    func toggleLoveTrack() -> Bool { false }
    func setShuffle(shuffleIsOn: Bool) -> Bool { shuffleIsOn }
    func setRepeat(repeatIsOn: Bool) -> Bool { repeatIsOn }
    func getCurrentSeekerPosition() -> Double { responding ? 81 : 0 }
    func seekTrack(seekerPosition: CGFloat) {}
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
