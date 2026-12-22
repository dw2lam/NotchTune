import Foundation
import ScriptingBridge

/// The scripting handle on a player app, by bundle ID.
///
/// Every question waits on the main thread for the player's answer, for up to
/// a minute, and one refresh asks several. A player that hangs would freeze
/// the notch with it, so after one timeout it is left alone for a while.
final class MusicScriptingHandle {
    /// How long a player that has answered before may take, in ticks (5 s).
    static let answerTimeout = 300

    private let bundleID: String
    private let watch = MusicResponseWatch()
    private var application: SBApplication?
    private let defaults: UserDefaults
    /// It has answered once, in this run or an earlier one.
    private(set) var hasAnswered: Bool

    init(bundleID: String, defaults: UserDefaults = .standard) {
        self.bundleID = bundleID
        self.defaults = defaults
        hasAnswered = defaults.bool(forKey: Self.answeredKey(bundleID))
    }

    private static func answeredKey(_ bundleID: String) -> String { "music.answered.\(bundleID)" }

    /// `nil` while the app isn't installed; looked for again each time, so
    /// installing it later is enough.
    var app: SBApplication? {
        if application == nil {
            application = SBApplication(bundleIdentifier: bundleID)
            application?.delegate = watch
            if hasAnswered { application?.timeout = Self.answerTimeout }
        }
        return application
    }

    /// For questions, not commands: `nil` while the player is left alone.
    var reads: SBApplication? { isResponding ? app : nil }

    var isResponding: Bool { watch.isResponding }

    /// The first answer means the Automation question is behind us. Before
    /// that, an event may be waiting for the user and keeps the full minute.
    /// Remembered, or a player hung at launch would hold the notch that long.
    func noteAnswer() {
        guard !hasAnswered else { return }
        hasAnswered = true
        application?.timeout = Self.answerTimeout
        defaults.set(true, forKey: Self.answeredKey(bundleID))
    }
}

/// Remembers that an event timed out. Every failed event reads as `nil`.
final class MusicResponseWatch: NSObject, SBApplicationDelegate {
    static let quietPeriod: TimeInterval = 20

    private let now: () -> TimeInterval
    private var quietUntil: TimeInterval?

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    var isResponding: Bool { quietUntil.map { now() >= $0 } ?? true }

    func eventDidFail(_ event: UnsafePointer<AppleEvent>, withError error: any Error) -> Any? {
        if (error as NSError).code == Int(errAETimeout) {
            quietUntil = now() + Self.quietPeriod
        }
        return nil
    }
}
