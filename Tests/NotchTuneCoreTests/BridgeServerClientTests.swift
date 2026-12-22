import Darwin
import Dispatch
import Foundation
import Testing
@testable import NotchTuneCore

/// What the bridge does with clients that don't behave: ones that never read,
/// ones it stopped waiting for, and ones that send a lot. No hook may be held
/// up by another.
struct BridgeServerClientTests {
    /// A hook process seen from the socket. It reads only when asked to.
    private final class RawClient {
        let fileDescriptor: Int32
        private var isOpen = true

        init(socketURL: URL) throws {
            fileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
            try disableSocketSigPipe(fileDescriptor)
            try withUnixSocketAddress(path: socketURL.path) { address, length in
                guard Darwin.connect(fileDescriptor, address, length) != -1 else {
                    throw BridgeTransportError.systemCallFailed("connect", errno)
                }
            }
        }

        func send(_ command: BridgeCommand) throws {
            try writeAll(try BridgeCodec.encodeLine(.command(command)), to: fileDescriptor)
        }

        /// Every envelope that arrives until the line goes quiet.
        func envelopes(quietFor seconds: Int = 1) throws -> [BridgeEnvelope] {
            var timeout = timeval(tv_sec: seconds, tv_usec: 0)
            setsockopt(fileDescriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = read(fileDescriptor, &chunk, chunk.count)
                guard count > 0 else { break }
                buffer.append(chunk, count: count)
            }
            return try BridgeCodec.decodeLines(from: &buffer)
        }

        func close() {
            guard isOpen else { return }
            isOpen = false
            Darwin.close(fileDescriptor)
        }
    }

    private func startServer() throws -> (server: BridgeServer, socketURL: URL) {
        let socketURL = BridgeSocketLocation.uniqueTestURL()
        let server = BridgeServer(socketURL: socketURL)
        try server.start()
        return (server, socketURL)
    }

    private func openCodePermission(_ command: String) -> OpenCodeHookPayload {
        OpenCodeHookPayload(
            hookEventName: .permissionRequest,
            sessionID: "opencode-1",
            cwd: "/tmp/worktree",
            toolName: "Bash",
            toolInput: command
        )
    }

    private func codexPermission(_ command: String) -> CodexHookPayload {
        CodexHookPayload(
            cwd: "/tmp/worktree",
            hookEventName: .permissionRequest,
            sessionID: "codex-1",
            transcriptPath: "/tmp/worktree/rollout.jsonl",
            toolName: "Bash",
            toolInput: .init(command: command)
        )
    }

    private func toolFinished(_ output: String = "ok", sessionID: String = "claude-1") -> ClaudeHookPayload {
        ClaudeHookPayload(
            cwd: "/tmp/worktree",
            hookEventName: .postToolUse,
            sessionID: sessionID,
            toolName: "Bash",
            toolInput: .object(["command": .string("ls")]),
            toolResponse: .string(output)
        )
    }

    /// The path is usually the last run's socket. Whatever else is there is
    /// the user's.
    @Test
    func startingReplacesOnlyAnOldSocket() throws {
        let fileManager = FileManager.default
        let root = URL(fileURLWithPath: "/tmp/notchtune-socket-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let folder = root.appendingPathComponent("folder.sock", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = folder.appendingPathComponent("note.txt")
        try Data("mine".utf8).write(to: note)
        let file = root.appendingPathComponent("file.sock")
        try Data("mine".utf8).write(to: file)
        let link = root.appendingPathComponent("link.sock")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: file)

        for url in [folder, file, link] {
            #expect(throws: BridgeTransportError.self) { try BridgeServer(socketURL: url).start() }
        }
        #expect(try String(contentsOf: note, encoding: .utf8) == "mine")
        #expect(try String(contentsOf: file, encoding: .utf8) == "mine")
        #expect(try fileManager.destinationOfSymbolicLink(atPath: link.path) == file.path)

        let socketURL = root.appendingPathComponent("bridge.sock")
        let crashed = BridgeServer(socketURL: socketURL)
        try crashed.start()
        crashed.stop()
        #expect(fileManager.fileExists(atPath: socketURL.path))
        let server = BridgeServer(socketURL: socketURL)
        try server.start()
        defer { server.stop() }
        #expect(try BridgeCommandClient(socketURL: socketURL).send(.doctorPing(nonce: "n"), timeout: 3) == .doctorPong(nonce: "n"))
    }

    /// The OpenCode plugin takes the line after the hello as its answer, so
    /// an event in between cost the user the approval they gave.
    @Test
    func aWaitingClientReceivesNothingBeforeItsAnswer() throws {
        let (server, socketURL) = try startServer()
        defer { server.stop() }

        let plugin = try RawClient(socketURL: socketURL)
        defer { plugin.close() }
        try plugin.send(.processOpenCodeHook(openCodePermission("rm -rf build")))
        usleep(200_000)

        _ = try BridgeCommandClient(socketURL: socketURL)
            .send(.resolvePermission(sessionID: "opencode-1", resolution: .allowOnce()), timeout: 3)

        let received = try plugin.envelopes()
        #expect(received.count == 2)
        guard case .hello? = received.first,
              case .response(.openCodeHookDirective(.allow))? = received.dropFirst().first else {
            Issue.record("expected hello then the answer, got \(received)")
            return
        }
    }

    /// OpenCode keeps running after an answer in its own window, so a
    /// connection left waiting would pile up with every request.
    @Test
    func answeringInOpenCodeEndsTheWait() throws {
        let (server, socketURL) = try startServer()
        defer { server.stop() }
        let client = BridgeCommandClient(socketURL: socketURL)
        let question = OpenCodeHookPayload(hookEventName: .questionAsked, sessionID: "opencode-1", cwd: "/tmp/worktree", questionText: "Which?")

        for request in [openCodePermission("rm -rf build"), question] {
            let plugin = try RawClient(socketURL: socketURL)
            defer { plugin.close() }
            try plugin.send(.processOpenCodeHook(request))
            usleep(200_000)

            let replied = OpenCodeHookPayload(hookEventName: .postToolUse, sessionID: "opencode-1", cwd: "/tmp/worktree")
            #expect(try client.send(.processOpenCodeHook(replied), timeout: 3) == .acknowledged)

            let received = try plugin.envelopes()
            #expect(received.count == 2)
            #expect(received.last == .response(.acknowledged))
        }
    }

    /// Ctrl-Z on an agent also stops the hook it's waiting for.
    @Test
    func aStoppedHookDoesNotHoldUpTheOthers() throws {
        let (server, socketURL) = try startServer()
        defer { server.stop() }
        let stopped = try RawClient(socketURL: socketURL)
        defer { stopped.close() }
        try stopped.send(.processCodexHook(codexPermission("sleep 100")))

        let client = BridgeCommandClient(socketURL: socketURL)
        for _ in 0..<60 {
            let response = try client.send(.processClaudeHook(toolFinished(String(repeating: "x", count: 400))), timeout: 3)
            #expect(response == .acknowledged)
        }
    }

    @Test
    func anAnswerNobodyReadsIsGivenUpOn() throws {
        let (server, socketURL) = try startServer()
        defer { server.stop() }
        let stopped = try RawClient(socketURL: socketURL)
        defer { stopped.close() }
        let bigInput = ClaudeHookJSONValue.object(["content": .string(String(repeating: "x", count: 2_000_000))])
        try stopped.send(.processClaudeHook(ClaudeHookPayload(
            cwd: "/tmp/worktree",
            hookEventName: .permissionRequest,
            sessionID: "claude-1",
            toolName: "Write",
            toolInput: .object(["content": .string("small")])
        )))
        usleep(200_000)

        let answering = Thread {
            _ = try? BridgeCommandClient(socketURL: socketURL).send(
                .resolvePermission(sessionID: "claude-1", resolution: .allowOnce(updatedInput: bigInput)),
                timeout: 10
            )
        }
        answering.start()
        usleep(500_000)

        let response = try BridgeCommandClient(socketURL: socketURL)
            .send(.processClaudeHook(toolFinished(sessionID: "claude-2")), timeout: 6)
        #expect(response == .acknowledged)
    }

    /// An app that's stopped still has a socket that accepts connections.
    @Test
    func aHookGivesUpOnAnAppThatNeverReads() async throws {
        let socketURL = BridgeSocketLocation.uniqueTestURL()
        try FileManager.default.createDirectory(at: socketURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        try withUnixSocketAddress(path: socketURL.path) { address, length in
            #expect(bind(listener, address, length) == 0)
        }
        #expect(listen(listener, 4) == 0)
        defer {
            Darwin.close(listener)
            try? FileManager.default.removeItem(at: socketURL)
        }

        let payload = toolFinished(String(repeating: "x", count: 3_000_000))
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = try? BridgeCommandClient(socketURL: socketURL).send(.processClaudeHook(payload), timeout: 1)
            finished.signal()
        }
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: finished.wait(timeout: .now() + 5))
            }
        }
        #expect(result == .success)
    }

    @Test
    func aHugeToolResultIsReadInOneGo() throws {
        let (server, socketURL) = try startServer()
        defer { server.stop() }

        let payload = toolFinished(String(repeating: "x", count: 4_000_000))
        let started = Date.now
        let response = try BridgeCommandClient(socketURL: socketURL).send(.processClaudeHook(payload), timeout: 60)
        #expect(response == .acknowledged)
        #expect(Date.now.timeIntervalSince(started) < 3, "\(Date.now.timeIntervalSince(started)) s")
    }

    @Test
    func aTaskNumberThatFitsNowhereIsIgnored() throws {
        let (server, socketURL) = try startServer()
        defer { server.stop() }
        let client = BridgeCommandClient(socketURL: socketURL)
        for (event, response) in [
            (ClaudeHookEventName.preToolUse, nil),
            (.postToolUse, ClaudeHookJSONValue.object(["task": .object(["id": .number(1e300)])])),
        ] {
            let payload = ClaudeHookPayload(
                cwd: "/tmp/worktree",
                hookEventName: event,
                sessionID: "claude-1",
                toolName: "TaskCreate",
                toolInput: .object(["subject": .string("Write it")]),
                toolUseID: "use-1",
                toolResponse: response
            )
            #expect(try client.send(.processClaudeHook(payload), timeout: 3) == .acknowledged)
        }
    }

    /// The app may be running on this Mac while the tests are.
    @Test
    func aTestServerLeavesTheRealAppsSocketAlone() throws {
        func inode() -> UInt64? {
            (try? FileManager.default.attributesOfItem(atPath: BridgeSocketLocation.legacyURL.path))?[.systemFileNumber] as? UInt64
        }
        let before = inode()
        let (server, _) = try startServer()
        defer { server.stop() }
        #expect(inode() == before)
    }

    /// One card per session: the request it replaced goes back to the terminal.
    @Test
    func aReplacedRequestIsReleased() throws {
        let (server, socketURL) = try startServer()
        defer { server.stop() }

        let commands: [(BridgeCommand, BridgeCommand)] = [
            (.processCodexHook(codexPermission("first")), .processCodexHook(codexPermission("second"))),
            (.processOpenCodeHook(openCodePermission("first")), .processOpenCodeHook(openCodePermission("second"))),
        ]
        for (first, second) in commands {
            let firstHook = try RawClient(socketURL: socketURL)
            let secondHook = try RawClient(socketURL: socketURL)
            defer {
                firstHook.close()
                secondHook.close()
            }
            try firstHook.send(first)
            usleep(200_000)
            try secondHook.send(second)
            #expect(try firstHook.envelopes().contains(.response(.acknowledged)))
            #expect(try secondHook.envelopes().allSatisfy { if case .response = $0 { false } else { true } })
        }
    }

    /// The user clicked Allow on the first command just as the second arrived.
    @Test
    func aLateAnswerDoesNotApproveTheNextCommand() async throws {
        let (server, socketURL) = try startServer()
        defer { server.stop() }
        let observer = LocalBridgeClient(socketURL: socketURL)
        let stream = try observer.connect()
        try await observer.send(.registerClient(role: .observer))
        defer { observer.disconnect() }
        var events = stream.makeAsyncIterator()

        for (sessionID, first, second) in [
            ("codex-1", BridgeCommand.processCodexHook(codexPermission("ls")), BridgeCommand.processCodexHook(codexPermission("rm -rf /"))),
            ("opencode-1", .processOpenCodeHook(openCodePermission("ls")), .processOpenCodeHook(openCodePermission("rm -rf /"))),
        ] {
            let firstHook = try RawClient(socketURL: socketURL)
            let secondHook = try RawClient(socketURL: socketURL)
            defer {
                firstHook.close()
                secondHook.close()
            }
            try firstHook.send(first)
            var shown: PermissionRequest?
            while shown == nil, let event = try await events.next() {
                if case let .permissionRequested(payload) = event, payload.sessionID == sessionID { shown = payload.request }
            }
            try secondHook.send(second)
            usleep(200_000)
            _ = try BridgeCommandClient(socketURL: socketURL).send(
                .resolvePermission(sessionID: sessionID, resolution: .allowOnce(), requestID: shown?.id),
                timeout: 3
            )
            let answers = try secondHook.envelopes().filter { if case .response = $0 { true } else { false } }
            #expect(answers.isEmpty)
        }
    }
}
