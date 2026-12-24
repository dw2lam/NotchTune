import NotchTuneCore
import SwiftUI

/// "Codex finished", and what it did: hangs from the closed notch for a
/// moment. A click goes to the session.
struct FinishedPeek: Equatable, Sendable {
    var sessionID: String
    var title: String
    var detail: String
    var tool: AgentTool?

    init(sessionID: String, title: String, detail: String, tool: AgentTool? = nil) {
        self.sessionID = sessionID
        self.tool = tool
        self.title = title
        self.detail = detail
    }

    /// Nil when it's at work again, or was never done.
    init?(session: AgentSession?) {
        guard let session, session.phase == .completed else { return nil }
        sessionID = session.id
        tool = session.tool
        title = "\(session.tool.displayName) finished"
        // What it did reads at a glance; the reply's first words rarely do.
        detail = IslandLiveActivity.firstNonEmpty(
            TaskSummaryParts(summary: session.taskSummary)?.compactText,
            session.completionAssistantMessageText.map(CompletionPreviewText.plain),
            IslandLiveActivity.workspaceName(of: session)
        ) ?? ""
    }

    /// How long it stays before it tucks back: less than a warning, it had a
    /// card of its own.
    nonisolated static let duration: TimeInterval = 4
}

struct FinishedPeekRow: View {
    let peek: FinishedPeek
    var layout = PopupLayout.row

    /// As wide as its words where it isn't as wide as the notch.
    @MainActor
    static func size(for peek: FinishedPeek, in layout: PopupLayout) -> PopupSize {
        if case let .wings(cutout, _) = layout { return PopupSize(width: cutout + PopupParts.wing * 2, height: 42) }
        return PopupSize(width: words(of: peek) + PopupParts.rowSign * 2, height: 46)
    }

    @MainActor
    private static func words(of peek: FinishedPeek) -> CGFloat {
        let title = IslandLiveActivity.textWidth(peek.title, font: .systemFont(ofSize: 12, weight: .semibold))
        let detail = IslandLiveActivity.textWidth(peek.detail, font: .systemFont(ofSize: 11))
        return min(250, max(150, ceil(max(title, detail)) + 6))
    }

    var body: some View {
        PopupFrame(
            layout: layout, size: Self.size(for: peek, in: layout), wing: layout == .row ? PopupParts.rowSign : PopupParts.wing,
            meterWidth: 0
        ) {
            PopupCheck(tint: IslandDesignPalette.Status.completed)
        } figure: {
            icon
        } meter: {
            EmptyView()
        } words: {
            VStack(spacing: 1) {
                Text(peek.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.96))
                Text(peek.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(V6Palette.paper.opacity(0.66))
            }
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var icon: some View {
        if let icon = peek.tool.flatMap({ AgentAppIconProvider.icon(forProviderTitle: $0.displayName) }) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: 18, height: 18)
        } else {
            Image(systemName: "terminal").font(.system(size: 13, weight: .semibold)).foregroundStyle(V6Palette.paper.opacity(0.62))
        }
    }
}

/// The check a finish leads with. It draws itself.
private struct PopupCheck: View {
    let tint: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isIn = false

    var body: some View {
        CheckStroke()
            .trim(from: 0, to: isIn || reduceMotion ? 1 : 0)
            .stroke(tint, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
            .frame(width: 30, height: 30)
            .animation(.easeOut(duration: 0.28).delay(0.16), value: isIn)
            .onAppear { isIn = true }
            .accessibilityHidden(true)
    }
}

/// The round mark a popup leads with. The check draws itself.
struct PopupMark: View {
    enum Kind: Equatable {
        case check
        case symbol(String)
    }

    let kind: Kind
    let tint: Color
    var size: CGFloat = 28

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isIn = false

    var body: some View {
        let shows = isIn || reduceMotion
        ZStack {
            Circle().fill(tint)
            switch kind {
            case .check:
                CheckStroke()
                    .trim(from: 0, to: shows ? 1 : 0)
                    .stroke(V6Palette.ink.opacity(0.86), style: StrokeStyle(lineWidth: size * 0.1, lineCap: .round, lineJoin: .round))
                    .animation(.easeOut(duration: 0.24).delay(0.14), value: isIn)
            case let .symbol(name):
                Image(systemName: name)
                    .font(.system(size: size * 0.46, weight: .bold))
                    .foregroundStyle(V6Palette.ink.opacity(0.86))
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(shows ? 1 : 0.4)
        .animation(.spring(response: 0.42, dampingFraction: 0.52), value: isIn)
        .onAppear { isIn = true }
        .accessibilityHidden(true)
    }
}

struct CheckStroke: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.width * 0.3, y: rect.height * 0.515))
            p.addLine(to: CGPoint(x: rect.width * 0.443, y: rect.height * 0.657))
            p.addLine(to: CGPoint(x: rect.width * 0.714, y: rect.height * 0.343))
        }
        .offsetBy(dx: rect.minX, dy: rect.minY)
    }
}
