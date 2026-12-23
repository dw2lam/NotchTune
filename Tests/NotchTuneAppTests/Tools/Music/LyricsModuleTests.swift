import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct LyricsModuleTests {
    @MainActor
    private final class Rig {
        let player = FakeMusicToolsPlayer()
        let clock = FakeMusicToolsClock()
        let server: FakeLyricsServer
        let folder = scratchMusicToolsFolder()
        let notices = NotificationCenter()
        let context: ToolContext
        let module: LyricsModule

        init(
            _ defaults: UserDefaults, replies: [LyricsReply] = [FakeLyricsServer.found()], stored: String? = nil,
            settle: Duration = .zero
        ) {
            server = FakeLyricsServer(replies)
            context = musicToolsContext(defaults)
            var finder = server.finder(folder: folder, stored: stored)
            finder.settle = settle
            module = LyricsModule(
                context: context, player: player, finder: finder,
                clock: clock.clock, screen: isolatedMusicToolsScreen(notices))
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func show() async {
            module.start()
            module.setTabShowing(true)
            await found()
        }

        func found() async {
            await musicToolsSettle()
            await module.search?.value
            await musicToolsSettle()
        }
    }

    @Test
    func oneTimerWaitsForTheNextLine() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.player.actualPosition = 5
            await rig.show()
            #expect(rig.module.current == nil && rig.clock.waiting == 1)
            #expect(abs((rig.clock.nextDelay ?? 0) - 5.01) < 0.001)
            rig.clock.advance(by: 5.02)
            #expect(rig.module.current == 0 && rig.clock.waiting == 1)
            rig.player.actualPosition = 20.02
            rig.clock.advance(by: 10)
            #expect(rig.module.current == 1)
            // Past the last line there's nothing to wait for.
            rig.player.actualPosition = 85
            rig.player.position = 85
            await musicToolsSettle()
            #expect(rig.module.current == 7 && rig.clock.waiting == 0)
        }
    }

    @Test
    func nothingWaitsWhilePausedHiddenOrAsleep() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.player.actualPosition = 12
            await rig.show()
            #expect(rig.module.current == 0 && rig.clock.waiting == 1)

            rig.player.isPlaying = false
            await musicToolsSettle()
            #expect(rig.clock.waiting == 0)
            rig.player.actualPosition = 33
            rig.player.isPlaying = true
            await musicToolsSettle()
            #expect(rig.module.current == 2 && rig.clock.waiting == 1)

            rig.module.setTabShowing(false)
            #expect(rig.clock.waiting == 0 && !rig.module.isFollowing)
            rig.module.setTabShowing(true)
            #expect(rig.clock.waiting == 1)

            rig.notices.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            #expect(rig.clock.waiting == 0 && !rig.module.isFollowing)
            rig.notices.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            #expect(rig.clock.waiting == 1)

            rig.module.stop()
            #expect(rig.clock.waiting == 0 && !rig.module.isFollowing && rig.module.phase == .idle)
            rig.player.isPlaying = false
            rig.notices.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            await musicToolsSettle()
            #expect(rig.clock.waiting == 0)
            #expect(rig.server.count == 1)
        }
    }

    /// On, but with nothing on screen: no lookups, no player calls.
    @Test
    func nothingHappensUntilItShows() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.module.start()
            rig.player.track = .other
            await rig.found()
            #expect(rig.server.count == 0 && rig.player.samples == 0 && rig.clock.waiting == 0 && !rig.module.isFollowing)
        }
    }

    @Test
    func eachTrackIsLookedUpOnce() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults, replies: [
                FakeLyricsServer.found(), FakeLyricsServer.found(LyricsCatalogTests.answer(title: "Second Fixture", duration: 200)),
            ])
            await rig.show()
            // The uri comes a moment after the rest and isn't a new track.
            rig.player.track?.uri = "spotify:track:1"
            await rig.found()
            #expect(rig.server.count == 1 && rig.module.phase != .loading)
            rig.player.track = .other
            await rig.found()
            #expect(rig.server.count == 2 && rig.module.track == .other)
            rig.player.track = .sample
            await rig.found()
            #expect(rig.server.count == 2)
            guard case .synced = rig.module.display else { Issue.record("\(rig.module.display)"); return }
        }
    }

    @Test
    func aSeekMovesTheLineAndSmallDriftDoesNot() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.player.actualPosition = 11
            await rig.show()
            let samples = rig.player.samples
            rig.clock.advance(by: 1)
            rig.player.position = 12.1
            await musicToolsSettle()
            #expect(rig.module.current == 0 && rig.clock.waiting == 1)
            rig.player.isScrubbing = true
            rig.player.position = 70
            await musicToolsSettle()
            #expect(rig.module.current == 0)
            rig.player.isScrubbing = false
            await musicToolsSettle()
            #expect(rig.module.current == 6 && rig.player.samples == samples)
        }
    }

    @Test
    func theTimingIsKeptPerTrack() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.player.actualPosition = 19.6
            await rig.show()
            #expect(rig.module.current == 0)
            rig.module.nudge(by: -LyricsOffsets.step)
            rig.module.nudge(by: -LyricsOffsets.step)
            #expect(rig.module.offset == -0.5 && rig.module.current == 1)
            let keys = defaults.stringArray(forKey: LyricsOffsets.key) ?? []
            #expect(keys.count == 1 && !keys[0].contains("Harbour"))

            let again = Rig(defaults)
            await again.show()
            #expect(again.module.offset == -0.5)
            again.module.resetOffset()
            #expect(again.module.offset == 0 && defaults.stringArray(forKey: LyricsOffsets.key) == [])
        }
        var offsets = LyricsOffsets()
        for number in 0..<300 {
            offsets[MusicToolsTrack(title: "\(number)", artist: "A", album: "", duration: 1, player: .spotify)] = 99
        }
        #expect(offsets.entries.count == LyricsOffsets.maximumTracks)
        #expect(offsets[MusicToolsTrack(title: "299", artist: "A", album: "", duration: 1, player: .spotify)] == LyricsOffsets.limit)
    }

    @Test
    func optionsDecideWhatShows() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults, replies: [FakeLyricsServer.found(LyricsCatalogTests.answer(synced: nil, plain: PlaceholderLyrics.plain))])
            await rig.show()
            #expect(rig.module.display == .plain(PlaceholderLyrics.plain) && rig.clock.waiting == 0)
            rig.module.options.showsPlain = false
            await rig.found()
            #expect(rig.module.display == .none && rig.server.count == 1)
            rig.module.options.hidesWhenNone = true
            #expect(rig.module.display == .hidden)

            let again = LyricsOptions(defaults)
            #expect(again == rig.module.options && !again.showsPlain && again.hidesWhenNone)
            defaults.set("enormous", forKey: LyricsOptions.key("textSize"))
            defaults.set("maybe", forKey: LyricsOptions.key("online"))
            #expect(LyricsOptions(defaults).textSize == .medium && LyricsOptions(defaults).looksOnline)
        }
    }

    @Test
    func lookingOnlineIsAChoice() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.module.options.looksOnline = false
            await rig.show()
            #expect(rig.module.display == .offline && rig.server.count == 0)
            rig.module.lookOnline()
            await rig.found()
            #expect(rig.server.count == 1)
            guard case .synced = rig.module.display else { Issue.record("\(rig.module.display)"); return }
        }
    }

    /// Turned off while a lookup waits its turn: nothing is sent any more.
    @Test
    func turningTheLookupOffStopsTheOneUnderWay() async {
        await withScratchDefaults { defaults in
            for isClosed in [false, true] {
                let rig = Rig(defaults, settle: .seconds(600))
                rig.module.options.looksOnline = true
                rig.module.start()
                rig.module.setTabShowing(true)
                await musicToolsSettle()
                let search = rig.module.search
                #expect(rig.module.phase == .loading && search != nil)
                if isClosed { rig.module.setTabShowing(false) }

                rig.module.options.looksOnline = false
                await search?.value
                await rig.found()
                #expect(rig.server.count == 0)
                #expect(rig.module.phase == (isClosed ? .idle : .offline))
                rig.module.stop()
            }
        }
    }

    /// Turned on in Settings, with the notch closed, during the same song.
    @Test
    func lookingOnlineTurnedOnWhileClosedCounts() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.module.options.looksOnline = false
            await rig.show()
            #expect(rig.module.display == .offline)
            rig.module.setTabShowing(false)
            rig.module.options.looksOnline = true
            await rig.found()
            #expect(rig.server.count == 0)
            rig.module.setTabShowing(true)
            await rig.found()
            #expect(rig.server.count == 1)
            guard case .synced = rig.module.display else { Issue.record("\(rig.module.display)"); return }
        }
    }

    /// Lyrics kept in Music have no timing, so the catalog wasn't asked.
    @Test
    func plainLyricsTurnedOffWhileClosedAskForTimedOnes() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults, stored: PlaceholderLyrics.plain)
            await rig.show()
            #expect(rig.module.display == .plain(PlaceholderLyrics.plain) && rig.server.count == 0)
            rig.module.setTabShowing(false)
            rig.module.options.showsPlain = false
            rig.module.setTabShowing(true)
            await rig.found()
            #expect(rig.server.count == 1)
            guard case .synced = rig.module.display else { Issue.record("\(rig.module.display)"); return }
        }
    }

    @Test
    func aFailureCanBeTriedAgain() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults, replies: [.failed, FakeLyricsServer.found()])
            await rig.show()
            #expect(rig.module.display == .failed)
            // Reopening the notch at once doesn't ask again.
            rig.module.setTabShowing(false)
            rig.module.setTabShowing(true)
            await rig.found()
            #expect(rig.server.count == 1)
            rig.module.retry()
            await rig.found()
            #expect(rig.server.count == 2 && rig.module.phase != .failed)
        }
    }

    @Test
    func theClosedNotchShowsOnlyTimedLinesThatPlay() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.player.actualPosition = 22
            rig.module.start()
            await rig.found()
            #expect(rig.module.closedActivity == nil && rig.server.count == 0)
            rig.module.options.showsClosedLine = true
            await rig.found()
            // The pill isn't on screen: nothing to look up yet.
            #expect(rig.server.count == 0 && rig.clock.waiting == 0)
            rig.player.showsClosedPill = true
            await rig.found()
            #expect(rig.module.closedLine == PlaceholderLyrics.lines[1] && rig.clock.waiting == 1)
            #expect(rig.module.closedActivity?.priority == .ambient)
            rig.player.actualPosition = 51
            rig.player.isPlaying = false
            await musicToolsSettle()
            #expect(rig.module.closedLine == nil && rig.clock.waiting == 0)
            rig.player.isPlaying = true
            await musicToolsSettle()
            #expect(rig.module.closedLine == "♪")
            rig.player.showsClosedPill = false
            await musicToolsSettle()
            #expect(rig.clock.waiting == 0)
        }
    }

    /// The player says nothing when a song repeats or is moved back, so the
    /// closed notch asks where it is now and then, and only while it plays.
    @Test
    func theClosedLineNoticesARepeat() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.module.options.showsClosedLine = true
            rig.player.showsClosedPill = true
            rig.player.actualPosition = 85
            rig.module.start()
            await rig.found()
            #expect(rig.module.closedLine == PlaceholderLyrics.lines[7])
            let samples = rig.player.samples
            rig.clock.advance(by: 80)
            #expect(rig.player.samples > samples && rig.player.samples - samples <= 10)
            rig.player.actualPosition = 22
            rig.clock.advance(by: LyricsModule.staleAfter + 0.2)
            #expect(rig.module.closedLine == PlaceholderLyrics.lines[1])
            rig.player.isPlaying = false
            await musicToolsSettle()
            #expect(rig.clock.waiting == 0)
        }
    }

    @Test
    func settingsSayWhatIsSent() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            await rig.show()
            await rig.module.readCacheUsage()
            #expect(rig.module.cacheUsage?.tracks == 1)
            await rig.module.clearCache()
            #expect(rig.module.cacheUsage == LyricsCache.Usage())
            #expect(LyricsSettings.disclosure.contains("title, artist, album and length") && LyricsSettings.disclosure.contains("lrclib.net"))
        }
    }

    // MARK: Pictures

    @Test
    func renders() async throws {
        try await withScratchDefaults { defaults in
            @MainActor func section(_ name: String, _ rig: Rig) throws {
                let size = try renderToolView(LyricsSection(module: rig.module, isLive: true), name: name)
                #expect(size.height > 40)
            }
            let timed = Rig(defaults)
            timed.player.actualPosition = 32
            await timed.show()
            try section("lyrics-synced", timed)
            timed.module.nudge(by: 0.5)
            timed.module.options.textSize = .large
            try section("lyrics-synced-large", timed)
            timed.module.options.textSize = .small
            try section("lyrics-synced-small", timed)
            timed.module.options.textSize = .medium
            timed.module.resetOffset()
            timed.player.actualPosition = 2
            timed.player.isPlaying = false
            await musicToolsSettle()
            // The windows drawn above have closed, so the section let go.
            #expect(!timed.module.isFollowing && timed.clock.waiting == 0)
            timed.module.setTabShowing(true)
            #expect(timed.module.current == nil)
            try section("lyrics-synced-before", timed)
            try renderToolView(settingsCard(timed), name: "lyrics-settings", width: 560)

            let plain = Rig(defaults, replies: [FakeLyricsServer.found(LyricsCatalogTests.answer(synced: nil, plain: PlaceholderLyrics.plain))])
            await plain.show()
            try section("lyrics-plain", plain)

            let missing = Rig(defaults, replies: [.missing, .missing])
            await missing.show()
            try section("lyrics-none", missing)

            let failed = Rig(defaults, replies: [.failed])
            await failed.show()
            try section("lyrics-failed", failed)

            let instrumental = Rig(defaults, replies: [FakeLyricsServer.found(LyricsCatalogTests.answer(synced: nil, instrumental: true))])
            await instrumental.show()
            try section("lyrics-instrumental", instrumental)

            let loading = Rig(defaults)
            loading.module.start()
            loading.module.setTabShowing(true)
            #expect(loading.module.display == .loading)
            try section("lyrics-loading", loading)

            defaults.set(false, forKey: LyricsOptions.key("online"))
            let offline = Rig(defaults)
            await offline.show()
            try section("lyrics-offline", offline)

            try renderToolView(HStack(spacing: 8) {
                MusicWaveformView(isPlaying: false, color: .teal)
                LyricsClosedLine(text: PlaceholderLyrics.lines[1])
            }
            .frame(height: 32), name: "lyrics-closed-line", width: 180)

            offline.player.track = nil
            #expect(offline.module.notchSection(isLive: true) == nil)
        }
    }

    private func settingsCard(_ rig: Rig) -> some View {
        VStack(alignment: .leading, spacing: 0) { LyricsSettings(module: rig.module) }
    }
}
