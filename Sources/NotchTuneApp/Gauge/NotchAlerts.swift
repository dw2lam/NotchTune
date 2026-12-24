import Accessibility
import Observation
import SwiftUI

/// One thing the Mac has to say, in figures: comes out of the notch for a
/// moment (`SystemAlertRow`).
struct SystemAlert: Equatable, Sendable {
    enum Kind: CaseIterable, Sendable { case charging, charged, lowBattery, disk, memory, cpu, heat }

    /// The big figure, counted up to as it comes out.
    struct Figure: Equatable, Sendable {
        var value: Int
        var unit: String
        var text: String { "\(value)\(unit)" }
    }

    var kind: Kind
    var title: String
    /// Said quietly, under the title.
    var detail: String?
    var figure: Figure?
    /// What the figure is of, or a second one.
    var note: String?
    /// 0…1, along the meter; without one there's no meter.
    var level: Double?
    /// Coming in from the charger: the more, the faster its light runs.
    var watts: Double?
    /// Which of several, such as a disk.
    var subject: String?
    /// How long it stays before it tucks back, if not for as long as its
    /// class does.
    var seconds: TimeInterval?

    /// Power is going into the battery.
    var isFlowing = false

    var stays: TimeInterval {
        // Long enough to read when it'll be full.
        seconds ?? (kind == .charging ? 5 : kind.notchClass.stays ?? 6)
    }

    var spoken: String {
        [title, [figure?.text, note].compactMap(\.self).joined(separator: " "), detail]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ". ")
    }

    /// The same news, told again.
    func isSameNews(as other: SystemAlert) -> Bool { kind == other.kind && subject == other.subject }

    /// The charger answers a low battery.
    func settles(_ other: SystemAlert) -> Bool { kind == .charging && other.kind == .lowBattery }

}

/// The alert hanging from the notch, and those waiting for their turn.
@MainActor
@Observable
final class NotchAlerts {
    /// Kept while it slides back.
    private(set) var current: SystemAlert?
    private(set) var isShown = false
    /// Counts what has come out: each one plays from its start.
    private(set) var count = 0

    @ObservationIgnored private(set) var waiting: [SystemAlert] = []
    /// Whether there's a place for it right now.
    @ObservationIgnored var canShow: (SystemAlert) -> Bool = { _ in false }
    /// Puts it on screen, before the first frame of it coming out.
    @ObservationIgnored var onPresent: (() -> Void)?
    /// It's on its way back.
    @ObservationIgnored var onHide: (() -> Void)?
    @ObservationIgnored var onDismiss: (() -> Void)?
    @ObservationIgnored private var hiding: Task<Void, Never>?

    func show(_ alert: SystemAlert) {
        waiting.removeAll { alert.isSameNews(as: $0) || alert.settles($0) }
        if isShown, let current, alert.isSameNews(as: current) || alert.settles(current) {
            present(alert)
        } else if alert.kind.notchClass.canWait || canShow(alert) {
            waiting.append(alert)
            showNext()
        }
    }

    /// New figures for the one that's out; it goes on as it was.
    func update(_ alert: SystemAlert) {
        guard isShown, let current, alert.isSameNews(as: current), alert != current else { return }
        self.current = alert
    }

    /// It's no longer so.
    func withdraw(_ kind: SystemAlert.Kind) {
        waiting.removeAll { $0.kind == kind }
        if isShown, current?.kind == kind { hide() }
    }

    /// The feature they belong to was turned off.
    func clear() {
        waiting = []
        if isShown { hide() }
    }

    /// There may be a place for it now: a film ended, the Mac was unlocked.
    func showNext() {
        guard current == nil, let index = waiting.firstIndex(where: canShow) else { return }
        present(waiting.remove(at: index))
    }

    /// It stays while the pointer is on it.
    func hold(_ holds: Bool) {
        guard isShown else { return }
        if holds { hiding?.cancel() } else { hide(after: 1.5) }
    }

    func hide() { hide(after: 0) }

    private func present(_ alert: SystemAlert) {
        current = alert
        count += 1
        onPresent?()
        isShown = true
        AccessibilityNotification.Announcement(alert.spoken).post()
        hide(after: alert.stays)
    }

    private func hide(after seconds: TimeInterval) {
        hiding?.cancel()
        hiding = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled, let self else { return }
            isShown = false
            onHide?()
            try? await Task.sleep(for: NotchGauge.fade)
            guard !Task.isCancelled else { return }
            current = nil
            onDismiss?()
            showNext()
        }
    }
}
