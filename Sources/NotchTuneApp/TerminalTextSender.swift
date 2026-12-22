import Foundation
import NotchTuneCore

/// Sends reply text to a terminal where an agent session is running.
///
/// Currently supported:
/// - **tmux**: `tmux send-keys -l "text" Enter`
/// - **Ghostty**: AppleScript `input text` (requires Automation permission)
///
/// A shell runs what is typed into it, so nothing is sent unless the agent is
/// what the terminal is showing at that moment.
///
/// The static ``canReply(to:)`` method gates the UI — the reply input field
/// is only shown when the session's terminal supports text injection.
struct TerminalTextSender {

    // MARK: - Capability check

    static func canReply(to session: AgentSession, enabled: Bool) -> Bool {
        guard enabled else { return false }
        guard session.phase == .completed else { return false }
        return session.jumpTarget.map(isReachable) ?? false
    }

    private static func isReachable(_ target: JumpTarget) -> Bool {
        // tmux sessions: any terminal can receive send-keys.
        if target.tmuxTarget != nil { return true }

        // Ghostty: native AppleScript input text (1.3.0+). Only with an exact
        // terminal id: nothing else tells two tabs in one folder apart.
        let app = target.terminalApp.lowercased()
        if app == "ghostty" { return target.hasTerminalSessionID }

        return false
    }

    // MARK: - Send

    /// Send `text` followed by Enter to the terminal that owns `session`.
    /// Returns `true` on success. Looks at the running processes and waits for
    /// the terminal: not for the main thread.
    @discardableResult
    static func send(_ text: String, to session: AgentSession) -> Bool {
        guard let target = session.jumpTarget, isReachable(target),
              let processes = NativeProcessInspector.processTable() else { return false }

        let reader = NativeProcessInspector.CommandLineReader()
        func findAgent(on tty: String) -> RunningAgent? {
            runningAgent(session.tool, on: tty, processes: processes) {
                reader.commandLine(pid: $0.pid, shortName: $0.shortName)
            }
        }

        // The TTY is the agent's own. A tmux address may since have gone to
        // another pane, and a Ghostty id may be a guess from the tab's folder.
        guard let tty = normalizedTTY(target.terminalTTY) ?? discoveredTTY(of: session) else {
            guard let tmuxTarget = target.tmuxTarget else { return false }
            return sendViaTmux(text, socketPath: target.tmuxSocketPath) { pane in
                (pane.id == tmuxTarget || pane.address == tmuxTarget) && findAgent(on: pane.tty) != nil
            }
        }

        guard let agent = findAgent(on: tty) else { return false }
        if agent.isInTmux || target.tmuxTarget != nil {
            return sendViaTmux(text, socketPath: agent.tmuxSocketPath ?? target.tmuxSocketPath) { pane in
                agent.ttys.contains(pane.tty)
            }
        }
        return sendViaGhostty(text, target: target, ttys: agent.ttys)
    }

    // MARK: - The agent's terminal

    struct RunningAgent: Equatable {
        /// The agent's own terminal, then any that shows it from outside (it
        /// was started inside `script` or an editor's terminal).
        var ttys: [String]
        var isInTmux = false
        var tmuxSocketPath: String?
    }

    /// The agent, if it is what typing in `tty` reaches. `nil` once it has
    /// quit or been stopped and the shell is back.
    static func runningAgent(
        _ tool: AgentTool,
        on tty: String,
        processes: [NativeProcessInspector.ProcessEntry],
        command: (NativeProcessInspector.ProcessEntry) -> String
    ) -> RunningAgent? {
        let discovery = ActiveAgentProcessDiscovery()
        guard let process = processes.first(where: {
            guard $0.isForeground, $0.terminalTTY == tty else { return false }
            let command = command($0)
            return discovery.runs(tool, command: command) ?? !isShell(command)
        }) else { return nil }

        var agent = RunningAgent(ttys: [tty])
        let byPID = Dictionary(processes.map { ($0.pid, $0) }) { first, _ in first }
        var parent = byPID[process.parentPID]
        for _ in 0..<32 {
            guard let ancestor = parent, ancestor.pid > 1 else { break }
            if ancestor.shortName == "tmux" {
                agent.isInTmux = true
                agent.tmuxSocketPath = ActiveAgentProcessDiscovery.tmuxSocketPath(inServerCommand: command(ancestor))
                break
            }
            if ancestor.isForeground, let outer = ancestor.terminalTTY, !agent.ttys.contains(outer) {
                agent.ttys.append(outer)
            }
            parent = byPID[ancestor.parentPID]
        }
        return agent
    }

    private static let shells: Set<String> = [
        "sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "pwsh", "elvish", "xonsh", "login",
    ]

    private static func isShell(_ command: String) -> Bool {
        guard let program = command.split(separator: " ").first else { return true }
        // A login shell's name starts with "-".
        return shells.contains((String(program) as NSString).lastPathComponent.trimmingCharacters(in: ["-"]).lowercased())
    }

    /// For a session found without its TTY (from a log, say).
    private static func discoveredTTY(of session: AgentSession) -> String? {
        let running = ActiveAgentProcessDiscovery().discover().filter { $0.tool == session.tool }
        if let own = running.first(where: { $0.sessionID == session.id.lowercased() }) {
            return own.terminalTTY
        }
        let inFolder = running.filter {
            $0.sessionID == nil && $0.workingDirectory != nil
                && $0.workingDirectory == session.jumpTarget?.workingDirectory
        }
        return inFolder.count == 1 ? inFolder[0].terminalTTY : nil
    }

    private static func normalizedTTY(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value.hasPrefix("/dev/") ? value : "/dev/\(value)"
    }

    // MARK: - tmux

    struct TmuxPane: Equatable {
        /// `%12`: the pane's own, wherever it is moved to.
        var id: String
        var tty: String
        /// `session:window.pane`
        var address: String
    }

    private static func sendViaTmux(
        _ text: String,
        socketPath: String?,
        to isAgents: (TmuxPane) -> Bool
    ) -> Bool {
        guard let tmuxPath = resolveTmuxPath() else { return false }

        var baseArgs: [String] = []
        if let socketPath, !socketPath.isEmpty {
            baseArgs = ["-S", socketPath]
        }

        guard let listing = try? TimedProcess.run(tmuxPath, arguments: baseArgs + tmuxListArguments, timeout: 5),
              listing.status == 0,
              let pane = tmuxPanes(in: listing.text).first(where: isAgents) else { return false }

        // Send the literal text (no Enter yet).
        guard runProcess(tmuxPath, arguments: baseArgs + tmuxTypeArguments(text, target: pane.id)) else { return false }

        // Send Enter as a separate command.
        return runProcess(tmuxPath, arguments: baseArgs + ["send-keys", "-t", pane.id, "Enter"])
    }

    private static let tmuxListArguments = [
        "-u", "list-panes", "-a", "-F",
        "#{pane_id} #{pane_tty} #{session_name}:#{window_index}.#{pane_index}",
    ]

    static func tmuxPanes(in listing: String) -> [TmuxPane] {
        listing.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
            return parts.count == 3 ? TmuxPane(id: parts[0], tty: parts[1], address: parts[2]) : nil
        }
    }

    /// tmux reads a leading "-" as an option and a ";" at the end as the end
    /// of its own command.
    static func tmuxTypeArguments(_ text: String, target: String) -> [String] {
        ["send-keys", "-t", target, "-l", "--", text.hasSuffix(";") ? text.dropLast() + "\\;" : text]
    }

    // MARK: - Ghostty

    private static func sendViaGhostty(_ text: String, target: JumpTarget, ttys: [String]) -> Bool {
        runAppleScript(ghosttySendScript(text: text, target: target, ttys: ttys))
    }

    /// Typing here runs as a command, so the terminal must be the one the
    /// agent is in. Before 1.4 Ghostty doesn't tell a terminal's TTY: then it
    /// goes by the session's id, unless the title is the folder a shell
    /// writes there while it waits for a command. Nothing else will do: tabs
    /// share folders and titles.
    static func ghosttySendScript(text: String, target: JumpTarget, ttys: [String]) -> String {
        let terminalSessionID = escapeAppleScript(target.terminalSessionID)
        let escapedText = escapeAppleScript(text)
        let agentTTYs = ttys.map { "\"\(escapeAppleScript($0))\"" }.joined(separator: ", ")

        return """
        tell application "Ghostty"
            if not (it is running) then return "error"

            set targetTerminal to missing value

            repeat with aWindow in windows
                repeat with aTab in tabs of aWindow
                    repeat with aTerminal in terminals of aTab
                        set aTTY to ""
                        try
                            set aTTY to (tty of aTerminal as text)
                        end try
                        if {\(agentTTYs)} contains aTTY then
                            set targetTerminal to aTerminal
                            exit repeat
                        end if
                        if {"", "missing value"} contains aTTY and (id of aTerminal as text) is "\(terminalSessionID)" then
                            set aTitle to (name of aTerminal as text)
                            if not (aTitle starts with "~" or aTitle starts with "/" or aTitle starts with "…/") then
                                set targetTerminal to aTerminal
                                exit repeat
                            end if
                        end if
                    end repeat
                    if targetTerminal is not missing value then exit repeat
                end repeat
                if targetTerminal is not missing value then exit repeat
            end repeat

            if targetTerminal is missing value then return "error"

            -- Send the text, then press Enter as a separate key event.
            -- `input text` sends characters; `send key` simulates a key press.
            input text "\(escapedText)" to targetTerminal
            send key "enter" to targetTerminal
            return "ok"
        end tell
        """
    }

    // MARK: - Helpers

    private static func escapeAppleScript(_ value: String?) -> String {
        guard let value else { return "" }
        return value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// In a process of its own: this isn't the main thread, where
    /// `NSAppleScript` belongs, and Ghostty may have stopped answering.
    private static func runAppleScript(_ script: String) -> Bool {
        let output = BoundedProcess.run(
            executablePath: "/usr/bin/osascript",
            arguments: ["-"],
            deadline: 20,
            input: Data(script.utf8)
        )
        return output?.status == 0 && output?.text?.trimmingCharacters(in: .whitespacesAndNewlines) == "ok"
    }

    private static func resolveTmuxPath() -> String? {
        let candidates = [
            "/opt/homebrew/bin/tmux",
            "/usr/local/bin/tmux",
            "/usr/bin/tmux",
        ]
        for path in candidates {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }

        // Fallback: `which tmux`
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        task.arguments = ["tmux"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { return nil }
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let output, FileManager.default.isExecutableFile(atPath: output) {
                return output
            }
        } catch {}
        return nil
    }

    @discardableResult
    private static func runProcess(_ path: String, arguments: [String]) -> Bool {
        (try? TimedProcess.run(path, arguments: arguments, timeout: 10))?.status == 0
    }
}

private extension JumpTarget {
    var hasTerminalSessionID: Bool {
        terminalSessionID?.isEmpty == false
    }
}
