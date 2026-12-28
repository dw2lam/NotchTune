import Foundation

/// Which terminal a hook runs in, and where in it. The hook is the only one
/// who can tell, so it adds this to what the agent sent.
protocol HookTerminalContext {
    var terminalApp: String? { get set }
    var terminalSessionID: String? { get set }
    var terminalTTY: String? { get set }
    var terminalTitle: String? { get set }
}

/// The front tab of a terminal, as its app describes it.
typealias TerminalLocation = (sessionID: String?, tty: String?, title: String?)

extension HookTerminalContext {
    /// `isUserHere`: this event is sure to find the user in this terminal. A
    /// terminal app only tells about its *focused* tab. A session's start and
    /// a new prompt are safe; a later event can fire after the user switched
    /// tabs, and asking would stall a tool call to return some other tab.
    mutating func addTerminalContext(
        environment: [String: String],
        isUserHere: Bool,
        desktopApp: (_ environment: [String: String]) -> String? = { _ in nil },
        currentTTY: () -> String?,
        locate: (_ terminalApp: String) -> TerminalLocation
    ) {
        if terminalApp == nil {
            terminalApp = TerminalInference.app(from: environment, desktopApp: desktopApp)
        }
        if terminalSessionID == nil {
            terminalSessionID = TerminalInference.sessionID(in: terminalApp, from: environment)
        }
        if terminalTTY == nil {
            terminalTTY = currentTTY()
        }

        guard let terminalApp else {
            return
        }
        guard isUserHere else {
            if TerminalInference.isGhostty(terminalApp) {
                // Ghostty's ids only ever come from its focused tab, so one
                // that's already here is stale.
                terminalSessionID = nil
                terminalTitle = nil
            }
            return
        }
        guard TerminalInference.answersLocator(terminalApp) else {
            return
        }

        let location = locate(terminalApp)
        terminalSessionID = terminalSessionID ?? location.sessionID
        terminalTTY = terminalTTY ?? location.tty
        terminalTitle = terminalTitle ?? location.title
    }
}

/// Which terminal a process says it runs in, and which pane, read as the
/// hooks read their own.
public enum AgentTerminal {
    /// All that's ever looked at of a process's environment.
    public static let variables: Set<String> = [
        "CMUX_WORKSPACE_ID", "CMUX_SOCKET_PATH", "CMUX_SURFACE_ID", "ZELLIJ", "ZELLIJ_PANE_ID", "ZELLIJ_SESSION_NAME",
        "REX_BLOCK", "TERM_PROGRAM", "CURSOR_TRACE_ID", "ITERM_SESSION_ID", "LC_TERMINAL", "WARP_IS_LOCAL_SHELL_SESSION",
        "GHOSTTY_RESOURCES_DIR", "TERMINAL_EMULATOR", "__CFBundleIdentifier",
    ]

    public static func app(from environment: [String: String]) -> String? {
        TerminalInference.app(from: environment, desktopApp: { _ in nil })
    }

    public static func pane(in app: String?, from environment: [String: String]) -> String? {
        TerminalInference.sessionID(in: app, from: environment)
    }
}

enum TerminalInference {
    /// Multiplexers run inside a host terminal but have their own panes, so
    /// they go first: the jump has to lead to the pane.
    ///
    /// `desktopApp` recognises the agent's own desktop app. It goes before
    /// `TERM_PROGRAM`, which an app opened from a terminal inherits from it.
    static func app(
        from environment: [String: String],
        desktopApp: (_ environment: [String: String]) -> String?
    ) -> String? {
        if environment["CMUX_WORKSPACE_ID"] != nil || environment["CMUX_SOCKET_PATH"] != nil {
            return "cmux"
        }
        if environment["ZELLIJ"] != nil {
            return "Zellij"
        }
        if let app = desktopApp(environment) {
            return app
        }
        if RexTerminal.isHost(environment) {
            return RexTerminal.name
        }
        return namedApp(environment) ?? markedApp(environment) ?? jetBrainsApp(environment)
    }

    /// TERM_PROGRAM is the only authoritative terminal signal. Each
    /// terminal sets it explicitly when it execs the user's shell, so
    /// unlike per-app env vars (GHOSTTY_RESOURCES_DIR,
    /// WARP_IS_LOCAL_SHELL_SESSION, ITERM_SESSION_ID, ...) it cannot
    /// leak across apps via macOS GUI app environment inheritance.
    ///
    /// Concrete leak this guards against: launching Warp via
    /// `open -a Warp` (or any other path) from a Ghostty tab causes
    /// Warp's main process — and every shell Warp later spawns — to
    /// inherit Ghostty's GHOSTTY_RESOURCES_DIR. The previous
    /// env-var-first ordering then tagged those Warp shells as
    /// Ghostty, which fed the wrong terminal app to the locator,
    /// which queried Ghostty's `focused terminal of selected tab of
    /// front window` and stamped a foreign Ghostty pane's
    /// sessionID/cwd/title onto the Warp session's jumpTarget. The
    /// resulting liveAttachmentKey collided with the real Ghostty
    /// owner and the Warp session was deduped out of the island list.
    private static func namedApp(_ environment: [String: String]) -> String? {
        guard let name = environment["TERM_PROGRAM"]?.lowercased() else {
            return nil
        }
        switch name {
        case "apple_terminal": return "Terminal"
        case "iterm.app", "iterm2": return "iTerm"
        case _ where name.contains("warp"): return "Warp"
        case _ where name.contains("ghostty"): return "Ghostty"
        case _ where name.contains("wezterm"): return "WezTerm"
        case "kaku": return "Kaku"
        // Cursor says it's VS Code too; only this variable is its own.
        case "vscode": return environment["CURSOR_TRACE_ID"] != nil ? "Cursor" : "VS Code"
        case "vscode-insiders": return "VS Code Insiders"
        case "windsurf": return "Windsurf"
        case "trae": return "Trae"
        default: return nil
        }
    }

    /// For terminals that don't set TERM_PROGRAM (older builds, exotic
    /// launchers) or a multiplexer that replaced it. These variables leak as
    /// described above. Warp goes before Ghostty so a leaked
    /// GHOSTTY_RESOURCES_DIR can't win over a real
    /// WARP_IS_LOCAL_SHELL_SESSION on the same shell.
    private static func markedApp(_ environment: [String: String]) -> String? {
        if environment["ITERM_SESSION_ID"] != nil || environment["LC_TERMINAL"] == "iTerm2" {
            return "iTerm"
        }
        if environment["WARP_IS_LOCAL_SHELL_SESSION"] != nil {
            return "Warp"
        }
        if environment["GHOSTTY_RESOURCES_DIR"] != nil {
            return "Ghostty"
        }
        return nil
    }

    private static let jetBrainsApps = [
        "webstorm": "WebStorm", "pycharm": "PyCharm", "goland": "GoLand", "clion": "CLion",
        "rubymine": "RubyMine", "phpstorm": "PhpStorm", "rider": "Rider", "rustrover": "RustRover",
    ]

    /// JetBrains IDEs set TERMINAL_EMULATOR=JetBrains-JediTerm. An unknown
    /// one passes for IntelliJ IDEA.
    private static func jetBrainsApp(_ environment: [String: String]) -> String? {
        guard environment["TERMINAL_EMULATOR"]?.lowercased().contains("jetbrains") == true else {
            return nil
        }
        let bundleID = environment["__CFBundleIdentifier"]?.lowercased() ?? ""
        return jetBrainsApps.first { bundleID.contains($0.key) }?.value ?? "IntelliJ IDEA"
    }

    /// The pane, for the terminals that name it in the environment.
    static func sessionID(in terminalApp: String?, from environment: [String: String]) -> String? {
        switch terminalApp {
        case "cmux":
            return environment["CMUX_SURFACE_ID"]
        case RexTerminal.name:
            return RexTerminal.blockID(environment["REX_BLOCK"])
        case let app? where app.lowercased() == "zellij":
            // With the session's name, so the jump service can focus the
            // right pane via the Zellij CLI.
            guard let pane = environment["ZELLIJ_PANE_ID"], !pane.isEmpty else {
                return nil
            }
            return "\(pane):\(environment["ZELLIJ_SESSION_NAME"] ?? "")"
        default:
            return nil
        }
    }

    static func isGhostty(_ terminalApp: String) -> Bool {
        terminalApp.lowercased().contains("ghostty")
    }

    /// Whether the app can say which tab is in front. For the others the
    /// question would only cost time.
    static func answersLocator(_ terminalApp: String) -> Bool {
        let name = terminalApp.lowercased()
        return isGhostty(name) || name.contains("iterm") || name.contains("terminal")
    }

    static func location(in terminalApp: String) -> TerminalLocation {
        let name = terminalApp.lowercased()
        if name.contains("iterm") {
            let values = ask(iTermScript)
            return (values[safe: 0], values[safe: 1], values[safe: 2])
        }
        if isGhostty(name) {
            let values = ask(ghosttyScript)
            return (values[safe: 0], nil, values[safe: 2])
        }
        if name.contains("terminal") {
            let values = ask(terminalScript)
            return (nil, values[safe: 0], values[safe: 1])
        }
        return (nil, nil, nil)
    }

    private static let iTermScript = """
    tell application "iTerm"
        if not (it is running) then return ""
        tell current session of current window
            return (id as text) & (ASCII character 31) & (tty as text) & (ASCII character 31) & (name as text)
        end tell
    end tell
    """

    static let ghosttyScript = """
    tell application "Ghostty"
        if not (it is running) then return ""
        tell focused terminal of selected tab of front window
            return (id as text) & (ASCII character 31) & (working directory as text) & (ASCII character 31) & (name as text)
        end tell
    end tell
    """

    private static let terminalScript = """
    tell application "Terminal"
        if not (it is running) then return ""
        tell selected tab of front window
            return (tty as text) & (ASCII character 31) & (custom title as text)
        end tell
    end tell
    """

    private static func ask(_ script: String) -> [String] {
        guard let answer = HookTerminalProbe.osascript(script) else {
            return []
        }
        return answer
            .components(separatedBy: "\u{1F}")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Tries the PID-based lookup first (unambiguous even for sibling tabs
    /// sharing a cwd) and falls back to the cwd-based lookup when PID
    /// correlation is unavailable — either because the hook is running
    /// outside a Warp pane (e.g. invoked by tests) or because Warp's
    /// terminal-server child enumeration is in a transient state.
    static func warpPane(in directory: String) -> String? {
        let reader = WarpSQLiteReader()
        if let context = WarpProcessResolver.resolveCurrentPaneContext(),
           let pane = reader.lookupPaneUUIDByShellPID(
               context.shellPID,
               terminalServerPID: context.terminalServerPID
           ) {
            return pane
        }
        return reader.lookupPaneUUID(forCwd: directory)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
