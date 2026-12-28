import Foundation
import NotchTuneCore
import Testing
@testable import NotchTuneApp

struct RexPaneJumpTests {
    private static let first = "block:01a29af3-0c38-7e0d-b4e9-e65ef3fb69b1"
    private static let second = "block:01a29b60-2b68-717a-b30e-238661fab259"
    private static let place = #"{"session_id":"session:s","block":{"block_id":"b","window_id":"window:w","label":"x"},"api":{}}"#
    private static let clients = """
    {"clients":[{"client_id":"client:cli","info":{"kind":"cli"},"principal":{"pid":9}},{"client_id":"client:bare","principal":{"pid":7}},
    {"client_id":"client:phone","info":{"kind":"app","platform":"ios"},"principal":{"uid":1}},
    {"client_id":"client:mac","info":{"kind":"app","platform":"macos"},"principal":{"pid":7}}]}
    """

    /// What was asked of Rex and of macOS, in order.
    private final class Log: @unchecked Sendable {
        let lines = LockedBox<[String]>([])
        func add(_ line: String) { lines.withLock { $0.append(line) } }
    }

    private func service(_ log: Log, replies: @escaping @Sendable (String) -> String?) -> TerminalJumpService {
        TerminalJumpService(
            applicationResolver: { _ in URL(fileURLWithPath: "/Applications/Rex.app") },
            appRunningChecker: { _ in true },
            openAction: { log.add("open " + $0.joined(separator: " ")) },
            appleScriptRunner: { _ in Issue.record("Rex isn't scripted"); return "" },
            rexPaneJump: RexPaneJump(
                run: { arguments in
                    let line = arguments.joined(separator: " ")
                    log.add(line)
                    return replies(line).map { Data($0.utf8) }
                },
                processes: { $0 == "/dev/ttys004" ? [501, 502] : [] },
                appProcess: { 7 }
            )
        )
    }

    private func target(pane: String? = nil, tty: String? = nil) -> JumpTarget {
        JumpTarget(terminalApp: "Rex", workspaceName: "demo", paneTitle: "Claude", workingDirectory: "/tmp", terminalSessionID: pane, terminalTTY: tty)
    }

    @Test
    func aMessageGoesOnlyToThePaneItsAgentRunsIn() {
        let line = String(repeating: "─", count: 20)
        let empty = "\(line)\n❯\u{a0}\n\(line)\n  status"
        for (child, screen, sends) in [(501, empty, true), (900, empty, false), (501, "❯ 1. Yes\n  2. No\n", false)] {
            let log = Log()
            let rex = RexPaneJump(
                run: { arguments in
                    log.add(arguments.joined(separator: " "))
                    return switch arguments.prefix(2).joined(separator: " ") {
                    case "block ls": Data("\(Self.first)\n\(Self.second)\n".utf8)
                    case "block call": Data(#"{"child":{"pid":\#(child)}}"#.utf8)
                    case let line where line.hasPrefix("capture"): Data(screen.utf8)
                    default: Data()
                    }
                },
                processes: { $0 == "/dev/ttys004" ? [501, 502] : [] }, appProcess: { 7 }, pause: {}
            )
            #expect(rex.send("-go \"on\"", to: target(pane: Self.second, tty: "/dev/ttys004"), tty: "/dev/ttys004", tool: .claudeCode) == sends)
            #expect(log.lines.withLock { $0.filter { $0.hasPrefix("send") } } == (sends ? [
                "send --block \(Self.second) -- -go \"on\"", "send-key --block \(Self.second) enter",
            ] : []))
            #expect(!rex.send("go", to: target(), tty: "/dev/ttys009", tool: .claudeCode))
        }
    }

    /// As Rex printed them.
    @Test
    func onlyAnEmptyPromptTakesAMessage() throws {
        let e = "\u{1b}", line = "\(e)[0m\(e)[38;2;136;136;136m" + String(repeating: "─", count: 30) + " Notes ─\(e)[0m"
        func claude(_ prompt: String) -> Bool { AgentPrompt(.claudeCode)!.isEmpty(on: Data("old\n❯ sent before\n\(line)\n\(prompt)\n\(line)\n  auto mode".replacingOccurrences(of: "\n", with: "\r\n").utf8)) }
        #expect(claude("❯\u{a0}"))
        #expect(claude("\(e)[0m\(e)[38;2;168;168;168m❯\u{a0}\(e)[0m"))
        #expect(claude("❯\u{a0}\(e)[7mT\(e)[0m\(e)[2mry \"fix lint\"\(e)[0m"), "a hint under the cursor")
        #expect(!claude("❯\u{a0}half a thou"))
        #expect(!claude("❯\u{a0}\nmore of a draft"))
        #expect(!AgentPrompt(.claudeCode)!.isEmpty(on: Data("Do you want to proceed?\n❯ 1. Yes\n  2. No\n\n Esc to cancel".utf8)))
        let back = "\(e)[48;2;30;30;30m"
        func codex(_ prompt: String) -> Bool { AgentPrompt(.codex)!.isEmpty(on: Data("\n\(e)[0m\(e)[1m\(e)[38;2;229;229;231m\(back)›\(e)[0m\(back) \(e)[0m\(prompt)\(e)[0m\(back)     \(e)[0m\n\n  GPT · ~".utf8)) }
        #expect(codex("\(e)[2m\(e)[38;2;229;229;231m\(back)Ask Codex to do anything"))
        #expect(!codex("\(e)[38;2;229;229;231m\(back)half a thought"))
        #expect(!AgentPrompt(.codex)!.isEmpty(on: Data("Switch?\n\n\(e)[1m\(e)[38;2;0;0;46m› 1. Switch to it  \(e)[0m\n  2. Keep current\n\n  enter select · esc back".utf8)))
        #expect(AgentPrompt(.openCode) == nil)
    }

    @Test
    func aJumpFocusesThePaneThenShowsItsSessionInThisMacsApp() throws {
        let log = Log()
        let message = try service(log) { line in
            switch line {
            case let line where line.hasPrefix("block ls"): "\(Self.first)\n\(Self.second)\n"
            case let line where line.hasPrefix("block inspect"): Self.place
            case let line where line.hasPrefix("client ls"): Self.clients
            default: ""
            }
        }.jump(to: target(pane: Self.second, tty: "/dev/ttys004"))
        #expect(message == "Focused the matching Rex pane.")
        #expect(log.lines.withLock { $0 } == [
            "block ls --all --quiet --short=false", "block focus \(Self.second)", "block inspect \(Self.second) --json",
            "open -b com.superlogical.rex", "client ls --json",
            "--client client:mac do session.select session_id=session:s window_id=window:w",
        ])
    }

    @Test
    func aSessionFoundWithoutAHookIsMatchedByItsPrograms() throws {
        let log = Log()
        _ = try service(log) { line in
            switch line {
            case let line where line.hasPrefix("block ls"): "\(Self.first)\n\(Self.second)\n"
            case "block call process --block \(Self.first)": #"{"child":{"pid":11},"foreground":null,"ancestors":[]}"#
            case "block call process --block \(Self.second)": #"{"child":{"pid":500},"foreground":{"pid":502},"ancestors":[{"pid":501}]}"#
            default: ""
            }
        }.jump(to: target(tty: "/dev/ttys004"))
        #expect(log.lines.withLock { $0 }.contains("block focus \(Self.second)"))
    }

    @Test
    func withRemoteControlOffItSaysWhatWouldHelp() throws {
        let message = try service(Log()) { line in
            switch line {
            case let line where line.hasPrefix("block ls"): Self.first
            case let line where line.hasPrefix("block inspect"): Self.place
            case let line where line.hasPrefix("client ls"): Self.clients
            case let line where line.contains("session.select"): nil
            default: ""
            }
        }.jump(to: target(pane: Self.first))
        #expect(message.contains("Remote Control"))
    }

    @Test
    func aClosedPaneOrNoServerStillOpensRex() throws {
        for reply in [Self.first, nil] {
            let log = Log()
            let message = try service(log) { $0.hasPrefix("block ls") ? reply : nil }.jump(to: target(pane: Self.second, tty: "/dev/ttys004"))
            #expect(message.hasPrefix("Activated Rex."))
            #expect(log.lines.withLock { $0 }.last == "open -b com.superlogical.rex")
        }
    }

    @Test
    func rexIsKnownByNameAndByItsServer() {
        #expect(TerminalJumpService.bundleIdentifiers(forTerminalAppName: "Rex") == ["com.superlogical.rex"])
        for path in [
            "/Users/me/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex server run",
            "/Applications/Rex.app/Contents/MacOS/Rex",
        ] {
            #expect(ActiveAgentProcessDiscovery.recognizedTerminalApp(for: path) == "Rex")
        }
        #expect(ActiveAgentProcessDiscovery.recognizedTerminalApp(for: "/Applications/T-Rex.app/Contents/MacOS/T-Rex") == nil)
    }
}
