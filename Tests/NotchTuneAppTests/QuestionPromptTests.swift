import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp
import NotchTuneCore

/// The question card, answered with its own key commands in an offscreen
/// window (nothing is posted to the system's event stream).
@MainActor
@Suite(.serialized)
struct QuestionPromptTests {
    /// Two questions with the same text are answered one by one, and both
    /// answers reach the agent under the one text it can be told them by.
    @Test
    func twoQuestionsWithTheSameTextKeepTheirOwnAnswers() async {
        let twice = [
            QuestionPromptItem(question: "Which one?", header: "Colour", options: ["Red", "Blue"].map { QuestionOption(label: $0) }),
            QuestionPromptItem(question: "Which one?", header: "Size", options: ["S", "Large"].map { QuestionOption(label: $0) }),
        ]
        var sent: [QuestionPromptResponse] = []
        let host = NSHostingView(rootView: StructuredQuestionPromptView(
            prompt: QuestionPrompt(title: "Two things", questions: twice), keyboardSessionID: "twice", onAnswer: { sent.append($0) }
        ))
        let window = NSWindow(
            contentRect: NSRect(x: HarnessHeadless.offscreenOffsetX, y: 0, width: 420, height: 420),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(seconds: 0.2)

        func press(_ command: NotificationCardKeyCommand) async {
            NotificationCardKeyCommandBus.post(command, sessionID: "twice")
            await settle(seconds: 0.1)
        }
        await press(.pickOption(0))
        await press(.submit)
        #expect(sent.isEmpty, "the second question hasn't been answered")
        await press(.pickOption(1))
        await press(.submit)
        #expect(sent.map(\.answers) == [["Which one?": "Colour: Red; Size: Large"]])
    }
}
