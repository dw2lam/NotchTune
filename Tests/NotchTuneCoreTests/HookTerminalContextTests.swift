import Foundation
import Testing
@testable import NotchTuneCore

/// Every agent finds its terminal the same way.
struct HookTerminalContextTests {
    private func contexts(
        _ environment: [String: String],
        locate: @escaping (String) -> TerminalLocation = { _ in (nil, nil, nil) }
    ) -> [any HookTerminalContext] {
        [
            ClaudeHookPayload(cwd: "/tmp/demo", hookEventName: .sessionStart, sessionID: "s")
                .withRuntimeContext(environment: environment, currentTTYProvider: { nil }, terminalLocatorProvider: locate),
            CodexHookPayload(
                cwd: "/tmp/demo", hookEventName: .sessionStart, model: "m", permissionMode: .default, sessionID: "s", transcriptPath: nil
            ).withRuntimeContext(environment: environment, currentTTYProvider: { nil }, terminalLocatorProvider: locate),
            GeminiHookPayload(cwd: "/tmp/demo", hookEventName: .sessionStart, sessionID: "s")
                .withRuntimeContext(environment: environment, currentTTYProvider: { nil }, terminalLocatorProvider: locate),
            AntigravityHookPayload(cwd: "/tmp/demo", hookEventName: .sessionStart, sessionID: "s")
                .withRuntimeContext(environment: environment, currentTTYProvider: { nil }, terminalLocatorProvider: locate),
        ]
    }

    /// Terminals opened from a Ghostty tab inherit its variables.
    @Test(arguments: [
        ("WarpTerminal", "Warp"), ("Apple_Terminal", "Terminal"), ("iTerm.app", "iTerm"),
        ("WezTerm", "WezTerm"), ("kaku", "Kaku"), ("vscode", "VS Code"), ("windsurf", "Windsurf"), ("trae", "Trae"),
    ])
    func theTerminalsOwnNameBeatsALeakedVariable(program: String, app: String) {
        for context in contexts(["TERM_PROGRAM": program, "GHOSTTY_RESOURCES_DIR": "/Applications/Ghostty.app"]) {
            #expect(context.terminalApp == app)
        }
    }

    @Test
    func cursorIsToldFromVSCode() {
        for context in contexts(["TERM_PROGRAM": "vscode", "CURSOR_TRACE_ID": "1"]) {
            #expect(context.terminalApp == "Cursor")
        }
    }

    @Test
    func jetBrainsIDEsGoByTheirBundle() {
        let terminal = ["TERMINAL_EMULATOR": "JetBrains-JediTerm"]
        for (bundleID, app) in ["com.jetbrains.pycharm": "PyCharm", "com.jetbrains.intellij": "IntelliJ IDEA", "com.example": "IntelliJ IDEA"] {
            for context in contexts(terminal.merging(["__CFBundleIdentifier": bundleID]) { $1 }) {
                #expect(context.terminalApp == app)
            }
        }
    }

    @Test
    func multiplexersNameTheirPane() {
        for context in contexts(["TERM_PROGRAM": "ghostty", "ZELLIJ": "0", "ZELLIJ_PANE_ID": "3", "ZELLIJ_SESSION_NAME": "work"]) {
            #expect(context.terminalApp == "Zellij" && context.terminalSessionID == "3:work")
        }
        for context in contexts(["TERM_PROGRAM": "ghostty", "CMUX_WORKSPACE_ID": "w", "CMUX_SURFACE_ID": "surface"]) {
            #expect(context.terminalApp == "cmux" && context.terminalSessionID == "surface")
        }
    }

    @Test
    func onlyTerminalsThatCanAnswerAreAsked() {
        for (program, isAsked) in ["ghostty": true, "iTerm.app": true, "Apple_Terminal": true, "WezTerm": false, "vscode": false] {
            for context in contexts(["TERM_PROGRAM": program], locate: { _ in ("tab", "/dev/ttys001", "title") }) {
                #expect((context.terminalTitle == "title") == isAsked && (context.terminalTTY != nil) == isAsked)
            }
        }
    }

    @Test
    func anUnknownTerminalStaysUnknown() {
        for context in contexts([:]) { #expect(context.terminalApp == nil && context.terminalSessionID == nil) }
    }
}
