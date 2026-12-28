import Foundation
import os
import Testing
@testable import NotchTuneApp
import NotchTuneCore

struct ActiveAgentProcessDiscoveryTests {
    /// A window's helpers log in the same process, and one left to Codex's
    /// background service has no log open at all.
    @Test
    func codexWindowsAreFoundByTheirOwnLogs() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-logs-\(getpid())").appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent().deletingLastPathComponent()) }
        func log(_ time: String, _ id: String, cwd: String, helper: Bool = false) throws -> String {
            let url = root.appendingPathComponent("rollout-2026-12-\(time)-\(id).jsonl")
            try #"{"type":"session_meta","payload":{"id":"\#(id)","cwd":"\#(cwd)","thread_source":"\#(helper ? "subagent" : "user")"}}"#
                .appending("\n").write(to: url, atomically: true, encoding: .utf8)
            return url.path
        }
        let main = "01a2b4f5-a6ea-7461-804f-5091c734cf6b", helper = "01a2bacc-d789-7612-8c63-321c80acb09d"
        let old = "01a2ba48-51c3-7852-ba65-8d0affd8166a", new = "01a2ba49-51c3-7852-ba65-8d0affd8166a", elsewhere = "01a2ba50-51c3-7852-ba65-8d0affd8166a"
        let files: [String: (String, [String])] = [
            "10": ("/work", [try log("26", main, cwd: "/work"), try log("27", helper, cwd: "/work", helper: true)]),
            "20": ("/home", []), "21": ("/home", []), "22": ("/nowhere", []),
            "30": ("/", [try log("27T01", old, cwd: "/home"), try log("27T02", new, cwd: "/home"), try log("27T03", elsewhere, cwd: "/other")]),
        ]
        let found = ActiveAgentProcessDiscovery { path, arguments in
            if path == "/bin/ps" {
                return """
                  10 1 ttys000 codex --yolo
                  20 1 ttys001 codex
                  21 1 ttys002 codex
                  22 1 ttys003 codex
                  30 1 ?? /Users/test/.codex/packages/bin/codex app-server --listen unix
                """
            }
            guard path == "/usr/sbin/lsof", let (cwd, logs) = files[arguments[2]] else { return nil }
            return (["fcwd", "n" + cwd] + logs.map { "n" + $0 }).joined(separator: "\n")
        }.discover()
        #expect(Dictionary(uniqueKeysWithValues: found.map { ($0.terminalTTY, $0.sessionID) }) == [
            "/dev/ttys000": main, "/dev/ttys001": old, "/dev/ttys002": new,
        ])
    }

    @Test
    func discoverOnlyReturnsInteractiveClaudeAndCodexProcesses() {
        let discovery = ActiveAgentProcessDiscovery { executablePath, arguments in
            if executablePath == "/bin/ps" {
                return """
                  101 1 ?? /Users/test/.local/bin/claude --resume abc
                  102 301 ttys002 claude
                  201 1 ttys000 node /Users/test/.nvm/versions/node/v22/bin/codex
                  202 401 ttys001 /Users/test/.nvm/versions/node/v22/lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/codex/codex
                  301 900 ttys002 -/opt/homebrew/bin/fish
                  401 900 ttys001 -/opt/homebrew/bin/fish
                  900 1 ?? /Applications/Ghostty.app/Contents/MacOS/ghostty
                """
            }

            guard executablePath == "/usr/sbin/lsof",
                  let pid = arguments.dropFirst(2).first else {
                return nil
            }

            switch pid {
            case "102":
                return """
                fcwd
                n/tmp/open-island
                """
            case "202":
                return """
                fcwd
                n/tmp/open-island
                n/Users/test/.codex/sessions/2026/04/03/rollout-2026-04-03T11-42-31-019d516f-71ee-7e40-bcff-502fedac0928.jsonl
                """
            default:
                Issue.record("unexpected lsof lookup for pid \(pid)")
                return nil
            }
        }

        let snapshots = discovery.discover()

        #expect(snapshots.count == 2)
        #expect(snapshots.contains(.init(
            tool: .claudeCode,
            sessionID: nil,
            workingDirectory: "/tmp/open-island",
            terminalTTY: "/dev/ttys002",
            terminalApp: "Ghostty"
        )))
        #expect(snapshots.contains(.init(
            tool: .codex,
            sessionID: "019d516f-71ee-7e40-bcff-502fedac0928",
            workingDirectory: "/tmp/open-island",
            terminalTTY: "/dev/ttys001",
            terminalApp: "Ghostty"
        )))
    }

    @Test
    func discoverClaudeSessionIDFromResumeFlagWhenTranscriptIsNotOpen() {
        let discovery = ActiveAgentProcessDiscovery { executablePath, _ in
            if executablePath == "/bin/ps" {
                return """
                  102 301 ttys002 /Users/test/.local/bin/claude --resume 9df061a9-6836-4ccb-b83b-aea3196eca43 --permission-mode acceptEdits
                  301 900 ttys002 -/opt/homebrew/bin/fish
                  900 1 ?? /Applications/Ghostty.app/Contents/MacOS/ghostty
                """
            }

            guard executablePath == "/usr/sbin/lsof" else {
                return nil
            }

            return """
            fcwd
            n/tmp/open-island
            """
        }

        let snapshots = discovery.discover()

        #expect(snapshots == [
            .init(
                tool: .claudeCode,
                sessionID: "9df061a9-6836-4ccb-b83b-aea3196eca43",
                workingDirectory: "/tmp/open-island",
                terminalTTY: "/dev/ttys002",
                terminalApp: "Ghostty"
            ),
        ])
    }

    @Test
    func codexDiscoveryUsesNewestOpenRolloutWhenProcessKeepsOldDescriptors() {
        let discovery = ActiveAgentProcessDiscovery { executablePath, arguments in
            if executablePath == "/bin/ps" {
                return """
                  202 401 ttys001 /opt/homebrew/bin/codex
                  401 900 ttys001 -/opt/homebrew/bin/fish
                  900 1 ?? /Applications/Ghostty.app/Contents/MacOS/ghostty
                """
            }

            guard executablePath == "/usr/sbin/lsof",
                  let pid = arguments.dropFirst(2).first else {
                return nil
            }

            guard pid == "202" else {
                Issue.record("unexpected lsof lookup for pid \(pid)")
                return nil
            }

            return """
            fcwd
            n/tmp/open-island
            n/Users/test/.codex/sessions/2026/05/10/rollout-2026-05-10T01-04-52-019e0db2-f3a5-7fe0-bea8-e63bd356c226.jsonl
            n/Users/test/.codex/sessions/2026/05/10/rollout-2026-05-10T01-20-29-019e0dc1-3f8b-7eb0-ae8d-04a5911e95b9.jsonl
            """
        }

        let snapshots = discovery.discover()

        #expect(snapshots == [
            .init(
                tool: .codex,
                sessionID: "019e0dc1-3f8b-7eb0-ae8d-04a5911e95b9",
                workingDirectory: "/tmp/open-island",
                terminalTTY: "/dev/ttys001",
                terminalApp: "Ghostty"
            ),
        ])
    }

    /// VS Code forks (Cursor, Windsurf, Trae, Qoder) bundle Electron's "Code
    /// Helper" inside their .app bundles. Their helper paths therefore contain
    /// both "/<fork>.app/" and "/code helper", and Open Island used to match
    /// the broad "/code helper" check first → mis-attributed every fork to
    /// stock VS Code (#415). Verify each fork is recognized correctly.
    @Test(arguments: [
        ("/Applications/Cursor.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper", "Cursor"),
        ("/Applications/Windsurf.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper", "Windsurf"),
        ("/Applications/Trae.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper", "Trae"),
        ("/Applications/Qoder.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper", "Qoder"),
        ("/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper", "VS Code"),
    ])
    func recognizesVSCodeForkBeforeFallingBackToVSCode(parentCommand: String, expectedTerminal: String) {
        let discovery = ActiveAgentProcessDiscovery { executablePath, arguments in
            if executablePath == "/bin/ps" {
                return """
                  102 301 ttys002 /Users/test/.local/bin/claude
                  301 900 ttys002 -/opt/homebrew/bin/fish
                  900 1 ?? \(parentCommand)
                """
            }
            guard executablePath == "/usr/sbin/lsof" else {
                return nil
            }
            return """
            fcwd
            n/tmp/open-island
            """
        }

        let snapshots = discovery.discover()

        #expect(snapshots == [
            .init(
                tool: .claudeCode,
                sessionID: nil,
                workingDirectory: "/tmp/open-island",
                terminalTTY: "/dev/ttys002",
                terminalApp: expectedTerminal
            ),
        ])
    }

    // MARK: tmux

    /// Discovery of one `claude` in a pane of a tmux server started with
    /// `server`, shown in Ghostty. Prints like tmux does for an app opened
    /// from Finder, which has no locale: tabs and é come out as "_" without -u.
    private func discoverInTmux(server: String) -> (snapshots: [ActiveAgentProcessDiscovery.ProcessSnapshot], tmuxCalls: [[String]]) {
        let calls = OSAllocatedUnfairLock(initialState: [[String]]())
        let discovery = ActiveAgentProcessDiscovery { executablePath, arguments in
            switch (executablePath as NSString).lastPathComponent {
            case "ps":
                return """
                  102 301 ttys005 claude
                  301 400 ttys005 -/bin/zsh
                  400 1 ?? \(server)
                  500 600 ttys001 tmux attach
                  600 900 ttys001 -/bin/zsh
                  900 1 ?? /Applications/Ghostty.app/Contents/MacOS/ghostty
                """
            case "lsof":
                return "fcwd\nn/tmp/repo"
            case "which":
                return "/opt/local/bin/tmux"
            case "tmux":
                calls.withLock { $0.append(arguments) }
                let printed = arguments.contains("list-panes") ? "/dev/ttys005\tcafé:1.0" : "/dev/ttys001"
                guard !arguments.contains("-u") else { return printed }
                return printed.replacingOccurrences(of: "\t", with: "_").replacingOccurrences(of: "é", with: "__")
            default:
                return nil
            }
        }
        let snapshots = discovery.discover()
        return (snapshots, calls.withLock { $0 })
    }

    @Test
    func aTmuxPaneIsFoundWithoutALocale() {
        let found = discoverInTmux(server: "tmux new-session -s café").snapshots
        #expect(found.map(\.tmuxTarget) == ["café:1.0"])
        #expect(found.map(\.terminalApp) == ["Ghostty"])
        #expect(found.map(\.tmuxSocketPath) == [nil])
    }

    /// `-L` names a socket and `-S` is its path; the name was used as a path.
    @Test
    func aTmuxServerWithANamedSocketIsAskedAtItsPath() {
        let path = "/private/tmp/tmux-\(getuid())/work"
        let named = discoverInTmux(server: "tmux -L work new-session")
        #expect(named.snapshots.map(\.tmuxSocketPath) == [path])
        #expect(named.tmuxCalls.allSatisfy { $0.starts(with: ["-S", path]) })
        #expect(discoverInTmux(server: "tmux -S /tmp/mine new-session").snapshots.map(\.tmuxSocketPath) == ["/tmp/mine"])
    }
}
