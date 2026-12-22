import SwiftUI

struct PlayerTrack: Equatable {
    var title: String = ""
    var artist: String = ""
    var album: String = ""
    var albumArt: Image = Image(systemName: "music.note")
    var nsAlbumArt: NSImage = NSImage()
    var avgAlbumColor: Color = .gray
    /// Bumped each time real artwork is swapped in (see `updateAlbumArt`).
    /// Drives the album-art flip animation; intentionally ignored by `Equatable`.
    var artworkVersion: Int = 0
    var duration: CGFloat = 0.0
    var isLoved: Bool = false
    /// Player-native handle for replaying this track (Spotify's
    /// `spotify:track:…` URI). Filled on track change only; ignored by `==`.
    var playbackURI: String?
    /// Remote cover URL when the player exposes one (Spotify).
    var artworkURL: URL?

    /// Spoken word, which is skipped through 15 seconds at a time. Spotify
    /// says what it is; anything else counts as one when it's long.
    var isPodcast: Bool {
        if let playbackURI {
            if playbackURI.hasPrefix("spotify:episode:") { return true }
            if playbackURI.hasPrefix("spotify:track:") { return false }
        }
        return duration > MusicConstants.podcastThresholdDurationSec
    }

    static func == (lhs: PlayerTrack, rhs: PlayerTrack) -> Bool {
        if lhs.title == "" && lhs.artist == "" && lhs.album == "" { return false }
        return lhs.title == rhs.title && lhs.artist == rhs.artist && lhs.album == rhs.album
    }

    func isEmpty() -> Bool {
        title == "" && artist == "" && album == ""
    }

    func matchesMetadata(_ other: PlayerTrack) -> Bool {
        title == other.title && artist == other.artist && album == other.album
    }

    mutating func clearAlbumArt() {
        albumArt = Image(systemName: "music.note")
        nsAlbumArt = NSImage()
        avgAlbumColor = .gray
    }
}
