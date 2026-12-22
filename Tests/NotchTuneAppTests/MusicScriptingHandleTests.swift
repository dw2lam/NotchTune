import Combine
import Testing
@testable import NotchTuneApp

struct MusicScriptingHandleTests {
    /// Spotify picked in Settings, then uninstalled: every launch crashed.
    @Test
    func anUninstalledPlayerIsJustSilent() {
        let missing = "app.notchtune.tests.not-installed"
        #expect(MusicScriptingHandle(bundleID: missing).app == nil)

        let spotify = MusicSpotifyManager(
            notificationSubject: PassthroughSubject<MusicAlertItem, Never>(),
            bundleID: missing
        )
        #expect(!spotify.isPlaying)
        #expect(spotify.getTrackInfo().isEmpty())
        #expect(spotify.getCurrentSeekerPosition() == 0)
        spotify.playPause()
        spotify.setVolume(volume: 10)
    }
}
