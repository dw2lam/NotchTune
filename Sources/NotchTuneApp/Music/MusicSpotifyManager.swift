import os
import Combine
import Foundation
import AppKit
import SwiftUI
import ScriptingBridge

class MusicSpotifyManager: MusicPlayerProtocol {
    private let player: MusicScriptingHandle
    private var app: SpotifyApplication? { player.app }
    var notificationSubject: PassthroughSubject<MusicAlertItem, Never>

    var bundleId: String { MusicConstants.Spotify.bundleID }
    var appName: String { "Spotify" }
    var appPath: URL = URL(fileURLWithPath: "/Applications/Spotify.app")
    var appNotification: String { "\(bundleId).PlaybackStateChanged" }
    var defaultAlbumArt: NSImage { MusicAppIcons().getIcon(bundleID: bundleId) ?? NSImage() }

    var playerPosition: Double? { app?.playerPosition }
    var isPlaying: Bool { app?.playerState == .playing }
    var volume: CGFloat { CGFloat(app?.soundVolume ?? 50) }
    var isLikeAuthorized: Bool = false
    var shuffleIsOn: Bool { app?.shuffling ?? false }
    var shuffleContextEnabled: Bool { app?.shufflingEnabled ?? false }
    var repeatContextEnabled: Bool { app?.repeatingEnabled ?? false }
    var playbackSeekerEnabled: Bool { true }

    init(
        notificationSubject: PassthroughSubject<MusicAlertItem, Never>,
        bundleID: String = MusicConstants.Spotify.bundleID
    ) {
        player = MusicScriptingHandle(bundleID: bundleID)
        self.notificationSubject = notificationSubject
    }

    func getTrackInfo() -> PlayerTrack {
        var track = PlayerTrack()
        let name = app?.currentTrack?.name
        let artist = app?.currentTrack?.artist
        // Spotify open with nothing queued: report an empty track (→ the
        // "Nothing playing" state), not "Unknown Title".
        guard name != nil || artist != nil else { return track }
        track.title = name ?? "Unknown Title"
        track.artist = artist ?? "Unknown Artist"
        track.album = app?.currentTrack?.album ?? "Unknown Album"
        track.duration = CGFloat(app?.currentTrack?.duration ?? 0) / 1000
        return track
    }

    func currentTrackIdentity() -> MusicTrackIdentity? {
        guard isRunning(), let track = app?.currentTrack,
              let uri = track.id?(), uri.hasPrefix("spotify:") else { return nil }
        return MusicTrackIdentity(
            playbackURI: uri,
            artworkURL: track.artworkUrl.flatMap(URL.init(string:))
        )
    }

    func getAlbumArt(completion: @escaping @Sendable (MusicFetchedAlbumArt?) -> Void) {
        guard let urlString = app?.currentTrack?.artworkUrl, let url = URL(string: urlString) else {
            completion(nil)
            return
        }
        URLSession.shared.dataTask(with: url) { data, _, error in
            guard error == nil, let data, let image = NSImage(data: data) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let fetched = MusicFetchedAlbumArt(image: Image(nsImage: image), nsImage: image)
            DispatchQueue.main.async {
                completion(fetched)
            }
        }.resume()
    }

    func playPause() { app?.playpause?() }
    func previousTrack() { app?.previousTrack?() }
    func nextTrack() { app?.nextTrack?() }
    func toggleLoveTrack() -> Bool { false }

    func setShuffle(shuffleIsOn: Bool) -> Bool {
        app?.setShuffling?(!shuffleIsOn)
        return !shuffleIsOn
    }

    func setRepeat(repeatIsOn: Bool) -> Bool {
        app?.setRepeating?(!repeatIsOn)
        return !repeatIsOn
    }

    func getCurrentSeekerPosition() -> Double { Double(app?.playerPosition ?? 0) }
    func seekTrack(seekerPosition: CGFloat) { app?.setPlayerPosition?(Double(seekerPosition)) }
    func setVolume(volume: Int) { app?.setSoundVolume?(volume) }

    func isRunning() -> Bool { MusicRunningPlayers.shared.contains(.spotify) }
}
