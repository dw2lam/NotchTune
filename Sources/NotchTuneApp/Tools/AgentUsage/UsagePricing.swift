// Ported from Vorssaint (Services/AgentUsage/AgentPricing.swift, Resources/agent-prices.json), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// US dollars per million tokens, from each provider's published API list.
struct UsagePrice: Equatable, Sendable {
    let input: Double
    let output: Double
    let cacheRead: Double
    /// Short-lived cache writes. Providers that don't bill writes separately
    /// charge the input price.
    let cacheWrite: Double
    /// Long-lived cache writes.
    let cacheWriteLong: Double
    /// Premium for the fast tier; nil where that tier has no published rate.
    var fastMultiplier: Double? = 1
    /// Sold in OpenAI's Ultrafast tier (see `UsagePricing.ultrafast`).
    var hasUltrafast = false
    /// A premium on the whole request once its prompt passes a threshold.
    var longContext: LongContext?

    struct LongContext: Equatable, Sendable {
        let above: Int
        let input: Double
        let output: Double
    }
}

enum UsageServiceTier: UInt8, Codable, Sendable {
    case standard = 0, fast, ultrafast, unknown

    init(codex tier: String) {
        switch tier.lowercased() {
        case "default", "standard": self = .standard
        case "fast", "priority": self = .fast
        case "ultrafast": self = .ultrafast
        default: self = .unknown
        }
    }
}

/// What one response bills, beyond its model.
struct UsageBillable: Equatable, Codable, Sendable {
    var tokens = UsageTokens()
    /// Session totals don't reveal single prompt sizes. Price these at base
    /// rates instead of reading a long-context request into their sum.
    var isAggregate = false
    /// The part of `tokens.cacheWrite` kept for an hour.
    var longCacheWrite = 0
    var tier = UsageServiceTier.standard
    /// Inference pinned to the United States.
    var domestic = false
    var webSearches = 0
}

/// What the same traffic would bill through the API. A plan pays a flat
/// price instead, so the UI calls this value, never spending. The list ships
/// with the app: nothing here uses the network.
enum UsagePricing {
    /// The day the whole list was last reviewed. Claude's prices were checked
    /// again on 2026-12-21.
    static let reviewed = "2026-12-12"
    static var reviewedText: String {
        UsageTimestamp.parse(reviewed + "T12:00:00Z").map { $0.formatted(.dateTime.month(.abbreviated).day().year()) } ?? reviewed
    }
    static let webSearch = 0.01
    static let usOnlyMultiplier = 1.1
    /// Ultrafast is 3x Standard until March 2027, then 6x.
    static let ultrafast = (promotional: 3.0, list: 6.0, listStartsAt: Date(timeIntervalSince1970: 1_803_888_000))

    struct Model: Equatable, Sendable {
        let id: String
        let price: UsagePrice
    }

    static let models: [Model] = parse(table)

    /// Changes with the list, so saved costs are worked out again with it.
    static let fingerprint = UsageHash.of(table + reviewed)

    /// Provider prefixes, snapshot dates and context tags vary by where the
    /// model runs; the family name in the middle doesn't.
    static func normalized(_ model: String) -> String {
        var id = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = id.range(of: "claude-") { id = String(id[range.lowerBound...]) }
        // Copilot names Claude point releases with a dot where Anthropic's
        // own logs and the price list use a dash.
        if id.hasPrefix("claude-") { id = id.replacingOccurrences(of: ".", with: "-") }
        if let slash = id.lastIndex(of: "/") { id = String(id[id.index(after: slash)...]) }
        // Bedrock: "us.openai.gpt-6-sol", at the same rates.
        if let range = id.range(of: "openai."), !id.hasPrefix("claude-") { id = String(id[range.upperBound...]) }
        for marker in ["@", "["] {
            if let index = id.firstIndex(of: Character(marker)) { id = String(id[..<index]) }
        }
        return id
    }

    /// Words that make a variant a model of its own, with its own price.
    private static let siblings = ["mini", "nano", "pro", "lite", "research", "search", "audio", "realtime",
                                   "transcribe", "tts", "cyber", "image", "law"]

    /// The longest matching family wins, so a point release the list names
    /// never takes the price of the version it extends.
    static func price(for model: String) -> UsagePrice? {
        let id = normalized(model)
        guard !id.isEmpty, let match = models.filter({ matches(id, family: $0.id) })
            .max(by: { $0.id.count < $1.id.count }) else { return nil }
        // A smaller, larger or specialized sibling the list doesn't name is
        // priced very differently from its family; better no figure than a
        // wrong one.
        let rest = id.dropFirst(match.id.count)
        return siblings.contains(where: { rest.contains($0) }) ? nil : match.price
    }

    /// A family matches at a word boundary: "gpt-5" is not "gpt-5.1", and a
    /// number after it names another version, so "claude-opus-5" is not a
    /// later "claude-opus-5-7". A snapshot date after it is the same model.
    private static func matches(_ id: String, family: String) -> Bool {
        guard id.hasPrefix(family) else { return false }
        let rest = id.dropFirst(family.count)
        guard let next = rest.first else { return true }
        guard next == "-" || next == "_" || next == ":" else { return false }
        let number = rest.dropFirst().prefix { $0.isNumber }
        return number.isEmpty || number.count >= 4
    }

    static func cost(_ billable: UsageBillable, price: UsagePrice?, at date: Date?) -> (cost: Double?, savings: Double) {
        // A reply without counters is activity, not unpriced use.
        if billable.tokens.total == 0 && billable.webSearches == 0 { return (0, 0) }
        guard let price else { return (nil, 0) }
        let tokens = billable.tokens
        let long = min(max(0, billable.longCacheWrite), tokens.cacheWrite)
        var multiplier: Double
        switch billable.tier {
        case .standard: multiplier = 1
        case .fast:
            guard let fast = price.fastMultiplier else { return (nil, 0) }
            multiplier = fast
        case .ultrafast:
            guard price.hasUltrafast, let date else { return (nil, 0) }
            multiplier = date < ultrafast.listStartsAt ? ultrafast.promotional : ultrafast.list
        case .unknown: return (nil, 0)
        }
        if billable.domestic { multiplier *= usOnlyMultiplier }
        var inputRate = multiplier
        var outputRate = multiplier
        if !billable.isAggregate, let long = price.longContext, tokens.prompt > long.above {
            inputRate *= long.input
            outputRate *= long.output
        }
        let input = Double(tokens.input) * price.input
            + Double(tokens.cacheWrite - long) * price.cacheWrite
            + Double(long) * price.cacheWriteLong
            + Double(tokens.cacheRead) * price.cacheRead
        let cost = (input * inputRate + Double(tokens.output) * price.output * outputRate) / 1_000_000
            + Double(max(0, billable.webSearches)) * webSearch
        let savings = Double(tokens.cacheRead) * max(0, price.input - price.cacheRead) * inputRate / 1_000_000
        return (cost, savings)
    }

    static func cost(_ billable: UsageBillable, model: String, at date: Date? = nil) -> (cost: Double?, savings: Double) {
        cost(billable, price: price(for: model), at: date)
    }

    /// Readable model names: "claude-opus-5-5" reads "Opus 5.5" and
    /// "gpt-6-astra" reads "GPT-6 Astra". Built from the name itself, so a
    /// model the list doesn't know still reads well.
    static func displayName(_ model: String) -> String {
        let id = normalized(model)
        guard !id.isEmpty else { return "" }
        if id.hasPrefix("claude-") {
            // A router's tag after a colon, like ":thinking", is a mode of the same model.
            let family = id.split(separator: ":", maxSplits: 1).first.map(String.init) ?? id
            var parts = family.dropFirst(7).split(separator: "-").map(String.init)
            // Snapshot dates and version suffixes add nothing to a name.
            parts.removeAll { $0.count >= 6 && $0.allSatisfy(\.isNumber) }
            parts.removeAll { $0.hasPrefix("v") && $0.dropFirst().first?.isNumber == true }
            parts.removeAll { $0 == "latest" }
            let words = parts.filter { !$0.allSatisfy({ $0.isNumber || $0 == "." }) }
            let version = parts.filter { $0.allSatisfy({ $0.isNumber || $0 == "." }) }.joined(separator: ".")
            let name = [words.first?.capitalized ?? "", version] + words.dropFirst().map(\.capitalized)
            return name.filter { !$0.isEmpty }.joined(separator: " ")
        }
        guard id.hasPrefix("gpt-") else { return id }
        var parts = id.dropFirst(4).split(separator: "-").map(String.init)
        // An alias names whatever it points to today.
        parts.removeAll { $0 == "latest" }
        // A dated snapshot, "-2026-10-01" or "-20261001", is the same model.
        parts.removeAll { $0.count >= 6 && $0.allSatisfy(\.isNumber) }
        if parts.count >= 4, let year = Int(parts[parts.count - 3]), (2000...2100).contains(year),
           parts.suffix(2).allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isNumber) }) {
            parts.removeLast(3)
        }
        guard let first = parts.first else { return "GPT" }
        let head = first.first?.isNumber == true ? "GPT-" + first : "GPT " + first.capitalized
        return ([head] + parts.dropFirst().map(\.capitalized)).joined(separator: " ")
    }

    private static func parse(_ table: String) -> [Model] {
        table.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ").map(String.init)
            guard fields.count >= 8, let input = Double(fields[1]), let output = Double(fields[2]),
                  let cacheRead = Double(fields[3]) else { return nil }
            let write = Double(fields[4]) ?? input
            let long = fields[7].split(separator: "/").compactMap { Double($0) }
            return Model(id: fields[0], price: UsagePrice(
                input: input, output: output, cacheRead: cacheRead, cacheWrite: write,
                cacheWriteLong: Double(fields[5]) ?? write,
                fastMultiplier: fields[6] == "none" ? nil : Double(fields[6]) ?? 1,
                hasUltrafast: fields.count > 8 && fields[8] == "ultra",
                longContext: long.count == 3 ? .init(above: Int(long[0]), input: long[1], output: long[2]) : nil
            ))
        }
    }

    /// id, input, output, cache read, cache write, hour-long cache write,
    /// fast multiplier ("none": no published rate), long context
    /// (tokens/input multiplier/output multiplier), "ultra".
    /// From platform.claude.com/docs/en/about-claude/pricing and
    /// developers.openai.com/api/docs/pricing.
    private static let table = """
    claude-fable-5-2 8 40 0.2 10 16 2 -
    claude-fable-5-2-fast 16 80 0.4 20 32 - -
    claude-mythos-5-2 8 40 0.2 10 16 2 -
    claude-mythos-5-2-fast 16 80 0.4 20 32 - -
    claude-fable-5-1 10 50 0.25 12.5 20 - -
    claude-mythos-5-1 10 50 0.25 12.5 20 - -
    claude-fable-5 10 50 1 12.5 20 - -
    claude-mythos-5 10 50 1 12.5 20 - -
    claude-mythos-preview 25 125 2.5 31.25 50 - -
    claude-opus-5-6 4 20 0.2 5 8 2 -
    claude-opus-5-6-fast 8 40 0.4 10 16 - -
    claude-opus-5-5 4 20 0.2 5 8 2 -
    claude-opus-5-5-fast 8 40 0.4 10 16 - -
    claude-opus-5 5 25 0.5 6.25 10 2 -
    claude-opus-4-8 5 25 0.5 6.25 10 2 -
    claude-opus-4-7 5 25 0.5 6.25 10 - -
    claude-opus-4-6 5 25 0.5 6.25 10 - -
    claude-opus-4-5 5 25 0.5 6.25 10 - -
    claude-opus-4-1 15 75 1.5 18.75 30 - -
    claude-opus-4 15 75 1.5 18.75 30 - -
    claude-opus-4-0 15 75 1.5 18.75 30 - -
    claude-4-opus-20250514 15 75 1.5 18.75 30 - -
    claude-sonnet-5-6 2 10 0.1 2.5 4 - -
    claude-sonnet-5-5 2 10 0.1 2.5 4 - -
    claude-sonnet-5 2 10 0.2 2.5 4 - -
    claude-sonnet-4-6 3 15 0.3 3.75 6 - -
    claude-sonnet-4-5 3 15 0.3 3.75 6 - 200000/2/1.5
    claude-sonnet-4 3 15 0.3 3.75 6 - 200000/2/1.5
    claude-sonnet-4-0 3 15 0.3 3.75 6 - 200000/2/1.5
    claude-4-sonnet-20250514 3 15 0.3 3.75 6 - 200000/2/1.5
    claude-3-7-sonnet 3 15 0.3 3.75 6 - -
    claude-3-5-sonnet 3 15 0.3 3.75 6 - -
    claude-haiku-5-5 0.1 0.5 0.01 0.125 0.2 - 100000/5/5
    claude-haiku-4-5 1 5 0.1 1.25 2 - -
    claude-3-5-haiku 0.8 4 0.08 1 1.6 - -
    claude-3-opus 15 75 1.5 18.75 30 - -
    claude-3-haiku 0.25 1.25 0.03 0.3 0.5 - -
    gpt-6.3-astra 8 40 0.4 10 - 2 272000/2/1.5
    gpt-6.1-sol 2 10 0.1 2.5 - 2 272000/2/1.5
    gpt-6.1-sol-healthcare 2 10 0.1 - - 2 272000/2/1.5
    gpt-6.1-terra 1 5 0.05 1.25 - 2 272000/2/1.5
    gpt-6-astra 10 50 1 12.5 - 2 272000/2/1.5
    gpt-6-astra-law 10 50 1 - - - 272000/2/1.5
    gpt-6-astra-healthcare 10 50 1 - - 2 272000/2/1.5
    gpt-6-rosalind 10 50 1 12.5 - - 272000/2/1.5
    gpt-6-cyber 20 100 2 25 - - 272000/2/1.5
    gpt-6-sol 2 10 0.2 2.5 - 2 272000/2/1.5
    gpt-6-luna 0.1 0.5 0.01 0.125 - 2 272000/2/1.5
    gpt-6-luna-decision 0.1 0 0.01 0.125 - - 272000/2/1
    gpt-5.6-sol 5 30 0.5 6.25 - 2 272000/2/1.5
    gpt-5.6 5 30 0.5 6.25 - 2 272000/2/1.5
    gpt-5.6-terra 2 12 0.2 2.5 - 2 272000/2/1.5
    gpt-5.6-luna 0.2 1.2 0.02 0.25 - 2 272000/2/1.5
    gpt-5.6-cyber 12.5 75 1.25 15.625 - - 272000/2/1.5
    gpt-daybreak-blue-latest 5 30 0.5 6.25 - 2 272000/2/1.5
    gpt-daybreak-red-latest 12.5 75 1.25 15.625 - - 272000/2/1.5
    gpt-5.5 5 30 0.5 - - 2.5 272000/2/1.5
    gpt-5.5-pro 30 180 30 - - - 272000/2/1.5
    gpt-5.5-cyber 12.5 75 1.25 - - - -
    gpt-5.4 2.5 15 0.25 - - 2 272000/2/1.5
    gpt-5.4-mini 0.75 4.5 0.075 - - 2 -
    gpt-5.4-nano 0.2 1.25 0.02 - - - -
    gpt-5.4-pro 30 180 30 - - - 272000/2/1.5
    gpt-5.3-codex 1.75 14 0.175 - - 2 -
    gpt-5.3-chat 1.75 14 0.175 - - - -
    gpt-5.3-chat-latest 1.75 14 0.175 - - - -
    gpt-5.2 1.75 14 0.175 - - 2 -
    gpt-5.2-codex 1.75 14 0.175 - - - -
    gpt-5.2-chat 1.75 14 0.175 - - - -
    gpt-5.2-chat-latest 1.75 14 0.175 - - - -
    gpt-5.2-pro 21 168 21 - - - -
    gpt-5.1-codex-mini 0.25 2 0.025 - - - -
    gpt-5.1-codex-max 1.25 10 0.125 - - - -
    gpt-5.1-codex 1.25 10 0.125 - - 2 -
    gpt-5.1-chat 1.25 10 0.125 - - - -
    gpt-5.1-chat-latest 1.25 10 0.125 - - - -
    gpt-5.1 1.25 10 0.125 - - 2 -
    gpt-5-codex 1.25 10 0.125 - - 2 -
    gpt-5-chat 1.25 10 0.125 - - - -
    gpt-5-chat-latest 1.25 10 0.125 - - - -
    gpt-5-search-api 1.25 10 0.125 - - - -
    gpt-5-mini 0.25 2 0.025 - - 1.8 -
    gpt-5-nano 0.05 0.4 0.005 - - - -
    gpt-5-pro 15 120 15 - - - -
    gpt-5 1.25 10 0.125 - - 2 -
    gpt-rosalind-research 5 25 0.5 - - - -
    gpt-rosalind-discovery 5 25 0.5 - - - -
    gpt-chat-latest 5 30 0.5 - - - -
    chat-latest 5 30 0.5 - - - -
    codex-mini 1.5 6 0.375 - - - -
    codex-mini-latest 1.5 6 0.375 - - - -
    computer-use-preview 3 12 3 - - - -
    gpt-4.5-preview 75 150 37.5 - - - -
    gpt-4.1 2 8 0.5 - - 1.75 -
    gpt-4.1-mini 0.4 1.6 0.1 - - 1.75 -
    gpt-4.1-nano 0.1 0.4 0.025 - - 2 -
    gpt-4o 2.5 10 1.25 - - 1.7 -
    gpt-4o-2024-05-13 5 15 5 - - 1.75 -
    gpt-4o-mini 0.15 0.6 0.075 - - 1.666667 -
    gpt-4o-search-preview 2.5 10 2.5 - - - -
    gpt-4o-mini-search-preview 0.15 0.6 0.15 - - - -
    chatgpt-4o-latest 5 15 5 - - - -
    o1 15 60 7.5 - - - -
    o1-pro 150 600 150 - - - -
    o1-mini 1.1 4.4 0.55 - - - -
    o1-preview 15 60 7.5 - - - -
    o3-pro 20 80 20 - - - -
    o3-deep-research 10 40 2.5 - - - -
    o3 2 8 0.5 - - 1.75 -
    o4-mini 1.1 4.4 0.275 - - 1.818182 -
    o4-mini-deep-research 2 8 0.5 - - - -
    o3-mini 1.1 4.4 0.55 - - - -
    gpt-4-turbo-2024-04-09 10 30 10 - - - -
    gpt-4-0613 30 60 30 - - - -
    gpt-4-turbo 10 30 10 - - - -
    gpt-4-turbo-preview 10 30 10 - - - -
    gpt-4-0125-preview 10 30 10 - - - -
    gpt-4-1106-preview 10 30 10 - - - -
    gpt-4-1106-vision-preview 10 30 10 - - - -
    gpt-4 30 60 30 - - - -
    gpt-3.5-turbo 0.5 1.5 0.5 - - - -
    gpt-3.5-turbo-0125 0.5 1.5 0.5 - - - -
    gpt-3.5-turbo-1106 1 2 1 - - - -
    gpt-35-turbo-0125 0.5 1.5 0.5 - - - -
    gpt-35-turbo-1106 1 2 1 - - - -
    gpt-3.5-turbo-instruct 1.5 2 1.5 - - - -
    gpt-6.2-astra 8 40 0.4 10 20 2 272000/2/1.5 ultra
    gpt-6.2-astra-law 8 40 0.4 10 20 none 272000/2/1.5
    gpt-6.2-sol 2 10 0.1 2.5 5 2 272000/2/1.5 ultra
    gpt-6.2-astra-healthcare 8 40 0.4 10 20 2 272000/2/1.5
    gpt-6.2-sol-healthcare 2 10 0.1 2.5 5 2 272000/2/1.5
    """
}
