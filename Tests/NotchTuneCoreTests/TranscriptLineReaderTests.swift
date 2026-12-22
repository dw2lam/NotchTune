import Foundation
import Testing
@testable import NotchTuneCore

/// Agents' logs grow without limit (one Codex session's reached 1.4 GB), so
/// what's read of them must not.
struct TranscriptLineReaderTests {
    private func withFile(_ text: String, _ body: (FileHandle) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lines-\(UUID().uuidString).jsonl")
        try Data(text.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try body(handle)
    }

    private func headAndTail(_ handle: FileHandle, whole: UInt64, head: UInt64, tail: UInt64) -> [String] {
        var lines: [String] = []
        TranscriptLineReader.forEachLine(inHeadAndTailOf: handle, wholeFileLimit: whole, head: head, tail: tail) { lines.append($0) }
        return lines
    }

    @Test
    func aSmallFileIsReadWhole() throws {
        try withFile("one\n\ntwo\nthree") { handle in
            #expect(headAndTail(handle, whole: 100, head: 4, tail: 4) == ["one", "two", "three"])
            // Reading again starts over.
            #expect(headAndTail(handle, whole: 100, head: 4, tail: 4).count == 3)
        }
        try withFile("") { #expect(headAndTail($0, whole: 100, head: 4, tail: 4).isEmpty) }
    }

    @Test
    func aBigFileGivesOnlyWholeLinesFromItsEnds() throws {
        let lines = (0..<1_000).map { String(format: "line-%04d", $0) }  // 10 bytes with the newline
        try withFile(lines.joined(separator: "\n") + "\n") { handle in
            let read = headAndTail(handle, whole: 1_000, head: 35, tail: 25)
            #expect(read == ["line-0000", "line-0001", "line-0002", "line-0998", "line-0999"])
        }
    }

    /// Head and tail that would meet are one read, so no line comes twice.
    @Test
    func overlappingEndsReadEachLineOnce() throws {
        let lines = (0..<100).map { String(format: "line-%04d", $0) }
        try withFile(lines.joined(separator: "\n") + "\n") { handle in
            #expect(headAndTail(handle, whole: 10, head: 600, tail: 600) == lines)
        }
    }

    @Test
    func theEndIsReadFromItsFirstWholeLine() throws {
        try withFile("aaaa\nbbbb\ncccc\ndd") { handle in
            var lines: [String] = []
            #expect(!TranscriptLineReader.forEachLine(inLast: 9, of: handle) { lines.append($0) })
            #expect(lines == ["cccc", "dd"], "bbbb was cut, so it's skipped")
            lines = []
            #expect(TranscriptLineReader.forEachLine(inLast: 500, of: handle) { lines.append($0) })
            #expect(lines == ["aaaa", "bbbb", "cccc", "dd"])
        }
    }

    /// Told once, between the two ends, and only when something was skipped.
    @Test
    func aSkippedMiddleIsAnnounced() throws {
        func read(_ handle: FileHandle, whole: UInt64) -> [String] {
            var lines: [String] = []
            TranscriptLineReader.forEachLine(
                inHeadAndTailOf: handle, wholeFileLimit: whole, head: 5, tail: 5, onGap: { lines.append("gap") }
            ) { lines.append($0) }
            return lines
        }
        try withFile("aaaa\nbbbb\ncccc\ndddd\n") { handle in
            #expect(read(handle, whole: 10) == ["aaaa", "gap"], "the end holds no whole line")
            #expect(read(handle, whole: 100) == ["aaaa", "bbbb", "cccc", "dddd"])
        }
    }

    /// Lines longer than a chunk come through whole, wherever they fall.
    @Test
    func longLinesSurviveChunkEdges() throws {
        let long = String(repeating: "é", count: TranscriptLineReader.chunkSize)  // two bytes each
        try withFile("a\n\(long)\nb\n") { handle in
            #expect(headAndTail(handle, whole: 1 << 20, head: 1, tail: 1) == ["a", long, "b"])
            var lines: [String] = []
            TranscriptLineReader.forEachLine(inLast: UInt64(TranscriptLineReader.chunkSize), of: handle) { lines.append($0) }
            #expect(lines == ["b"])
        }
    }
}
