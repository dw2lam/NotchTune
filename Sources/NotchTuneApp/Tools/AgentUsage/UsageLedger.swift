// Ported from Vorssaint (Services/AgentUsage/AgentUsageStore.swift, AgentUsageSummary.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// A month of use, reduced to totals per quarter hour, agent, model and
/// project. Replies themselves are only kept while a later line could still
/// change them; after that a short hash remembers they were counted.
struct UsageLedger: Equatable {
    /// How far back the longest period reaches, with a day to spare for a
    /// change of time zone.
    static let horizonDays = 32
    /// Quarter hours line up with days in every time zone.
    static let slot: TimeInterval = 900
    /// How long a counted reply can still be corrected.
    static let settle: TimeInterval = 36 * 3600
    /// Hashes kept at most; past this the oldest go, day by day.
    static let maximumSeen = 1_500_000

    struct Cell: Hashable, Codable {
        var slot: Int32
        var agent: UInt8
        var model: UInt16
        var project: UInt16
    }

    struct Record: Equatable, Codable {
        var cell: Cell
        var date: Date
        var replies: Int
        var billable: UsageBillable
        var reportedCost: Double?
        var isUnmetered: Bool
    }

    private(set) var models: [String] = []
    private(set) var projects: [String] = []
    private(set) var cells: [Cell: UsageTotals] = [:]
    private(set) var recent: [UInt64: Record] = [:]
    /// Settled replies, with the day each belongs to, by agent.
    private(set) var seen: [UInt8: [UInt64: Int32]] = [:]
    private var modelIndex: [String: UInt16] = [:]
    private var projectIndex: [String: UInt16] = [:]
    private var prices: [UInt16: UsagePrice?] = [:]

    init() {}

    static func horizon(_ now: Date) -> Date { now.addingTimeInterval(-Double(horizonDays) * 86_400) }

    private static func day(_ date: Date) -> Int32 { Int32(clamping: Int((date.timeIntervalSince1970 / 86_400).rounded(.down))) }

    // MARK: Counting

    mutating func add(_ entry: UsageEntry, now: Date) {
        // A clock that ran ahead doesn't push use into tomorrow.
        let date = min(entry.date, now)
        guard date >= Self.horizon(now) else { return }
        let agent = entry.agent.code
        if var known = recent[entry.key] {
            let before = known
            known.billable.tokens = known.billable.tokens.merged(with: entry.billable.tokens)
            known.billable.longCacheWrite = max(known.billable.longCacheWrite, entry.billable.longCacheWrite)
            known.billable.webSearches = max(known.billable.webSearches, entry.billable.webSearches)
            known.billable.domestic = known.billable.domestic || entry.billable.domestic
            if known.billable.tier == .standard { known.billable.tier = entry.billable.tier }
            known.reportedCost = entry.reportedCost ?? known.reportedCost
            known.isUnmetered = known.isUnmetered && entry.isUnmetered
            if models[Int(known.cell.model)].isEmpty, !entry.model.isEmpty { known.cell.model = index(model: entry.model) }
            guard known != before else { return }
            subtract(before)
            recent[entry.key] = known
            count(known)
            return
        }
        guard seen[agent]?[entry.key] == nil else { return }
        let record = Record(
            cell: Cell(slot: Int32(clamping: Int((date.timeIntervalSince1970 / Self.slot).rounded(.down))), agent: agent,
                       model: index(model: entry.model), project: index(project: entry.project)),
            date: date, replies: entry.replies, billable: entry.billable, reportedCost: entry.reportedCost,
            isUnmetered: entry.isUnmetered
        )
        recent[entry.key] = record
        count(record)
    }

    mutating func setModel(_ name: String, of key: UInt64) {
        guard var record = recent[key] else { return }
        subtract(record)
        record.cell.model = index(model: name)
        recent[key] = record
        count(record)
    }

    private mutating func contribution(_ record: Record) -> UsageTotals {
        let price: UsagePrice?
        if let cached = prices[record.cell.model] {
            price = cached
        } else {
            price = UsagePricing.price(for: models[Int(record.cell.model)])
            prices[record.cell.model] = price
        }
        let priced = UsagePricing.cost(record.billable, price: price, at: record.date)
        // A model the list doesn't know costs what the agent recorded.
        let cost = priced.cost ?? record.reportedCost
        return UsageTotals(tokens: record.billable.tokens, cost: cost ?? 0, savings: priced.savings, replies: record.replies,
                           unpriced: cost == nil ? max(1, record.replies) : 0,
                           unmetered: record.isUnmetered ? record.replies : 0)
    }

    private mutating func count(_ record: Record) { cells[record.cell, default: UsageTotals()] += contribution(record) }

    private mutating func subtract(_ record: Record) {
        let change = contribution(record)
        guard var totals = cells[record.cell] else { return }
        totals -= change
        cells[record.cell] = totals.isEmpty ? nil : totals
    }

    private mutating func index(model: String) -> UInt16 { Self.index(model, in: &models, &modelIndex) }
    private mutating func index(project: String) -> UInt16 { Self.index(project, in: &projects, &projectIndex) }

    private static func index(_ name: String, in names: inout [String], _ index: inout [String: UInt16]) -> UInt16 {
        // The first entry stands for no name, and for any past the table's end.
        if names.isEmpty { names = [""]; index[""] = 0 }
        if let known = index[name] { return known }
        guard names.count < Int(UInt16.max) else { return 0 }
        let new = UInt16(names.count)
        names.append(name)
        index[name] = new
        return new
    }

    // MARK: Forgetting

    /// Lets go of replies nothing can change any more, and of everything
    /// older than the longest period.
    mutating func settle(now: Date, after age: TimeInterval = UsageLedger.settle) {
        let cutoff = now.addingTimeInterval(-age)
        for (key, record) in recent where record.date < cutoff {
            seen[record.cell.agent, default: [:]][key] = Self.day(record.date)
            recent[key] = nil
        }
    }

    mutating func prune(now: Date) {
        let horizon = Self.horizon(now)
        let slot = Int32(clamping: Int(horizon.timeIntervalSince1970 / Self.slot))
        if cells.contains(where: { $0.key.slot < slot }) { cells = cells.filter { $0.key.slot >= slot } }
        var day = Self.day(horizon)
        for agent in seen.keys where seen[agent]?.contains(where: { $0.value < day }) == true {
            seen[agent] = seen[agent]?.filter { $0.value >= day }
        }
        while seen.values.reduce(0, { $0 + $1.count }) > Self.maximumSeen, day < Self.day(now) {
            day += 1
            seen = seen.mapValues { $0.filter { $0.value >= day } }
        }
    }

    /// Forgets one agent, so its logs can be counted afresh.
    mutating func remove(_ agent: UsageAgent) {
        cells = cells.filter { $0.key.agent != agent.code }
        recent = recent.filter { $0.value.cell.agent != agent.code }
        seen[agent.code] = nil
    }

    // MARK: Summaries

    func summaries(now: Date, agents shown: Set<UsageAgent> = Set(UsageAgent.allCases),
                   calendar: Calendar = .current) -> (periods: [UsagePeriod: UsagePeriodSummary], agents: Set<UsageAgent>) {
        let today = calendar.startOfDay(for: now)
        var periods: [UsagePeriod: UsagePeriodSummary] = [:]
        let codes = Set(shown.map(\.code))
        let agents = Set(cells.keys.map(\.agent)).intersection(codes).compactMap(UsageAgent.init(code:))
        for period in UsagePeriod.allCases {
            let start = calendar.date(byAdding: .day, value: 1 - period.days, to: today) ?? today
            periods[period] = summary(from: start, now: now, agents: codes, calendar: calendar, byHour: period == .today)
        }
        return (periods, Set(agents))
    }

    private func summary(from start: Date, now: Date, agents shown: Set<UInt8>, calendar: Calendar,
                         byHour: Bool) -> UsagePeriodSummary {
        struct Key: Hashable { let name: String; let agent: UInt8 }
        var summary = UsagePeriodSummary()
        var agents: [UInt8: UsageTotals] = [:]
        var byModel: [Key: UsageTotals] = [:]
        var byProject: [String: (totals: UsageTotals, agents: Set<UInt8>)] = [:]
        var bars: [UsageBar] = []
        let end = calendar.dateInterval(of: .day, for: now)?.end ?? now
        var next = start
        while next < end, bars.count < 64 {
            bars.append(UsageBar(start: next))
            guard let following = calendar.date(byAdding: byHour ? .hour : .day, value: 1, to: next), following > next else { break }
            next = following
        }
        let first = Int32(clamping: Int((start.timeIntervalSince1970 / Self.slot).rounded(.down)))
        var names: [UInt16: String] = [:]
        for (cell, totals) in cells where cell.slot >= first && shown.contains(cell.agent) {
            let date = Date(timeIntervalSince1970: Double(cell.slot) * Self.slot)
            guard date < end else { continue }
            summary.total += totals
            agents[cell.agent, default: UsageTotals()] += totals
            let name = names[cell.model] ?? UsagePricing.displayName(models[Int(cell.model)])
            names[cell.model] = name
            byModel[Key(name: name, agent: cell.agent), default: UsageTotals()] += totals
            let project = projects[Int(cell.project)]
            byProject[project, default: (UsageTotals(), [])].totals += totals
            byProject[project]?.agents.insert(cell.agent)
            // The last bar that starts at or before this quarter hour.
            var low = 0, high = bars.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if bars[middle].start <= date { low = middle } else { high = middle - 1 }
            }
            if bars.indices.contains(low) { bars[low].totals += totals }
        }
        let byCost = summary.isFullyPriced
        func ranked(_ shares: [UsageShare]) -> [UsageShare] {
            shares.sorted {
                let left = $0.totals.weight(byCost: byCost), right = $1.totals.weight(byCost: byCost)
                if left != right { return left > right }
                if $0.totals.replies != $1.totals.replies { return $0.totals.replies > $1.totals.replies }
                return $0.id < $1.id
            }
        }
        summary.bars = bars
        summary.agents = ranked(agents.compactMap { code, totals in
            UsageAgent(code: code).map { UsageShare(id: $0.rawValue, name: $0.title, agent: $0, totals: totals) }
        })
        summary.models = ranked(byModel.map { key, totals in
            UsageShare(id: "\(key.agent)/\(key.name)", name: key.name.isEmpty ? "Unnamed model" : key.name,
                       agent: UsageAgent(code: key.agent), totals: totals)
        })
        summary.projects = ranked(byProject.map { name, value in
            UsageShare(id: name, name: name.isEmpty ? "No project" : name,
                       agent: value.agents.count == 1 ? value.agents.first.flatMap(UsageAgent.init(code:)) : nil, totals: value.totals)
        })
        return summary
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.models == rhs.models && lhs.projects == rhs.projects && lhs.cells == rhs.cells && lhs.recent == rhs.recent
            && lhs.seen == rhs.seen
    }
}

// MARK: - Saving

/// Everything a later launch needs to go on reading where this one stopped.
/// It holds counts, model names, folder names and hashes, never text from a
/// conversation.
struct UsageCache: Codable {
    static let version = 1

    var version = Self.version
    var prices = UsagePricing.fingerprint
    var ledger = UsageLedger()
    var cursors: [String: UsageLogCursor] = [:]
    var openCode = UsageOpenCodeCursor()
    /// The folders each agent's numbers came from.
    var folders: [String: [String]] = [:]
    var codexLimits: [String: UsageCodexReading] = [:]

    static func load(_ url: URL) -> UsageCache? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 256 << 20,
              let data = try? Data(contentsOf: url),
              let cache = try? PropertyListDecoder().decode(UsageCache.self, from: data),
              cache.version == version, cache.prices == UsagePricing.fingerprint else { return nil }
        return cache
    }

    func save(_ url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(self)
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

extension UsageLedger: Codable {
    private enum CodingKeys: String, CodingKey { case models, projects, cells, recentKeys, recent, seen }

    /// Fixed-width rows: the tables are far smaller and quicker this way
    /// than as property list dictionaries.
    private struct Packed {
        var data = Data()
        var position = 0

        mutating func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }

        mutating func take<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            let size = MemoryLayout<T>.size
            guard position + size <= data.count else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "short table"))
            }
            defer { position += size }
            return data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: position, as: T.self)) }
        }

        var isAtEnd: Bool { position >= data.count }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(models, forKey: .models)
        try container.encode(projects, forKey: .projects)
        var rows = Packed()
        rows.data.reserveCapacity(cells.count * 100)
        for (cell, totals) in cells {
            rows.put(cell.slot); rows.put(cell.agent); rows.put(cell.model); rows.put(cell.project)
            for value in [totals.tokens.input, totals.tokens.cacheWrite, totals.tokens.cacheRead, totals.tokens.output,
                          totals.tokens.reasoning, totals.replies, totals.unpriced, totals.unmetered] { rows.put(Int64(value)) }
            rows.put(totals.cost.bitPattern); rows.put(totals.savings.bitPattern)
        }
        try container.encode(rows.data, forKey: .cells)
        let keys = Array(recent.keys)
        var keyRows = Packed()
        for key in keys { keyRows.put(key) }
        try container.encode(keyRows.data, forKey: .recentKeys)
        try container.encode(keys.compactMap { recent[$0] }, forKey: .recent)
        var hashes = Packed()
        for (agent, days) in seen {
            for (key, day) in days { hashes.put(agent); hashes.put(key); hashes.put(day) }
        }
        try container.encode(hashes.data, forKey: .seen)
    }

    init(from decoder: any Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        models = try container.decode([String].self, forKey: .models)
        projects = try container.decode([String].self, forKey: .projects)
        guard Set(models).count == models.count, Set(projects).count == projects.count, models.count <= Int(UInt16.max),
              projects.count <= Int(UInt16.max) else {
            throw DecodingError.dataCorruptedError(forKey: .models, in: container, debugDescription: "bad names")
        }
        for (position, name) in models.enumerated() { modelIndex[name] = UInt16(position) }
        for (position, name) in projects.enumerated() { projectIndex[name] = UInt16(position) }
        func check(_ cell: Cell) throws {
            guard models.indices.contains(Int(cell.model)), projects.indices.contains(Int(cell.project)) else {
                throw DecodingError.dataCorruptedError(forKey: .cells, in: container, debugDescription: "bad row")
            }
        }
        var rows = Packed(data: try container.decode(Data.self, forKey: .cells))
        while !rows.isAtEnd {
            let cell = Cell(slot: try rows.take(Int32.self), agent: try rows.take(UInt8.self),
                            model: try rows.take(UInt16.self), project: try rows.take(UInt16.self))
            try check(cell)
            var values: [Int] = []
            for _ in 0..<8 { values.append(Int(try rows.take(Int64.self))) }
            var totals = UsageTotals(tokens: UsageTokens(input: values[0], cacheWrite: values[1], cacheRead: values[2],
                                                         output: values[3], reasoning: values[4]),
                                     replies: values[5], unpriced: values[6], unmetered: values[7])
            totals.cost = Double(bitPattern: try rows.take(UInt64.self))
            totals.savings = Double(bitPattern: try rows.take(UInt64.self))
            cells[cell] = totals
        }
        var keys = Packed(data: try container.decode(Data.self, forKey: .recentKeys))
        for record in try container.decode([Record].self, forKey: .recent) {
            try check(record.cell)
            recent[try keys.take(UInt64.self)] = record
        }
        var hashes = Packed(data: try container.decode(Data.self, forKey: .seen))
        while !hashes.isAtEnd {
            let agent = try hashes.take(UInt8.self)
            let key = try hashes.take(UInt64.self)
            seen[agent, default: [:]][key] = try hashes.take(Int32.self)
        }
    }
}
