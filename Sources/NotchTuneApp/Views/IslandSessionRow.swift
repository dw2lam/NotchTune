import SwiftUI
@preconcurrency import MarkdownUI
import NotchTuneCore

enum IslandSessionRowPresentation {
    case list
    case notification
}

/// One session: a row of the list, or the card of a notification.
struct IslandSessionRow: View {
    let session: AgentSession
    let referenceDate: Date
    var stateIndicator: IslandSessionStateIndicator = .animatedDot
    var completedStaleThreshold: TimeInterval = AgentSession.staleCompletedDisplayThreshold
    var isActionable: Bool = false
    var showsWaitingTime: Bool = false
    var waitingSince: Date?
    var useDrawingGroup: Bool = true
    var isInteractive: Bool = true
    var presentation: IslandSessionRowPresentation = .list
    var sideInset: CGFloat = 16
    var isFlashing: Bool = false
    var lang: LanguageManager = .shared
    /// Where this card sits among the sessions waiting on the user.
    var queuePosition: AttentionQueuePosition?
    var onApprove: ((ApprovalAction) -> Void)?
    var onAnswer: ((QuestionPromptResponse) -> Void)?
    var onReply: ((String) -> Void)?
    /// A reply that failed to send, back for the field.
    var unsentReply: String?
    var onChat: (() -> Void)?
    let onJump: () -> Void
    var onDismiss: (() -> Void)?
    /// The row's context menu, offered when the session looks stuck.
    var onDismissStuck: (() -> Void)?

    @State private var isHighlighted = false
    @State private var detailOverride: Bool?
    @Environment(\.islandControlGlass) private var usesGlassControls
    @State private var replyText: String = ""

    var body: some View {
        rowBody(referenceDate: referenceDate)
    }

    private func rowBody(referenceDate: Date) -> some View {
        let rawPresence = session.islandPresence(at: referenceDate)
        let isStaleCompleted = session.isStaleCompletedForIsland(
            at: referenceDate,
            threshold: completedStaleThreshold
        )
        let defaultShowsDetail = !isStaleCompleted && (rawPresence != .inactive || isActionable)
        let showsDetail = detailOverride ?? defaultShowsDetail
        let presence = isStaleCompleted
            ? .inactive
            : ((showsDetail && rawPresence == .inactive) ? .active : rawPresence)
        return VStack(alignment: .leading, spacing: 0) {
            rowSummary(presence: presence, showsDetail: showsDetail)

            if showsDetail {
                rowAuxiliaryDetails(presence: presence)

                if shouldShowEmbeddedDetailBody {
                    embeddedDetailBody
                        .padding(.leading, detailLeadingInset)
                        .padding(.trailing, sideInset)
                        .padding(.bottom, 13)
                }
            }
        }
        .background {
            if presentation == .list {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(rowFillColor(for: presence))
                    .padding(.horizontal, max(4, sideInset - 8))
                    .padding(.vertical, 1)
            } else {
                rowFillColor(for: presence)
            }
        }
        .overlay {
            if isFlashing {
                RoundedRectangle(cornerRadius: presentation == .list ? 12 : 0, style: .continuous)
                    .fill((Color(hex: session.tool.brandColorHex) ?? .blue).opacity(0.18))
                    .padding(.horizontal, presentation == .list ? max(4, sideInset - 8) : 0)
            }
        }
        .overlay(alignment: .top) {
            if presentation == .notification {
                Rectangle()
                    .fill(.white.opacity(0.045))
                    .frame(height: 1)
            }
        }
        .overlay(alignment: .leading) {
            if showsLeadingStatusBar {
                RoundedRectangle(cornerRadius: 999, style: .continuous)
                    .fill(statusTint(for: presence))
                    .frame(width: 3)
                    .padding(.vertical, showsDetail ? 10 : 8)
                    .padding(.leading, 14)
            }
        }
        .opacity(isStaleCompleted ? 0.7 : 1)
        .modifier(ConditionalDrawingGroup(enabled: useDrawingGroup && !isActionable))
        .contentShape(Rectangle())
        .animation(.easeInOut(duration: 0.15), value: isHighlighted)
        .onTapGesture(perform: handlePrimaryTap)
        .contextMenu {
            if let onDismissStuck, session.isDismissibleLocally(at: referenceDate) {
                Button(lang.t("island.dismissSession"), action: onDismissStuck)
            }
        }
        .onHover { hovering in
            guard isInteractive, allowsRowHoverHighlight else { return }
            isHighlighted = hovering
        }
        .onChange(of: isInteractive) { _, interactive in
            if !interactive {
                detailOverride = nil
            }
        }
    }

    @ViewBuilder
    private func rowSummary(presence: IslandSessionPresence, showsDetail: Bool) -> some View {
        if presentation == .list {
            listRowSummary(presence: presence, showsDetail: showsDetail)
        } else {
            notificationRowSummary(presence: presence, showsDetail: showsDetail)
        }
    }

    /// Hover list row: status indicator centred on a title + one-line
    /// subtitle, flat agent tag and age pill on the title line. No dividers,
    /// no chevron — the whole row jumps to the terminal.
    private func listRowSummary(presence: IslandSessionPresence, showsDetail: Bool) -> some View {
        HStack(alignment: .center, spacing: Self.listIndicatorGap) {
            if showsLeadingStatusIndicator {
                statusIndicator(for: presence)
                    .frame(width: Self.listIndicatorWidth)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 8) {
                    Text(summaryHeadlineText)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(titleColor(for: presence))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 10)

                    HStack(spacing: 6) {
                        listAgentTag
                        if session.isRemote {
                            listPill("SSH")
                        }
                        if let terminal = session.spotlightTerminalBadge {
                            listPill(terminal)
                        }
                        listPill(session.spotlightAgeBadge, minWidth: 38)
                        if let onChat {
                            Button(action: onChat) {
                                Image(systemName: "bubble.left")
                                    .font(.system(size: 12, weight: .medium))
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(NotchPlainButtonStyle())
                            .accessibilityLabel("Chat with \(session.title)")
                            .help("Open conversation")
                        }
                        if let onDismiss {
                            DismissButton(action: onDismiss)
                        }
                    }
                    .fixedSize()
                }

                if showsDetail {
                    listSubtitleLines(presence: presence)
                }
            }
        }
        .padding(.leading, rowLeadingInset)
        .padding(.trailing, sideInset)
        .padding(.vertical, 9)
        .help(session.spotlightTerminalLabel ?? "")
    }

    @ViewBuilder
    private func listSubtitleLines(presence: IslandSessionPresence) -> some View {
        let subtle = V6Palette.paper.opacity(presence == .inactive ? 0.36 : 0.5)

        if session.phase == .running, let prompt = session.spotlightPromptText {
            Text(listPromptLine(prompt))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(V6Palette.paper.opacity(0.74))
                .lineLimit(1)
                .truncationMode(.tail)
        }

        if let subtitle = listSubtitleText {
            Text(session.phase == .running ? listActivityLine(subtitle) : AttributedString(subtitle))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(subtle)
                .lineLimit(1)
                .truncationMode(.tail)
        }

        if session.phase == .completed,
           let taskSummary = TaskSummaryParts(summary: session.taskSummary, lang: lang) {
            TaskSummaryLine(parts: taskSummary)
                .opacity(presence == .inactive ? 0.75 : 1)
        }
    }

    /// "You:" in the dim ink, the prompt itself a step brighter.
    private func listPromptLine(_ prompt: String) -> AttributedString {
        var label = AttributedString("You: ")
        label.foregroundColor = V6Palette.paper.opacity(0.42)
        return label + AttributedString(CompletionPreviewText.plain(prompt))
    }

    /// "Editing AppModel.swift" with the verb in the running tint.
    private func listActivityLine(_ phrase: String) -> AttributedString {
        let parts = phrase.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let verb = parts.first else { return AttributedString(phrase) }
        var head = AttributedString(String(verb))
        head.foregroundColor = IslandDesignPalette.Status.running
        guard parts.count > 1 else { return head }
        return head + AttributedString(" " + parts[1])
    }

    private static let listIndicatorWidth: CGFloat = 20
    private static let listIndicatorGap: CGFloat = 12

    /// One plain-text line: what a running agent is doing right now, or the
    /// first line of its last reply. Attention rows carry their own card.
    private var listSubtitleText: String? {
        if session.phase.requiresAttention, shouldShowEmbeddedDetailBody {
            return nil
        }

        let raw: String?
        if session.phase == .running,
           let tool = session.currentToolName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !tool.isEmpty {
            raw = IslandLiveActivity.activityPhrase(tool: tool, session: session)
        } else {
            raw = session.spotlightActivityLineText ?? expandedActivityLineText
        }

        guard let raw else { return nil }
        let plain = CompletionPreviewText.plain(raw)
        return plain.isEmpty ? nil : plain
    }

    private var listAgentTag: some View {
        let tint = Color(hex: session.tool.brandColorHex) ?? V6Palette.paper
        return Text(session.completionReplyRecipientName)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func listPill(_ title: String, minWidth: CGFloat = 0) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(V6Palette.paper.opacity(0.55))
            .frame(minWidth: max(0, minWidth - 14))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func notificationRowSummary(presence: IslandSessionPresence, showsDetail: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if showsLeadingStatusIndicator {
                statusIndicator(for: presence)
                    .frame(width: 20, alignment: .top)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(summaryHeadlineText)
                    .font(summaryTitleFont)
                    .foregroundStyle(titleColor(for: presence))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if showsDetail,
                   let promptLine = summaryPromptLineText {
                    Text(promptLine)
                        .font(.system(size: 11.2, weight: .medium))
                        .foregroundStyle(summaryPromptColor(for: presence))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 10)

            // Same flat tags as the session list, so a card and its row match.
            HStack(spacing: 6) {
                if let queuePosition {
                    listPill(lang.t("approval.queuePosition", queuePosition.index + 1, queuePosition.count))
                }
                listAgentTag
                if session.isRemote {
                    listPill("SSH")
                }
                if let terminalBadge = session.spotlightTerminalBadge {
                    listPill(terminalBadge)
                }
                listPill(session.spotlightAgeBadge, minWidth: 38)
                detailToggleButton(isOpen: showsDetail)
                if let onDismiss {
                    DismissButton(action: onDismiss)
                }
            }
        }
        .padding(.leading, rowLeadingInset)
        .padding(.trailing, sideInset)
        .padding(.top, 11)
        .padding(.bottom, showsDetail ? 8 : 11)
    }

    @ViewBuilder
    private func rowAuxiliaryDetails(presence: IslandSessionPresence) -> some View {
        if showsWaitingTime, session.phase.requiresAttention {
            HStack(spacing: 5) {
                Image(systemName: "hourglass")
                    .font(.system(size: 9, weight: .semibold))
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    Text("Waiting \(subagentElapsed(since: waitingSince ?? session.updatedAt, at: timeline.date))")
                        .font(.system(size: 10.5, weight: .medium))
                }
            }
            .foregroundStyle(statusTint(for: presence).opacity(0.9))
            .padding(.leading, detailLeadingInset)
            .padding(.trailing, sideInset)
            .padding(.bottom, 10)
        }

        if presentation == .notification,
           !shouldShowEmbeddedDetailBody,
           let activityLine = session.spotlightActivityLineText ?? expandedActivityLineText {
            Text(activityLine)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(activityColor(for: presence).opacity(0.94))
                .lineLimit(2)
                .padding(.leading, detailLeadingInset)
                .padding(.trailing, sideInset)
                .padding(.bottom, 10)
        }

        if let subagents = session.claudeMetadata?.activeSubagents,
           !subagents.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 9, weight: .medium))
                    Text(lang.t("subagents.title", subagents.count))
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.cyan.opacity(0.8))

                ForEach(subagents, id: \.agentID) { sub in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(sub.summary != nil
                                ? IslandDesignPalette.Status.completed
                                : IslandDesignPalette.Status.running)
                            .frame(width: 6, height: 6)
                        Text(sub.agentType ?? sub.agentID)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                        if let desc = sub.taskDescription {
                            Text("(\(desc))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.5))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if sub.summary != nil {
                            Text(lang.t("subagents.completed"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.4))
                        } else if let started = sub.startedAt {
                            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                                Text(subagentElapsed(since: started, at: timeline.date))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.4))
                            }
                        }
                    }
                }
            }
            .padding(.leading, detailLeadingInset)
            .padding(.trailing, sideInset)
            .padding(.bottom, 10)
        }

        if let tasks = session.claudeMetadata?.activeTasks,
           !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(taskSummary(tasks))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
                ForEach(tasks) { task in
                    HStack(spacing: 5) {
                        taskStatusIcon(task.status)
                        Text(task.title)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(task.status == .completed
                                ? .white.opacity(0.4)
                                : .white.opacity(0.7))
                            .strikethrough(task.status == .completed)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.leading, detailLeadingInset)
            .padding(.trailing, sideInset)
            .padding(.bottom, 10)
        }
    }

    private func sideBadge(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(V6Palette.paper.opacity(sideBadgeForegroundOpacity))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .islandChipBackground(Capsule(), usesGlass: usesGlassControls) { chip in
                chip.background(.white.opacity(presentation == .notification ? 0.045 : 0.06), in: Capsule())
            }
    }

    private var sideBadgeForegroundOpacity: Double {
        if usesGlassControls {
            return presentation == .notification ? 0.66 : 0.76
        }
        return presentation == .notification ? 0.52 : 0.7
    }

    private var summaryPromptLineText: String? {
        if presentation == .notification {
            if session.phase == .completed {
                return notificationCompletedPromptLineText
            }
            return session.notificationHeaderPromptLineText
        }

        return session.spotlightPromptLineText ?? expandedPromptLineText
    }

    private var summaryHeadlineText: String {
        if presentation == .notification, session.phase == .completed {
            return notificationWorkspaceHeadlineText
        }

        return session.spotlightHeadlineText
    }

    private var notificationWorkspaceHeadlineText: String {
        let workspace = session.spotlightWorkspaceName.trimmedForNotificationCard
        let title = workspace.isEmpty ? session.tool.displayName : workspace
        guard let branch = session.spotlightWorktreeBranch?.trimmedForNotificationCard,
              !branch.isEmpty else {
            return title
        }

        return "\(title) (\(branch))"
    }

    private var notificationCompletedPromptLineText: String? {
        if let prompt = session.latestUserPromptText?.trimmedForNotificationCard, !prompt.isEmpty {
            return "You: \(prompt)"
        }

        if let prompt = session.initialUserPromptText?.trimmedForNotificationCard, !prompt.isEmpty {
            return "You: \(prompt)"
        }

        return nil
    }

    private var rowLeadingInset: CGFloat {
        if presentation == .notification {
            return sideInset
        }

        return switch stateIndicator {
        case .bar:
            max(28, sideInset)
        case .tint:
            sideInset
        case .animatedDot, .glyph:
            sideInset
        }
    }

    private var detailLeadingInset: CGFloat {
        if presentation == .notification {
            return sideInset
        }

        return switch stateIndicator {
        case .bar:
            max(28, sideInset)
        case .tint:
            sideInset
        case .animatedDot, .glyph:
            sideInset + Self.listIndicatorWidth + Self.listIndicatorGap
        }
    }

    private var showsLeadingStatusIndicator: Bool {
        presentation == .list && stateIndicator != .tint && stateIndicator != .bar
    }

    private var showsLeadingStatusBar: Bool {
        presentation == .list && stateIndicator == .bar
    }

    private var summaryTitleFont: Font {
        .system(size: presentation == .notification ? 13.2 : (isActionable ? 13.8 : 13.2), weight: .semibold)
    }

    private func summaryPromptColor(for presence: IslandSessionPresence) -> Color {
        if presentation == .notification {
            return V6Palette.paper.opacity(session.phase == .completed ? 0.38 : 0.46)
        }

        return V6Palette.paper.opacity(presence == .inactive ? 0.34 : 0.52)
    }

    private func titleColor(for presence: IslandSessionPresence) -> Color {
        if stateIndicator == .tint && presence != .inactive {
            return statusTint(for: presence)
        }

        if presentation == .notification, session.phase == .completed {
            return .white.opacity(0.78)
        }

        return headlineColor(for: presence)
    }

    @ViewBuilder
    private var actionableBody: some View {
        switch session.phase {
        case .waitingForApproval:
            approvalActionBody
        case .waitingForAnswer:
            questionActionBody
        case .completed:
            completionActionBody
        case .running:
            EmptyView()
        }
    }

    private var shouldShowEmbeddedDetailBody: Bool {
        if session.phase.requiresAttention {
            return true
        }
        if session.phase == .completed {
            return isActionable && completionHasExpandedBody
        }
        return presentation == .notification && session.phase == .running && runningDetailText != nil
    }

    private var completionHasExpandedBody: Bool {
        !completionMessageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || onReply != nil
    }

    @ViewBuilder
    private var embeddedDetailBody: some View {
        switch session.phase {
        case .waitingForApproval, .waitingForAnswer, .completed:
            actionableBody
        case .running:
            runningDetailBody
        }
    }

    private var runningDetailBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let runningDetailText {
                Text(runningDetailText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                            .fill(Color.white.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                            .strokeBorder(.white.opacity(0.06))
                    )
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Approval action area

    /// About ten lines: most commands fit whole, the rest scroll.
    private static let approvalCommandMaxHeight: CGFloat = 150

    private var approvalActionBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(lang.t("approval.toolPermissionRequested"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(0.86))

            VStack(alignment: .leading, spacing: 8) {
                AutoHeightScrollView(maxHeight: Self.approvalCommandMaxHeight) {
                    Text(commandPreviewText)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(V6Palette.paper.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if session.permissionRequest?.commandPreview?.isTruncated == true {
                    Text(lang.t("approval.commandTruncated"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(V6Palette.paper.opacity(0.72))
                }

                if let path = approvalPathLine {
                    Text(path)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(V6Palette.paper.opacity(0.42))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                    .fill(Color.white.opacity(0.045))
            )

            HStack(spacing: 8) {
                approvalAnswerButtons
            }

            // A row of its own: the label is what it grants, so it can't be
            // squeezed down to "Always Al…".
            if let offer = session.alwaysAllowOffer {
                alwaysAllowButton(offer)
            }
        }
    }

    /// Key hints only where the shortcuts work: the notification card
    /// (see NotificationCardKeyCommand).
    private var showsApprovalKeyHints: Bool {
        presentation == .notification
    }

    @ViewBuilder
    private var approvalAnswerButtons: some View {
        Button { onApprove?(.deny) } label: {
            NotificationKeyHintedTitle(
                session.permissionRequest?.secondaryActionTitle ?? lang.t("approval.deny"),
                keys: showsApprovalKeyHints ? "⌘N" : nil
            )
        }
        .buttonStyle(IslandActionButtonStyle(kind: .secondary, expands: true, haptic: .decline))
        Button { onApprove?(.allowOnce) } label: {
            NotificationKeyHintedTitle(
                session.permissionRequest?.primaryActionTitle ?? lang.t("approval.allowOnce"),
                keys: showsApprovalKeyHints ? "⌘Y" : nil
            )
        }
        .buttonStyle(IslandActionButtonStyle(kind: .warning, expands: true))
    }

    private func alwaysAllowButton(_ offer: AlwaysAllowOffer) -> some View {
        let title = switch offer.grant {
        case let .scope(scope):
            lang.t("approval.alwaysAllow", scope)
        case .allEdits:
            lang.t("approval.alwaysAllowEdits")
        }
        return Button { onApprove?(offer.action) } label: {
            NotificationKeyHintedTitle(keys: showsApprovalKeyHints ? "⇧⌘Y" : nil) {
                Text(title).truncationMode(.middle)
            }
        }
        .buttonStyle(IslandActionButtonStyle(kind: .primary, expands: true))
        .help(title)
    }

    // MARK: - Question action area

    private var questionActionBody: some View {
        StructuredQuestionPromptView(
            prompt: session.questionPrompt,
            lang: lang,
            keyboardSessionID: presentation == .notification ? session.id : nil,
            onAnswer: { onAnswer?($0) }
        )
    }

    // MARK: - Completion action area

    private var completionActionBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !completionMessageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                AutoHeightScrollView(maxHeight: 2000) {
                    Markdown(completionMessageText)
                        .markdownTheme(.completionCard)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
            } else {
                completionEmptyState
            }

            if onReply != nil {
                Rectangle()
                    .fill(.white.opacity(completionDividerOpacity))
                    .frame(height: 1)

                completionReplyInput
            }
        }
        .background(
            RoundedRectangle(cornerRadius: IslandRadius.card, style: .continuous)
                .fill(Color.white.opacity(completionCardFillOpacity))
        )
        .overlay(
            RoundedRectangle(cornerRadius: IslandRadius.card, style: .continuous)
                .strokeBorder(.white.opacity(completionCardStrokeOpacity))
        )
    }

    private var completionDoneOpacity: Double {
        presentation == .notification ? 0.82 : 0.96
    }

    private var completionDividerOpacity: Double {
        presentation == .notification ? 0.035 : 0.04
    }

    private var completionCardFillOpacity: Double {
        presentation == .notification ? 0.035 : 0.045
    }

    private var completionCardStrokeOpacity: Double {
        presentation == .notification ? 0.06 : 0.08
    }

    private var completionEmptyState: some View {
        HStack {
            Text(lang.t("completion.done"))
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(IslandDesignPalette.Status.completed.opacity(completionDoneOpacity))

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var completionReplyInput: some View {
        HStack(spacing: 8) {
            ReplyTextField(
                placeholder: lang.t("completion.replyPlaceholder", session.completionReplyRecipientName),
                text: $replyText,
                onSubmit: { submitReply() }
            )
            .frame(height: 32)

            Button {
                submitReply()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 24))
                    .foregroundColor(replyText.trimmingCharacters(in: .whitespaces).isEmpty
                        ? .white.opacity(0.2) : .white.opacity(0.9))
            }
            .buttonStyle(NotchPlainButtonStyle(haptic: .confirm))
            .disabled(replyText.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityLabel(lang.t("question.sendReply"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onChange(of: unsentReply, initial: true) { _, unsent in
            if let unsent { replyText = unsent }
        }
    }

    private func submitReply() {
        let text = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        replyText = ""
        onReply?(text)
    }

    // MARK: - Actionable helpers

    private var completionMessageText: String {
        if let text = session.completionAssistantMessageText?.trimmedForNotificationCard, !text.isEmpty {
            return text
        }
        let summary = session.summary.trimmedForNotificationCard
        return summary == SessionPhase.completed.displayName ? "" : summary
    }

    private var commandPreviewText: String {
        if let command = session.permissionRequest?.commandPreview {
            return "$ \(command.text)"
        }
        let preview = session.currentCommandPreviewText?.trimmedForNotificationCard
        if let preview, !preview.isEmpty {
            return "$ \(preview)"
        }
        return session.permissionRequest?.summary.trimmedForNotificationCard ?? session.summary.trimmedForNotificationCard
    }

    /// The affected path, unless it only repeats the command above it.
    private var approvalPathLine: String? {
        guard let path = session.permissionRequest?.affectedPath.trimmedForNotificationCard,
              !path.isEmpty else {
            return nil
        }
        return session.permissionRequest?.commandPreview?.repeats(path) == true ? nil : path
    }

    private var runningDetailText: String? {
        if let preview = session.currentCommandPreviewText?.trimmedForNotificationCard,
           !preview.isEmpty {
            return "$ \(preview)"
        }

        if let activity = session.spotlightActivityLineText?.trimmedForNotificationCard,
           !activity.isEmpty {
            return activity
        }

        let summary = session.summary.trimmedForNotificationCard
        return summary.isEmpty ? nil : summary
    }

    private func subagentElapsed(since start: Date, at now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(start))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        let secs = seconds % 60
        return "\(minutes)m \(secs)s"
    }

    private func taskSummary(_ tasks: [ClaudeTaskInfo]) -> String {
        let done = tasks.filter { $0.status == .completed }.count
        let prog = tasks.filter { $0.status == .inProgress }.count
        let pend = tasks.filter { $0.status == .pending }.count
        return lang.t("tasks.summary", done, prog, pend)
    }

    @ViewBuilder
    private func taskStatusIcon(_ status: ClaudeTaskInfo.Status) -> some View {
        switch status {
        case .completed:
            Image(systemName: "checkmark.square.fill")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
        case .inProgress:
            Circle()
                .fill(IslandDesignPalette.Status.running)
                .frame(width: 6, height: 6)
        case .pending:
            Circle()
                .strokeBorder(.white.opacity(0.3), lineWidth: 1)
                .frame(width: 6, height: 6)
        }
    }

    @ViewBuilder
    private func statusIndicator(for presence: IslandSessionPresence) -> some View {
        let tint = statusTint(for: presence)
        switch stateIndicator {
        case .animatedDot:
            // Only running / actionable dots pulse; every other row's dot is
            // static, so its timeline stays paused instead of ticking 30×/s
            // for every idle row while the list is open.
            let pulses = presence == .running || isActionable
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !pulses)) { context in
                let pulse = pulses
                    ? (sin(context.date.timeIntervalSinceReferenceDate * 3.2) + 1) / 2
                    : 0
                Circle()
                    .fill(tint)
                    .frame(width: 9, height: 9)
                    .shadow(color: tint.opacity(presence == .inactive ? 0 : 0.36 + (pulse * 0.26)), radius: 4 + (pulse * 3))
                    .padding(.top, 6)
            }
            .frame(width: 10, height: 24, alignment: .top)
        case .bar:
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(tint)
                .frame(width: 4, height: isActionable ? 34 : 28)
                .padding(.top, 2)
        case .glyph:
            Image(systemName: statusGlyphName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 14, height: 20)
                .padding(.top, 1)
        case .tint:
            Circle()
                .fill(tint.opacity(presence == .inactive ? 0.54 : 0.92))
                .frame(width: 8, height: 8)
                .padding(.top, 6)
        }
    }

    private func rowFillColor(for presence: IslandSessionPresence) -> Color {
        if presentation == .notification {
            return Color.clear
        }

        let base = isHighlighted ? Color.white.opacity(isActionable ? 0.06 : 0.04) : Color.clear
        guard stateIndicator == .tint else { return base }

        let tintOpacity: Double
        if isHighlighted {
            tintOpacity = isActionable ? 0.16 : 0.11
        } else {
            tintOpacity = presence == .inactive ? 0.035 : 0.075
        }
        return statusTint(for: presence).opacity(tintOpacity)
    }

    private var statusGlyphName: String {
        switch session.phase {
        case .waitingForApproval:
            "exclamationmark.triangle.fill"
        case .waitingForAnswer:
            "questionmark.circle.fill"
        case .running:
            "circle.dashed"
        case .completed:
            "checkmark.circle.fill"
        }
    }

    private var allowsRowHoverHighlight: Bool {
        presentation != .notification
    }

    /// Prompt line for manually expanded inactive rows (bypasses time-based filter).
    private var expandedPromptLineText: String? {
        guard detailOverride == true, let prompt = session.spotlightPromptText else { return nil }
        return "You: \(prompt)"
    }

    /// Activity line for manually expanded inactive rows (bypasses time-based filter).
    private var expandedActivityLineText: String? {
        guard detailOverride == true else { return nil }
        let trimmed = session.lastAssistantMessageText?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let assistantMessage = trimmed, !assistantMessage.isEmpty {
            return assistantMessage
        }
        return session.jumpTarget != nil ? "Ready" : "Completed"
    }

    private func handlePrimaryTap() {
        guard isInteractive else { return }
        NotchHaptics.play(.jump)
        onJump()
    }

    private func detailToggleButton(isOpen: Bool) -> some View {
        Button {
            guard isInteractive else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                detailOverride = !isOpen
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(isOpen || isHighlighted ? .white.opacity(0.68) : .white.opacity(0.42))
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(.white.opacity(detailToggleFillOpacity(isOpen: isOpen)))
                )
                .rotationEffect(.degrees(isOpen ? 180 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle(haptic: .switches))
        .accessibilityLabel(isOpen ? "Collapse session detail" : "Expand session detail")
    }

    private func detailToggleFillOpacity(isOpen: Bool) -> Double {
        if isHighlighted {
            return isOpen ? 0.075 : 0.055
        }

        return isOpen ? 0.045 : 0.02
    }

    private func headlineColor(for presence: IslandSessionPresence) -> Color {
        presence == .inactive ? .white.opacity(0.78) : .white
    }

    private func statusTint(for presence: IslandSessionPresence) -> Color {
        IslandDesignPalette.Status.tint(for: session.phase, presence: presence)
    }

    private func activityColor(for presence: IslandSessionPresence) -> Color {
        switch session.spotlightActivityTone {
        case .attention:
            IslandDesignPalette.Status.tint(for: session.phase)
        case .live:
            statusTint(for: presence)
        case .idle:
            .white.opacity(0.46)
        case .ready:
            presence == .inactive ? .white.opacity(0.46) : statusTint(for: presence)
        }
    }
}

// MARK: - Row Height Estimation

extension AgentSession {
    /// Estimated row height matching `IslandSessionRow` layout for viewport sizing.
    func estimatedIslandRowHeight(at date: Date) -> CGFloat {
        let presence = islandPresence(at: date)
        // v8 list rows are full-width scan rows, not rounded cards.
        // Base: vertical padding (22) + headline (~17) + divider rounding.
        var height: CGFloat = 40
        guard presence != .inactive else { return height }
        if spotlightPromptLineText != nil { height += 17 }
        if spotlightActivityLineText != nil { height += 20 }
        // A finished turn's summary row (`TaskSummaryLine`, 14pt + spacing 4).
        if phase == .completed, taskSummary.map({ !$0.isEmpty }) == true { height += 18 }
        if let subagents = claudeMetadata?.activeSubagents, !subagents.isEmpty {
            height += 18
            height += CGFloat(subagents.count) * 18  // each subagent row (spacing 4 + text 14)
        }
        if let tasks = claudeMetadata?.activeTasks, !tasks.isEmpty {
            height += 17
            height += CGFloat(tasks.count) * 16  // each task row (spacing 3 + text 13)
        }
        return height
    }
}

// MARK: - Parts

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Auto-height container: renders content directly (auto-sizing).
/// When content exceeds maxHeight, wraps in ScrollView at fixed maxHeight.
private struct AutoHeightScrollView<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var contentHeight: CGFloat = 0

    private var isScrollable: Bool { contentHeight > maxHeight }

    var body: some View {
        // Always use ScrollView so the content gets unconstrained vertical
        // space for measurement.  Without this, a tight parent window can
        // cap the GeometryReader measurement, making long content appear
        // truncated instead of scrollable.
        ScrollView(.vertical) {
            content()
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                    }
                )
                .onPreferenceChange(ContentHeightKey.self) { height in
                    if height > 0 { contentHeight = height }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(isScrollable ? .automatic : .hidden)
        .frame(height: contentHeight > 0 ? min(contentHeight, maxHeight) : nil)
    }
}

private struct ConditionalDrawingGroup: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.drawingGroup()
        } else {
            content
        }
    }
}

private struct DismissButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(isHovered ? 0.8 : 0.4))
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
    }
}

extension String {
    var trimmedForNotificationCard: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
