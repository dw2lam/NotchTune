import AppKit
import SwiftUI

/// Where a feature's activity stands against the closed notch's other
/// content.
extension ToolClosedActivity {
    /// Brings the pill out when it would tuck away with nothing to show. An
    /// ambient mark (Keep Awake) only shows on a pill that's out anyway.
    var keepsNotchVisible: Bool { priority > .ambient }
    /// Takes the pill from the music when agents are idle: you started the
    /// timer to watch it. A download or an ambient mark leaves the music.
    var outranksMusic: Bool { priority >= .countdown }
    /// Takes the agent timer's place while an agent works.
    var joinsLiveActivity: Bool { priority > .ambient }

    static let symbolWidth: CGFloat = 13
    static let ringSize: CGFloat = 11
    static let maxTextWidth: CGFloat = 60
    private static let gap: CGFloat = 4
    private static var font: NSFont { NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold) }

    /// "4:09", or "1:04:09" from an hour up.
    static func countdownText(until end: Date, now: Date) -> String {
        clockText(max(0, Int(end.timeIntervalSince(now).rounded(.up))))
    }

    private static func clockText(_ seconds: Int) -> String {
        let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }

    /// "0:07", or "1:00:07" from an hour up.
    static func elapsedText(since start: Date, now: Date) -> String {
        clockText(max(0, Int(now.timeIntervalSince(start))))
    }

    /// The running time to draw, if it counts down or up.
    func clockText(now: Date) -> String? {
        if let endsAt { return Self.countdownText(until: endsAt, now: now) }
        if let startedAt { return Self.elapsedText(since: startedAt, now: now) }
        return nil
    }

    /// When a stopwatch's time next gains a digit, and with it needs more
    /// room: "10:00", "1:00:00", "10:00:00".
    static func nextWidthChange(since start: Date, after now: Date) -> Date? {
        [600, 3600, 36_000].map(start.addingTimeInterval).first { $0 > now }
    }

    /// Room it needs in the pill. A countdown reserves its widest digits, so
    /// the pill doesn't twitch as they change.
    func intrinsicWidth(now: Date = .now) -> CGFloat {
        var width = Self.symbolWidth
        let label = clockText(now: now).map { clock in String(clock.map { $0.isNumber ? "0" : $0 }) } ?? text
        if let label, !label.isEmpty {
            let measured = ceil((label as NSString).size(withAttributes: [.font: Self.font]).width) + 1
            width += Self.gap + min(measured, Self.maxTextWidth)
        }
        if progress != nil { width += Self.gap + Self.ringSize }
        return width
    }
}

/// A feature's activity in the closed notch: its symbol, then a countdown or
/// a word, then a small progress ring.
struct ToolClosedActivityView: View {
    let activity: ToolClosedActivity

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: activity.symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: ToolClosedActivity.symbolWidth)
            if activity.endsAt != nil || activity.startedAt != nil {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    label(activity.clockText(now: context.date) ?? "")
                }
            } else if let text = activity.text, !text.isEmpty {
                label(text)
                    .truncationMode(.tail)
                    .frame(maxWidth: ToolClosedActivity.maxTextWidth)
            }
            if let progress = activity.progress {
                ZStack {
                    Circle().stroke(V6Palette.paper.opacity(0.18), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: min(max(progress, 0), 1))
                        .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .padding(1)
                .frame(width: ToolClosedActivity.ringSize, height: ToolClosedActivity.ringSize)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(activity.feature.info.title)
        .accessibilityValue(accessibilityValue)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(V6Palette.paper.opacity(0.82))
    }

    private var tint: Color {
        activity.priority == .alert ? IslandDesignPalette.Status.waitingForApproval : V6Palette.paper.opacity(0.72)
    }

    private var accessibilityValue: String {
        if let clock = activity.clockText(now: .now) { return clock }
        if let progress = activity.progress { return "\(Int(progress * 100)) percent" }
        return activity.text ?? ""
    }
}
