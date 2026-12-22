import AppKit

/// The brightness and volume keys.
enum LevelKey: Hashable, Sendable {
    case brightnessUp, brightnessDown, volumeUp, volumeDown, mute

    static let brightness: Set<LevelKey> = [.brightnessUp, .brightnessDown]

    /// Media keys (`NX_KEYTYPE_…`).
    init?(media: Int) {
        switch media {
        case 0: self = .volumeUp
        case 1: self = .volumeDown
        case 2: self = .brightnessUp
        case 3: self = .brightnessDown
        case 7: self = .mute
        default: return nil
        }
    }

    /// Some keyboards send brightness as an ordinary key.
    init?(keyCode: Int64) {
        switch keyCode {
        case 144: self = .brightnessUp
        case 145: self = .brightnessDown
        default: return nil
        }
    }
}

/// A brightness or volume key going down, repeating or coming up.
struct LevelKeyEvent: Equatable, Sendable {
    let key: LevelKey
    let isDown: Bool
    let isRepeat: Bool
    /// Sent as a media key rather than an ordinary one.
    let isMedia: Bool

    init(key: LevelKey, isDown: Bool, isRepeat: Bool = false, isMedia: Bool = true) {
        self.key = key
        self.isDown = isDown
        self.isRepeat = isRepeat
        self.isMedia = isMedia
    }

    /// Nil for anything else. Runs for every key typed, so the key code is
    /// looked at first.
    init?(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .keyDown, .keyUp:
            guard let key = LevelKey(keyCode: event.getIntegerValueField(.keyboardEventKeycode)) else { return nil }
            self.init(
                key: key, isDown: type == .keyDown,
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0, isMedia: false
            )
        case CleaningInput.systemDefined:
            // Also carries mouse button notes, which are not keys.
            guard let event = NSEvent(cgEvent: event), event.subtype.rawValue == 8 else { return nil }
            self.init(media: event.data1)
        default:
            return nil
        }
    }

    /// `data1` of a media key event: the key, then whether it's down.
    init?(media data: Int) {
        guard let key = LevelKey(media: (data >> 16) & 0xFFFF) else { return nil }
        self.init(key: key, isDown: (data >> 8) & 0xFF == 0xA, isRepeat: data & 1 != 0)
    }
}

/// Decides, on the event tap's own thread, which of the keys NotchTune
/// answers. One that nothing here could act on still reaches macOS, and so
/// do the combinations macOS gives a meaning of its own.
final class LevelKeyGate: @unchecked Sendable {
    /// A press to act on. `isFine` moves a quarter as far.
    typealias Press = @Sendable (_ key: LevelKey, _ isFine: Bool, _ isRepeat: Bool) -> Void

    private let lock = NSLock()
    private let clock: @Sendable () -> TimeInterval
    private let onPress: Press
    private var taken: Set<LevelKey> = []
    /// Taken and not come up yet: the release is ours, too.
    private var held: Set<LevelKey> = []
    private var last: (event: LevelKeyEvent, at: TimeInterval)?

    /// A keyboard that sends both kinds for one press sends them this close.
    static let echo: TimeInterval = 0.02

    init(clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, onPress: @escaping Press) {
        self.clock = clock
        self.onPress = onPress
    }

    var keys: Set<LevelKey> {
        get { lock.withLock { taken } }
        set { lock.withLock { taken = newValue } }
    }

    func swallows(_ event: LevelKeyEvent, _ flags: CGEventFlags) -> Bool {
        let (swallows, acts): (Bool, Bool) = lock.withLock {
            guard event.isDown else { return (held.remove(event.key) != nil, false) }
            // ⌥ opens System Settings; ⌘ and ⌃ mirror displays or pick one.
            let isPlain = flags.isDisjoint(with: [.maskCommand, .maskControl])
                && (!flags.contains(.maskAlternate) || flags.contains(.maskShift))
            guard taken.contains(event.key), isPlain else { return (false, false) }
            held.insert(event.key)
            let now = clock()
            defer { last = (event, now) }
            if let last, last.event.key == event.key, last.event.isMedia != event.isMedia, now - last.at < Self.echo {
                return (true, false)
            }
            return (true, true)
        }
        if acts { onPress(event.key, flags.contains([.maskAlternate, .maskShift]), event.isRepeat) }
        return swallows
    }

    /// Watches the keys until the closure it returns is called. Nil when
    /// macOS doesn't allow it. Ordinary keys are listened to only for
    /// brightness, which some keyboards send as one.
    @MainActor
    static func watch(_ gate: LevelKeyGate, ordinaryKeys: Bool, onLost: @escaping @MainActor () -> Void) -> (() -> Void)? {
        let tap = ToolEventTap(
            events: [CleaningInput.systemDefined] + (ordinaryKeys ? [.keyDown, .keyUp] : []),
            onLost: { Task { @MainActor in onLost() } }
        ) { type, event in
            guard let press = LevelKeyEvent(type, event) else { return event }
            return gate.swallows(press, event.flags) ? nil : event
        }
        return tap.start() ? { tap.stop() } : nil
    }
}

/// The tick macOS plays as the volume changes, for those who have it on.
@MainActor
enum VolumeTick {
    private static var sound: NSSound?

    static func play() {
        guard UserDefaults.standard.integer(forKey: "com.apple.sound.beep.feedback") == 1 else { return }
        if sound == nil {
            sound = NSSound(
                contentsOfFile: "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff", byReference: true
            )
        }
        sound?.stop()
        sound?.play()
    }
}
