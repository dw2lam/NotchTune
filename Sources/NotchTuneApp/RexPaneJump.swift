import AppKit
import NotchTuneCore

/// Shows a pane of Rex through its command line tool. The server focuses the
/// pane; the app then has to show that session, which it does only while
/// Remote Control is on in its settings.
struct RexPaneJump: Sendable {
    static let bundleIdentifier = "com.superlogical.rex"

    enum Outcome: Equatable {
        case shown
        /// Focused in its session, but the app may be showing another one.
        case focused
        case notFound
    }

    /// Runs `rex` with these arguments: what it printed, or nil if it failed.
    var run: @Sendable ([String]) -> Data?
    /// The processes on a terminal device.
    var processes: @Sendable (_ tty: String) -> Set<Int>
    var appProcess: @Sendable () -> Int?
    var pause: @Sendable () -> Void = { usleep(250_000) }

    func jump(to target: JumpTarget, openApp: () throws -> Void) rethrows -> Outcome {
        guard let block = block(for: target), run(["block", "focus", block]) != nil else {
            try openApp()
            return .notFound
        }
        let place = run(["block", "inspect", block, "--json"]).flatMap { try? JSONDecoder().decode(Place.self, from: $0) }
        // First: an app in the background may not act.
        try openApp()
        guard let place, let client = client() else { return .focused }
        let select = ["--client", client, "do", "session.select", "session_id=\(place.sessionID)", "window_id=\(place.block.windowID)"]
        return run(select) != nil ? .shown : .focused
    }

    /// Types `text` and Enter into the session's pane, if that pane runs on
    /// the terminal its agent was just seen on, and the agent's prompt is
    /// there and empty. A menu would take the Enter for its choice.
    func send(_ text: String, to target: JumpTarget, tty: String, tool: AgentTool) -> Bool {
        guard let block = block(for: target), let data = run(["block", "call", "process", "--block", block]),
              let running = try? JSONDecoder().decode(Running.self, from: data),
              !processes(tty).isDisjoint(with: running.pids) else { return false }
        if let prompt = AgentPrompt(tool) {
            guard let screen = run(["capture", "--block", block, "--trim", "--format=vt"]), prompt.isEmpty(on: screen) else { return false }
        }
        guard run(["send", "--block", block, "--", text]) != nil else { return false }
        // Right behind the text, Codex takes an Enter for part of a paste.
        pause()
        return run(["send-key", "--block", block, "enter"]) != nil
    }

    // MARK: Finding the pane

    /// The pane the hook named, or the one whose programs run on the
    /// session's terminal: sessions found without a hook know only that. A
    /// named pane that's gone isn't looked for by terminal, whose device name
    /// may be another pane's by now.
    private func block(for target: JumpTarget) -> String? {
        guard let listed = run(["block", "ls", "--all", "--quiet", "--short=false"]) else { return nil }
        let blocks = String(decoding: listed, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
            .filter { RexTerminal.blockID($0) != nil }
        if let named = RexTerminal.blockID(target.terminalSessionID) { return blocks.contains(named) ? named : nil }
        guard let tty = target.terminalTTY, !tty.isEmpty else { return nil }
        let wanted = processes(tty)
        guard !wanted.isEmpty else { return nil }
        return blocks.prefix(60).first { block in
            guard let data = run(["block", "call", "process", "--block", block]),
                  let running = try? JSONDecoder().decode(Running.self, from: data) else { return false }
            return !wanted.isDisjoint(with: running.pids)
        }
    }

    /// The Rex app on this Mac: phones and other Macs can be connected too.
    private func client() -> String? {
        guard let data = run(["client", "ls", "--json"]),
              let clients = try? JSONDecoder().decode(Clients.self, from: data).clients else { return nil }
        let apps = clients.filter { $0.info?.kind == "app" }
        let pid = appProcess()
        return (apps.first { pid != nil && $0.principal?.pid == pid } ?? (apps.count == 1 ? apps.first : nil))?.clientID
    }

    // MARK: What rex prints

    private struct Place: Decodable {
        struct Block: Decodable {
            let windowID: String
            enum CodingKeys: String, CodingKey { case windowID = "window_id" }
        }
        let sessionID: String
        let block: Block
        enum CodingKeys: String, CodingKey { case block, sessionID = "session_id" }
    }

    private struct Running: Decodable {
        struct Process: Decodable { let pid: Int }
        let child, foreground: Process?
        let ancestors: [Process]?
        var pids: [Int] { ([child, foreground].compactMap { $0 } + (ancestors ?? [])).map(\.pid) }
    }

    private struct Clients: Decodable {
        struct Client: Decodable {
            struct Info: Decodable { let kind: String? }
            struct Principal: Decodable { let pid: Int? }
            let clientID: String
            let info: Info?
            let principal: Principal?
            enum CodingKeys: String, CodingKey { case info, principal, clientID = "client_id" }
        }
        let clients: [Client]
    }
}

extension RexPaneJump {
    static let live = RexPaneJump(
        run: { arguments in
            guard let tool else { return nil }
            // Never starts a server: with none, there's no pane to show.
            return output(tool, ["--autostart=false", "--timeout", "3s"] + arguments)
        },
        processes: { tty in
            let name = tty.hasPrefix("/dev/") ? String(tty.dropFirst(5)) : tty
            guard let data = output("/bin/ps", ["-t", name, "-o", "pid="]) else { return [] }
            return Set(String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { Int($0) })
        },
        appProcess: {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first.map { Int($0.processIdentifier) }
        }
    )

    /// The running server's own copy, or the one inside the app.
    private static var tool: String? {
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)?.path ?? "/Applications/Rex.app"
        return [
            NSHomeDirectory() + "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
            app + "/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex",
        ].first(where: FileManager.default.isExecutableFile)
    }

    private static func output(_ tool: String, _ arguments: [String]) -> Data? {
        guard let output = try? TimedProcess.run(tool, arguments: arguments, timeout: 4), output.status == 0 else { return nil }
        return output.standardOutput
    }
}
