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
        /// What's being changed, when it could be more than one thing.
        var name: String?
        /// The display it belongs to; nil for the one the notch is on.
        var display: UInt32?

        var symbol: String {
            switch kind {
            case .brightness: "sun.max.fill"
            case .volume where isMuted || level <= 0: "speaker.slash.fill"
            case .volume: "speaker.wave.3.fill"
            }
        }

        /// How much of the symbol is lit.
        var symbolValue: Double { kind == .brightness || symbol == "speaker.slash.fill" ? 1 : max(level, 0.01) }
        var isOff: Bool { kind == .volume && (isMuted || level <= 0) }
        var spokenValue: String { isOff ? "Off" : SystemMetricsFormat.percent(level) }
        var label: String { [name, kind == .brightness ? "brightness" : "volume"].compactMap(\.self).joined(separator: " ") }
    }

    /// The presses it has shown: it gives a little at each one, and leans
    /// against its end at one that had nowhere left to go.
    struct Presses: Equatable, Sendable {
        enum Limit: Sendable { case bottom, top }

        var count = 0
        var limit: Limit?
    }

    /// A hand on it: a click, or a drag it follows without a spring.
    enum Hand: Sendable { case away, pressed, turning }

    /// Kept through the fade out.
    private(set) var reading: Reading?
    private(set) var isShown = false
    private(set) var presses = Presses()
    private(set) var hand = Hand.away

    /// Puts it on screen, before the first frame of it growing, and again
    /// when it moves to another display.
    @ObservationIgnored var onPresent: ((Reading) -> Void)?
    @ObservationIgnored var onDismiss: (() -> Void)?
    /// It's out, or on its way back: when a hand can be on it.
    @ObservationIgnored var onTurnout: (() -> Void)?
    @ObservationIgnored var linger: Duration = .seconds(NotchClass.glance.stays ?? 1.4)
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var isPointedAt = false
    /// Moves the thing itself.
    @ObservationIgnored private var move: (@MainActor (Double) -> Void)?

    /// The last part of `hide`: the row has slid back by then.
    static let fade: Duration = .milliseconds(420)

    /// `move` sets the level when it's changed by hand, in the notch.
    func show(_ reading: Reading, isAtLimit: Bool = false, move: (@MainActor (Double) -> Void)? = nil) {
        let isNew = self.reading == nil || self.reading?.display != reading.display, wasShown = isShown
        self.move = move
        if self.reading != reading { self.reading = reading }
        presses = Presses(count: presses.count + 1, limit: isAtLimit ? (reading.level > 0.5 ? .top : .bottom) : nil)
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

    func take(_ hand: Hand) {
        guard self.hand != hand else { return }
        self.hand = hand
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
        move = nil
        onDismiss?()
    }
}
