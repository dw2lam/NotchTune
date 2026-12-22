import Foundation
import Testing
@testable import NotchTuneApp

struct UsagePricingTests {
    @Test func theListIsWhole() {
        #expect(UsagePricing.models.count == 131)
        #expect(Set(UsagePricing.models.map(\.id)).count == UsagePricing.models.count)
        #expect(UsagePricing.models.allSatisfy { $0.price.input >= 0 && $0.price.output >= 0 && $0.price.cacheRead <= $0.price.input })
    }

    @Test func currentClaudePrices() throws {
        let opus = try #require(UsagePricing.price(for: "claude-opus-5-6"))
        #expect(opus == UsagePrice(input: 4, output: 20, cacheRead: 0.2, cacheWrite: 5, cacheWriteLong: 8, fastMultiplier: 2))
        #expect(UsagePricing.price(for: "claude-sonnet-5-6")?.input == 2)
        let haiku = try #require(UsagePricing.price(for: "claude-haiku-5-5"))
        #expect(haiku.input == 0.1)
        #expect(haiku.longContext == .init(above: 100_000, input: 5, output: 5))
    }

    @Test func namesMatchTheirFamilyOnly() {
        let opus = UsagePricing.price(for: "claude-opus-5-5")
        #expect(opus != nil)
        #expect(UsagePricing.price(for: "claude-opus-5-5-20261001") == opus)
        #expect(UsagePricing.price(for: "us.anthropic.claude-opus-5-5-v1:0") == opus)
        #expect(UsagePricing.price(for: "anthropic/claude-opus-5.5") == opus)
        #expect(UsagePricing.price(for: "claude-opus-5-5[1m]") == opus)
        // A version the list doesn't know has no price, not its elder's.
        #expect(UsagePricing.price(for: "claude-opus-5-9") == nil)
        #expect(UsagePricing.price(for: "gpt-5.99") == nil)
        #expect(UsagePricing.price(for: "claude-opus-5-5-mini") == nil)
        #expect(UsagePricing.price(for: "") == nil)
        #expect(UsagePricing.price(for: "llama-local") == nil)
    }

    @Test func aReplyAddsUp() throws {
        var billable = UsageBillable(tokens: UsageTokens(input: 1_000_000, cacheWrite: 1_000_000, cacheRead: 1_000_000, output: 1_000_000))
        billable.longCacheWrite = 400_000
        billable.webSearches = 3
        let plain = UsagePricing.cost(billable, model: "claude-opus-5-6")
        // 4 + 0.6 * 5 + 0.4 * 8 + 0.2 + 20, and three searches.
        #expect(abs(try #require(plain.cost) - 30.43) < 0.0001)
        #expect(abs(plain.savings - 3.8) < 0.0001)
        billable.tier = .fast
        billable.domestic = true
        #expect(abs(try #require(UsagePricing.cost(billable, model: "claude-opus-5-6").cost) - (30.4 * 2.2 + 0.03)) < 0.0001)
    }

    @Test func longPromptsPayTheirPremium() throws {
        let short = UsageBillable(tokens: UsageTokens(input: 100_000, output: 1000))
        let long = UsageBillable(tokens: UsageTokens(input: 1, cacheRead: 100_000, output: 1000))
        #expect(abs(try #require(UsagePricing.cost(short, model: "claude-haiku-5-5").cost) - 0.0105) < 1e-9)
        #expect(abs(try #require(UsagePricing.cost(long, model: "claude-haiku-5-5").cost) - (0.0000005 + 0.005 + 0.0025)) < 1e-9)
        var sum = long
        sum.isAggregate = true
        #expect(try #require(UsagePricing.cost(sum, model: "claude-haiku-5-5").cost) < 0.0016)
    }

    @Test func tiersWithoutARateHaveNoPrice() {
        let tokens = UsageTokens(input: 1000, output: 10)
        #expect(UsagePricing.cost(UsageBillable(tokens: tokens, tier: .unknown), model: "gpt-6.2-sol").cost == nil)
        #expect(UsagePricing.cost(UsageBillable(tokens: tokens, tier: .ultrafast), model: "claude-opus-5-6", at: Date()).cost == nil)
        let before = UsagePricing.cost(UsageBillable(tokens: tokens, tier: .ultrafast), model: "gpt-6.2-sol", at: UsagePricing.ultrafast.listStartsAt.addingTimeInterval(-1)).cost
        let after = UsagePricing.cost(UsageBillable(tokens: tokens, tier: .ultrafast), model: "gpt-6.2-sol", at: UsagePricing.ultrafast.listStartsAt).cost
        #expect(after == before.map { $0 * 2 })
        #expect(UsagePricing.cost(UsageBillable(), model: "llama-local").cost == 0)
    }

    @Test(arguments: [
        ("claude-opus-5-6", "Opus 5.6"), ("claude-opus-5-5-20261001", "Opus 5.5"), ("us.anthropic.claude-haiku-4-5-v1:0", "Haiku 4.5"),
        ("claude-sonnet-5.5", "Sonnet 5.5"), ("claude-fable-5-2-fast", "Fable 5.2 Fast"), ("gpt-6.2-astra", "GPT-6.2 Astra"),
        ("gpt-5.1-codex-2026-10-01", "GPT-5.1 Codex"), ("openai/gpt-5", "GPT-5"), ("llama-local", "llama-local"), ("", ""),
    ])
    func names(model: String, name: String) {
        #expect(UsagePricing.displayName(model) == name)
    }
}
