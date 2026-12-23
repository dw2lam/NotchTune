import Foundation
import Testing
@testable import NotchTuneCore

/// Pins the per-request timeout for `CodexAppServerClient`. Without it,
/// a wedged codex app-server (no disconnect, no reply) would suspend
/// the caller's `Task` and pin a `CheckedThrowingContinuation` plus
/// every byte its closure captured for the lifetime of the process.
struct CodexAppServerTimeoutTests {
    /// `codex app-server` quits at once on a config it can't read.
    @Test
    func aServerThatQuitsIsNoticedAtOnce() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("codex-quits-\(UUID().uuidString)")
        try Data("#!/bin/sh\nread line\nexit 1\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }

        let client = CodexAppServerClient(codexPath: script.path)
        client.requestTimeoutSeconds = 120
        let started = Date.now
        await #expect(throws: CodexAppServerError.self) { try await client.start() }
        // A write to it now fails instead of raising a signal.
        await #expect(throws: CodexAppServerError.self) { _ = try await client.listLoadedThreads() }
        #expect(Date.now.timeIntervalSince(started) < 60, "it didn't wait for an answer")
        for _ in 0..<3_000 where client.readers.contains(where: { $0.readabilityHandler != nil }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(client.readers.count == 2)
        #expect(client.readers.allSatisfy { $0.readabilityHandler == nil })
        client.stop()
    }

    @Test
    func stoppingTheServerStopsReadingFromIt() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("codex-runs-\(UUID().uuidString)")
        try Data("#!/bin/sh\nread line\necho '{\"id\":1,\"result\":{}}'\nread line\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }

        let client = CodexAppServerClient(codexPath: script.path)
        client.requestTimeoutSeconds = 60
        try await client.start()
        let readers = client.readers
        #expect(readers.allSatisfy { $0.readabilityHandler != nil })
        client.stop()
        #expect(readers.allSatisfy { $0.readabilityHandler == nil })
    }

    @Test
    func sendRequestThrowsTimeoutWhenAppServerNeverReplies() async {
        let client = CodexAppServerClient()
        client.requestTimeoutSeconds = 0.1

        // Discard pipe stands in for a real codex stdin — writes
        // succeed (empty 64 KB kernel buffer absorbs them) but
        // nothing on the read side ever produces a reply.
        let pipe = Pipe()
        client.stdin = pipe.fileHandleForWriting

        let start = Date()

        await #expect(throws: CodexAppServerError.self) {
            _ = try await client.listLoadedThreads()
        }

        // Its own timeout, not the 30 s a client starts out with.
        #expect(Date().timeIntervalSince(start) < 25)
    }

    @Test
    func sendRequestSurfacesTimeoutErrorCase() async throws {
        let client = CodexAppServerClient()
        client.requestTimeoutSeconds = 0.1

        let pipe = Pipe()
        client.stdin = pipe.fileHandleForWriting

        do {
            _ = try await client.listLoadedThreads()
            Issue.record("Expected CodexAppServerError.timeout, got nothing")
        } catch let error as CodexAppServerError {
            switch error {
            case .timeout:
                break  // expected
            default:
                Issue.record("Expected .timeout, got \(error)")
            }
        } catch {
            Issue.record("Expected CodexAppServerError, got \(type(of: error))")
        }
    }
}
