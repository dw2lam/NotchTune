// Ported from Vorssaint (Services/AgentUsage/AgentUsageStore.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation
import os

/// Follows the agents' logs off the main thread, one read at a time. A
/// first look covers a month of logs, newest first; after that only what
/// was added is read.
final class UsageScanner: @unchecked Sendable {
    struct Sources: Equatable, Sendable {
        var home: URL
        var claudeFolder: URL?
        var codexHomes: [String] = []
        var agents = Set(UsageAgent.allCases.filter(\.hasLogs))
    }

    struct Progress: Sendable {
        /// 0…1 of the bytes there were to read.
        let fraction: Double
        /// What has been counted so far, now and then.
        let snapshot: UsageSnapshot?
    }

    private struct Control {
        var generation = 0
        var isStopped = false
    }

    private let queue = DispatchQueue(label: "app.notchtune.agent-usage", qos: .utility, autoreleaseFrequency: .workItem)
    private let control = OSAllocatedUnfairLock(initialState: Control())
    private let cacheURL: URL?
    private let saveInterval: TimeInterval

    // Only touched on `queue`.
    private var cache: UsageCache?
    private var reader = UsageLogReader()
    private var isDirty = false
    private var lastSave = Date.distantPast

    /// Log bytes read since the scanner was made, for tests.
    var bytesRead: UInt64 { queue.sync { reader.bytesRead } }

    init(cacheURL: URL?, saveInterval: TimeInterval = 600) {
        self.cacheURL = cacheURL
        self.saveInterval = saveInterval
    }

    /// Reads what is new and returns the totals; nil when stopped meanwhile.
    func refresh(_ sources: Sources, now: Date = Date(),
                 progress: @escaping @Sendable (Progress) -> Void = { _ in }) async -> UsageSnapshot? {
        let generation = control.withLock { control -> Int in
            control.isStopped = false
            return control.generation
        }
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.scan(sources, now: now, generation: generation, progress: progress))
            }
        }
    }

    /// Ends any reading, keeps what it found and frees the memory.
    func stop() {
        control.withLock { $0.generation += 1; $0.isStopped = true }
        queue.async {
            self.save(force: true)
            // Started again meanwhile: keep going with what is loaded.
            guard self.control.withLock({ $0.isStopped }) else { return }
            self.cache = nil
            self.reader = UsageLogReader()
        }
    }

    /// Forgets everything counted, so the next refresh reads the logs again.
    func forget() {
        control.withLock { $0.generation += 1 }
        queue.async {
            self.cache = UsageCache()
            self.isDirty = true
        }
    }

    /// Waits for work already queued, for tests.
    func settle() { queue.sync {} }

    // MARK: On the queue

    private func isCurrent(_ generation: Int) -> Bool { control.withLock { $0.generation == generation } }

    private func scan(_ sources: Sources, now: Date, generation: Int, progress: (Progress) -> Void) -> UsageSnapshot? {
        guard isCurrent(generation) else { return nil }
        if cache == nil { cache = cacheURL.flatMap(UsageCache.load) ?? UsageCache() }
        guard var cache else { return nil }
        // Hold the only copy while it changes, so nothing is duplicated.
        self.cache = nil
        defer {
            self.cache = cache
            reader.rest()
        }
        let shouldContinue = { self.isCurrent(generation) }

        let roots = UsageLogRoot.all(home: sources.home, claudeFolder: sources.claudeFolder, codexHomes: sources.codexHomes)
            .filter { sources.agents.contains($0.agent) }
        dropRemovedFolders(roots, agents: sources.agents, homes: Set(sources.codexHomes), cache: &cache)
        cache.ledger.prune(now: now)
        cache.ledger.settle(now: now)

        // A closed folder is looked at once per refresh and otherwise left
        // alone. Its place is kept for when it opens again.
        let access = roots.map { ($0, $0.access) }
        let readable = access.filter { $0.1 == .readable }.map(\.0)
        let unreadable = Set(access.filter { $0.1 == .unreadable }.map(\.0.agent))
        let linked = Set(access.filter { $0.1 == .linked }.map(\.0.agent)).subtracting(readable.map(\.agent))
        let shown = sources.agents.subtracting(unreadable.subtracting(readable.map(\.agent)))
        func snapshot(_ cache: UsageCache) -> UsageSnapshot {
            let summary = cache.ledger.summaries(now: now, agents: shown)
            return UsageSnapshot(date: now, periods: summary.periods, agents: summary.agents,
                                 unreadable: UsageAgent.allCases.filter(unreadable.contains),
                                 linked: UsageAgent.allCases.filter(linked.contains),
                                 codexLimits: shown.contains(.codex) ? cache.codexLimits : [:])
        }

        let horizon = UsageLedger.horizon(now)
        let found = UsageLogReader.discover(readable, since: horizon, shouldContinue: shouldContinue)
        guard shouldContinue() else { return nil }
        let paths = Set(found.map(\.path))
        let followed = sources.agents.subtracting(unreadable)
        let stale = cache.cursors.filter { followed.contains($0.value.agent) && !paths.contains($0.key) }.map(\.key)
        if !stale.isEmpty {
            isDirty = true
            for path in stale { cache.cursors[path] = nil }
        }

        let changed = found.filter { file in
            guard file.root.agent != .opencode, let cursor = cache.cursors[file.path] else { return true }
            return cursor.modified != file.modified || cursor.size != file.size
        }
        let total = changed.reduce(0.0) { $0 + Self.remaining($1, cache.cursors[$1.path]) }
        // A quick look needs no progress bar.
        let reports = total > 32_000_000
        var done = 0.0
        var lastReport = Date(), lastSnapshot = Date()
        if reports { progress(Progress(fraction: 0, snapshot: nil)) }
        var kept = cache.ledger.recent.count

        for file in changed {
            guard shouldContinue() else { break }
            let share = Self.remaining(file, cache.cursors[file.path])
            if file.root.agent == .opencode {
                var cursor = cache.openCode.path == file.path ? cache.openCode : UsageOpenCodeCursor(path: file.path)
                UsageOpenCodeReader.read(&cursor, since: horizon, now: now, shouldContinue: shouldContinue) {
                    cache.ledger.add($0, now: now)
                }
                if cache.openCode != cursor { isDirty = true }
                cache.openCode = cursor
            } else {
                read(file, cache: &cache, now: now, shouldContinue: shouldContinue)
            }
            // It goes through every recent reply, so not after each file.
            if cache.ledger.recent.count > kept + 2000 {
                cache.ledger.settle(now: now)
                kept = cache.ledger.recent.count
            }
            done += share
            guard reports, Date().timeIntervalSince(lastReport) > 0.4 else { continue }
            lastReport = Date()
            var partial: UsageSnapshot?
            if lastReport.timeIntervalSince(lastSnapshot) > 2 {
                lastSnapshot = lastReport
                partial = snapshot(cache)
            }
            progress(Progress(fraction: min(1, done / max(1, total)), snapshot: partial))
            if lastReport.timeIntervalSince(lastSave) > 30 { save(cache, force: true) }
        }
        cache.ledger.settle(now: now)
        guard shouldContinue() else { return nil }
        // The end of a first read is worth keeping at once.
        save(cache, force: reports)
        return snapshot(cache)
    }

    private static func remaining(_ file: UsageLogReader.Found, _ cursor: UsageLogCursor?) -> Double {
        guard file.root.agent != .opencode else { return 0 }
        let offset = cursor?.offset ?? 0
        return Double(file.size > offset ? file.size - offset : file.size)
    }

    private func read(_ file: UsageLogReader.Found, cache: inout UsageCache, now: Date, shouldContinue: () -> Bool) {
        var cursor = cache.cursors[file.path] ?? {
            var new = UsageLogCursor(path: file.path, agent: file.root.agent, codexHome: file.root.codexHome)
            new.state = UsageLogReader.freshState(new)
            return new
        }()
        let agent = file.root.agent, home = file.root.codexHome
        let isNew = reader.read(&cursor, shouldContinue: shouldContinue) { line, state, modified in
            for event in UsageLogParser.parse(line, agent: agent, state: &state, modified: modified) {
                switch event {
                case .reply(let entry): cache.ledger.add(entry, now: now)
                case .model(let key, let name): cache.ledger.setModel(name, of: key)
                case .codexLimits(let reading):
                    // The main folder's limits already come from NotchTune.
                    guard let home, reading.observedAt > cache.codexLimits[home]?.observedAt ?? .distantPast else { continue }
                    cache.codexLimits[home] = reading
                }
            }
        }
        if isNew { isDirty = true }
        cache.cursors[file.path] = cursor
    }

    /// Numbers from a folder that is no longer followed can't be told apart
    /// from the agent's others, so that agent is counted again.
    private func dropRemovedFolders(_ roots: [UsageLogRoot], agents: Set<UsageAgent>, homes: Set<String>, cache: inout UsageCache) {
        for agent in agents {
            let folders = roots.filter { $0.agent == agent }.map(\.url.path)
            let known = cache.folders[agent.rawValue] ?? []
            if !Set(known).isSubset(of: folders) {
                cache.ledger.remove(agent)
                cache.cursors = cache.cursors.filter { $0.value.agent != agent }
                if agent == .opencode { cache.openCode = UsageOpenCodeCursor() }
            }
            if known != folders { isDirty = true }
            cache.folders[agent.rawValue] = folders
        }
        if agents.contains(.codex) { cache.codexLimits = cache.codexLimits.filter { homes.contains($0.key) } }
    }

    private func save(force: Bool) {
        if let cache { save(cache, force: force) }
    }

    private func save(_ cache: UsageCache, force: Bool) {
        guard isDirty, let cacheURL, force || Date().timeIntervalSince(lastSave) > saveInterval else { return }
        lastSave = Date()
        // Without it the next launch reads the logs again, nothing worse.
        if (try? cache.save(cacheURL)) != nil { isDirty = false }
    }
}
