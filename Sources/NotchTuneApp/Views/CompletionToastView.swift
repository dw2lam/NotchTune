import NotchTuneCore
import SwiftUI

/// Position of the current toast inside the ring of recent completions.
struct CompletionToastQueuePosition: Equatable {
    let index: Int
    let count: Int
}

/// The compact "agent finished" surface that hangs off the notch.
///
/// Budgeted to roughly a fifth of the screen (see `NotificationSurfaceMetrics`):
/// a mark, what was asked for, who finished it, what the turn did ("Edited 4
/// files · Tests passed"), a three-line plain-text excerpt of the reply (two
/// under a summary, so the card keeps its height), and a single row of
/// actions. Anything longer lives behind "Jump" or the full session list —
/// never inline.
struct CompletionToastView: View {
    let session: AgentSession
    let referenceDate: Date
    var queuePosition: CompletionToastQueuePosition?
    var totalSessionCount: Int
    var isFlashing = false
    var isInteractive = true
    var lang: LanguageManager = .shared
    let onJump: () -> Void
    var onReply: ((String) -> Void)?
    /// A reply that failed to send, back for the field.
    var unsentReply: String?
    var onRotate: ((Bool) -> Void)?
    let onShowAll: () -> Void

    @State private var isReplying = false
    @State private var replyText = ""

    private static let horizontalInset: CGFloat = 18
    private static let topInset: CGFloat = 10
    private static let bottomInset: CGFloat = 12
    private static let rowSpacing: CGFloat = 6
    private static let actionRowHeight: CGFloat = 28
    private static let markSize: CGFloat = 30
    private static let markGap: CGFloat = 13
    /// The title and the line under it.
    private static let headerHeight: CGFloat = 34
    /// `TaskSummaryLine` at 11pt.
    private static let summaryRowHeight: CGFloat = 14
    private static let previewFont = Font.system(size: 12.5, weight: .regular)

    var body: some View {
        HStack(alignment: .top, spacing: Self.markGap) {
            PopupMark(kind: .check, tint: IslandDesignPalette.Status.completed, size: Self.markSize)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                header

                if let taskSummary {
                    TaskSummaryLine(parts: taskSummary)
                }

                if !previewText.isEmpty {
                    Text(previewText)
                        .font(Self.previewFont)
                        .foregroundStyle(V6Palette.paper.opacity(0.86))
                        .lineSpacing(1.5)
                        .lineLimit(Self.previewLineLimit(hasSummary: taskSummary != nil))
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                actionRow
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, Self.horizontalInset)
        .padding(.top, Self.topInset)
        .padding(.bottom, Self.bottomInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            guard isInteractive, !isReplying else { return }
            onJump()
        }
        .overlay {
            if isFlashing {
                (Color(hex: session.tool.brandColorHex) ?? .blue)
                    .opacity(0.18)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(headlineText)
        .onChange(of: unsentReply, initial: true) { _, unsent in
            guard let unsent else { return }
            replyText = unsent
            isReplying = true
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(promptText ?? headlineText)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.96))
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(session.spotlightAgeBadge)
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
                    .fixedSize()
            }
            Text(promptText == nil ? workspaceText : "\(headlineText) · \(workspaceText)")
                .font(.system(size: 11.5))
                .foregroundStyle(V6Palette.paper.opacity(0.62))
                .truncationMode(.middle)
        }
        .lineLimit(1)
        .frame(height: Self.headerHeight)
    }

    // MARK: - Actions

    @ViewBuilder
    private var actionRow: some View {
        if isReplying {
            replyRow
        } else {
            HStack(spacing: 8) {
                Button(action: onJump) {
                    NotificationKeyHintedTitle(keys: "⏎") {
                        Label(jumpTitle, systemImage: "arrow.up.forward")
                            .labelStyle(.titleAndIcon)
                    }
                    // ⌘R from NotificationCardKeyCommand: open the reply row.
                    // Lives on the Jump label because the action row (and so
                    // this label) is exactly what the reply row replaces.
                    .onReceive(NotificationCenter.default.publisher(for: .notificationCardKeyCommand)) { notification in
                        guard onReply != nil,
                              NotificationCardKeyCommandBus.command(from: notification, sessionID: session.id) == .openReply else {
                            return
                        }
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isReplying = true
                        }
                    }
                }
                .buttonStyle(ToastButtonStyle(kind: .primary, haptic: .jump))

                if onReply != nil {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isReplying = true
                        }
                    } label: {
                        Label(lang.t("completion.toast.reply"), systemImage: "arrowshape.turn.up.left")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(ToastButtonStyle(kind: .secondary))
                }

                Spacer(minLength: 4)

                if let queuePosition, queuePosition.count > 1 {
                    queueControls(queuePosition)
                }

                Button(action: onShowAll) {
                    Text(lang.t("completion.toast.showAll", totalSessionCount))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(V6Palette.paper.opacity(0.42))
                }
                .buttonStyle(NotchPlainButtonStyle())
            }
            .frame(height: Self.actionRowHeight)
            .transition(.opacity)
        }
    }

    private func queueControls(_ position: CompletionToastQueuePosition) -> some View {
        HStack(spacing: 2) {
            Button {
                onRotate?(false)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(ToastIconButtonStyle(haptic: .tabs))
            .accessibilityLabel(lang.t("completion.toast.previous"))

            Text("\(position.index + 1)/\(position.count)")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(V6Palette.paper.opacity(0.5))
                .monospacedDigit()

            Button {
                onRotate?(true)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(ToastIconButtonStyle(haptic: .tabs))
            .accessibilityLabel(lang.t("completion.toast.next"))
        }
        .padding(.trailing, 4)
    }

    private var replyRow: some View {
        HStack(spacing: 8) {
            ReplyTextField(
                placeholder: lang.t("completion.replyPlaceholder", session.completionReplyRecipientName),
                text: $replyText,
                onSubmit: { submitReply() }
            )
            .frame(height: Self.actionRowHeight)

            Button {
                submitReply()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(
                        trimmedReply.isEmpty ? V6Palette.paper.opacity(0.22) : V6Palette.paper.opacity(0.92)
                    )
            }
            .buttonStyle(NotchPlainButtonStyle(haptic: .confirm))
            .disabled(trimmedReply.isEmpty)
            .accessibilityLabel(lang.t("question.sendReply"))

            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isReplying = false
                    replyText = ""
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(ToastIconButtonStyle())
            .accessibilityLabel(lang.t("settings.general.cancel"))
        }
        .frame(height: Self.actionRowHeight)
        .transition(.opacity)
    }

    private var trimmedReply: String {
        replyText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submitReply() {
        let text = trimmedReply
        guard !text.isEmpty else { return }
        replyText = ""
        isReplying = false
        onReply?(text)
    }

    // MARK: - Text

    private var headlineText: String {
        lang.t("completion.toast.finished", session.tool.displayName)
    }

    private var workspaceText: String {
        let workspace = session.spotlightWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = workspace.isEmpty ? session.tool.displayName : workspace
        guard let branch = session.spotlightWorktreeBranch?.trimmingCharacters(in: .whitespacesAndNewlines),
              !branch.isEmpty else {
            return title
        }
        return "\(title) (\(branch))"
    }

    /// What the turn was asked to do, in the user's own words.
    private var promptText: String? {
        let prompt = [session.latestUserPromptText, session.initialUserPromptText]
            .compactMap { $0?.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return prompt
    }

    private var previewText: String {
        Self.previewText(for: session)
    }

    private var taskSummary: TaskSummaryParts? {
        TaskSummaryParts(summary: session.taskSummary, lang: lang)
    }

    private var jumpTitle: String {
        if let terminal = session.spotlightTerminalBadge, !terminal.isEmpty {
            return lang.t("completion.toast.jumpTo", terminal)
        }
        return lang.t("completion.toast.jump")
    }

    static func previewText(for session: AgentSession) -> String {
        if let text = session.completionAssistantMessageText, !text.isEmpty {
            let plain = CompletionPreviewText.plain(text)
            if !plain.isEmpty { return plain }
        }
        let summary = CompletionPreviewText.plain(session.summary)
        return summary == SessionPhase.completed.displayName ? "" : summary
    }

    // MARK: - Height estimate (window sizing before the first SwiftUI measure)

    /// The reply preview gives up a line to the summary row, so the card
    /// keeps its height.
    nonisolated static func previewLineLimit(hasSummary: Bool) -> Int {
        NotificationSurfaceMetrics.previewLineLimit - (hasSummary ? 1 : 0)
    }

    /// Estimates the toast height so the panel opens at (nearly) its final
    /// size instead of flashing a tall blank surface and shrinking.
    nonisolated static func estimatedHeight(
        for session: AgentSession,
        contentWidth: CGFloat
    ) -> CGFloat {
        var height = topInset + headerHeight + rowSpacing
        let hasSummary = session.taskSummary.map { !$0.isEmpty } ?? false
        if hasSummary {
            height += summaryRowHeight + rowSpacing
        }
        let preview = previewText(for: session)
        if !preview.isEmpty {
            let font = NSFont.systemFont(ofSize: 12.5)
            let lineHeight = ceil(font.ascender - font.descender + font.leading) + 1.5
            let available = max(120, contentWidth - horizontalInset * 2 - markSize - markGap)
            let rect = (preview as NSString).boundingRect(
                with: NSSize(width: available, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font]
            )
            let lines = min(
                CGFloat(previewLineLimit(hasSummary: hasSummary)),
                max(1, ceil(rect.height / lineHeight))
            )
            height += lines * lineHeight + rowSpacing
        }
        height += 2 + actionRowHeight + bottomInset
        return ceil(height)
    }
}

// MARK: - Button styles

/// Toast actions. Liquid Glass capsules on a glass panel (Jump = paper-tinted
/// prominent glass, Reply = plain glass); the original solid capsules otherwise.
struct ToastButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
    }

    let kind: Kind
    var haptic: HapticEvent = .buttons

    @Environment(\.islandControlGlass) private var usesGlass

    func makeBody(configuration: Configuration) -> some View {
        toastBody(configuration).notchHapticOnPress(configuration.isPressed, haptic)
    }

    @ViewBuilder
    private func toastBody(_ configuration: Configuration) -> some View {
        if usesGlass, LiquidGlass.isSupported {
            configuration.label
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(glassForeground)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .contentShape(Capsule())
                .islandGlass(in: Capsule(), tint: glassTint(configuration.isPressed))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        } else {
            configuration.label
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(foreground)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(background.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
                .overlay(Capsule().strokeBorder(stroke, lineWidth: 1))
                .contentShape(Capsule())
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }

    private var glassForeground: Color {
        switch kind {
        case .primary: V6Palette.ink.opacity(0.9)
        case .secondary: V6Palette.paper.opacity(0.9)
        }
    }

    private func glassTint(_ isPressed: Bool) -> Color? {
        switch kind {
        case .primary: V6Palette.paper.opacity(isPressed ? 0.7 : 0.86)
        case .secondary: isPressed ? .white.opacity(0.08) : nil
        }
    }

    private var foreground: Color {
        switch kind {
        case .primary: V6Palette.ink.opacity(0.92)
        case .secondary: V6Palette.paper.opacity(0.82)
        }
    }

    private var background: Color {
        switch kind {
        case .primary: V6Palette.paper.opacity(0.9)
        case .secondary: .white.opacity(0.08)
        }
    }

    private var stroke: Color {
        switch kind {
        case .primary: .clear
        case .secondary: .white.opacity(0.1)
        }
    }
}

/// Small circular toast controls (queue chevrons, cancel reply).
struct ToastIconButtonStyle: ButtonStyle {
    var haptic: HapticEvent = .buttons

    @Environment(\.islandControlGlass) private var usesGlass

    func makeBody(configuration: Configuration) -> some View {
        IslandGlassIconDisc(
            label: configuration.label,
            isPressed: configuration.isPressed,
            fallbackFill: .white.opacity(0.06),
            fallbackPressedFill: .white.opacity(0.14),
            foreground: V6Palette.paper.opacity(usesGlass ? 0.72 : 0.55),
            pressedForeground: V6Palette.paper.opacity(0.9),
            haptic: haptic
        )
    }
}
