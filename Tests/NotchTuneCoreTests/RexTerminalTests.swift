import Foundation
import Testing
@testable import NotchTuneCore

struct RexTerminalTests {
    private static let block = "block:01a29af3-0c38-7e0d-b4e9-e65ef3fb69b1"

    private func context(_ environment: [String: String]) -> [(app: String?, pane: String?)] {
        let noLocator: (String) -> (sessionID: String?, tty: String?, title: String?) = {
            Issue.record("Asked \($0) for its front tab")
            return (nil, nil, nil)
        }
        let claude = ClaudeHookPayload(cwd: "/tmp/demo", hookEventName: .sessionStart, sessionID: "s")
            .withRuntimeContext(environment: environment, currentTTYProvider: { nil }, terminalLocatorProvider: noLocator)
        let codex = CodexHookPayload(
            cwd: "/tmp/demo", hookEventName: .sessionStart, model: "m", permissionMode: .default, sessionID: "s", transcriptPath: nil
        ).withRuntimeContext(environment: environment, currentTTYProvider: { nil }, terminalLocatorProvider: noLocator)
        let gemini = GeminiHookPayload(cwd: "/tmp/demo", hookEventName: .sessionStart, sessionID: "s")
            .withRuntimeContext(environment: environment, currentTTYProvider: { nil }, terminalLocatorProvider: noLocator)
        let antigravity = AntigravityHookPayload(cwd: "/tmp/demo", hookEventName: .sessionStart, sessionID: "s")
            .withRuntimeContext(environment: environment, currentTTYProvider: { nil }, terminalLocatorProvider: noLocator)
        return [
            (claude.terminalApp, claude.terminalSessionID), (codex.terminalApp, codex.terminalSessionID),
            (gemini.terminalApp, gemini.terminalSessionID), (antigravity.terminalApp, antigravity.terminalSessionID),
        ]
    }

    @Test
    func everyAgentSaysWhichPaneItRunsIn() {
        for (app, pane) in context(["TERM_PROGRAM": "rex", "REX_BLOCK": Self.block]) {
            #expect(app == "Rex" && pane == Self.block)
        }
        // tmux takes TERM_PROGRAM over.
        for (app, pane) in context(["TERM_PROGRAM": "tmux", "REX_BLOCK": Self.block]) {
            #expect(app == "Rex" && pane == Self.block)
        }
        for (app, pane) in context(["TERM_PROGRAM": "rex"]) {
            #expect(app == "Rex" && pane == nil)
        }
    }

    @Test
    func anotherTerminalStartedFromRexKeepsItsName() {
        for program in ["WezTerm", "vscode", "kaku"] {
            for (app, pane) in context(["TERM_PROGRAM": program, "REX_BLOCK": Self.block]) {
                #expect(app != "Rex" && pane == nil)
            }
        }
    }

    @Test
    func onlyAPaneIDPasses() {
        #expect(RexTerminal.blockID(Self.block) == Self.block)
        for other in [nil, "", "block:", "block:--help", "--help", "window:01a29af3-0c38-7e0d-b4e9-e65ef3fb69b1", Self.block + " x"] {
            #expect(RexTerminal.blockID(other) == nil)
        }
    }
}
