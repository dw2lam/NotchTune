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
        var label: String { [name, kind == .brightness ? "brightness" : "volume"].compactMap(\.self).joined(separator: " ") }
    }

    /// The presses it has shown: it gives a little at each one, and leans
    /// against its end at one that had nowhere left to go.
    struct Presses: Equatable, Sendable {
        enum Limit: Sendable { case bottom, top }

        var count = 0
        var limit: Limit?
    }

    /// Kept through the fade out.
    private(set) var reading: Reading?
    private(set) var isShown = false
    private(set) var presses = Presses()
    var look = NotchLevelLook.dial

    /// Puts it on screen, before the first frame of it growing, and again
    /// when it moves to another display.
    @ObservationIgnored var onPresent: ((Reading) -> Void)?
    @ObservationIgnored var onDismiss: (() -> Void)?
    @ObservationIgnored var linger: Duration = .milliseconds(1400)
    @ObservationIgnored private var hiding: Task<Void, Never>?

    /// The last part of `hide`: the row has slid back by then.
    static let fade: Duration = .milliseconds(420)

    func show(_ reading: Reading, isAtLimit: Bool = false) {
        let isNew = self.reading == nil || self.reading?.display != reading.display
        if self.reading != reading { self.reading = reading }
        presses = Presses(count: presses.count + 1, limit: isAtLimit ? (reading.level > 0.5 ? .top : .bottom) : nil)
        if isNew { onPresent?(reading) }
        if !isShown { isShown = true }
        hiding?.cancel()
        hiding = Task { [weak self, linger] in
            try? await Task.sleep(for: linger)
            guard !Task.isCancelled, let self else { return }
            isShown = false
            try? await Task.sleep(for: Self.fade)
            guard !Task.isCancelled else { return }
            clear()
        }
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
        onDismiss?()
    }
}
