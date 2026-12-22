import Combine
import Foundation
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

    /// Only a first contact may be waiting for the user's permission.
    @Test
    func aPlayerThatEverAnsweredIsRememberedAtTheNextLaunch() {
        let suite = scratchSuite("notchtune.tests.\(UUID().uuidString)")
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let missing = "app.notchtune.tests.not-installed"
        let first = MusicScriptingHandle(bundleID: missing, defaults: defaults)
        #expect(!first.hasAnswered)
        first.noteAnswer()
        #expect(first.hasAnswered)
        #expect(MusicScriptingHandle(bundleID: missing, defaults: defaults).hasAnswered)
        #expect(!MusicScriptingHandle(bundleID: missing + ".other", defaults: defaults).hasAnswered)
    }

    private final class Uptime {
        var now: TimeInterval = 100
    }

    /// One question a hung player didn't answer is enough: the next ones
    /// would each hold the notch up again.
    @Test
    func aTimeoutLeavesThePlayerAloneForAWhile() {
        let uptime = Uptime()
        let watch = MusicResponseWatch(now: { uptime.now })
        func fail(_ status: Int) {
            let error = NSError(domain: NSOSStatusErrorDomain, code: status)
            #expect(watch.eventDidFail(NSAppleEventDescriptor.null().aeDesc!, withError: error) == nil)
        }
        #expect(watch.isResponding)
        // Refused, or no such track: an answer, only not a useful one.
        fail(-1743)
        fail(-1728)
        #expect(watch.isResponding)

        fail(Int(errAETimeout))
        #expect(!watch.isResponding)
        uptime.now += MusicResponseWatch.quietPeriod - 1
        #expect(!watch.isResponding)
        uptime.now += 1
        #expect(watch.isResponding)
    }
}
