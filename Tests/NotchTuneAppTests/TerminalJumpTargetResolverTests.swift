import Foundation
import Testing
@testable import NotchTuneApp
import NotchTuneCore

/// What the resolver writes is where a jump goes and where a reply is typed,
/// so a guess must never replace what's known, or pick between equals.
struct TerminalJumpTargetResolverTests {
    private typealias Resolver = TerminalJumpTargetResolver

    private func session(_ id: String, app: String, title: String = "✳ Claude Code", tty: String? = nil, terminalID: String? = nil, pane: String? = nil) -> AgentSession {
        AgentSession(
            id: id, title: "Claude · repo", tool: .claudeCode, origin: .live, attachmentState: .attached,
            phase: .running, summary: "", updatedAt: .now,
            jumpTarget: JumpTarget(
                terminalApp: app, workspaceName: "repo", paneTitle: title, workingDirectory: "/tmp/repo",
                terminalSessionID: terminalID, terminalTTY: tty, tmuxTarget: pane
            )
        )
    }

    private func resolve(
        _ sessions: [AgentSession],
        ghostty: [Resolver.GhosttyTerminalSnapshot] = [],
        terminal: [Resolver.TerminalTabSnapshot] = [],
        tmux: [Resolver.TmuxPaneSnapshot]? = nil
    ) -> [String: JumpTarget] {
        Resolver().resolveJumpTargets(for: sessions, activeProcesses: [], sources: .init(
            ghostty: { ghostty }, terminal: { terminal }, tmux: { tmux }, weztermFamily: { _ in [] }
        ))
    }

    /// A pane keeps its title after `claude` exits. A session in a plain tab
    /// with the same title was moved to that pane.
    @Test
    func aTmuxPaneWithTheSameTitleDoesntTakeASessionOnAnotherTerminal() {
        let moved = resolve(
            [session("s-1", app: "Terminal", tty: "/dev/ttys002")],
            tmux: [.init(paneID: "old:1.0", tty: "/dev/ttys009", title: "✳ Claude Code")]
        )
        #expect(moved["s-1"]?.tmuxTarget == nil)
        #expect(moved["s-1"]?.terminalTTY == nil)
    }

    @Test
    func aTmuxPaneOnTheSessionsTerminalIsStillFound() {
        let found = resolve(
            [session("s-1", app: "Terminal", tty: "/dev/ttys009")],
            tmux: [
                .init(paneID: "old:1.0", tty: "/dev/ttys004", title: "✳ Claude Code"),
                .init(paneID: "main:2.1", tty: "/dev/ttys009", title: "zsh"),
            ]
        )
        #expect(found["s-1"]?.tmuxTarget == "main:2.1")
    }

    /// Two panes traded places. The shell now at the agent's old address was
    /// listed first, so the session took over the shell's terminal.
    @Test
    func aSessionStaysWithItsTerminalWhenItsPaneMoves() {
        let agent = session("s-1", app: "Terminal", tty: "/dev/ttys004", pane: "main:1.0")
        let moved = resolve([agent], tmux: [
            .init(paneID: "main:1.0", tty: "/dev/ttys009", title: "zsh"),
            .init(paneID: "main:1.1", tty: "/dev/ttys004", title: "✳ Claude Code"),
        ])
        #expect(moved["s-1"]?.terminalTTY == "/dev/ttys004")
        #expect(moved["s-1"]?.tmuxTarget == "main:1.1")

        // Its pane is gone, and another now has the address.
        #expect(resolve([agent], tmux: [.init(paneID: "main:1.0", tty: "/dev/ttys009", title: "zsh")]).isEmpty)
        // Without a known terminal, the address is all there is.
        let unknown = session("s-1", app: "Terminal", pane: "main:1.0")
        #expect(resolve([unknown], tmux: [
            .init(paneID: "main:1.0", tty: "/dev/ttys009", title: "zsh"),
        ])["s-1"]?.terminalTTY == "/dev/ttys009")
    }

    @Test
    func aTerminalTabWithTheSameTitleDoesntTakeASessionOnAnotherTab() {
        let tab = Resolver.TerminalTabSnapshot(tty: "/dev/ttys009", customTitle: "✳ Claude Code")
        #expect(resolve([session("s-1", app: "Terminal", tty: "/dev/ttys002")], terminal: [tab]).isEmpty)
        // Without a known terminal, the title is all there is.
        #expect(resolve([session("s-1", app: "Terminal")], terminal: [tab])["s-1"]?.terminalTTY == "/dev/ttys009")
    }

    /// The first tab in the folder used to win: often a plain shell, where a
    /// reply would have run as a command.
    @Test
    func twoGhosttyTabsInOneFolderAreNotGuessedBetween() {
        let shell = Resolver.GhosttyTerminalSnapshot(sessionID: "shell", workingDirectory: "/tmp/repo", title: "~/repo")
        let agent = Resolver.GhosttyTerminalSnapshot(sessionID: "agent", workingDirectory: "/tmp/repo", title: "✳ Fix it")
        #expect(resolve([session("s-1", app: "Ghostty", title: "Claude 1a2b3c")], ghostty: [shell, agent]).isEmpty)

        // One tab, but two sessions that could be in it.
        let two = [session("s-1", app: "Ghostty", title: "a"), session("s-2", app: "Ghostty", title: "b")]
        #expect(resolve(two, ghostty: [shell]).isEmpty)

        // A session that knows its tab leaves the other one to the rest.
        let known = [session("s-1", app: "Ghostty", title: "a", terminalID: "agent"), session("s-2", app: "Ghostty", title: "b")]
        #expect(resolve(known, ghostty: [shell, agent])["s-2"]?.terminalSessionID == "shell")
        #expect(resolve([session("s-1", app: "Ghostty", title: "a")], ghostty: [agent])["s-1"]?.terminalSessionID == "agent")
    }
}
