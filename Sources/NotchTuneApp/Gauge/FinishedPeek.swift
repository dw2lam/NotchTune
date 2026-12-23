import NotchTuneCore
import SwiftUI

/// "Codex finished", and what it did: hangs from the closed notch for a
/// moment. A click goes to the session.
struct FinishedPeek: Equatable, Sendable {
    var sessionID: String
    var title: String
    var detail: String

    init(sessionID: String, title: String, detail: String) {
        self.sessionID = sessionID
        self.title = title
        self.detail = detail
    }

    /// Nil when it's at work again, or was never done.
    init?(session: AgentSession?) {
        guard let session, session.phase == .completed else { return nil }
        sessionID = session.id
        title = "\(session.tool.displayName) finished"
        // What it did reads at a glance; the reply's first words rarely do.
        detail = IslandLiveActivity.firstNonEmpty(
            TaskSummaryParts(summary: session.taskSummary)?.compactText,
            session.completionAssistantMessageText.map(CompletionPreviewText.plain),
            IslandLiveActivity.workspaceName(of: session)
        ) ?? ""
    }

    /// How long it stays before it tucks back.
    nonisolated static let duration: TimeInterval = 4
}

struct FinishedPeekRow: View {
    let peek: FinishedPeek

    static let height: CGFloat = 58
    private static let sideInset: CGFloat = 18
    private static let markSize: CGFloat = 28
    private static let gap: CGFloat = 11

    /// As wide as its words, within reason.
    @MainActor
    static func width(for peek: FinishedPeek) -> CGFloat {
        let title = IslandLiveActivity.textWidth(peek.title, font: .systemFont(ofSize: 13, weight: .semibold))
        let detail = IslandLiveActivity.textWidth(peek.detail, font: .systemFont(ofSize: 11))
        return min(360, max(NotchLevelRow.width, ceil(max(title, detail)) + sideInset * 2 + markSize + gap + 4))
    }

    var body: some View {
        HStack(spacing: Self.gap) {
            PopupMark(kind: .check, tint: IslandDesignPalette.Status.completed, size: Self.markSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(peek.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.96))
                Text(peek.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(V6Palette.paper.opacity(0.68))
            }
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .padding(.horizontal, Self.sideInset)
        .frame(width: Self.width(for: peek), height: Self.height, alignment: .leading)
        .accessibilityElement(children: .combine)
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

private struct CheckStroke: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.width * 0.3, y: rect.height * 0.515))
            p.addLine(to: CGPoint(x: rect.width * 0.443, y: rect.height * 0.657))
            p.addLine(to: CGPoint(x: rect.width * 0.714, y: rect.height * 0.343))
        }
        .offsetBy(dx: rect.minX, dy: rect.minY)
    }
}
