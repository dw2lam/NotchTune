import Foundation
import SwiftUI
import Testing
@testable import NotchTuneApp
import NotchTuneCore

/// A reply is typed and entered as a command, so it may only ever reach the
/// session's own terminal.
@MainActor
@Suite(.serialized)
struct TerminalReplySafetyTests {
    private let now = Date()

    private func session(terminalApp: String = "Ghostty", terminalID: String? = "term-1", tmux: String? = nil) -> AgentSession {
        AgentSession(
            id: "s1",
            title: "Claude",
            tool: .claudeCode,
            phase: .completed,
            summary: "Done",
            updatedAt: now,
            jumpTarget: JumpTarget(
                terminalApp: terminalApp,
                workspaceName: "repo",
                paneTitle: "claude",
                workingDirectory: "/tmp/repo",
                terminalSessionID: terminalID,
                tmuxTarget: tmux
            )
        )
    }

    @Test
    func theGhosttyScriptMatchesOnlyTheAgentsTerminal() throws {
        let target = try #require(session().jumpTarget)
        let script = TerminalTextSender.ghosttySendScript(text: "ls", target: target, ttys: ["/dev/ttys003"])

        #expect(script.contains("if {\"/dev/ttys003\"} contains aTTY then"))
        // The id counts only where Ghostty is too old to name the TTY.
        #expect(script.contains("contains aTTY and (id of aTerminal as text) is \"term-1\""))
        #expect(!script.contains("working directory"))
        #expect(!script.contains("/tmp/repo"))
    }

    // MARK: - What is running in the terminal

    private typealias Entry = NativeProcessInspector.ProcessEntry

    private func process(_ pid: pid_t, parent: pid_t, tty: String?, foreground: Bool = false, _ name: String) -> Entry {
        Entry(pid: pid, parentPID: parent, ttyDevice: 0, terminalTTY: tty, isForeground: foreground, shortName: name)
    }

    private func agent(_ tool: AgentTool = .claudeCode, on tty: String, in processes: [Entry]) -> TerminalTextSender.RunningAgent? {
        TerminalTextSender.runningAgent(tool, on: tty, processes: processes, command: \.shortName)
    }

    /// The agent had quit and its shell was back: the reply ran as a command.
    @Test
    func aReplyIsOnlyForAnAgentThatIsStillThere() {
        let shell = process(10, parent: 9, tty: "/dev/ttys003", "-zsh")
        let claude = process(11, parent: 10, tty: "/dev/ttys003", foreground: true, "claude --resume")
        #expect(agent(on: "/dev/ttys003", in: [shell, claude])?.ttys == ["/dev/ttys003"])
        #expect(agent(on: "/dev/ttys004", in: [shell, claude]) == nil)

        // Quit, or stopped with Ctrl-Z.
        let prompt = process(10, parent: 9, tty: "/dev/ttys003", foreground: true, "-zsh")
        let stopped = process(11, parent: 10, tty: "/dev/ttys003", "claude --resume")
        #expect(agent(on: "/dev/ttys003", in: [prompt]) == nil)
        #expect(agent(on: "/dev/ttys003", in: [prompt, stopped]) == nil)

        // Something else took its place.
        let editor = process(12, parent: 10, tty: "/dev/ttys003", foreground: true, "vim notes.md")
        #expect(agent(on: "/dev/ttys003", in: [shell, editor]) == nil)
    }

    /// Discovery has no name to look for: anything but a shell will do.
    @Test
    func anAgentWithoutAKnownCommandIsToldFromAShell() {
        let droid = process(11, parent: 10, tty: "/dev/ttys003", foreground: true, "node /opt/homebrew/bin/droid")
        #expect(agent(.factory, on: "/dev/ttys003", in: [droid]) != nil)
        for shell in ["-zsh", "/bin/bash --login", "/opt/homebrew/bin/fish"] {
            #expect(agent(.factory, on: "/dev/ttys003", in: [process(10, parent: 9, tty: "/dev/ttys003", foreground: true, shell)]) == nil)
        }
    }

    @Test
    func anAgentInsideAnotherProgramsTerminalIsFoundFromOutside() {
        let processes = [
            process(10, parent: 9, tty: "/dev/ttys003", "-zsh"),
            process(11, parent: 10, tty: "/dev/ttys003", foreground: true, "nvim"),
            process(12, parent: 11, tty: "/dev/ttys008", "zsh"),
            process(13, parent: 12, tty: "/dev/ttys008", foreground: true, "claude"),
        ]
        #expect(agent(on: "/dev/ttys008", in: processes)?.ttys == ["/dev/ttys008", "/dev/ttys003"])
        #expect(agent(on: "/dev/ttys008", in: processes)?.isInTmux == false)
    }

    @Test
    func anAgentInTmuxIsReachedThroughItsOwnServer() {
        let server = process(20, parent: 1, tty: nil, "tmux")
        let processes = [
            process(21, parent: 20, tty: "/dev/ttys009", "-zsh"),
            process(22, parent: 21, tty: "/dev/ttys009", foreground: true, "claude"),
        ]
        #expect(agent(on: "/dev/ttys009", in: [server] + processes) == .init(ttys: ["/dev/ttys009"], isInTmux: true))

        let named = TerminalTextSender.runningAgent(.claudeCode, on: "/dev/ttys009", processes: [server] + processes) {
            $0.pid == 20 ? "tmux -S /tmp/work.sock new -s work" : $0.shortName
        }
        #expect(named?.tmuxSocketPath == "/tmp/work.sock")
    }

    @Test
    func tmuxPanesAreReadWithTheirOwnID() {
        #expect(TerminalTextSender.tmuxPanes(in: "%0 /dev/ttys004 main:1.0\n%12 /dev/ttys009 my work:2.1") == [
            .init(id: "%0", tty: "/dev/ttys004", address: "main:1.0"),
            .init(id: "%12", tty: "/dev/ttys009", address: "my work:2.1"),
        ])
    }

    /// tmux read a reply starting with "-" as an option and refused it, and
    /// took a ";" at the end as the end of its own command.
    @Test
    func tmuxGetsTheReplyExactlyAsTyped() {
        func typed(_ text: String) -> [String] {
            TerminalTextSender.tmuxTypeArguments(text, target: "main:1.0")
        }
        #expect(typed("- fix the tests") == ["send-keys", "-t", "main:1.0", "-l", "--", "- fix the tests"])
        #expect(typed("let a = 1;").last == "let a = 1\\;")
        #expect(typed("a; b").last == "a; b")
    }

    @Test
    func aGhosttySessionWithoutAnIDIsNeverSentTo() {
        for missing in [nil, ""] as [String?] {
            let session = session(terminalID: missing)
            #expect(!TerminalTextSender.canReply(to: session, enabled: true))
            #expect(!TerminalTextSender.send("rm -rf build", to: session))
        }
    }

    @Test
    func repliesStayAvailableWhereTheTargetIsExact() {
        #expect(TerminalTextSender.canReply(to: session(), enabled: true))
        #expect(TerminalTextSender.canReply(to: session(terminalApp: "Terminal", terminalID: nil, tmux: "%3"), enabled: true))
        #expect(!TerminalTextSender.canReply(to: session(), enabled: false))
    }

    @Test
    func aFailedReplyPostsANoticeAndKeepsTheText() async throws {
        let model = makeModel()
        model.replySender = { _, _ in false }
        let session = session()
        model.state.insertSession(session)

        model.replyToSession(session, text: "keep going")
        try await waitUntil { model.unsentReplies["s1"] != nil }

        #expect(model.unsentReplies["s1"] == "keep going")
        #expect(model.notice?.message.contains("wasn't sent") == true)
    }

    @Test
    func aDeliveredReplyClearsAnEarlierFailure() async throws {
        let model = makeModel()
        model.replySender = { _, _ in true }
        let session = session()
        model.state.insertSession(session)
        model.unsentReplies["s1"] = "older attempt"

        model.replyToSession(session, text: "again")
        try await waitUntil { model.lastActionMessage.hasPrefix("Sent reply") }

        #expect(model.unsentReplies["s1"] == nil)
        #expect(model.notice == nil)
    }

    @Test
    func onlyVerifiedCmuxCanChatWhileWorking() {
        let id = UUID()
        var row = session(terminalApp: "cmux", terminalID: id.uuidString)
        #expect(!TerminalTextSender.canChat(to: row, enabled: true))
        row.jumpTarget?.terminalTTY = "ttys003"
        #expect(TerminalTextSender.canReply(to: row, enabled: true))
        row.phase = .running
        #expect(TerminalTextSender.canChat(to: row, enabled: true))
        #expect(!TerminalTextSender.canReply(to: row, enabled: true))
        row.jumpTarget?.terminalApp = "Rex"
        #expect(TerminalTextSender.canChat(to: row, enabled: true) == (AgentPrompt(row.tool) != nil))
        row.jumpTarget?.terminalApp = "cmux"
        for phase in [SessionPhase.waitingForApproval, .waitingForAnswer] {
            row.phase = phase
            #expect(!TerminalTextSender.canChat(to: row, enabled: true))
        }
        row.phase = .completed
        row.isRemote = true
        #expect(!TerminalTextSender.canChat(to: row, enabled: true))
        #expect(TerminalTextSender.cmuxArguments("hello", surface: id) == ["send", "--surface", id.uuidString, "hello"])
        for unsafe in ["--force", "first\nsecond", "send\\n", "\u{1b}"] {
            #expect(TerminalTextSender.cmuxArguments(unsafe, surface: id) == nil)
        }
    }

    @Test
    func directSendNeedsAnExactPane() {
        let pane = #"{"window_id":0,"tab_id":0,"pane_id":7,"title":"repo","cwd":"repo","tty_name":"/dev/ttys004","is_active":true}"#
        let one = Data("[\(pane)]".utf8)
        #expect(TerminalTextSender.matchingPane(in: one, tty: "/dev/ttys004", id: "7") == 7)
        #expect(TerminalTextSender.matchingPane(in: one, tty: "/dev/ttys005", id: "7") == nil)
        #expect(TerminalTextSender.matchingPane(in: one, tty: "/dev/ttys004", id: "8") == nil)
        #expect(TerminalTextSender.matchingPane(in: Data("[\(pane),\(pane)]".utf8), tty: "/dev/ttys004", id: nil) == nil)
        #expect(!TerminalTextSender.canChat(to: session(terminalApp: "VS Code"), enabled: true))
        #expect(TerminalTextSender.canChat(to: session(terminalApp: "VS Code", tmux: "%5"), enabled: true))
    }

    @Test
    func chatKeepsDraftsOnFailureAndBlocksDuplicateSubmission() async throws {
        let state = SessionChatState()
        state.drafts["s1"] = "hello"
        state.send(to: session()) { _, _ in false }
        state.send(to: session()) { _, _ in true }
        try await waitUntil { state.sending.isEmpty }
        #expect(state.drafts["s1"] == "hello" && state.failed.contains("s1"))
        state.send(to: session()) { _, _ in true }
        state.drafts["s1"] = "next draft"
        try await waitUntil { state.sending.isEmpty }
        #expect(state.drafts["s1"] == "next draft" && state.failed.isEmpty)
        let model = makeModel()
        model.overlay.notchStatus = .opened
        model.overlay.hasChatDraft = true
        #expect(!model.shouldAutoCollapseOnMouseLeave)
    }

    @Test
    func chatFitsTheNarrowPanel() throws {
        let model = makeModel()
        let row = session(terminalApp: "VS Code")
        model.chat.drafts[row.id] = "Continue with the next task"
        let size = try renderToolView(SessionChatView(model: model, session: row), name: "agent-chat", width: 340)
        #expect(size.height > 200 && size.height < 380)
        _ = try renderToolView(VStack(alignment: .leading, spacing: 10) {
            ConversationTurnView(turn: .init(fromUser: true, text: "Make the home screen simpler"), agent: "Claude Code")
            ConversationTurnView(turn: .init(fromUser: false, text: "I cut it to **three sections** in `HomeView.swift`.\n\n- Shorter header\n- All 42 tests pass"), agent: "Claude Code")
        }.font(.system(size: 12)).foregroundStyle(V6Palette.paper), name: "agent-chat-turns", width: 340)
    }

    private func makeModel() -> AppModel {
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            frontmostBundleIdentifierProvider: { nil }
        )
        model.disablesOverlayEventMonitoringDuringHarness = true
        model.isSoundMuted = true
        return model
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        _ = await becomesTrue(condition)
    }
}
