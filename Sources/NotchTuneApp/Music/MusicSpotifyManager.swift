import os
import Combine
import Foundation
import AppKit
import SwiftUI
import ScriptingBridge

class MusicSpotifyManager: MusicPlayerProtocol {
    private let player: MusicScriptingHandle
    private var app: SpotifyApplication? { player.app }
    /// For questions; `app` is for what the user asked it to do.
    private var reads: SpotifyApplication? { player.reads }
    var isResponding: Bool { player.isResponding }
    var notificationSubject: PassthroughSubject<MusicAlertItem, Never>

    var bundleId: String { MusicConstants.Spotify.bundleID }
    var appName: String { "Spotify" }
    var appPath: URL = URL(fileURLWithPath: "/Applications/Spotify.app")
    var appNotification: String { "\(bundleId).PlaybackStateChanged" }
    var defaultAlbumArt: NSImage { MusicAppIcons().getIcon(bundleID: bundleId) ?? NSImage() }

    var playerPosition: Double? { reads?.playerPosition }
    var isPlaying: Bool { reads?.playerState == .playing }
    var volume: CGFloat { CGFloat(reads?.soundVolume ?? 50) }
    var isLikeAuthorized: Bool = false
    var shuffleIsOn: Bool { reads?.shuffling ?? false }
    var shuffleContextEnabled: Bool { reads?.shufflingEnabled ?? false }
    var repeatIsOn: Bool { reads?.repeating ?? false }
    var repeatContextEnabled: Bool { reads?.repeatingEnabled ?? false }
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
        let name = reads?.currentTrack?.name
        let artist = reads?.currentTrack?.artist
        // Spotify open with nothing queued: report an empty track (→ the
        // "Nothing playing" state), not "Unknown Title".
        guard name != nil || artist != nil else { return track }
        player.noteAnswer()
        track.title = name ?? "Unknown Title"
        track.artist = artist ?? "Unknown Artist"
        track.album = reads?.currentTrack?.album ?? "Unknown Album"
        track.duration = CGFloat(reads?.currentTrack?.duration ?? 0) / 1000
        return track
    }

    func currentTrackIdentity() -> MusicTrackIdentity? {
        guard isRunning(), let track = reads?.currentTrack,
              let uri = track.id?(), uri.hasPrefix("spotify:") else { return nil }
        return MusicTrackIdentity(
            playbackURI: uri,
            artworkURL: track.artworkUrl.flatMap(URL.init(string:))
        )
    }

    func getAlbumArt(completion: @escaping @Sendable (MusicFetchedAlbumArt?) -> Void) {
        guard let urlString = reads?.currentTrack?.artworkUrl, let url = URL(string: urlString) else {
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

    func getCurrentSeekerPosition() -> Double { Double(reads?.playerPosition ?? 0) }
    func seekTrack(seekerPosition: CGFloat) { app?.setPlayerPosition?(Double(seekerPosition)) }
    func setVolume(volume: Int) { app?.setSoundVolume?(volume) }

    func isRunning() -> Bool { MusicRunningPlayers.shared.contains(.spotify) }
}
