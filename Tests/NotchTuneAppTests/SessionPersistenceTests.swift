import Foundation
import Testing
@testable import NotchTuneApp
import NotchTuneCore

/// Sessions are saved after every event and every monitor change, so a save
/// that would write the same file again has to cost nothing.
@MainActor
struct SessionPersistenceTests {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SessionPersistenceTests-\(UUID().uuidString)", isDirectory: true)

    private var claudeFile: URL {
        directory.appendingPathComponent(ClaudeSessionRegistry.defaultFileURL.lastPathComponent)
    }

    private final class Box { var state = SessionState() }

    private func makeCoordinator(_ box: Box) -> SessionDiscoveryCoordinator {
        let coordinator = SessionDiscoveryCoordinator(directory: directory)
        coordinator.stateAccessor = { box.state }
        coordinator.stateUpdater = { box.state = $0 }
        return coordinator
    }

    private func claudeSession(summary: String) -> AgentSession {
        AgentSession(
            id: "s-1", title: "Claude · repo", tool: .claudeCode, origin: .live, attachmentState: .attached,
            phase: .running, summary: summary, updatedAt: .now,
            jumpTarget: JumpTarget(terminalApp: "Ghostty", workspaceName: "repo", paneTitle: "claude", workingDirectory: "/tmp/repo")
        )
    }

    private func fileAppears(within timeout: Duration) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: claudeFile.path) { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test
    func savingTheSameSessionsAgainWritesNothing() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let box = Box()
        let coordinator = makeCoordinator(box)
        box.state = SessionState(sessions: [claudeSession(summary: "one")])

        coordinator.scheduleClaudeSessionPersistence()
        #expect(try await fileAppears(within: .seconds(30)))

        try FileManager.default.removeItem(at: claudeFile)
        coordinator.scheduleClaudeSessionPersistence()
        #expect(try await !fileAppears(within: .seconds(1)))

        box.state = SessionState(sessions: [claudeSession(summary: "two")])
        coordinator.scheduleClaudeSessionPersistence()
        // The same again before it lands must not lose it.
        coordinator.scheduleClaudeSessionPersistence()
        #expect(try await fileAppears(within: .seconds(30)))
        #expect(try ClaudeSessionRegistry(fileURL: claudeFile).load().map(\.summary) == ["two"])
    }

    @Test
    func aSaveThatFailedIsTriedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // A file where the folder should go: saving can't work.
        try Data().write(to: directory)
        let box = Box()
        let coordinator = makeCoordinator(box)
        box.state = SessionState(sessions: [claudeSession(summary: "one")])
        coordinator.scheduleClaudeSessionPersistence()
        try await Task.sleep(for: .seconds(1))

        try FileManager.default.removeItem(at: directory)
        coordinator.scheduleClaudeSessionPersistence()
        #expect(try await fileAppears(within: .seconds(30)))
    }
}
