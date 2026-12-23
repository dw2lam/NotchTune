import Foundation

/// What NotchTune and DotStudio say to each other, one JSON object a line
/// (DotStudio's docs/remote.md). Unknown keys and events are passed over, so
/// either app can be newer.
enum DotStudioWire {
    static let version = 1
    /// A line longer than this isn't DotStudio.
    static let longestLine = 1 << 20

    enum Event: Equatable, Sendable {
        case welcome(protocol: Int, version: String)
        case state(DotStudioState)
        case still(style: UUID, stamp: String, jpeg: Data?)
        case failed(message: String)
    }

    private struct Envelope: Decodable {
        let event: String
        var `protocol`: Int?
        var version: String?
        var style: UUID?
        var stamp: String?
        var jpeg: Data?
        var message: String?
    }

    /// Nil for one this version doesn't know.
    static func event(from line: Data) -> Event? {
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: line) else { return nil }
        switch envelope.event {
        case "welcome":
            return .welcome(protocol: envelope.protocol ?? 1, version: envelope.version ?? "")
        case "state":
            return (try? decoder.decode(DotStudioState.self, from: line)).map(Event.state)
        case "still":
            return envelope.style.map { .still(style: $0, stamp: envelope.stamp ?? "", jpeg: envelope.jpeg) }
        case "failed":
            return envelope.message.map { .failed(message: $0) }
        default:
            return nil
        }
    }

    static func line(_ request: DotStudioRequest) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return ((try? encoder.encode(request)) ?? Data()) + Data([0x0A])
    }
}

/// Something asked of DotStudio, as its own menu would do it.
enum DotStudioRequest: Encodable, Equatable, Sendable {
    enum Page: String, Encodable, Sendable { case main, settings, setup, lyrics }

    case hello(version: String)
    /// The tab came up: look again at what changes without saying so.
    case refresh
    case stills([UUID])
    case playScreensaver(UUID)
    case setWallpaper(UUID)
    case followScreensaver(Bool)
    case pauseWallpaper(Bool)
    case stopWallpaper
    case lyrics(DotStudioLyricsChange)
    case lyricsDisplay(key: String, on: Bool)
    case answer(notice: String, button: String)
    case open(Page)
    case update
    case quit

    var opensWindow: Bool {
        switch self {
        case .open, .update, .answer: true
        default: false
        }
    }

    private enum Key: String, CodingKey {
        case op, `protocol`, client, version, holdsMenu, styles, style, on, display, notice, button, page
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        switch self {
        case let .hello(version):
            try values.encode("hello", forKey: .op)
            try values.encode(DotStudioWire.version, forKey: .protocol)
            try values.encode("NotchTune", forKey: .client)
            try values.encode(version, forKey: .version)
            // The notch has its controls, so its menu bar icon can go.
            try values.encode(true, forKey: .holdsMenu)
        case .refresh:
            try values.encode("refresh", forKey: .op)
        case let .stills(styles):
            try values.encode("stills", forKey: .op)
            try values.encode(styles, forKey: .styles)
        case let .playScreensaver(style):
            try values.encode("playScreensaver", forKey: .op)
            try values.encode(style, forKey: .style)
        case let .setWallpaper(style):
            try values.encode("setWallpaper", forKey: .op)
            try values.encode(style, forKey: .style)
        case let .followScreensaver(on):
            try values.encode("followScreensaver", forKey: .op)
            try values.encode(on, forKey: .on)
        case let .pauseWallpaper(on):
            try values.encode("pauseWallpaper", forKey: .op)
            try values.encode(on, forKey: .on)
        case .stopWallpaper:
            try values.encode("stopWallpaper", forKey: .op)
        case let .lyrics(change):
            try values.encode("lyrics", forKey: .op)
            try change.encode(to: encoder)
        case let .lyricsDisplay(key, on):
            try values.encode("lyricsDisplay", forKey: .op)
            try values.encode(key, forKey: .display)
            try values.encode(on, forKey: .on)
        case let .answer(notice, button):
            try values.encode("answer", forKey: .op)
            try values.encode(notice, forKey: .notice)
            try values.encode(button, forKey: .button)
        case let .open(page):
            try values.encode("open", forKey: .op)
            try values.encode(page, forKey: .page)
        case .update:
            try values.encode("update", forKey: .op)
        case .quit:
            try values.encode("quit", forKey: .op)
        }
    }
}

/// Only what's set changes.
struct DotStudioLyricsChange: Encodable, Equatable, Sendable {
    var style: String?
    var onScreensaver: Bool?
    var onLockScreen: Bool?
    var onDesktop: Bool?
    var overWindows: Bool?
    var keepsAwake: Bool?
    var size: Double?
}

/// Everything the tab shows, as DotStudio last said it.
struct DotStudioState: Decodable, Equatable, Sendable {
    /// Whether DotStudio is the Mac's screensaver.
    enum Setup: String, Decodable, Sendable { case ready, notInstalled, notChosen }

    struct Style: Decodable, Equatable, Identifiable, Sendable {
        enum Kind: String, Decodable, Sendable { case scene, look }
        let id: UUID
        let name: String
        var kind: Kind
        /// Changes when its picture does.
        var stamp: String
    }

    /// A display with a style of its own.
    struct DisplayStyle: Decodable, Equatable, Sendable {
        let name: String
        var style: UUID?
    }

    struct Screensaver: Decodable, Equatable, Sendable {
        var now: UUID?
        var lineup: [UUID]
        var night: UUID?
        var displays: [DisplayStyle]?
    }

    struct Wallpaper: Decodable, Equatable, Sendable {
        var isOn: Bool
        /// What the desktop shows, or would once it's on.
        var style: UUID?
        /// Same as the screensaver.
        var follows: Bool
        var isPaused: Bool
        /// Why it holds still by itself ("Paused on battery").
        var status: String?
        var displays: [DisplayStyle]?
    }

    struct Lyrics: Decodable, Equatable, Sendable {
        struct Style: Decodable, Equatable, Identifiable, Sendable {
            let id: String
            let name: String
            var family: String?
            var isPinned: Bool?
        }

        struct Display: Decodable, Equatable, Identifiable, Sendable {
            let key: String
            let name: String
            var isOn: Bool
            var id: String { key }
        }

        var style: String
        var styles: [Style]
        var onScreensaver: Bool
        var onLockScreen: Bool
        var canLockScreen: Bool
        var onDesktop: Bool
        var overWindows: Bool
        var keepsAwake: Bool
        var size: Double
        var minSize: Double
        var maxSize: Double
        var step: Double
        var displays: [Display]?
        /// On in a window of its own: there's a Mac to keep awake for it, and
        /// displays to choose from.
        var hasWindow: Bool { onDesktop || onLockScreen }
    }

    /// Something DotStudio would like answered: a new display, say.
    struct Notice: Decodable, Equatable, Identifiable, Sendable {
        struct Button: Decodable, Equatable, Identifiable, Sendable {
            let id: String
            let title: String
        }

        let id: String
        let text: String
        var detail: String?
        var buttons: [Button]?
    }

    struct Update: Decodable, Equatable, Sendable {
        var canCheck: Bool
        /// Downloaded: a restart puts it in.
        var isReady: Bool
    }

    var setup: Setup
    var styles: [Style]
    var screensaver: Screensaver
    var wallpaper: Wallpaper
    var lyrics: Lyrics?
    var notices: [Notice]?
    var update: Update?

    func style(_ id: UUID?) -> Style? { id.flatMap { id in styles.first { $0.id == id } } }
}

// What a newer DotStudio might say still reads as something here.
extension DotStudioState.Setup {
    init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .ready
    }
}

extension DotStudioState.Style.Kind {
    init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .scene
    }
}
