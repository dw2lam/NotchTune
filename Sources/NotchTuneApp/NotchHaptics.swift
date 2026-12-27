import AppKit
import IOKit
import SwiftUI

/// Where the notch plays a haptic. Each one picks its own feel in
/// Settings → Appearance → Haptics.
enum HapticEvent: String, CaseIterable, Identifiable, Sendable {
    /// Any other button inside the open notch: settings, search, close, copy.
    case buttons
    /// Moving between pages: tabs, section pickers, filters, the ‹ › through
    /// finished tasks.
    case tabs
    /// Changing a setting in place: flip, zoom, expand, shuffle, repeat, a
    /// question's options.
    case switches
    /// Saying yes or finishing something: Allow, Submit, Send, Join, saving
    /// a note, ticking off a reminder, picking a song, Update.
    case confirm
    /// Saying no or throwing something away: Deny, delete, remove.
    case decline
    /// Leaving the notch for somewhere else: jump to a terminal, open a
    /// file or the player's app.
    case jump
    /// Play and pause, the top of the hierarchy (the buttons and the closed
    /// pill's cover). Keeps the raw value it had when it also covered skip,
    /// so a feel the user already picked carries over.
    case playPause = "playback"
    /// Previous and next (the buttons and the two-finger swipe): a step
    /// below play and pause, a step above any other button.
    case skip
    /// The notch opening on hover.
    case hoverOpen
    /// An agent finishing its task.
    case agentFinished
    /// A level moved by hand: a dial or bar for brightness, volume or a
    /// timer. A pulse at every step.
    case levels

    var id: String { rawValue }

    /// The ones to pick from: only a level can grow, and a sequence at every
    /// step would run into the next.
    var feels: [HapticFeel] {
        self == .levels ? [.off, .grow, .tap, .click, .bump] : HapticFeel.allCases.filter { $0 != .grow }
    }
}

/// One trackpad pulse, faintest to firmest.
enum HapticStrength: Int, CaseIterable, Sendable {
    case whisper = 1
    case faint
    case light
    case soft
    case medium
    case strong

    /// Firmer the higher a level is, 0 to 1.
    init(level: Double) {
        let level = level.isFinite ? min(1, max(0, level)) : 0
        self = Self(rawValue: 1 + Int(level * 6)) ?? .strong
    }

    /// MultitouchSupport actuation IDs 1 (faintest) to 6 (firmest), the
    /// scale HapticKey and friends use.
    var actuationID: Int32 {
        switch self {
        case .whisper: 1
        case .faint: 2
        case .light: 4
        case .soft: 5
        case .medium, .strong: 6
        }
    }

    /// Strong is the firmest pulse played twice, back to back, for more
    /// body than any single actuation has.
    var repeats: Int {
        self == .strong ? 2 : 1
    }

    /// The closest AppKit pattern, for the fallback.
    var pattern: NSHapticFeedbackManager.FeedbackPattern {
        switch self {
        case .whisper, .faint, .light: .generic
        case .soft, .medium: .alignment
        case .strong: .levelChange
        }
    }
}

/// How a haptic feels: a single pulse, or a timed sequence of them.
enum HapticFeel: String, CaseIterable, Identifiable, Sendable {
    case off
    /// The lightest single pulse.
    case tap
    /// A detent, like snapping into place.
    case click
    /// The firmest single pulse.
    case bump
    /// Strong first, then lighter pulses that ease out.
    case ripple
    /// Two soft pulses: a gentle "hey".
    case nudge
    /// A short firm pulse and a faint echo.
    case flick
    /// Two pulses climbing, a small "yes".
    case rise
    /// Two firm, even knocks, a small "no".
    case knock
    /// Three quick pulses climbing, off to somewhere else.
    case swoosh
    /// One pulse, as firm as the level is high.
    case grow

    var id: String { rawValue }

    /// Pulses as (seconds after the first, strength).
    var pulses: [(offset: TimeInterval, strength: HapticStrength)] {
        switch self {
        case .off: []
        case .tap: [(0, .light)]
        case .click: [(0, .medium)]
        case .bump: [(0, .strong)]
        case .ripple: zip(Self.rippleOffsets, Self.rippleStrengths).map { ($0, $1) }
        case .nudge: [(0, .light), (0.12, .light)]
        case .flick: [(0, .soft), (0.08, .faint)]
        case .rise: [(0, .light), (0.07, .medium)]
        case .knock: [(0, .medium), (0.11, .medium)]
        case .swoosh: [(0, .faint), (0.04, .light), (0.08, .medium)]
        // Picking it plays the whole way up.
        case .grow: HapticStrength.allCases.enumerated().map { (Double($0.offset) * 0.09, $0.element) }
        }
    }

    /// At a level moved by hand.
    func pulses(at level: Double) -> [(offset: TimeInterval, strength: HapticStrength)] {
        self == .grow ? [(0, HapticStrength(level: level))] : pulses
    }

    /// At a tick between two steps: the same, two shades lighter.
    func lightPulses(at level: Double) -> [(offset: TimeInterval, strength: HapticStrength)] {
        pulses(at: level).prefix(1).map { ($0.offset, HapticStrength(rawValue: $0.strength.rawValue - 2) ?? .whisper) }
    }

    /// "doo dooo dooooo doo do": five pulses that swell to a peak and settle,
    /// after the pulse iOS plays when wired earbuds pause. The longest note
    /// is the firmest (played twice) and holds a beat before the tail.
    static let rippleOffsets: [TimeInterval] = [0, 0.12, 0.26, 0.44, 0.56]
    static let rippleStrengths: [HapticStrength] = [.light, .soft, .strong, .light, .faint]
}

struct HapticSettings: Equatable, Sendable {
    static let defaultFeels: [HapticEvent: HapticFeel] = [
        .buttons: .tap,
        .tabs: .click,
        .switches: .click,
        .confirm: .rise,
        .decline: .knock,
        .jump: .swoosh,
        .playPause: .ripple,
        .skip: .flick,
        .hoverOpen: .click,
        .agentFinished: .nudge,
        .levels: .grow,
    ]

    var feels: [HapticEvent: HapticFeel] = Self.defaultFeels

    func feel(for event: HapticEvent) -> HapticFeel {
        feels[event] ?? Self.defaultFeels[event] ?? .off
    }

    /// Persisted as `[event: feel]` raw values; unknown entries are dropped.
    init(feels: [HapticEvent: HapticFeel] = Self.defaultFeels) {
        self.feels = feels
    }

    init(stored: [String: String]) {
        var feels = Self.defaultFeels
        for (key, value) in stored {
            if let event = HapticEvent(rawValue: key), let feel = HapticFeel(rawValue: value) {
                feels[event] = feel
            }
        }
        self.feels = feels
    }

    var stored: [String: String] {
        Dictionary(uniqueKeysWithValues: feels.map { ($0.key.rawValue, $0.value.rawValue) })
    }
}

/// Trackpad haptics for the notch, off unless Settings turns them on
/// (`AppModel` keeps `isEnabled` and `settings` in sync). Buttons fire
/// theirs as they go down, while the finger is still on the trackpad.
@MainActor
enum NotchHaptics {
    static var isEnabled = false
    static var settings = HapticSettings()

    static func play(_ event: HapticEvent) {
        guard isEnabled else { return }
        perform(settings.feel(for: event))
    }

    /// macOS's own keys have as many steps.
    nonisolated private static let steps = 16.0
    private static var lastTick: TimeInterval = 0

    /// Whether a level going from `old` to `new` passes a step, or reaches
    /// an end.
    nonisolated static func passesStep(from old: Double, to new: Double) -> Bool {
        guard old.isFinite, new.isFinite, old != new else { return false }
        return (old * steps).rounded(.down) != (new * steps).rounded(.down) || new <= 0 || new >= 1
    }

    /// A level moved by hand, 0 to 1.
    static func turn(from old: Double, to new: Double) {
        if passesStep(from: old, to: new) { tick(at: new) }
    }

    /// One step of it. A quick turn passes several at once, which would only
    /// buzz; the ends are always felt.
    static func tick(at level: Double, isLight: Bool = false) {
        guard isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // A step comes through where a tick between two would be too much.
        guard now - lastTick > (isLight ? 0.02 : 0.012) || level <= 0 || level >= 1 else { return }
        lastTick = now
        let feel = settings.feel(for: .levels)
        perform(isLight ? feel.lightPulses(at: level) : feel.pulses(at: level))
    }

    /// A wheel's tick coming to the needle: every one is felt, and macOS's
    /// own steps a little more.
    static func click(from old: Double, to new: Double) {
        guard old != new, new.isFinite else { return }
        tick(at: new, isLight: isBetweenSteps(new))
    }

    nonisolated static func isBetweenSteps(_ level: Double) -> Bool {
        let step = level * steps
        return abs(step - step.rounded()) > 0.01
    }

    /// The wheel can't go further.
    static func stop() {
        guard isEnabled, settings.feel(for: .levels) != .off else { return }
        lastTick = ProcessInfo.processInfo.systemUptime
        perform(.bump)
    }

    /// The wheel rolling to a tick that was clicked: a few light ones, slower
    /// and slower, and the one it stops at.
    static func roll(from old: Double, to new: Double) {
        guard isEnabled, old != new, old.isFinite, new.isFinite else { return }
        let feel = settings.feel(for: .levels), ticks = Int((abs(new - old) * Double(DialTicks.count)).rounded())
        let passed = min(4, max(0, ticks - 1))
        let light = (0..<passed).flatMap { index in feel.lightPulses(at: new).map { (rollOffset(index, of: passed), $0.strength) } }
        perform(light + feel.pulses(at: new).map { ($0.offset + rollOffset(passed, of: passed), $0.strength) })
    }

    nonisolated private static func rollOffset(_ index: Int, of count: Int) -> TimeInterval {
        count == 0 ? 0 : 0.19 * pow(Double(index) / Double(count), 1.5)
    }

    /// Plays `feel` regardless of the settings: the preview when picking one.
    static func perform(_ feel: HapticFeel) { perform(feel.pulses) }

    private static func perform(_ pulses: [(offset: TimeInterval, strength: HapticStrength)]) {
        for pulse in pulses {
            if pulse.offset == 0 {
                fire(pulse.strength)
            } else {
                let strength = pulse.strength
                DispatchQueue.main.asyncAfter(deadline: .now() + pulse.offset) {
                    fire(strength)
                }
            }
        }
    }

    /// AppKit's haptics only play for the active app, and NotchTune never is
    /// (the notch is a non-activating panel), so they were silent. The
    /// trackpad's actuator plays for any app; AppKit stays as the fallback
    /// where there is no built-in Force Touch trackpad to drive.
    private static func fire(_ strength: HapticStrength) {
        if TrackpadActuator.shared?.actuate(strength.actuationID) == true {
            for repeatIndex in 1..<strength.repeats {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.014 * Double(repeatIndex)) {
                    _ = TrackpadActuator.shared?.actuate(strength.actuationID)
                }
            }
            return
        }
        NSHapticFeedbackManager.defaultPerformer.perform(strength.pattern, performanceTime: .now)
    }
}

/// The Force Touch trackpad's actuator, through the MultitouchSupport
/// framework (private, loaded at run time; `nil` when it or a trackpad with
/// an actuator isn't there).
@MainActor
final class TrackpadActuator {
    private typealias CreateFn = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias OpenFn = @convention(c) (CFTypeRef) -> Int32
    private typealias ActuateFn = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32
    private typealias CloseFn = @convention(c) (CFTypeRef) -> Int32

    static let shared: TrackpadActuator? = TrackpadActuator()

    private let create: CreateFn
    private let open: OpenFn
    private let actuateFn: ActuateFn
    private let close: CloseFn
    private var actuator: CFTypeRef?
    /// When the last search for an actuator came up empty. A Mac without a
    /// Force Touch trackpad shouldn't scan the IORegistry on every pulse.
    private var lastFailedOpen: Date?
    private static let retryInterval: TimeInterval = 10

    private init?() {
        guard let handle = dlopen(
            "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW
        ),
            let create = dlsym(handle, "MTActuatorCreateFromDeviceID"),
            let open = dlsym(handle, "MTActuatorOpen"),
            let actuate = dlsym(handle, "MTActuatorActuate"),
            let close = dlsym(handle, "MTActuatorClose") else {
            return nil
        }
        self.create = unsafeBitCast(create, to: CreateFn.self)
        self.open = unsafeBitCast(open, to: OpenFn.self)
        self.actuateFn = unsafeBitCast(actuate, to: ActuateFn.self)
        self.close = unsafeBitCast(close, to: CloseFn.self)
    }

    /// A trackpad with an actuator is connected and opens.
    var isAvailable: Bool {
        openIfNeeded() != nil
    }

    /// `true` when the pulse played.
    func actuate(_ actuationID: Int32) -> Bool {
        guard let actuator = openIfNeeded() else { return false }
        if actuateFn(actuator, actuationID, 0, 0, 0) == 0 {
            return true
        }
        // The trackpad went away (sleep, a reconnect): close this handle and
        // reopen next time.
        _ = close(actuator)
        self.actuator = nil
        return false
    }

    private func openIfNeeded() -> CFTypeRef? {
        if let actuator { return actuator }
        if let lastFailedOpen, Date().timeIntervalSince(lastFailedOpen) < Self.retryInterval {
            return nil
        }
        actuator = openActuator()
        lastFailedOpen = actuator == nil ? Date() : nil
        return actuator
    }

    private func openActuator() -> CFTypeRef? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"), &iterator
        ) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let supported = IORegistryEntryCreateCFProperty(
                service, "ActuationSupported" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? Bool
            guard supported == true,
                  let id = IORegistryEntryCreateCFProperty(
                      service, "Multitouch ID" as CFString, kCFAllocatorDefault, 0
                  )?.takeRetainedValue() as? NSNumber,
                  let actuator = create(id.uint64Value)?.takeRetainedValue(),
                  open(actuator) == 0 else { continue }
            return actuator
        }
        return nil
    }
}

/// `.plain` with a haptic: for the notch's plain text and icon buttons.
struct NotchPlainButtonStyle: ButtonStyle {
    var haptic: HapticEvent = .buttons

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .notchHapticOnPress(configuration.isPressed, haptic)
    }
}

extension View {
    /// Plays `event`'s haptic as a button goes down (pass the style's
    /// `isPressed`).
    func notchHapticOnPress(_ isPressed: Bool, _ event: HapticEvent = .buttons) -> some View {
        onChange(of: isPressed) { _, pressed in
            if pressed {
                NotchHaptics.play(event)
            }
        }
    }
}
