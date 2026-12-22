import Foundation
import Testing
@testable import NotchTuneApp
import NotchTuneCore

/// The Codex app-server re-sends `thread/status/changed` with the same
/// `waitingOnApproval` / `waitingOnUserInput` flag on every status tick.
/// The coordinator must emit the attention event once per waiting phase
/// and again only after the thread has left that phase.
@MainActor
struct CodexAppServerCoordinatorDedupeTests {
    private func status(_ json: String) throws -> CodexThreadStatus {
        try JSONDecoder().decode(CodexThreadStatus.self, from: Data(json.utf8))
    }

    private func makeCoordinator() -> (CodexAppServerCoordinator, () -> [AgentEvent]) {
        let coordinator = CodexAppServerCoordinator()
        final class Box: @unchecked Sendable { var events: [AgentEvent] = [] }
        let box = Box()
        coordinator.onEvent = { box.events.append($0) }
        return (coordinator, { box.events })
    }

    private func isPermissionRequested(_ event: AgentEvent) -> Bool {
        if case .permissionRequested = event { return true }
        return false
    }

    private func isQuestionAsked(_ event: AgentEvent) -> Bool {
        if case .questionAsked = event { return true }
        return false
    }

    @Test
    func repeatedWaitingOnApprovalEmitsPermissionRequestedOnce() throws {
        let (coordinator, events) = makeCoordinator()
        let waiting = try status(#"{"type":"active","activeFlags":["waitingOnApproval"]}"#)

        coordinator.handleNotification(.threadStatusChanged(threadId: "t1", status: waiting))
        coordinator.handleNotification(.threadStatusChanged(threadId: "t1", status: waiting))
        coordinator.handleNotification(.threadStatusChanged(threadId: "t1", status: waiting))

        #expect(events().filter(isPermissionRequested).count == 1)
    }

    @Test
    func leavingWaitingPhaseReArmsTheNextApproval() throws {
        let (coordinator, events) = makeCoordinator()
        let waiting = try status(#"{"type":"active","activeFlags":["waitingOnApproval"]}"#)
        let working = try status(#"{"type":"active","activeFlags":[]}"#)

        coordinator.handleNotification(.threadStatusChanged(threadId: "t1", status: waiting))
        coordinator.handleNotification(.threadStatusChanged(threadId: "t1", status: working))
        coordinator.handleNotification(.threadStatusChanged(threadId: "t1", status: waiting))

        #expect(events().filter(isPermissionRequested).count == 2)
    }

    @Test
    func switchingBetweenApprovalAndAnswerEmitsEachOnce() throws {
        let (coordinator, events) = makeCoordinator()
        let approval = try status(#"{"type":"active","activeFlags":["waitingOnApproval"]}"#)
        let answer = try status(#"{"type":"active","activeFlags":["waitingOnUserInput"]}"#)

        coordinator.handleNotification(.threadStatusChanged(threadId: "t1", status: approval))
        coordinator.handleNotification(.threadStatusChanged(threadId: "t1", status: answer))
        coordinator.handleNotification(.threadStatusChanged(threadId: "t1", status: answer))

        #expect(events().filter(isPermissionRequested).count == 1)
        #expect(events().filter(isQuestionAsked).count == 1)
    }

    /// Approved in Codex itself: the card stayed up while Codex worked on.
    @Test
    func approvingInCodexEndsTheRequestHere() throws {
        let waiting = try status(#"{"type":"active","activeFlags":["waitingOnApproval"]}"#)
        let asking = try status(#"{"type":"active","activeFlags":["waitingOnUserInput"]}"#)
        let working = try status(#"{"type":"active","activeFlags":[]}"#)
        let turn = try JSONDecoder().decode(CodexTurn.self, from: Data(#"{"id":"1","status":"inProgress"}"#.utf8))

        for (request, phase) in [(waiting, SessionPhase.waitingForApproval), (asking, .waitingForAnswer)] {
            for next in [CodexAppServerNotification.threadStatusChanged(threadId: "t1", status: working),
                         .turnStarted(threadId: "t1", turn: turn)] {
                let coordinator = CodexAppServerCoordinator()
                final class Box: @unchecked Sendable { var state = SessionState() }
                let box = Box()
                box.state.apply(.sessionStarted(SessionStarted(
                    sessionID: "t1", title: "t1", tool: .codex, summary: "", timestamp: .now
                )))
                coordinator.onEvent = { box.state.apply($0) }
                coordinator.pendingRequestID = { box.state.session(id: $0)?.pendingRequestID }

                coordinator.handleNotification(.threadStatusChanged(threadId: "t1", status: request))
                #expect(box.state.session(id: "t1")?.phase == phase)
                coordinator.handleNotification(next)
                #expect(box.state.session(id: "t1")?.phase == .running)
                #expect(box.state.session(id: "t1")?.hasPendingRequest == false)

                // One a hook still holds isn't Codex's status to end.
                coordinator.handleNotification(.threadStatusChanged(threadId: "t1", status: request))
                box.state.apply(.permissionRequested(PermissionRequested(
                    sessionID: "t1",
                    request: PermissionRequest(title: "Bash", summary: "ls", affectedPath: "/tmp"),
                    timestamp: .now
                )))
                coordinator.handleNotification(next)
                #expect(box.state.session(id: "t1")?.phase == .waitingForApproval)
            }
        }
    }

    @Test
    func dedupeIsPerThread() throws {
        let (coordinator, events) = makeCoordinator()
        let waiting = try status(#"{"type":"active","activeFlags":["waitingOnApproval"]}"#)

        coordinator.handleNotification(.threadStatusChanged(threadId: "t1", status: waiting))
        coordinator.handleNotification(.threadStatusChanged(threadId: "t2", status: waiting))

        #expect(events().filter(isPermissionRequested).count == 2)
    }

    /// Codex quit while its server was still starting: the server was kept,
    /// running and "connected", for an app that was gone.
    @Test
    func quittingCodexWhileConnectingStopsItsServer() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Answers the first request late, then stays until its input closes.
        let tool = folder.appendingPathComponent("codex")
        try """
        #!/bin/sh
        echo $$ > "\(folder.path)/pid"
        read -r _
        touch "\(folder.path)/asked"
        sleep 1
        echo '{"jsonrpc":"2.0","id":1,"result":{}}'
        exec cat > /dev/null
        """.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        let (coordinator, _) = makeCoordinator()
        coordinator.codexToolPath = { tool.path }
        coordinator.ensureConnected()
        let asked = folder.appendingPathComponent("asked").path
        for _ in 0..<1_000 where !FileManager.default.fileExists(atPath: asked) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(FileManager.default.fileExists(atPath: asked))
        coordinator.disconnect()

        let pid = try #require(Int32(String(contentsOf: folder.appendingPathComponent("pid"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        try await Task.sleep(for: .seconds(3))
        #expect(!coordinator.isConnected)
        #expect(kill(pid, 0) != 0)
    }

    /// The server died while Codex.app ran on: the app stayed "connected" to
    /// nothing until Codex was quit and opened again.
    @Test
    func aServerThatEndsIsStartedAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // The first run answers and ends at once, the second one stays.
        let tool = folder.appendingPathComponent("codex")
        try """
        #!/bin/sh
        read -r _
        echo '{"jsonrpc":"2.0","id":1,"result":{}}'
        if [ -e "\(folder.path)/first" ]; then touch "\(folder.path)/second"; while read -r _; do :; done; exit; fi
        touch "\(folder.path)/first"
        """.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        let (coordinator, _) = makeCoordinator()
        coordinator.codexToolPath = { tool.path }
        coordinator.retryDelay = .milliseconds(50)
        coordinator.ensureConnected()
        let second = folder.appendingPathComponent("second").path
        for _ in 0..<1_000 where !(coordinator.isConnected && FileManager.default.fileExists(atPath: second)) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(FileManager.default.fileExists(atPath: second))
        try await Task.sleep(for: .milliseconds(300))
        #expect(coordinator.isConnected)
        coordinator.disconnect()
        #expect(!coordinator.isConnected)
    }

    @Test
    func aServerThatNeverStartsIsGivenUpOn() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tool = folder.appendingPathComponent("codex")
        let log = folder.appendingPathComponent("runs")
        try "#!/bin/sh\necho run >> \"\(log.path)\"\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        let (coordinator, _) = makeCoordinator()
        coordinator.codexToolPath = { tool.path }
        coordinator.retryDelay = .milliseconds(1)
        coordinator.ensureConnected()
        func runs() -> Int {
            (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").count ?? 0
        }
        for _ in 0..<3_000 where runs() < 7 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(runs() == 7)
        #expect(!coordinator.isConnected)
    }
}
