import Foundation
import Testing
@testable import NotchTuneApp

struct UsageReaderTests {
    private let now = Date()

    private func scan(_ scanner: UsageScanner, _ home: ScratchHome) async throws -> UsageTotals {
        try #require(await scanner.refresh(home.sources)).summary(.month).total
    }

    @Test func aGrowingLogIsReadFromWhereItStopped() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let path = ".claude/projects/p/s.jsonl"
        try home.write(path, [Lines.claude("a", at: now), Lines.claude("b", at: now)])
        let scanner = UsageScanner(cacheURL: nil)
        #expect(try await scan(scanner, home).replies == 2)
        let first = scanner.bytesRead

        // Nothing new: nothing read.
        #expect(try await scan(scanner, home).replies == 2)
        #expect(scanner.bytesRead == first)

        // Half a line waits for the rest of it.
        let line = Lines.claude("c", at: now) + "\n"
        try home.append(path, String(line.prefix(80)))
        #expect(try await scan(scanner, home).replies == 2)
        try home.append(path, String(line.dropFirst(80)))
        #expect(try await scan(scanner, home).replies == 3)
        #expect(scanner.bytesRead - first == UInt64(line.utf8.count) + 80)
    }

    /// 20 MB of logs, then a little more: the second look reads only that.
    @Test func aSecondLookAtLargeLogsReadsOnlyTheNewBytes() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let filler = String(repeating: "x", count: 6000)
        var written: UInt64 = 0
        for file in 0..<4 {
            var lines: [String] = []
            for index in 0..<400 {
                lines.append(Lines.claude("\(file)-\(index)", at: now, text: filler))
                lines.append(#"{"type":"user","message":{"role":"user","content":"\#(filler)"}}"#)
            }
            let url = try home.write(".claude/projects/p\(file)/s\(file).jsonl", lines)
            written += UInt64(try #require(url.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        }
        #expect(written > 19_000_000)

        let cache = home.url.appendingPathComponent("cache/usage.cache")
        let scanner = UsageScanner(cacheURL: cache)
        #expect(try await scan(scanner, home).replies == 1600)
        #expect(scanner.bytesRead == written)

        let added = Lines.claude("new", at: now) + "\n"
        try home.append(".claude/projects/p2/s2.jsonl", added)
        #expect(try await scan(scanner, home).replies == 1601)
        #expect(scanner.bytesRead == written + UInt64(added.utf8.count))

        // The same after the app starts again, from the saved cache.
        scanner.stop()
        scanner.settle()
        try home.append(".claude/projects/p0/s0.jsonl", Lines.claude("later", at: now) + "\n")
        let next = UsageScanner(cacheURL: cache)
        #expect(try await scan(next, home).replies == 1602)
        #expect(next.bytesRead < 2000)
        let saved = try #require(cache.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(saved < 1_500_000)
    }

    @Test func aRewrittenLogIsNotCountedTwice() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let path = ".claude/projects/p/s.jsonl"
        try home.write(path, [Lines.claude("a", at: now), Lines.claude("b", at: now)])
        let scanner = UsageScanner(cacheURL: nil)
        #expect(try await scan(scanner, home).replies == 2)
        // Replaced with other lines before the same ones, and longer.
        try home.write(path, [Lines.claude("z", at: now), Lines.claude("a", at: now), Lines.claude("b", at: now)])
        #expect(try await scan(scanner, home).replies == 3)
        // Cut short.
        try home.write(path, [Lines.claude("y", at: now)])
        #expect(try await scan(scanner, home).replies == 4)
        // The same history copied to another log.
        try home.write(".claude/projects/p/copy.jsonl", [Lines.claude("a", at: now), Lines.claude("fork", at: now)])
        #expect(try await scan(scanner, home).replies == 5)
    }

    @Test func linksOutOfAnAgentsFolderAreNotFollowed() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let files = FileManager.default
        try home.write("outside/s.jsonl", [Lines.claude("secret", at: now)])
        try home.write(".claude/projects/p/s.jsonl", [Lines.claude("own", at: now)])
        try files.createSymbolicLink(at: home.url.appendingPathComponent(".claude/projects/p/link.jsonl"),
                                     withDestinationURL: home.url.appendingPathComponent("outside/s.jsonl"))
        try files.createSymbolicLink(at: home.url.appendingPathComponent(".claude/projects/linked"),
                                     withDestinationURL: home.url.appendingPathComponent("outside"))
        // A whole standard folder that is a link.
        try files.createDirectory(at: home.url.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: home.url.appendingPathComponent(".codex/sessions"),
                                     withDestinationURL: home.url.appendingPathComponent("outside"))
        let scanner = UsageScanner(cacheURL: nil)
        #expect(try await scan(scanner, home).replies == 1)

        // A log swapped for a link after it was found.
        var cursor = UsageLogCursor(path: home.url.appendingPathComponent(".claude/projects/p/link.jsonl").path, agent: .claude)
        var reader = UsageLogReader()
        #expect(!reader.read(&cursor) { _, _, _ in Issue.record("read through a link") })
        #expect(reader.bytesRead == 0)
    }

    /// As dotfiles setups do. Not followed, but said, and only for agents
    /// whose folder is there.
    @Test func aLinkedFolderIsSaidToBeOne() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try home.write("dotfiles/claude/projects/p/s.jsonl", [Lines.claude("a", at: now)])
        try home.write("dotfiles/local/share/other/x", ["x"])
        try home.write(".codex/sessions/a.jsonl", [Lines.codexMeta("a", at: now), Lines.codexRecord("r", model: "gpt-6.2-sol", input: 5, cached: 0, output: 1, at: now)])
        for (link, folder) in [(".claude", "dotfiles/claude"), (".local", "dotfiles/local")] {
            try FileManager.default.createSymbolicLink(at: home.url.appendingPathComponent(link),
                                                       withDestinationURL: home.url.appendingPathComponent(folder))
        }
        let snapshot = try #require(await UsageScanner(cacheURL: nil).refresh(home.sources))
        #expect(snapshot.linked == [.claude])
        #expect(snapshot.unreadable.isEmpty && snapshot.agents == [.codex])
        #expect(snapshot.summary(.today).total.replies == 1)
    }

    /// A folder macOS keeps closed is no data and a hint, and reading goes on
    /// where it was once the folder opens.
    @Test func aClosedFolderIsNoDataFromThatAgent() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try home.write(".claude/projects/p/s.jsonl", [Lines.claude("a", at: now)])
        try home.write(".codex/sessions/a.jsonl", [Lines.codexMeta("a", at: now), Lines.codexRecord("r", model: "gpt-6.2-sol", input: 5, cached: 0, output: 1, at: now)])
        let folder = home.url.appendingPathComponent(".codex/sessions").path
        func set(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder) }
        let scanner = UsageScanner(cacheURL: nil)
        #expect(try #require(await scanner.refresh(home.sources)).unreadable.isEmpty)
        let read = scanner.bytesRead
        try set(0)
        defer { try? set(0o755) }
        let closed = try #require(await scanner.refresh(home.sources))
        #expect(closed.unreadable == [.codex])
        #expect(closed.agents == [.claude])
        #expect(closed.summary(.today).total.replies == 1)
        try set(0o755)
        let open = try #require(await scanner.refresh(home.sources))
        #expect(open.unreadable.isEmpty)
        #expect(open.summary(.today).total.replies == 2)
        #expect(scanner.bytesRead == read)
    }

    @Test func onlyRecentLogsInTheirOwnPlacesAreFound() throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let old = now.addingTimeInterval(-90 * 86_400)
        for path in [".claude/projects/p/new.jsonl", ".claude/projects/p/sub/agent.jsonl", ".claude/projects/p/notes.txt",
                     ".codex/sessions/2026/12/01/r.jsonl", ".codex/history.jsonl", ".codex/auth.json", ".copilot/session-state/s/events.jsonl",
                     ".copilot/session-state/s/checkout/events.jsonl", ".cursor/projects/w/agent-transcripts/a.jsonl",
                     ".cursor/projects/w/agent-transcripts/b/b.jsonl", ".cursor/projects/w/agent-transcripts/b.jsonl",
                     ".cursor/projects/w/other/c.jsonl"] {
            try home.write(path, ["{}"])
        }
        try home.write(".claude/projects/p/old.jsonl", ["{}"], modified: old)
        let roots = UsageLogRoot.all(home: home.url, claudeFolder: nil, codexHomes: [])
        let found = UsageLogReader.discover(roots, since: UsageLedger.horizon(now)).map { $0.path.dropFirst(home.url.path.count + 1) }
        #expect(Set(found.map(String.init)) == [
            ".claude/projects/p/new.jsonl", ".claude/projects/p/sub/agent.jsonl", ".codex/sessions/2026/12/01/r.jsonl",
            ".copilot/session-state/s/events.jsonl", ".cursor/projects/w/agent-transcripts/a.jsonl",
            ".cursor/projects/w/agent-transcripts/b/b.jsonl",
        ])
    }

    @Test func aLineTooLongToKeepIsPassedOver() throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let long = String(repeating: "x", count: UsageLogReader.maximumLine + 5_000_000)
        let file = try home.write("s.jsonl", ["one", long, "two"])
        var cursor = UsageLogCursor(path: file.path, agent: .claude)
        var reader = UsageLogReader()
        var lines: [Int] = []
        reader.read(&cursor) { line, _, _ in lines.append(line.count) }
        #expect(lines == [3, 3])
        #expect(cursor.offset == cursor.size)
        #expect(!cursor.discarding)
    }

    @Test func stoppingPartWayGoesOnLater() throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let line = String(repeating: "y", count: 999)
        let file = try home.write("s.jsonl", Array(repeating: line, count: 5000))
        var cursor = UsageLogCursor(path: file.path, agent: .claude)
        var reader = UsageLogReader()
        var count = 0, checks = 0
        reader.read(&cursor, shouldContinue: { checks += 1; return checks < 4 }) { _, _, _ in count += 1 }
        #expect(count > 0 && count < 5000)
        reader.read(&cursor) { _, _, _ in count += 1 }
        #expect(count == 5000)
    }

    @Test func anExtraCodexFolderAddsItsUseAndLimits() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let limits = #"{"primary":{"used_percent":61,"window_minutes":300}}"#
        func log(_ id: String, _ tokens: Int) -> [String] {
            [Lines.codexMeta(id, at: now), Lines.codexContext("gpt-6.2-sol", at: now),
             Lines.codexTotal(tokens, cached: 0, output: 1, limits: limits, at: now)]
        }
        try home.write(".codex/sessions/a.jsonl", log("a", 100))
        try home.write("work/sessions/b.jsonl", log("b", 200))
        let work = home.url.appendingPathComponent("work").path
        var sources = home.sources
        let scanner = UsageScanner(cacheURL: nil)
        #expect(try #require(await scanner.refresh(sources)).summary(.today).total.tokens.input == 100)
        sources.codexHomes = [work]
        let both = try #require(await scanner.refresh(sources))
        #expect(both.summary(.today).total.tokens.input == 300)
        #expect(both.codexLimits.keys.sorted() == [work])
        #expect(both.codexLimits[work]?.windows.first?.usedPercent == 61)
        // Taken away again, its use goes too.
        sources.codexHomes = []
        let without = try #require(await scanner.refresh(sources))
        #expect(without.summary(.today).total.tokens.input == 100)
        #expect(without.codexLimits.isEmpty)
    }

    @Test func anAgentTurnedOffIsNeitherReadNorShown() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try home.write(".claude/projects/p/s.jsonl", [Lines.claude("a", at: now)])
        try home.write(".codex/sessions/a.jsonl", [Lines.codexMeta("a", at: now), Lines.codexRecord("r", model: "gpt-6.2-sol", input: 5, cached: 0, output: 1, at: now)])
        var sources = home.sources
        sources.agents = [.codex]
        let scanner = UsageScanner(cacheURL: nil)
        let some = try #require(await scanner.refresh(sources))
        #expect(some.agents == [.codex])
        sources.agents = [.claude, .codex]
        #expect(try #require(await scanner.refresh(sources)).agents == [.claude, .codex])
        sources.agents = [.claude]
        #expect(try #require(await scanner.refresh(sources)).summary(.today).total.replies == 1)
    }

    @Test func nothingInTheAgentsFoldersChanges() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try home.write(".claude/projects/p/s.jsonl", [Lines.claude("a", at: now)])
        try home.write(".cursor/projects/w/agent-transcripts/a.jsonl", [#"{"role":"assistant","message":{}}"#])
        func listing() throws -> [String: Date] {
            var found: [String: Date] = [:]
            let all = try #require(FileManager.default.enumerator(at: home.url, includingPropertiesForKeys: [.contentModificationDateKey], options: []))
            for case let url as URL in all { found[url.path] = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            return found
        }
        let before = try listing()
        _ = await UsageScanner(cacheURL: nil).refresh(home.sources)
        #expect(try listing() == before)
    }

    @Test func stoppingEndsAReadAndForgettingStartsOver() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try home.write(".claude/projects/p/s.jsonl", [Lines.claude("a", at: now)])
        let scanner = UsageScanner(cacheURL: nil)
        #expect(try await scan(scanner, home).replies == 1)
        let once = scanner.bytesRead
        scanner.forget()
        #expect(try await scan(scanner, home).replies == 1)
        #expect(scanner.bytesRead == once * 2)
        scanner.stop()
        scanner.settle()
        #expect(scanner.bytesRead == 0)
    }
}
