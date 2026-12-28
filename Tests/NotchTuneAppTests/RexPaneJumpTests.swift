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
        for (child, sends) in [(501, true), (900, false)] {
            let log = Log()
            let rex = RexPaneJump(
                run: { arguments in
                    log.add(arguments.joined(separator: " "))
                    return switch arguments.prefix(2).joined(separator: " ") {
                    case "block ls": Data("\(Self.first)\n\(Self.second)\n".utf8)
                    case "block call": Data(#"{"child":{"pid":\#(child)}}"#.utf8)
                    default: Data()
                    }
                },
                processes: { $0 == "/dev/ttys004" ? [501, 502] : [] }, appProcess: { 7 }
            )
            #expect(rex.send("-go \"on\"", to: target(pane: Self.second, tty: "/dev/ttys004"), tty: "/dev/ttys004") == sends)
            #expect(log.lines.withLock { Array($0.dropFirst(2)) } == (sends ? [
                "send --block \(Self.second) -- -go \"on\"", "send-key --block \(Self.second) enter",
            ] : []))
            #expect(!rex.send("go", to: target(), tty: "/dev/ttys009"))
        }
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
