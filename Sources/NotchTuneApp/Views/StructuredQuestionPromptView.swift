import NotchTuneCore
import SwiftUI

/// The answers to an agent's question: its options, its fields, a reply.
struct StructuredQuestionPromptView: View {
    let prompt: QuestionPrompt?
    var lang: LanguageManager = .shared
    /// Set when this prompt is the notification card: it then takes ⌘1…⌘9
    /// and Return from `NotificationCardKeyCommand` and shows the ⏎ hint.
    var keyboardSessionID: String?
    let onAnswer: (QuestionPromptResponse) -> Void

    /// By `questionKey`: an agent can ask the same thing twice in one prompt.
    @State private var selections: [String: Set<String>] = [:]
    @State private var freeformTexts: [String: String] = [:]
    @State private var typedReply: String = ""
    @State private var hoveredOptionKey: String?
    @Environment(\.islandControlGlass) private var usesGlassControls
    /// Question the last ⌘-number pick landed on.
    @State private var keyboardQuestionIndex: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsPromptTitle {
                Text(promptTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(IslandDesignPalette.Status.waitingForAnswer)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if structuredQuestions.isEmpty {
                freeformAnswerBody
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(structuredQuestions.enumerated()), id: \.offset) { index, question in
                        questionRow(question, at: index)
                    }
                }

                quickReplyField

                Button {
                    submitAnswer()
                } label: {
                    NotificationKeyHintedTitle(submitButtonTitle, keys: submitKeyHint)
                }
                .buttonStyle(IslandActionButtonStyle(kind: canSubmit ? .primary : .secondary, expands: true))
                .disabled(!canSubmit)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: IslandRadius.card, style: .continuous)
                .fill(Color.white.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: IslandRadius.card, style: .continuous)
                .strokeBorder(.white.opacity(0.05))
        )
        .onReceive(NotificationCenter.default.publisher(for: .notificationCardKeyCommand)) { notification in
            guard let keyboardSessionID,
                  let command = NotificationCardKeyCommandBus.command(from: notification, sessionID: keyboardSessionID) else {
                return
            }
            handleKeyboardCommand(command)
        }
    }

    // MARK: - Keyboard (notification card only)

    private var submitKeyHint: String? {
        keyboardSessionID != nil && canSubmit ? "⏎" : nil
    }

    private func handleKeyboardCommand(_ command: NotificationCardKeyCommand) {
        switch command {
        case let .pickOption(optionIndex):
            let questions = structuredQuestions
            guard !questions.isEmpty else { return }
            let questionIndex = keyboardTargetQuestionIndex(in: questions)
            let question = questions[questionIndex]
            guard question.options.indices.contains(optionIndex) else { return }
            withAnimation(.easeInOut(duration: 0.12)) {
                toggle(option: question.options[optionIndex].label, for: question, at: questionIndex)
            }
            keyboardQuestionIndex = questionIndex
        case .submit:
            if canSubmit {
                submitAnswer()
            }
        default:
            break
        }
    }

    /// ⌘-number picks land on a multi-select question the user is still
    /// working through, else on the first unanswered question, else on the
    /// question picked last (so ⌘2 after ⌘1 changes a single-select answer).
    private func keyboardTargetQuestionIndex(in questions: [QuestionPromptItem]) -> Int {
        let last = keyboardQuestionIndex.flatMap { questions.indices.contains($0) ? $0 : nil }
        if let last, questions[last].multiSelect {
            return last
        }
        if let firstUnanswered = questions.indices.first(where: { selectedLabels(for: questions[$0], at: $0).isEmpty }) {
            return firstUnanswered
        }
        return last ?? 0
    }

    // MARK: - Per-question row

    /// Renders a single question with its header, text, and vertical option list.
    @ViewBuilder
    private func questionRow(_ question: QuestionPromptItem, at questionIndex: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if structuredQuestions.count > 1 {
                Text(question.header)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.5))
            }

            Text(question.question)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(question.options.enumerated()), id: \.element.id) { index, option in
                    optionRow(option, optionIndex: index, question: question, questionIndex: questionIndex)
                }
            }
        }
    }

    // MARK: - Option row (vertical, CLI-style)

    @ViewBuilder
    private func optionRow(
        _ option: QuestionOption,
        optionIndex: Int,
        question: QuestionPromptItem,
        questionIndex: Int
    ) -> some View {
        let isSelected = selectedLabels(for: question, at: questionIndex).contains(option.label)
        let key = optionKey(for: question, at: questionIndex, option: option)
        let isHovered = hoveredOptionKey == key
        let showsFreeform = option.allowsFreeform && isSelected
        VStack(alignment: .leading, spacing: 0) {
            Button {
                toggle(option: option.label, for: question, at: questionIndex)
            } label: {
                HStack(spacing: 10) {
                    Text("\(optionIndex + 1)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isSelected ? .black.opacity(0.82) : V6Palette.paper.opacity(0.42))
                        .frame(width: 22, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: IslandRadius.chip, style: .continuous)
                                .fill(isSelected ? V6Palette.paper.opacity(0.88) : Color.white.opacity(0.045))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: IslandRadius.chip, style: .continuous)
                                .strokeBorder(.white.opacity(isSelected ? 0 : 0.08))
                        )

                    VStack(alignment: .leading, spacing: 1) {
                        Text(option.label)
                            .font(.system(size: 12.2, weight: .medium))
                            .foregroundStyle(.white.opacity(isSelected ? 1 : 0.78))

                        if !option.description.isEmpty {
                            Text(option.description)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(isHovered || isSelected ? 0.48 : 0.38))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(IslandDesignPalette.Status.completed)
                    }
                }
                .contentShape(Rectangle())
                .padding(.vertical, 6)
                .padding(.horizontal, 12)
            }
            .buttonStyle(NotchPlainButtonStyle(haptic: .switches))

            if showsFreeform {
                Divider()
                    .overlay(Color.white.opacity(0.08))
                freeformField(for: option, question: question, questionIndex: questionIndex)
            }
        }
        .background {
            let tile = RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
            if usesGlassControls, isSelected || isHovered {
                // Selected / hovered tiles lift onto a glass bezel so the choice
                // reads like a native selected control on the glass panel.
                IslandGlassBezel(shape: tile, tint: nil, isEmphasized: isSelected)
            } else {
                tile
                    .fill(optionFillColor(isSelected: isSelected, isHovered: isHovered))
                    .overlay(
                        tile.strokeBorder(optionStrokeColor(isSelected: isSelected, isHovered: isHovered))
                    )
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                hoveredOptionKey = hovering ? key : (hoveredOptionKey == key ? nil : hoveredOptionKey)
            }
        }
    }

    @ViewBuilder
    private func freeformField(for option: QuestionOption, question: QuestionPromptItem, questionIndex: Int) -> some View {
        let key = optionKey(for: question, at: questionIndex, option: option)
        ReplyTextField(
            placeholder: lang.t("question.otherPlaceholder"),
            text: Binding(
                get: { freeformTexts[key] ?? "" },
                set: { freeformTexts[key] = $0 }
            ),
            onSubmit: {
                if hasCompleteSelection {
                    onAnswer(QuestionPromptResponse(answers: answerMap))
                }
            }
        )
        .frame(height: 22)
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
    }

    private var freeformAnswerBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            quickReplyField

            Button {
                submitAnswer()
            } label: {
                NotificationKeyHintedTitle(lang.t("question.submit"), keys: submitKeyHint)
            }
            .buttonStyle(IslandActionButtonStyle(kind: canSubmit ? .primary : .secondary, expands: true))
            .disabled(!canSubmit)
        }
    }

    @ViewBuilder
    private var quickReplyField: some View {
        if showsGlobalReplyField {
            HStack(spacing: 6) {
                ReplyTextField(
                    placeholder: lang.t("question.otherPlaceholder"),
                    text: $typedReply,
                    onSubmit: {
                        if canSubmit {
                            submitAnswer()
                        }
                    }
                )
                .frame(height: 30)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                    .fill(Color.white.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                    .strokeBorder(.white.opacity(0.055))
                    .allowsHitTesting(false)
            )
        }
    }

    // MARK: - Helpers

    private var structuredQuestions: [QuestionPromptItem] {
        if let questions = prompt?.questions, !questions.isEmpty {
            return questions
        }

        guard let prompt, !prompt.options.isEmpty else {
            return []
        }

        return [
            QuestionPromptItem(
                question: prompt.title,
                header: lang.t("question.answerNeeded"),
                options: prompt.options.map { QuestionOption(label: $0) }
            ),
        ]
    }

    private var promptTitle: String {
        prompt?.title.trimmedForNotificationCard ?? lang.t("question.answerNeeded")
    }

    private var showsPromptTitle: Bool {
        guard !promptTitle.isEmpty else {
            return false
        }

        guard structuredQuestions.count == 1,
              let questionTitle = structuredQuestions.first?.question.trimmedForNotificationCard else {
            return true
        }

        return questionTitle.caseInsensitiveCompare(promptTitle) != .orderedSame
    }

    private var answerMap: [String: String] {
        let questions = structuredQuestions
        return Self.answerMap(for: questions) { resolvedAnswers(for: questions[$0], at: $0) }
    }

    /// Answers go back keyed by question text, and nothing stops an agent
    /// asking the same thing twice in one prompt. Two different answers to
    /// the same text go back together, each after its question's header.
    static func answerMap(
        for questions: [QuestionPromptItem],
        answers: (Int) -> [String]
    ) -> [String: String] {
        var given: [String: [(header: String, answer: String)]] = [:]
        for (index, question) in questions.enumerated() {
            let values = answers(index)
            guard !values.isEmpty else { continue }
            given[question.question, default: []].append((question.header, values.joined(separator: ", ")))
        }
        return given.mapValues { given in
            guard Set(given.map(\.answer)).count > 1 else { return given[0].answer }
            return given
                .map { $0.header.isEmpty ? $0.answer : "\($0.header): \($0.answer)" }
                .joined(separator: "; ")
        }
    }

    private var trimmedReply: String {
        typedReply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showsGlobalReplyField: Bool {
        structuredQuestions.isEmpty || !structuredQuestions.contains { question in
            question.options.contains { $0.allowsFreeform }
        }
    }

    private var primarySelectedAnswer: String? {
        guard structuredQuestions.count == 1,
              let question = structuredQuestions.first else {
            return nil
        }

        let values = resolvedAnswers(for: question, at: 0)
        guard !values.isEmpty else {
            return nil
        }

        return values.joined(separator: ", ")
    }

    private var canSubmit: Bool {
        !trimmedReply.isEmpty || (!structuredQuestions.isEmpty && hasCompleteSelection)
    }

    private var submitButtonTitle: String {
        if !trimmedReply.isEmpty {
            return lang.t("question.sendReply")
        }

        if let primarySelectedAnswer, !primarySelectedAnswer.isEmpty {
            return lang.t("question.sendAnswer")
        }

        return lang.t("question.submit")
    }

    private func submitAnswer() {
        if !trimmedReply.isEmpty {
            onAnswer(QuestionPromptResponse(answer: trimmedReply))
            return
        }

        onAnswer(
            QuestionPromptResponse(
                rawAnswer: primarySelectedAnswer,
                answers: answerMap
            )
        )
    }

    private var hasCompleteSelection: Bool {
        structuredQuestions.enumerated().allSatisfy { index, question in
            let selected = selectedLabels(for: question, at: index)
            guard !selected.isEmpty else {
                return false
            }
            // When a freeform option is selected, require non-empty text.
            for option in question.options where option.allowsFreeform && selected.contains(option.label) {
                if trimmedFreeform(for: question, at: index, option: option).isEmpty {
                    return false
                }
            }
            return true
        }
    }

    private func selectedLabels(for question: QuestionPromptItem, at index: Int) -> Set<String> {
        selections[questionKey(for: question, at: index)] ?? []
    }

    private func resolvedAnswers(for question: QuestionPromptItem, at index: Int) -> [String] {
        let selected = selectedLabels(for: question, at: index)
        guard !selected.isEmpty else { return [] }

        let optionOrder = question.options
        var answers: [String] = []
        for option in optionOrder where selected.contains(option.label) {
            if option.allowsFreeform {
                let text = trimmedFreeform(for: question, at: index, option: option)
                answers.append(text.isEmpty ? option.label : text)
            } else {
                answers.append(option.label)
            }
        }
        return answers
    }

    /// With the text, not just the place: the next prompt can reuse this view
    /// and mustn't start with this one's picks.
    private func questionKey(for question: QuestionPromptItem, at index: Int) -> String {
        "\(index)|\(question.question)"
    }

    private func optionKey(for question: QuestionPromptItem, at index: Int, option: QuestionOption) -> String {
        "\(questionKey(for: question, at: index))|\(option.label)"
    }

    private func optionFillColor(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return V6Palette.paper.opacity(0.10)
        }
        if isHovered {
            return Color.white.opacity(0.065)
        }
        return Color.white.opacity(0.028)
    }

    private func optionStrokeColor(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return V6Palette.paper.opacity(0.36)
        }
        if isHovered {
            return .white.opacity(0.13)
        }
        return .white.opacity(0.045)
    }

    private func trimmedFreeform(for question: QuestionPromptItem, at index: Int, option: QuestionOption) -> String {
        (freeformTexts[optionKey(for: question, at: index, option: option)] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func toggle(option: String, for question: QuestionPromptItem, at index: Int) {
        var selected = selectedLabels(for: question, at: index)

        if question.multiSelect {
            if selected.contains(option) {
                selected.remove(option)
            } else {
                selected.insert(option)
            }
        } else {
            if selected.contains(option) {
                selected.removeAll()
            } else {
                selected = [option]
            }
        }

        typedReply = ""
        selections[questionKey(for: question, at: index)] = selected
    }
}
