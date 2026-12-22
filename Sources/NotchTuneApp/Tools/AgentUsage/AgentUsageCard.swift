// Ported from Vorssaint (UI/Notch/NotchAgentsView.swift, UI/Notch/NotchAgentComponents.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

/// The Agents tab's card: a few limit bars and today's total, opening in
/// place to periods, a chart and breakdowns.
struct AgentUsageCard: View {
    let usage: AgentUsageModel
    var isLive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ToolCard {
            TimelineView(UsageClock(isLive: isLive)) { timeline in
                VStack(alignment: .leading, spacing: 10) {
                    header
                    UsageCardBody(usage: usage, now: max(timeline.date, usage.snapshot?.date ?? timeline.date))
                }
            }
        }
        .task(id: isLive) {
            if isLive { await usage.follow() }
        }
    }

    private var header: some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.26)) { usage.isExpanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: ToolFeatureID.agentUsage.info.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.55))
                Text(ToolFeatureID.agentUsage.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.85))
                Spacer(minLength: 8)
                if let progress = usage.progress {
                    Text("Reading logs, \(UsageFormat.percent(progress * 100))")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(V6Palette.paper.opacity(0.5))
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
                    .rotationEffect(.degrees(usage.isExpanded ? 180 : 0))
                    .frame(width: 16, height: 16)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .help(usage.isExpanded ? "Show less" : "Show models, projects and agents")
        .accessibilityLabel("Usage and limits")
        .accessibilityValue(usage.isExpanded ? "Expanded" : "Collapsed")
        .accessibilityHint(usage.isExpanded ? "Shows less" : "Shows models, projects and agents")
    }
}

/// Ticks for the reset countdowns, only while someone can see them.
private struct UsageClock: TimelineSchedule {
    let isLive: Bool

    func entries(from startDate: Date, mode: Mode) -> AnySequence<Date> {
        guard isLive else { return AnySequence([startDate]) }
        return AnySequence(sequence(first: startDate) { $0.addingTimeInterval(30) })
    }
}

private struct UsageCardBody: View {
    let usage: AgentUsageModel
    let now: Date

    var body: some View {
        let options = usage.options
        let groups = options.showsLimits ? usage.limitGroups(at: now) : []
        if !groups.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 24, alignment: .topLeading), count: groups.count == 1 ? 1 : 2),
                      alignment: .leading, spacing: 12) {
                ForEach(groups) { UsageLimitGroupView(group: $0, options: options, now: now) }
            }
        }
        if usage.isExpanded {
            if !groups.isEmpty { hairline }
            UsageDetails(usage: usage)
        } else {
            if options.showsTotals {
                if !groups.isEmpty { hairline }
                today
            } else if groups.isEmpty {
                note("No plan limits read yet. They appear once an agent has run.")
            }
        }
        if let unreadable = usage.snapshot?.unreadable, !unreadable.isEmpty {
            HStack(spacing: 8) {
                note(Self.unreadableNote(unreadable))
                Spacer(minLength: 0)
                Button("Permissions…", action: usage.openPermissions)
                    .buttonStyle(NotchPlainButtonStyle())
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(0.75))
            }
        }
        if let linked = usage.snapshot?.linked, !linked.isEmpty { note(Self.linkedNote(linked)) }
    }

    static func linkedNote(_ agents: [UsageAgent]) -> String {
        let names = agents.map(\.title).formatted(.list(type: .and))
        return "Can't read \(names)'s log \(agents.count == 1 ? "folder because it's a link, so its use isn't" : "folders because they're links, so their use isn't") counted."
    }

    static func unreadableNote(_ agents: [UsageAgent]) -> String {
        let names = agents.map(\.title).formatted(.list(type: .and))
        return "Can't open \(names)'s log \(agents.count == 1 ? "folder, so its use isn't" : "folders, so their use isn't") counted."
    }

    private var hairline: some View {
        Rectangle().fill(V6Palette.paper.opacity(0.07)).frame(height: 0.5).accessibilityHidden(true)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(V6Palette.paper.opacity(0.5))
    }

    @ViewBuilder private var today: some View {
        if let snapshot = usage.snapshot, snapshot.agents.isEmpty, usage.progress == nil {
            // The line about a closed or linked folder says it all.
            if snapshot.unreadable.isEmpty, snapshot.linked.isEmpty { note("No agent use logged in the last 30 days.") }
        } else if let snapshot = usage.snapshot {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("Today").foregroundStyle(V6Palette.paper.opacity(0.55))
                Spacer(minLength: 12)
                UsageFigures(totals: snapshot.summary(.today).total, showsValue: usage.options.showsValue)
            }
            .font(.system(size: 11.5))
        } else {
            note("Adding up your agents' logs…")
        }
    }
}

/// "48.2M tokens   $31.20 value", the numbers louder than their units.
private struct UsageFigures: View {
    let totals: UsageTotals
    let showsValue: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            figure(UsageFormat.tokens(totals.tokens.total), "tokens")
            if showsValue {
                figure(UsageFormat.value(totals.cost, isPartial: totals.isPartial), "API value")
                    .help("What these tokens would cost at API list prices. Not a bill.")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func figure(_ number: String, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(number).fontWeight(.semibold).monospacedDigit().foregroundStyle(V6Palette.paper.opacity(0.95))
            Text(unit).foregroundStyle(V6Palette.paper.opacity(0.5))
        }
        .lineLimit(1)
        .fixedSize()
    }
}

// MARK: - Limits

private struct UsageLimitGroupView: View {
    let group: UsageLimitGroup
    let options: UsageOptions
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                UsageAgentIcon(agent: group.agent, size: 14)
                Text(group.title)
                    .fontWeight(.medium)
                    .foregroundStyle(V6Palette.paper.opacity(0.8))
                if let plan = group.plan {
                    Text(plan).foregroundStyle(V6Palette.paper.opacity(0.4))
                }
            }
            .font(.system(size: 11))
            .lineLimit(1)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                ForEach(group.limits) { limit in
                    let level = limit.level(warnAt: options.warnAt)
                    let shown = options.showsRemaining ? 100 - limit.used : limit.used
                    GridRow {
                        Text(limit.label)
                            .foregroundStyle(V6Palette.paper.opacity(0.55))
                        UsageMeter(fraction: shown / 100, color: level.color)
                        Text(options.showsRemaining ? "\(UsageFormat.percent(shown)) left" : UsageFormat.percent(shown))
                            .fontWeight(.semibold)
                            .foregroundStyle(level == .normal ? V6Palette.paper.opacity(0.9) : level.color)
                            .gridColumnAlignment(.trailing)
                        Text(limit.resetsAt.flatMap { UsageFormat.remaining(until: $0, from: now) } ?? "")
                            .foregroundStyle(V6Palette.paper.opacity(0.45))
                            .frame(minWidth: 44, alignment: .trailing)
                            .gridColumnAlignment(.trailing)
                    }
                    .lineLimit(1)
                    .help(help(limit))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(group.title) \(limit.label) limit")
                    .accessibilityValue(spoken(limit, shown: shown))
                }
            }
            .font(.system(size: 11))
            .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func help(_ limit: UsageLimit) -> String {
        var parts = ["\(UsageFormat.percent(limit.used)) used, \(UsageFormat.percent(100 - limit.used)) left."]
        if let resetsAt = limit.resetsAt {
            parts.append("Resets \(resetsAt.formatted(.dateTime.weekday(.wide).hour().minute())).")
        }
        if let observedAt = group.observedAt {
            let style = Date.RelativeFormatStyle(presentation: .named, unitsStyle: .wide)
            parts.append("Read \(min(observedAt, now).formatted(style)).")
        }
        return parts.joined(separator: " ")
    }

    private func spoken(_ limit: UsageLimit, shown: Double) -> String {
        let reset = limit.resetsAt.flatMap { UsageFormat.spokenRemaining(until: $0, from: now) }.map { ", resets in \($0)" } ?? ""
        return "\(UsageFormat.percent(shown)) \(options.showsRemaining ? "left" : "used")\(reset)"
    }
}

private extension UsageLimit.Level {
    var color: Color {
        switch self {
        case .normal: V6Palette.paper.opacity(0.7)
        case .warning: IslandDesignPalette.Status.waitingAggregate
        case .critical: IslandDesignPalette.Status.waitingForApproval
        }
    }
}

private struct UsageMeter: View {
    /// 0…1
    let fraction: Double
    var color = V6Palette.paper.opacity(0.5)
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(V6Palette.paper.opacity(0.1))
                .overlay(alignment: .leading) {
                    if fraction > 0 {
                        Capsule().fill(color).frame(width: max(height, geometry.size.width * min(1, fraction)))
                    }
                }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// The agent's own icon, or a plain symbol for one that has none here.
struct UsageAgentIcon: View {
    let agent: UsageAgent
    var size: CGFloat = 13

    var body: some View {
        Group {
            if let icon = AgentAppIconProvider.icon(forProviderTitle: agent.title) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: agent == .copilot ? "chevron.left.forwardslash.chevron.right" : "terminal")
                    .resizable().aspectRatio(contentMode: .fit)
                    .foregroundStyle(V6Palette.paper.opacity(0.6))
                    .padding(1.5)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Details

private struct UsageDetails: View {
    @Bindable var usage: AgentUsageModel
    @State private var hovered: Int?

    private static let rowLimit = 6

    var body: some View {
        let summary = usage.snapshot?.summary(usage.period) ?? UsagePeriodSummary()
        let bar = hovered.flatMap { summary.bars.indices.contains($0) ? summary.bars[$0] : nil }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                UsageSegments(label: "Period", selection: $usage.period, options: UsagePeriod.allCases, title: \.title)
                Spacer(minLength: 0)
                if let bar {
                    Text(UsageChart.title(bar, period: usage.period)).foregroundStyle(V6Palette.paper.opacity(0.55))
                }
                UsageFigures(totals: bar?.totals ?? summary.total, showsValue: usage.options.showsValue)
            }
            .font(.system(size: 11.5))
            .lineLimit(1)

            if summary.total.isEmpty {
                Text(usage.snapshot == nil ? "Adding up your agents' logs…" : "Nothing logged \(emptyPeriod).")
                    .font(.system(size: 11.5))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                UsageChart(bars: summary.bars, period: usage.period, byCost: usage.options.showsValue && summary.isFullyPriced,
                           hovered: $hovered)
                stats(summary.total)
                breakdown(summary)
            }
            footnote(summary.total)
        }
        .onChange(of: usage.period) { hovered = nil }
    }

    private var emptyPeriod: String {
        switch usage.period {
        case .today: "today"
        case .week: "in the last 7 days"
        case .month: "in the last 30 days"
        }
    }

    private func stats(_ totals: UsageTotals) -> some View {
        var parts = ["\(totals.replies.formatted()) \(totals.replies == 1 ? "reply" : "replies")",
                     "\(UsageFormat.tokens(totals.tokens.output)) written"]
        if let rate = totals.tokens.cacheHitRate { parts.append("\(UsageFormat.percent(rate * 100)) read from cache") }
        if usage.options.showsValue, totals.savings >= 0.01 { parts.append("cache saved \(UsageFormat.value(totals.savings))") }
        return Text(parts.joined(separator: "  ·  "))
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(V6Palette.paper.opacity(0.5))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }

    @ViewBuilder private func breakdown(_ summary: UsagePeriodSummary) -> some View {
        let byCost = usage.options.showsValue && summary.isFullyPriced
        let rows = rows(summary, byCost: byCost)
        let shown = usage.showsAllRows ? rows : Array(rows.prefix(Self.rowLimit))
        let most = rows.first?.totals.weight(byCost: byCost) ?? 0
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                UsageSegments(label: "Breakdown", selection: $usage.breakdown, options: AgentUsageModel.Breakdown.allCases, title: \.title)
                Spacer(minLength: 0)
                if rows.count > Self.rowLimit {
                    Button(usage.showsAllRows ? "Show fewer" : "Show all \(rows.count)") { usage.showsAllRows.toggle() }
                        .buttonStyle(NotchPlainButtonStyle())
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(V6Palette.paper.opacity(0.6))
                }
            }
            VStack(spacing: 6) {
                ForEach(shown) { row in
                    UsageShareRow(share: row, fraction: most > 0 ? row.totals.weight(byCost: byCost) / most : 0,
                                  showsValue: usage.options.showsValue)
                }
            }
        }
    }

    private func rows(_ summary: UsagePeriodSummary, byCost: Bool) -> [UsageShare] {
        let rows = switch usage.breakdown {
        case .models: summary.models
        case .projects: summary.projects
        case .agents: summary.agents
        }
        // Ranked by value already; without it on show, by what is.
        guard summary.isFullyPriced, !byCost else { return rows }
        return rows.sorted { ($0.totals.tokens.total, $1.id) > ($1.totals.tokens.total, $0.id) }
    }

    private func footnote(_ totals: UsageTotals) -> some View {
        var lines: [String] = []
        if usage.options.showsValue {
            lines.append("API value is what the same tokens would cost at list prices (\(UsagePricing.reviewedText)). It isn't a bill.")
            if totals.unpriced > 0 {
                lines.append("\(Self.replies(totals.unpriced)) used a model without a listed price and \(totals.unpriced == 1 ? "isn't" : "aren't") included.")
            }
        }
        if totals.unmetered > 0 { lines.append("\(Self.replies(totals.unmetered)) had no token counts in the agent's log.") }
        return Text(lines.joined(separator: " "))
            .font(.system(size: 10.5))
            .foregroundStyle(V6Palette.paper.opacity(0.4))
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func replies(_ count: Int) -> String { "\(count.formatted()) \(count == 1 ? "reply" : "replies")" }
}

private struct UsageShareRow: View {
    let share: UsageShare
    let fraction: Double
    let showsValue: Bool

    var body: some View {
        let totals = share.totals
        HStack(spacing: 8) {
            if let agent = share.agent {
                UsageAgentIcon(agent: agent)
            } else {
                Image(systemName: "folder").font(.system(size: 10)).frame(width: 13)
                    .foregroundStyle(V6Palette.paper.opacity(0.5)).accessibilityHidden(true)
            }
            Text(share.name)
                .foregroundStyle(V6Palette.paper.opacity(0.85))
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if totals.tokens.total == 0 && totals.unmetered > 0 {
                Text("Tokens not recorded").foregroundStyle(V6Palette.paper.opacity(0.4))
            } else {
                UsageMeter(fraction: fraction, height: 4).frame(width: 150)
                Text(UsageFormat.tokens(totals.tokens.total))
                    .foregroundStyle(V6Palette.paper.opacity(showsValue ? 0.6 : 0.9))
                    .frame(width: 60, alignment: .trailing)
                if showsValue {
                    Text(value).foregroundStyle(V6Palette.paper.opacity(0.9)).frame(width: 68, alignment: .trailing)
                }
            }
        }
        .font(.system(size: 11.5))
        .monospacedDigit()
        .lineLimit(1)
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(share.name)
        .accessibilityValue(detail)
    }

    private var value: String {
        let totals = share.totals
        if totals.cost == 0, totals.unpriced > 0 { return "No price" }
        if totals.tokens.total == 0 { return "" }
        return UsageFormat.value(totals.cost, isPartial: totals.isPartial)
    }

    private var detail: String {
        let tokens = share.totals.tokens
        var parts = ["\(share.totals.replies.formatted()) \(share.totals.replies == 1 ? "reply" : "replies")"]
        if tokens.total > 0 {
            parts.append("\(UsageFormat.tokens(tokens.input)) input")
            parts.append("\(UsageFormat.tokens(tokens.cacheRead)) cache read")
            parts.append("\(UsageFormat.tokens(tokens.cacheWrite)) cache write")
            parts.append("\(UsageFormat.tokens(tokens.output)) output")
        }
        if showsValue, !value.isEmpty { parts.append(value) }
        return parts.joined(separator: ", ")
    }
}

/// One bar per hour or day. Pointing at one shows its figures above.
private struct UsageChart: View {
    let bars: [UsageBar]
    let period: UsagePeriod
    let byCost: Bool
    @Binding var hovered: Int?

    private static let height: CGFloat = 48

    var body: some View {
        let most = bars.map { $0.totals.weight(byCost: byCost) }.max() ?? 0
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geometry in
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(Array(bars.enumerated()), id: \.element.id) { index, bar in
                        let weight = bar.totals.weight(byCost: byCost)
                        let height = most > 0 ? weight / most * Self.height : 0
                        UnevenRoundedRectangle(topLeadingRadius: min(4, height / 2), topTrailingRadius: min(4, height / 2))
                            .fill(V6Palette.paper.opacity(weight > 0 ? (hovered == index ? 0.95 : 0.55) : 0.12))
                            .frame(maxWidth: 28)
                            .frame(height: max(weight > 0 ? 3 : 1.5, height))
                            .padding(.horizontal, 1)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        let index = Int(point.x / max(1, geometry.size.width) * CGFloat(bars.count))
                        let found = bars.indices.contains(index) && !bars[index].totals.isEmpty ? index : nil
                        if hovered != found { hovered = found }
                    case .ended: hovered = nil
                    }
                }
            }
            .frame(height: Self.height)
            axis
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(period == .today ? "Use by hour" : "Use by day")
        .accessibilityValue(spoken)
    }

    @ViewBuilder private var axis: some View {
        Group {
            if period == .week {
                HStack(spacing: 0) {
                    ForEach(bars) { bar in
                        Text(bar.start.formatted(.dateTime.weekday(.abbreviated))).frame(maxWidth: .infinity)
                    }
                }
            } else {
                GeometryReader { geometry in
                    ForEach(ticks, id: \.self) { index in
                        Text(tick(bars[index].start))
                            .fixedSize()
                            .offset(x: geometry.size.width * CGFloat(index) / CGFloat(max(1, bars.count)) + 1)
                    }
                }
                .frame(height: 12)
            }
        }
        .font(.system(size: 9.5))
        .foregroundStyle(V6Palette.paper.opacity(0.4))
    }

    private var ticks: [Int] {
        Array(stride(from: 0, to: bars.count, by: period == .today ? 6 : 7))
    }

    private func tick(_ date: Date) -> String {
        period == .today ? date.formatted(.dateTime.hour()) : date.formatted(.dateTime.month(.abbreviated).day())
    }

    private var spoken: String {
        guard let top = bars.max(by: { $0.totals.weight(byCost: byCost) < $1.totals.weight(byCost: byCost) }), !top.totals.isEmpty
        else { return "Nothing" }
        return "Most at \(Self.title(top, period: period)), \(UsageFormat.tokens(top.totals.tokens.total)) tokens"
    }

    static func title(_ bar: UsageBar, period: UsagePeriod) -> String {
        period == .today ? bar.start.formatted(.dateTime.hour())
            : bar.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}

/// A small segmented control in the notch's own ink.
private struct UsageSegments<Value: Hashable & Identifiable>: View {
    let label: String
    @Binding var selection: Value
    let options: [Value]
    let title: KeyPath<Value, String>

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button { selection = option } label: {
                    Text(option[keyPath: title])
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(V6Palette.paper.opacity(isSelected ? 0.95 : 0.55))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background { if isSelected { Capsule().fill(V6Palette.paper.opacity(0.15)) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(NotchPlainButtonStyle())
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(V6Palette.paper.opacity(0.06)))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}
