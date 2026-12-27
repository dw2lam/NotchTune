import Observation
import SwiftUI

/// The level a key is changing, shown for a moment: it hangs from the notch,
/// whatever the notch is showing. Features give it something to show
/// (`ToolContext.gauge`); it hides itself.
@MainActor
@Observable
final class NotchGauge {
    struct Reading: Equatable, Sendable {
        enum Kind: Sendable { case brightness, volume }

        var kind: Kind
        /// 0…1
        var level: Double
        var isMuted = false
        /// What's being changed, when it could be more than one thing. For
        /// VoiceOver: on screen, it would only push the notch out.
        var name: String?
        /// The display it belongs to; nil for the one the notch is on.
        var display: UInt32?

        var isOff: Bool { kind == .volume && (isMuted || level <= 0) }
        var spokenValue: String { isOff ? "Off" : SystemMetricsFormat.percent(level) }
        var label: String { [name, kind == .brightness ? "brightness" : "volume"].compactMap(\.self).joined(separator: " ") }
    }

    /// A hand on it: a click, or a drag it follows without a spring.
    enum Hand: Sendable { case away, pressed, turning }

    /// Kept through the fade out.
    private(set) var reading: Reading?
    private(set) var isShown = false
    private(set) var hand = Hand.away
    /// How far the wheel is turned from where it'll rest at this level:
    /// between two ticks, or against an end. Part of the whole range.
    private(set) var slack = 0.0

    /// Puts it on screen, before the first frame of it growing, and again
    /// when it moves to another display.
    @ObservationIgnored var onPresent: ((Reading) -> Void)?
    @ObservationIgnored var onDismiss: (() -> Void)?
    /// It's out, or on its way back: when a hand can be on it.
    @ObservationIgnored var onTurnout: (() -> Void)?
    @ObservationIgnored var linger: Duration = .seconds(NotchClass.glance.stays ?? 1.4)
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var isPointedAt = false
    @ObservationIgnored private var knocking: Task<Void, Never>?
    /// Moves the thing itself.
    @ObservationIgnored private var move: (@MainActor (Double) -> Void)?

    /// The last part of `hide`: the row has slid back by then.
    static let fade: Duration = .milliseconds(420)

    /// `move` sets the level when it's changed by hand, in the notch.
    func show(_ reading: Reading, move: (@MainActor (Double) -> Void)? = nil) {
        let isNew = self.reading == nil || self.reading?.display != reading.display, wasShown = isShown
        self.move = move
        if self.reading != reading {
            self.reading = reading
        } else if wasShown, reading.level <= 0 || reading.level >= 1 {
            knock(reading.level >= 1 ? 1 : -1)
        }
        if isNew { onPresent?(reading) }
        if !isShown { isShown = true }
        if isNew || !wasShown { onTurnout?() }
        stay()
    }

    /// For a while longer, or for as long as there's a hand on it.
    func stay() {
        hiding?.cancel()
        hiding = nil
        guard isShown, hand == .away, !isPointedAt else { return }
        hiding = Task { [weak self, linger] in
            try? await Task.sleep(for: linger)
            guard !Task.isCancelled, let self else { return }
            isShown = false
            onTurnout?()
            try? await Task.sleep(for: Self.fade)
            guard !Task.isCancelled else { return }
            clear()
        }
    }

    /// A key for more when there's no more: it goes against the end, and back.
    private func knock(_ way: Double) {
        guard hand == .away else { return }
        slack = way * 0.9 / Double(DialTicks.count)
        knocking?.cancel()
        knocking = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, let self, hand == .away else { return }
            slack = 0
        }
    }

    // MARK: By hand

    var isAdjustable: Bool { move != nil }

    func adjust(to level: Double) {
        guard isShown, let move, var reading, level.isFinite else { return }
        reading.level = min(1, max(0, level))
        // Moved by hand it's heard again, as with the keys.
        reading.isMuted = false
        guard reading != self.reading else { return }
        self.reading = reading
        move(reading.level)
    }

    /// Where the hand has the wheel, beside its level.
    func hold(_ slack: Double) {
        guard hand == .turning, slack.isFinite, self.slack != slack else { return }
        self.slack = slack
    }

    /// Let go, the wheel settles on its level.
    func take(_ hand: Hand) {
        guard self.hand != hand else { return }
        self.hand = hand
        if hand != .turning { slack = 0 }
        stay()
    }

    /// It stays out under the pointer.
    func point(_ isPointedAt: Bool) {
        guard self.isPointedAt != isPointedAt else { return }
        self.isPointedAt = isPointedAt
        stay()
    }

    /// What took the hand is gone, and can't say it was let go.
    func letGo() {
        guard hand != .away || isPointedAt else { return }
        hand = .away
        slack = 0
        isPointedAt = false
        stay()
    }

    /// The feature it belonged to was turned off.
    func hide() {
        guard reading != nil else { return }
        hiding?.cancel()
        clear()
    }

    private func clear() {
        hiding = nil
        isShown = false
        reading = nil
        slack = 0
        move = nil
        onDismiss?()
    }
}
