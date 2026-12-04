import Foundation

public final class ClaudeTranscriptDiscovery: @unchecked Sendable {
    private struct Candidate {
        var fileURL: URL
        var modifiedAt: Date
    }

    public static var defaultRootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true)
    }

    private let rootURL: URL
    private let fileManager: FileManager
    private let maxAge: TimeInterval
    private let maxFiles: Int

    public init(
        rootURL: URL = ClaudeTranscriptDiscovery.defaultRootURL,
        fileManager: FileManager = .default,
        maxAge: TimeInterval = 86_400,
        maxFiles: Int = 40
    ) {
        self.rootURL = rootURL
        self.fileManager = fileManager
        self.maxAge = maxAge
        self.maxFiles = maxFiles
    }

    public func discoverRecentSessions(now: Date = .now) -> [AgentSession] {
        guard fileManager.fileExists(atPath: rootURL.path),
              let enumerator = fileManager.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        let cutoff = now.addingTimeInterval(-maxAge)
        var candidates: [Candidate] = []

        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl",
                  !fileURL.path.contains("/subagents/") else {
                continue
            }

            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values?.isRegularFile == true,
                  let modifiedAt = values?.contentModificationDate,
                  modifiedAt >= cutoff else {
                continue
            }

            candidates.append(Candidate(fileURL: fileURL, modifiedAt: modifiedAt))
        }

        let sortedCandidates = candidates
            .sorted { $0.modifiedAt > $1.modifiedAt }
            .prefix(maxFiles)

        return sortedCandidates.compactMap { candidate in
            parseSession(at: candidate.fileURL, fallbackUpdatedAt: candidate.modifiedAt)
        }
    }

    private func parseSession(at fileURL: URL, fallbackUpdatedAt: Date) -> AgentSession? {
        // Stream the transcript line by line: `String(contentsOf:)` on a
        // multi-hundred-MB transcript caused multi-GB startup peaks.
        guard let fileHandle = try? FileHandle(forReadingFrom: fileURL) else {
            return nil
        }
        defer { try? fileHandle.close() }

        var sessionID = fileURL.deletingPathExtension().lastPathComponent
        var cwd: String?
        var updatedAt = fallbackUpdatedAt
        var initialUserPrompt: String?
        var lastUserPrompt: String?
        var lastAssistantMessage: String?
        var model: String?
        var currentTool: String?
        var currentToolInputPreview: String?
        var pendingToolUses: [String: (name: String, preview: String?)] = [:]

        let processLine: (String) -> Void = { line in
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return
            }

            if let value = object["sessionId"] as? String, !value.isEmpty {
                sessionID = value
            }

            if let value = object["cwd"] as? String, !value.isEmpty {
                cwd = value
            }

            if let timestampText = object["timestamp"] as? String,
               let timestamp = Self.timestampFormatter.date(from: timestampText) {
                updatedAt = timestamp
            }

            let topLevelType = object["type"] as? String
            let message = object["message"] as? [String: Any]
            let role = message?["role"] as? String

            if role == "user" {
                if let prompt = self.promptText(from: message?["content"]) {
                    if initialUserPrompt == nil {
                        initialUserPrompt = prompt
                    }
                    lastUserPrompt = prompt
                }

                if let toolResultIDs = self.toolResultIDs(from: message?["content"]) {
                    for toolResultID in toolResultIDs {
                        pendingToolUses.removeValue(forKey: toolResultID)
                    }

                    if pendingToolUses.isEmpty {
                        currentTool = nil
                        currentToolInputPreview = nil
                    } else if let lastPending = pendingToolUses.values.first {
                        currentTool = lastPending.name
                        currentToolInputPreview = lastPending.preview
                    }
                }
            } else if role == "assistant" {
                if let assistantText = self.assistantText(from: message?["content"]) {
                    lastAssistantMessage = assistantText
                }

                if let value = message?["model"] as? String, !value.isEmpty {
                    model = value
                }

                if let toolUses = self.toolUses(from: message?["content"]) {
                    for toolUse in toolUses {
                        pendingToolUses[toolUse.id] = (name: toolUse.name, preview: toolUse.preview)
                    }

                    if let lastToolUse = toolUses.last {
                        currentTool = lastToolUse.name
                        currentToolInputPreview = lastToolUse.preview
                    }
                }
            } else if topLevelType == "summary",
                      let summary = object["summary"] as? String,
                      !summary.isEmpty {
                lastAssistantMessage = summary
            }
        }

        // A long session's transcript runs to hundreds of MB, and parsing
        // all of it at every launch took ~11 s of CPU and ~800 MB here. Only
        // its start (folder, first prompt) and its end (latest state) are
        // shown, so a big file is read as its head and its tail.
        let fileSize = (try? fileHandle.seekToEnd()) ?? 0
        if fileSize > Self.wholeFileReadLimit {
            try? fileHandle.seek(toOffset: 0)
            streamLines(from: fileHandle, byteLimit: Self.headBytes, dropsFirstLine: false, keepsUnfinishedLine: false, processLine)
            try? fileHandle.seek(toOffset: fileSize - Self.tailBytes)
            streamLines(from: fileHandle, byteLimit: nil, dropsFirstLine: true, keepsUnfinishedLine: true, processLine)
        } else {
            try? fileHandle.seek(toOffset: 0)
            streamLines(from: fileHandle, byteLimit: nil, dropsFirstLine: false, keepsUnfinishedLine: true, processLine)
        }

        guard let cwd else {
            return nil
        }

        let workspaceName = WorkspaceNameResolver.workspaceName(for: cwd)
        let metadata = ClaudeSessionMetadata(
            transcriptPath: fileURL.path,
            initialUserPrompt: initialUserPrompt,
            lastUserPrompt: lastUserPrompt,
            lastAssistantMessage: lastAssistantMessage,
            currentTool: currentTool,
            currentToolInputPreview: currentToolInputPreview,
            model: model
        )
        let summary = lastAssistantMessage
            ?? lastUserPrompt
            ?? "Recovered Claude session in \(workspaceName)."

        return AgentSession(
            id: sessionID,
            title: "Claude · \(workspaceName)",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .stale,
            phase: .completed,
            summary: summary,
            updatedAt: updatedAt,
            jumpTarget: JumpTarget(
                terminalApp: "Unknown",
                workspaceName: workspaceName,
                paneTitle: "Claude \(sessionID.prefix(8))",
                workingDirectory: cwd
            ),
            claudeMetadata: metadata.isEmpty ? nil : metadata
        )
    }

    private static let streamingChunkSize = 64 * 1_024

    /// One formatter for every line (it's thread-safe): making one per line
    /// cost more than parsing the line.
    nonisolated(unsafe) private static let timestampFormatter = ISO8601DateFormatter()

    /// Files up to this size are read whole; bigger ones as head + tail.
    static let wholeFileReadLimit: UInt64 = 4 * 1_024 * 1_024
    static let headBytes: UInt64 = 256 * 1_024
    static let tailBytes: UInt64 = 2 * 1_024 * 1_024

    /// Feeds each complete line from the handle's position to `body`.
    /// - byteLimit: stop after this many bytes (a line cut off there is dropped).
    /// - dropsFirstLine: skip up to the first newline, for a read that
    ///   starts mid-line.
    /// - keepsUnfinishedLine: hand over a last line that has no newline
    ///   (Claude killed mid-write) instead of dropping it.
    private func streamLines(
        from fileHandle: FileHandle,
        byteLimit: UInt64?,
        dropsFirstLine: Bool,
        keepsUnfinishedLine: Bool,
        _ body: (String) -> Void
    ) {
        var buffer = Data()
        var bytesRead: UInt64 = 0
        var skipping = dropsFirstLine
        while byteLimit.map({ bytesRead < $0 }) ?? true {
            let want = byteLimit.map { Int(min(UInt64(Self.streamingChunkSize), $0 - bytesRead)) } ?? Self.streamingChunkSize
            guard let chunk = try? fileHandle.read(upToCount: want), !chunk.isEmpty else { break }
            bytesRead += UInt64(chunk.count)
            // Each line's JSON objects are autoreleased, and off the main
            // thread nothing drained them until the scan ended. Drain per chunk.
            autoreleasepool {
                buffer.append(chunk)
                if skipping {
                    guard let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) else {
                        buffer.removeAll(keepingCapacity: true)
                        return
                    }
                    buffer.removeSubrange(...newline)
                    skipping = false
                }
                for line in extractCompleteLines(from: &buffer) {
                    body(line)
                }
            }
        }
        if keepsUnfinishedLine, !skipping, !buffer.isEmpty {
            let trailing = String(decoding: buffer, as: UTF8.self)
            if !trailing.isEmpty {
                body(trailing)
            }
        }
    }

    private func extractCompleteLines(from buffer: inout Data) -> [String] {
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

    private func promptText(from content: Any?) -> String? {
        if let text = content as? String {
            return normalizedText(text)
        }

        guard let blocks = content as? [[String: Any]] else {
            return nil
        }

        for block in blocks {
            if block["type"] as? String == "text",
               let text = block["text"] as? String,
               let normalized = normalizedText(text) {
                return normalized
            }
        }

        return nil
    }

    private func assistantText(from content: Any?) -> String? {
        guard let blocks = content as? [[String: Any]] else {
            return nil
        }

        for block in blocks {
            if block["type"] as? String == "text",
               let text = block["text"] as? String,
               let normalized = normalizedText(text) {
                return normalized
            }
        }

        return nil
    }

    private func toolResultIDs(from content: Any?) -> [String]? {
        guard let blocks = content as? [[String: Any]] else {
            return nil
        }

        let ids = blocks.compactMap { block -> String? in
            guard block["type"] as? String == "tool_result" else {
                return nil
            }

            return block["tool_use_id"] as? String
        }

        return ids.isEmpty ? nil : ids
    }

    private func toolUses(from content: Any?) -> [(id: String, name: String, preview: String?)]? {
        guard let blocks = content as? [[String: Any]] else {
            return nil
        }

        let uses = blocks.compactMap { block -> (id: String, name: String, preview: String?)? in
            guard block["type"] as? String == "tool_use",
                  let name = block["name"] as? String,
                  let id = block["id"] as? String else {
                return nil
            }

            let inputPreview: String?
            if let input = block["input"] {
                inputPreview = previewText(for: input)
            } else {
                inputPreview = nil
            }

            return (id: id, name: name, preview: inputPreview)
        }

        return uses.isEmpty ? nil : uses
    }

    private func previewText(for value: Any) -> String? {
        if let text = value as? String {
            return normalizedText(text)
        }

        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }

        return normalizedText(text)
    }

    private func normalizedText(_ value: String) -> String? {
        let collapsed = value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")

        guard !collapsed.isEmpty else {
            return nil
        }

        guard collapsed.count > 140 else {
            return collapsed
        }

        let endIndex = collapsed.index(collapsed.startIndex, offsetBy: 139)
        return "\(collapsed[..<endIndex])…"
    }
}
