import os
import Combine
import Foundation
import AppKit
import ScriptingBridge
import SwiftUI

class MusicAppleMusicManager: MusicPlayerProtocol {
    private let player = MusicScriptingHandle(bundleID: MusicConstants.AppleMusic.bundleID)
    private var app: MusicApplication? { player.app }
    /// For questions; `app` is for what the user asked it to do.
    private var reads: MusicApplication? { player.reads }
    var isResponding: Bool { player.isResponding }
    var notificationSubject: PassthroughSubject<MusicAlertItem, Never>

    var bundleId: String { MusicConstants.AppleMusic.bundleID }
    var appName: String { "Apple Music" }
    var appPath: URL = URL(fileURLWithPath: "/System/Applications/Music.app")
    var appNotification: String { "\(bundleId).playerInfo" }
    var defaultAlbumArt: NSImage { MusicAppIcons().getIcon(bundleID: bundleId) ?? NSImage() }

    var playerPosition: Double? { reads?.playerPosition }
    var isPlaying: Bool { reads?.playerState == .playing }
    var volume: CGFloat { CGFloat(reads?.soundVolume ?? 50) }
    var isLikeAuthorized: Bool = true
    var shuffleIsOn: Bool { reads?.shuffleEnabled ?? false }
    var shuffleContextEnabled: Bool = true
    var repeatIsOn: Bool {
        let mode = reads?.songRepeat
        return mode == .one || mode == .all
    }
    var repeatContextEnabled: Bool = true
    var playbackSeekerEnabled: Bool = true

    init(notificationSubject: PassthroughSubject<MusicAlertItem, Never>) {
        self.notificationSubject = notificationSubject
    }

    func getAlbumArt(completion: @escaping @Sendable (MusicFetchedAlbumArt?) -> Void) {
        guard reads?.currentTrack != nil else {
            completion(nil)
            return
        }
        let expectedTitle = reads?.currentTrack?.name ?? ""
        let expectedArtist = reads?.currentTrack?.artist ?? ""
        let expectedAlbum = reads?.currentTrack?.album ?? ""

        guard let art = reads?.currentTrack?.artworks?()[0] as? MusicArtwork else {
            completion(nil)
            return
        }
        // ScriptingBridge can return NSAppleEventDescriptor typed as NSImage when art isn't ready
        guard let rawData = art.data, rawData.isKind(of: NSImage.self), !rawData.musicIsEmpty() else {
            completion(nil)
            return
        }
        guard let liveTrack = reads?.currentTrack,
              liveTrack.name == expectedTitle,
              liveTrack.artist == expectedArtist,
              liveTrack.album == expectedAlbum else {
            completion(nil)
            return
        }
        completion(MusicFetchedAlbumArt(image: Image(nsImage: rawData), nsImage: rawData))
    }

    func getTrackInfo() -> PlayerTrack {
        var track = PlayerTrack()
        let name = reads?.currentTrack?.name
        let artist = reads?.currentTrack?.artist
        // Music running with nothing loaded: no current track at all. Report
        // an empty track (→ the "Nothing playing" state), not "Unknown Title".
        guard name != nil || artist != nil else { return track }
        player.noteAnswer()
        track.title = name ?? "Unknown Title"
        track.artist = artist ?? "Unknown Artist"
        track.album = reads?.currentTrack?.album ?? "Unknown Album"
        track.isLoved = getIsLoved()
        track.duration = CGFloat(reads?.currentTrack?.duration ?? 0)
        return track
    }

    func playPause() { app?.playpause?() }
    func previousTrack() { app?.backTrack?() }
    func nextTrack() { app?.nextTrack?() }

    func toggleLoveTrack() -> Bool {
        if let loved = reads?.currentTrack?.loved {
            app?.currentTrack?.setLoved?(!loved)
            return !loved
        } else if let favorited = reads?.currentTrack?.favorited {
            app?.currentTrack?.setFavorited?(!favorited)
            return !favorited
        }
        sendNotification(title: "Error", message: "Could not save track to favorites")
        return false
    }

    func setShuffle(shuffleIsOn: Bool) -> Bool {
        app?.setShuffleEnabled?(!shuffleIsOn)
        return !shuffleIsOn
    }

    func setRepeat(repeatIsOn: Bool) -> Bool {
        let mode: MusicERpt = repeatIsOn ? .off : .all
        app?.setSongRepeat?(mode)
        return !repeatIsOn
    }

    func getCurrentSeekerPosition() -> Double { Double(reads?.playerPosition ?? 0) }
    func seekTrack(seekerPosition: CGFloat) { app?.setPlayerPosition?(seekerPosition) }
    func setVolume(volume: Int) { app?.setSoundVolume?(volume) }

    func isRunning() -> Bool { MusicRunningPlayers.shared.contains(.appleMusic) }

    private func getIsLoved() -> Bool {
        if let loved = reads?.currentTrack?.loved { return loved }
        if let favorited = reads?.currentTrack?.favorited { return favorited }
        return false
    }
}
