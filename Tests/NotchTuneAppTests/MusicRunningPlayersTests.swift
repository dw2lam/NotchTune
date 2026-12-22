import AppKit
import Testing
@testable import NotchTuneApp

/// The running check is asked while drawing, so it answers from a stored
/// value, which has to follow players starting and quitting.
struct MusicRunningPlayersTests {
    private final class Apps: @unchecked Sendable {
        var bundleIDs: [String]
        var reads = 0
        var onRead: (() -> Void)?
        var changed: (@Sendable () -> Void)?

        init(_ bundleIDs: [String]) { self.bundleIDs = bundleIDs }

        func set(_ bundleIDs: [String]) {
            self.bundleIDs = bundleIDs
            changed?()
        }

        var source: MusicRunningPlayers.Source {
            .init(
                bundleIDs: {
                    self.reads += 1
                    let list = self.bundleIDs
                    self.onRead?()
                    return list
                },
                watch: { changed in
                    self.changed = changed
                    return self
                }
            )
        }
    }

    private let spotify = MusicConstants.Spotify.bundleID
    private let music = MusicConstants.AppleMusic.bundleID

    @Test
    func aPlayerAlreadyRunningAtStartUpIsFound() {
        let players = MusicRunningPlayers(source: Apps(["com.apple.finder", spotify]).source)
        #expect(players.contains(.spotify))
        #expect(!players.contains(.appleMusic))
    }

    @Test
    func askingAgainDoesNotListTheAppsAgain() {
        let apps = Apps([spotify])
        let players = MusicRunningPlayers(source: apps.source)
        #expect(apps.reads == 0)
        for _ in 0..<50 {
            #expect(players.contains(.spotify))
            #expect(!players.contains(.appleMusic))
        }
        #expect(apps.reads == 1)
    }

    @Test
    func quittingAndRelaunchingAreFollowed() {
        let apps = Apps([spotify, music])
        let players = MusicRunningPlayers(source: apps.source)
        #expect(players.contains(.spotify))
        apps.set([music])
        #expect(!players.contains(.spotify))
        #expect(players.contains(.appleMusic))
        apps.set([music, spotify])
        #expect(players.contains(.spotify))
    }

    /// Changes nobody asks about cost nothing.
    @Test
    func changesAloneReadNothing() {
        let apps = Apps([])
        let players = MusicRunningPlayers(source: apps.source)
        for _ in 0..<10 { apps.set([spotify]) }
        #expect(apps.reads == 0)
        #expect(players.contains(.spotify))
    }

    /// A player that quits while the list is being read: that list is old.
    @Test
    func aChangeDuringTheReadIsNotOverwritten() {
        let apps = Apps([spotify])
        let players = MusicRunningPlayers(source: apps.source)
        apps.onRead = {
            apps.onRead = nil
            apps.set([])
        }
        _ = players.contains(.spotify)
        #expect(!players.contains(.spotify))
    }

    /// The real list agrees with asking macOS directly.
    @Test @MainActor
    func theRealListIsReadAsIs() {
        let players = MusicRunningPlayers(source: .workspace)
        for player in MusicPlayerKind.allCases {
            let direct = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == player.bundleID }
            #expect(players.contains(player) == direct)
        }
    }
}
