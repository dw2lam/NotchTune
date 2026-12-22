import Foundation

/// Reads an agent's JSONL log a line at a time, in small chunks.
///
/// These logs grow with the session: one long Codex session's reached 1.4 GB.
/// Anything that reads one repeatedly must read a bounded part of it, so a
/// reader says how much it wants (`forEachLine(inHeadAndTailOf:…)`,
/// `forEachLine(inLast:…)`) and never loads the file.
enum TranscriptLineReader {
    static let chunkSize = 64 * 1_024

    /// The whole of a file up to `wholeFileLimit`; of a bigger one, its first
    /// `head` bytes and its last `tail` bytes. The start has the folder and
    /// first prompt, the end the latest state; the middle isn't shown, and
    /// `onGap` is called where it was left out.
    static func forEachLine(
        inHeadAndTailOf fileHandle: FileHandle,
        wholeFileLimit: UInt64,
        head: UInt64,
        tail: UInt64,
        onGap: () -> Void = {},
        _ body: (String) -> Void
    ) {
        let fileSize = (try? fileHandle.seekToEnd()) ?? 0
        try? fileHandle.seek(toOffset: 0)
        guard fileSize > max(wholeFileLimit, head + tail) else {
            stream(fileHandle, byteLimit: nil, dropsFirstLine: false, keepsUnfinishedLine: true, body)
            return
        }
        stream(fileHandle, byteLimit: head, dropsFirstLine: false, keepsUnfinishedLine: false, body)
        onGap()
        try? fileHandle.seek(toOffset: fileSize - tail)
        stream(fileHandle, byteLimit: nil, dropsFirstLine: true, keepsUnfinishedLine: true, body)
    }

    /// The lines in the last `byteCount` bytes. Returns true if that was the
    /// whole file.
    @discardableResult
    static func forEachLine(
        inLast byteCount: UInt64, of fileHandle: FileHandle, _ body: (String) -> Void
    ) -> Bool {
        let fileSize = (try? fileHandle.seekToEnd()) ?? 0
        let isWhole = fileSize <= byteCount
        try? fileHandle.seek(toOffset: isWhole ? 0 : fileSize - byteCount)
        stream(fileHandle, byteLimit: nil, dropsFirstLine: !isWhole, keepsUnfinishedLine: true, body)
        return isWhole
    }

    /// Feeds each complete line from the handle's position to `body`.
    /// - byteLimit: stop after this many bytes (a line cut off there is dropped).
    /// - dropsFirstLine: skip up to the first newline, for a read that
    ///   starts mid-line.
    /// - keepsUnfinishedLine: hand over a last line that has no newline
    ///   (the agent was killed mid-write) instead of dropping it.
    private static func stream(
        _ fileHandle: FileHandle,
        byteLimit: UInt64?,
        dropsFirstLine: Bool,
        keepsUnfinishedLine: Bool,
        _ body: (String) -> Void
    ) {
        let newline = UInt8(ascii: "\n")
        var buffer = Data()
        var bytesRead: UInt64 = 0
        var skipping = dropsFirstLine
        while byteLimit.map({ bytesRead < $0 }) ?? true {
            // The chunk and each line's JSON objects are autoreleased, and
            // off the main thread nothing drains them until the scan ends.
            let reachedEnd = autoreleasepool { () -> Bool in
                let want = byteLimit.map { Int(min(UInt64(chunkSize), $0 - bytesRead)) } ?? chunkSize
                guard let chunk = try? fileHandle.read(upToCount: want), !chunk.isEmpty else { return true }
                bytesRead += UInt64(chunk.count)
                // Only the new bytes can hold a newline: searching the rest
                // again would make one very long line cost its length squared.
                let hasNewline = chunk.contains(newline)
                if skipping {
                    guard let first = chunk.firstIndex(of: newline) else { return false }
                    buffer.append(chunk[chunk.index(after: first)...])
                    skipping = false
                } else {
                    buffer.append(chunk)
                }
                if hasNewline { completeLines(from: &buffer).forEach(body) }
                return false
            }
            if reachedEnd { break }
        }
        if keepsUnfinishedLine, !skipping, !buffer.isEmpty {
            autoreleasepool { body(String(decoding: buffer, as: UTF8.self)) }
        }
    }

    private static func completeLines(from buffer: inout Data) -> [String] {
        // Find every line first and trim the buffer once: trimming after
        // each line copied the rest of the buffer every time.
        var lines: [String] = []
        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: UInt8(ascii: "\n")) {
            if newline > start {
                lines.append(String(decoding: buffer[start..<newline], as: UTF8.self))
            }
            start = buffer.index(after: newline)
        }
        if start > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<start)
        }
        return lines
    }
}
