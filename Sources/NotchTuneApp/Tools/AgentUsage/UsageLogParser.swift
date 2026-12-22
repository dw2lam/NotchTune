// Ported from Vorssaint (Services/AgentUsage/AgentLogParser.swift, Harness/ClaudeReader.swift, CodexReader.swift,
// CopilotReader.swift, CursorReader.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Darwin
import Foundation

/// One model reply, or a session's checkpoint standing for several.
struct UsageEntry: Equatable, Sendable {
    /// The same reply across streamed lines, copied history and rewrites.
    let key: UInt64
    let agent: UsageAgent
    var date: Date
    var model: String
    var project: String
    var replies = 1
    var billable: UsageBillable
    /// Dollars the agent recorded itself, used when the list has no price.
    var reportedCost: Double?
    /// The log gave no counts for this reply.
    var isUnmetered = false
}

/// What one log line says, reduced to the few facts the card keeps: counts,
/// model names, times and folder names. Prompts, replies and tool output are
/// never decoded.
enum UsageLogEvent: Equatable, Sendable {
    case reply(UsageEntry)
    /// A later line named the model of a reply already counted.
    case model(key: UInt64, name: String)
    case codexLimits(UsageCodexReading)
}

/// A Codex allowance as its log records it.
struct UsageCodexReading: Equatable, Codable, Sendable {
    struct Window: Equatable, Codable, Sendable {
        var minutes: Int?
        var usedPercent: Double
        var resetsAt: Date?
    }

    var windows: [Window]
    var observedAt: Date
    var plan: String?
}

/// What a log's earlier lines said that its later ones need.
struct UsageLogState: Equatable, Codable, Sendable {
    var session = ""
    var project = ""
    var model = ""

    // Codex. Newer logs write one usage record per response; older ones only
    // carry running totals, the fallback until a record appears.
    var sawUsageRecords = false
    var lastTotal: UsageTokens?
    var tier: UsageServiceTier?
    /// The first metadata line describes the log's own thread; a later one
    /// is history copied from the thread it came from.
    var headerRead = false
    var totalsSession = ""

    // Copilot. Shutdown counters are cumulative for the life of a session.
    var totals: [String: UsageTokens] = [:]
    /// Replies counted, by model; the empty key holds ones without a model.
    var counted: [String: Int] = [:]
    var reported: [String: Int] = [:]
    var calls: [UInt64: String] = [:]

    // Cursor.
    var replies = 0
    var promptDate: Date?
}

enum UsageLogParser {
    /// Structural keys are written without spaces and never appear unescaped
    /// inside a string value, so a byte match is a safe first filter.
    static func contains(_ line: UnsafeRawBufferPointer, _ needle: StaticString) -> Bool {
        guard let base = line.baseAddress, line.count >= needle.utf8CodeUnitCount else { return false }
        return memmem(base, line.count, needle.utf8Start, needle.utf8CodeUnitCount) != nil
    }

    /// `modified` dates a line that carries no time of its own.
    static func parse(_ line: UnsafeRawBufferPointer, agent: UsageAgent, state: inout UsageLogState,
                      modified: Date) -> [UsageLogEvent] {
        guard let base = line.baseAddress, !line.isEmpty else { return [] }
        let isWanted: Bool
        switch agent {
        case .claude: isWanted = contains(line, #""usage":"#) && contains(line, #""type":"assistant""#)
        case .codex: isWanted = wantsCodex(line)
        case .copilot: isWanted = wantsCopilot(line)
        case .cursor: isWanted = contains(line, #""role":"#)
        case .gemini, .opencode: isWanted = false
        }
        guard isWanted else { return [] }
        // The bytes stay put for this call; nothing keeps the object after it.
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: line.count, deallocator: .none)
        guard let json = UsageLogObject(data) else { return [] }
        switch agent {
        case .claude: return claude(json, state: &state, modified: modified)
        case .codex: return codex(json, state: &state, modified: modified)
        case .copilot: return copilot(json, state: &state, modified: modified)
        case .cursor: return cursor(json, state: &state, modified: modified)
        case .gemini, .opencode: return []
        }
    }

    // MARK: Claude Code

    private static func claude(_ json: UsageLogObject, state: inout UsageLogState, modified: Date) -> [UsageLogEvent] {
        guard json.string("type") == "assistant", let message = json.object("message") else { return [] }
        if let session = json.string("sessionId") { state.session = session }
        // Where the session started, not where a `cd` took it since.
        if state.project.isEmpty, let folder = json.string("cwd") { state.project = projectName(folder) }
        // An error written in place of a reply names its model "<synthetic>".
        guard let usage = message.object("usage"), let model = message.string("model"), !model.hasPrefix("<") else { return [] }
        let date = json.date("timestamp") ?? modified
        var billable = UsageBillable()
        billable.tokens = UsageTokens(
            input: usage.int("input_tokens"), cacheWrite: usage.int("cache_creation_input_tokens"),
            cacheRead: usage.int("cache_read_input_tokens"), output: usage.int("output_tokens"),
            reasoning: usage.object("output_tokens_details")?.int("thinking_tokens") ?? 0
        )
        billable.longCacheWrite = usage.object("cache_creation")?.int("ephemeral_1h_input_tokens") ?? 0
        billable.tier = usage.string("speed") == "fast" ? .fast : .standard
        billable.domestic = usage.string("inference_geo") == "us"
        billable.webSearches = usage.object("server_tool_use")?.int("web_search_requests") ?? 0
        let id = message.string("id") ?? "", request = json.string("requestId") ?? ""
        let key = id.isEmpty && request.isEmpty
            ? "claude:\(state.session):\(date.timeIntervalSince1970)" : "claude:\(id):\(request)"
        return [.reply(UsageEntry(key: UsageHash.of(key), agent: .claude, date: date, model: model,
                                  project: state.project, billable: billable))]
    }

    // MARK: Codex

    /// A rollout line writes its own type before its payload, and an event's
    /// payload opens with the event's type, so the search stops near the
    /// start instead of crossing tool output that can run to megabytes.
    private static func wantsCodex(_ line: UnsafeRawBufferPointer) -> Bool {
        guard let kind = firstType(line, from: 0) else { return false }
        switch kind.name {
        case "token_usage_record", "turn_context", "session_meta": return true
        case "event_msg":
            let event = firstType(line, from: kind.end)?.name
            return event == "token_count" || event == "thread_settings_applied"
        default: return false
        }
    }

    private static func firstType(_ line: UnsafeRawBufferPointer, from start: Int) -> (name: String, end: Int)? {
        let key: StaticString = #""type":""#
        guard let base = line.baseAddress, start < line.count,
              let found = memmem(base + start, line.count - start, key.utf8Start, key.utf8CodeUnitCount) else { return nil }
        let value = base.distance(to: UnsafeRawPointer(found)) + key.utf8CodeUnitCount
        let limit = min(line.count, value + 64)
        guard value < limit, let quote = memchr(base + value, 0x22, limit - value) else { return nil }
        let end = base.distance(to: UnsafeRawPointer(quote))
        return (String(decoding: UnsafeRawBufferPointer(rebasing: line[value..<end]), as: UTF8.self), end + 1)
    }

    private static func codex(_ json: UsageLogObject, state: inout UsageLogState, modified: Date) -> [UsageLogEvent] {
        guard let payload = json.object("payload") else { return [] }
        let eventDate = json.date("timestamp")
        let date = eventDate ?? modified
        func reply(_ tokens: UsageTokens, key: String, tier: String?, model: String? = nil) -> UsageLogEvent {
            let billable = UsageBillable(tokens: tokens, tier: tier.map(UsageServiceTier.init(codex:)) ?? state.tier ?? .standard)
            return .reply(UsageEntry(key: UsageHash.of(key), agent: .codex, date: date, model: model ?? state.model,
                                     project: state.project, billable: billable))
        }
        switch json.string("type") {
        case "session_meta":
            let id = payload.string("id") ?? ""
            if !id.isEmpty { state.totalsSession = id }
            guard !state.headerRead else { return [] }
            state.headerRead = true
            if !id.isEmpty { state.session = id }
            if let folder = payload.string("cwd") { state.project = projectName(folder) }
            return []
        case "turn_context":
            if let model = payload.string("model") { state.model = model }
            if state.project.isEmpty, let folder = payload.string("cwd") { state.project = projectName(folder) }
            if let tier = payload.string("service_tier") { state.tier = UsageServiceTier(codex: tier) }
            return []
        case "token_usage_record":
            guard let usage = payload.object("usage") else { return [] }
            state.sawUsageRecords = true
            if state.session.isEmpty, let session = payload.string("session_id") { state.session = session }
            let key = payload.string("response_id").map { "codex:\($0)" }
                ?? "codex:\(state.session):\(date.timeIntervalSince1970)"
            return [reply(codexTokens(usage), key: key, tier: payload.string("service_tier"), model: payload.string("model"))]
        case "event_msg":
            if payload.string("type") == "thread_settings_applied" {
                if let tier = payload.object("thread_settings")?.string("service_tier") { state.tier = UsageServiceTier(codex: tier) }
                return []
            }
            guard payload.string("type") == "token_count" else { return [] }
            var events: [UsageLogEvent] = []
            if let limits = payload.object("rate_limits"), let reading = codexLimits(limits, observed: date) {
                events.append(.codexLimits(reading))
            }
            // Running totals repeat when only the limits changed; a response
            // is whatever the total grew by since the previous reading.
            if !state.sawUsageRecords, let info = payload.object("info"), let usage = info.object("total_token_usage") {
                let total = codexTokens(usage)
                if total != state.lastTotal, total.total > (state.lastTotal?.total ?? 0) {
                    let grown = info.object("last_token_usage").map(codexTokens)
                        ?? total.growth(since: state.lastTotal ?? UsageTokens())
                    events.append(reply(grown, key: "codex:\(state.totalsSession):total:\(total.total)",
                                        tier: payload.string("service_tier")))
                }
                state.lastTotal = total
            }
            return events
        default:
            return []
        }
    }

    /// Input counts include what came from the cache.
    private static func codexTokens(_ usage: UsageLogObject) -> UsageTokens {
        let input = usage.int("input_tokens")
        let cached = min(input, usage.int("cached_input_tokens"))
        let written = min(input - cached, usage.int("cache_write_input_tokens"))
        return UsageTokens(input: input - cached - written, cacheWrite: written, cacheRead: cached,
                           output: usage.int("output_tokens"), reasoning: usage.int("reasoning_output_tokens"))
    }

    /// Codex logs a reading for each allowance: the main one under "codex",
    /// which older logs leave unnamed, and one per model that has its own.
    /// Only the main one is kept, so a model's windows never replace it.
    private static func codexLimits(_ limits: UsageLogObject, observed: Date) -> UsageCodexReading? {
        let id = limits.string("limit_id")?.lowercased() ?? "codex"
        guard id == "codex" else { return nil }
        let windows = ["primary", "secondary"].compactMap { slot -> UsageCodexReading.Window? in
            guard let window = limits.object(slot), let used = window.number("used_percent") else { return nil }
            var resets = window.date("resets_at")
            if resets == nil, let delay = window.number("resets_in_seconds") {
                resets = observed.addingTimeInterval(max(0, delay))
            }
            return .init(minutes: window.has("window_minutes") ? window.int("window_minutes") : nil,
                         usedPercent: min(100, max(0, used)), resetsAt: resets)
        }
        guard !windows.isEmpty else { return nil }
        return UsageCodexReading(windows: windows.sorted { ($0.minutes ?? .max) < ($1.minutes ?? .max) },
                                 observedAt: observed, plan: limits.string("plan_type"))
    }

    // MARK: GitHub Copilot

    private static let copilotEvents: Set<String> = [
        "assistant.message", "session.start", "session.context_changed", "session.model_change", "session.shutdown",
    ]

    private static func wantsCopilot(_ line: UnsafeRawBufferPointer) -> Bool {
        contains(line, "assistant.message") || contains(line, "session.")
    }

    /// Copilot CLI and the Copilot app share an append-only event log. Only
    /// session context and cumulative model counters are used.
    private static func copilot(_ json: UsageLogObject, state: inout UsageLogState, modified: Date) -> [UsageLogEvent] {
        guard let type = json.string("type"), copilotEvents.contains(type), let data = json.object("data") else { return [] }
        let agent = json.string("agentId")
        // Subagents share the log. Their replies count, but their lifecycle
        // and model changes never change the main task's.
        guard agent == nil || type == "assistant.message" else { return [] }
        let date = json.date("timestamp") ?? modified
        func folder(_ object: UsageLogObject) {
            if let path = ["gitRoot", "cwd", "repository"].lazy.compactMap({ object.string($0) }).first {
                state.project = projectName(path)
            }
        }
        switch type {
        case "session.start":
            if let session = data.string("sessionId") { state.session = session }
            if let model = data.string("selectedModel") { state.model = model }
            if let context = data.object("context") { folder(context) }
            return []
        case "session.context_changed":
            folder(data)
            return []
        case "session.model_change":
            if let model = data.string("newModel") { state.model = model }
            return []
        case "assistant.message":
            // A subagent can use another model; missing metadata is unknown,
            // not evidence that it used the main one.
            let model = data.string("model") ?? (agent == nil ? state.model : "")
            if agent == nil { state.model = model }
            return copilotReply(data, line: json, agent: agent, model: model, date: date, state: &state)
        case "session.shutdown":
            return copilotTotals(data.object("modelMetrics"), event: json.string("id"), date: date, state: &state)
        default:
            return []
        }
    }

    private static func copilotReply(_ data: UsageLogObject, line: UsageLogObject, agent: String?, model: String,
                                     date: Date, state: inout UsageLogState) -> [UsageLogEvent] {
        // Each API call can write several messages. Older logs have no call
        // id, so they fall back to the message's.
        let call = data.string("apiCallId").map { "api:\($0)" }
            ?? "message:\(data.string("messageId") ?? line.string("id") ?? String(date.timeIntervalSince1970))"
        let key = UsageHash.of("copilot:\(state.session):\(agent.map { "agent:\($0)" } ?? "root"):\(call)")
        if let previous = state.calls[key] {
            guard previous.isEmpty, !model.isEmpty else { return [] }
            state.calls[key] = model
            state.counted["", default: 0] -= 1
            state.counted[model, default: 0] += 1
            return [.model(key: key, name: model)]
        }
        state.calls[key] = model
        state.counted[model, default: 0] += 1
        // Counts arrive with the session's totals, when it ends.
        return [.reply(UsageEntry(key: key, agent: .copilot, date: date, model: model, project: state.project,
                                  billable: UsageBillable(isAggregate: true)))]
    }

    private static func copilotTotals(_ metrics: UsageLogObject?, event: String?, date: Date,
                                      state: inout UsageLogState) -> [UsageLogEvent] {
        guard let metrics else { return [] }
        var growth: [String: UsageTokens] = [:]
        for model in metrics.keys {
            guard let metric = metrics.object(model) else { continue }
            let total = copilotTokens(metric)
            let previous = state.totals[model]
            growth[model] = previous.map { total.total >= $0.total ? total.growth(since: $0) : total } ?? total
            state.totals[model] = total
            let reported = metric.object("requests")?.int("count") ?? 0
            state.reported[model] = max(state.reported[model, default: 0], reported, total.total > 0 ? 1 : 0)
        }
        // Replies the log reports but never wrote out. Ones without a model
        // can cover any model's shortfall, but only once across the session.
        let unknown = state.counted["", default: 0]
        let short = state.reported.mapValues { $0 }.reduce(into: [String: Int]()) { result, item in
            result[item.key] = max(0, item.value - state.counted[item.key, default: 0])
        }
        var missing = max(0, short.values.reduce(0, +) - unknown)
        var replies: [String: Int] = [:]
        for (model, count) in short.sorted(by: { $0.key < $1.key }) {
            let certain = min(missing, max(0, count - unknown))
            replies[model] = certain
            missing -= certain
        }
        if missing > 0 { replies["", default: 0] += missing }
        return Set(growth.keys).union(replies.keys).sorted().compactMap { model in
            let tokens = growth[model] ?? UsageTokens()
            let count = replies[model, default: 0]
            state.counted[model, default: 0] += count
            guard tokens.total > 0 || count > 0 else { return nil }
            let checkpoint = event ?? String(date.timeIntervalSince1970)
            return .reply(UsageEntry(
                key: UsageHash.of("copilot:\(state.session):\(checkpoint):\(model)"), agent: .copilot, date: date,
                model: model, project: state.project, replies: count,
                billable: UsageBillable(tokens: tokens, isAggregate: true)
            ))
        }
    }

    private static func copilotTokens(_ metric: UsageLogObject) -> UsageTokens {
        let details = metric.object("tokenDetails"), usage = metric.object("usage")
        func count(_ detail: String, _ fallback: String) -> Int {
            details?.object(detail)?.int("tokenCount") ?? usage?.int(fallback) ?? 0
        }
        return UsageTokens(input: count("input", "inputTokens"), cacheWrite: count("cache_write", "cacheWriteTokens"),
                           cacheRead: count("cache_read", "cacheReadTokens"), output: count("output", "outputTokens"),
                           reasoning: usage?.int("reasoningTokens") ?? 0)
    }

    // MARK: Cursor

    /// Cursor's transcripts always hold the conversation; only some replies
    /// also say what they used. The rest count as replies without tokens.
    private static func cursor(_ json: UsageLogObject, state: inout UsageLogState, modified: Date) -> [UsageLogEvent] {
        switch json.string("role") {
        case "user":
            state.promptDate = promptDate(json) ?? state.promptDate
            return []
        case "assistant":
            let message = json.object("message")
            let usage = message?.object("usage")
            state.replies += 1
            let id = usage?.string("message_id", maxBytes: 256) ?? message?.string("id", maxBytes: 256)
            // A reply without a time of its own belongs to the prompt it answers.
            let own = json.string("timestamp", maxBytes: 64).flatMap(UsageTimestamp.parseCursor)
                ?? json.number("timestamp").flatMap(UsageTimestamp.unix)
            let model = [message?.string("model", maxBytes: 256), message?.object("modelInfo")?.string("modelId", maxBytes: 256)]
                .compactMap { $0 }.first { !$0.hasPrefix("<") } ?? ""
            var tokens = UsageTokens()
            if let usage {
                let output = usage.int("output_tokens")
                tokens = UsageTokens(input: usage.int("input_tokens"), cacheWrite: usage.int("cache_creation_input_tokens"),
                                     cacheRead: usage.int("cache_read_input_tokens"), output: output,
                                     reasoning: min(output, usage.object("output_tokens_details")?.int("thinking_tokens") ?? 0))
            }
            return [.reply(UsageEntry(
                key: UsageHash.of("cursor:\(state.session):\(id ?? "#\(state.replies)")"), agent: .cursor,
                date: own ?? state.promptDate ?? modified, model: model, project: state.project,
                billable: UsageBillable(tokens: tokens), isUnmetered: tokens.total == 0
            ))]
        default:
            return []
        }
    }

    /// Cursor opens a prompt's first text block with its time. A tag quoted
    /// later in the text doesn't describe the prompt.
    private static func promptDate(_ json: UsageLogObject) -> Date? {
        guard let first = json.object("message")?.firstObject(inArray: "content"), first.string("type") == "text",
              let prefix = first.stringPrefix("text", maxBytes: 160) else { return nil }
        let text = String(decoding: prefix, as: UTF8.self)
        guard text.hasPrefix("<timestamp>"), let end = text.dropFirst(11).firstIndex(of: "<") else { return nil }
        return UsageTimestamp.parseCursor(String(text[text.index(text.startIndex, offsetBy: 11)..<end]))
    }

    /// The workspace Cursor encodes in `~/.cursor/projects/<slug>/…`, where
    /// both slashes and hyphens became hyphens. The home folder's part is
    /// known; the rest is kept as written unless a real folder matches it.
    static func cursorProject(slug: String, home: String, exists: (String) -> Bool = Self.isFolder) -> String {
        let encodedHome = home.split(separator: "/").joined(separator: "-")
        if slug == encodedHome { return projectName(home, home: home) }
        guard !encodedHome.isEmpty, slug.hasPrefix(encodedHome + "-") else { return slug }
        let rest = String(slug.dropFirst(encodedHome.count + 1))
        // Folders macOS guards with a prompt are never looked into.
        for guarded in ["Documents", "Desktop", "Downloads", "Library", "Music", "Movies", "Pictures"] {
            if rest == guarded { return guarded }
            if rest.hasPrefix(guarded + "-") { return String(rest.dropFirst(guarded.count + 1)) }
        }
        var budget = 200
        let path = resolve(base: home, tokens: rest.split(separator: "-", omittingEmptySubsequences: false).map(String.init)[...],
                           budget: &budget, exists: exists)
        return path.map { projectName($0, home: home) } ?? rest
    }

    /// Longest folder names first, giving up after `budget` lookups.
    private static func resolve(base: String, tokens: ArraySlice<String>, budget: inout Int,
                                exists: (String) -> Bool) -> String? {
        guard !tokens.isEmpty else { return base }
        for length in (1...tokens.count).reversed() {
            let name = tokens.prefix(length).joined(separator: "-")
            guard !name.isEmpty, name != ".", name != ".." else { continue }
            guard budget > 0 else { return nil }
            budget -= 1
            let next = base + "/" + name
            if exists(next), let found = resolve(base: next, tokens: tokens.dropFirst(length), budget: &budget, exists: exists) {
                return found
            }
        }
        return nil
    }

    static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    // MARK: Projects

    /// The folder an agent ran in names the project. A worktree kept inside
    /// the repository still belongs to that repository.
    static func projectName(_ path: String, home: String = NSHomeDirectory()) -> String {
        var path = path
        for marker in ["/.claude/worktrees/", "/.worktrees/"] {
            if let range = path.range(of: marker) { path = String(path[..<range.lowerBound]) }
        }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if path == home { return "Home folder" }
        let name = (path as NSString).lastPathComponent
        return String(decoding: name.utf8, as: UTF8.self)
    }
}
