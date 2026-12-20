import Foundation

public struct ModelPricingRate: Sendable, Codable, Equatable {
    public let inputPerMillionUSD: Double
    public let cacheReadPerMillionUSD: Double
    public let cacheWritePerMillionUSD: Double
    public let outputPerMillionUSD: Double

    public init(
        inputPerMillionUSD: Double,
        cacheReadPerMillionUSD: Double,
        cacheWritePerMillionUSD: Double? = nil,
        outputPerMillionUSD: Double
    ) {
        self.inputPerMillionUSD = inputPerMillionUSD
        self.cacheReadPerMillionUSD = cacheReadPerMillionUSD
        self.cacheWritePerMillionUSD = cacheWritePerMillionUSD ?? inputPerMillionUSD
        self.outputPerMillionUSD = outputPerMillionUSD
    }
}

public enum ModelPricingCatalog {
    private struct Rule: Sendable {
        let prefixes: [String]
        let rate: ModelPricingRate
    }

    // Ordered from most specific prefix to broader family prefix.
    // Rates are public API list prices in USD per 1M tokens.
    private static let rules: [Rule] = [
        // OpenAI GPT-5 / Codex family
        Rule(
            prefixes: ["gpt-5.4-pro", "gpt-5-pro"],
            rate: ModelPricingRate(inputPerMillionUSD: 15.0, cacheReadPerMillionUSD: 1.50, outputPerMillionUSD: 120.0)
        ),
        Rule(
            prefixes: ["gpt-5.4-nano", "gpt-5.3-nano", "gpt-5.2-nano", "gpt-5.1-nano", "gpt-5-nano"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.05, cacheReadPerMillionUSD: 0.005, outputPerMillionUSD: 0.40)
        ),
        Rule(
            prefixes: ["gpt-5.4-mini", "gpt-5.3-mini", "gpt-5.2-mini", "gpt-5.1-mini", "gpt-5-mini"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.25, cacheReadPerMillionUSD: 0.025, outputPerMillionUSD: 2.00)
        ),
        Rule(
            prefixes: ["codex-mini"],
            rate: ModelPricingRate(inputPerMillionUSD: 1.50, cacheReadPerMillionUSD: 0.375, outputPerMillionUSD: 6.00)
        ),
        Rule(
            prefixes: ["gpt-5.4"],
            rate: ModelPricingRate(inputPerMillionUSD: 2.50, cacheReadPerMillionUSD: 0.25, outputPerMillionUSD: 15.00)
        ),
        Rule(
            prefixes: ["gpt-5.3", "gpt-5.2"],
            rate: ModelPricingRate(inputPerMillionUSD: 1.75, cacheReadPerMillionUSD: 0.175, outputPerMillionUSD: 14.00)
        ),
        Rule(
            prefixes: ["gpt-5.1", "gpt-5"],
            rate: ModelPricingRate(inputPerMillionUSD: 1.25, cacheReadPerMillionUSD: 0.125, outputPerMillionUSD: 10.00)
        ),

        // OpenAI GPT-4.1 / GPT-4o family
        Rule(
            prefixes: ["gpt-4.1-nano"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.10, cacheReadPerMillionUSD: 0.025, outputPerMillionUSD: 0.40)
        ),
        Rule(
            prefixes: ["gpt-4.1-mini"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.40, cacheReadPerMillionUSD: 0.10, outputPerMillionUSD: 1.60)
        ),
        Rule(
            prefixes: ["gpt-4.1"],
            rate: ModelPricingRate(inputPerMillionUSD: 2.00, cacheReadPerMillionUSD: 0.50, outputPerMillionUSD: 8.00)
        ),
        Rule(
            prefixes: ["gpt-4o-mini"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.15, cacheReadPerMillionUSD: 0.075, outputPerMillionUSD: 0.60)
        ),
        Rule(
            prefixes: ["gpt-4o"],
            rate: ModelPricingRate(inputPerMillionUSD: 2.50, cacheReadPerMillionUSD: 1.25, outputPerMillionUSD: 10.00)
        ),

        // OpenAI o-series reasoning models
        Rule(
            prefixes: ["o4-mini"],
            rate: ModelPricingRate(inputPerMillionUSD: 1.10, cacheReadPerMillionUSD: 0.275, outputPerMillionUSD: 4.40)
        ),
        Rule(
            prefixes: ["o3-mini"],
            rate: ModelPricingRate(inputPerMillionUSD: 1.10, cacheReadPerMillionUSD: 0.55, outputPerMillionUSD: 4.40)
        ),
        Rule(
            prefixes: ["o3-pro"],
            rate: ModelPricingRate(inputPerMillionUSD: 20.00, cacheReadPerMillionUSD: 5.00, outputPerMillionUSD: 80.00)
        ),
        Rule(
            prefixes: ["o3"],
            rate: ModelPricingRate(inputPerMillionUSD: 2.00, cacheReadPerMillionUSD: 0.50, outputPerMillionUSD: 8.00)
        ),
        Rule(
            prefixes: ["o1-mini"],
            rate: ModelPricingRate(inputPerMillionUSD: 1.10, cacheReadPerMillionUSD: 0.55, outputPerMillionUSD: 4.40)
        ),
        Rule(
            prefixes: ["o1-pro"],
            rate: ModelPricingRate(inputPerMillionUSD: 150.00, cacheReadPerMillionUSD: 75.00, outputPerMillionUSD: 600.00)
        ),
        Rule(
            prefixes: ["o1"],
            rate: ModelPricingRate(inputPerMillionUSD: 15.00, cacheReadPerMillionUSD: 7.50, outputPerMillionUSD: 60.00)
        ),

        // Anthropic Claude family
        Rule(
            prefixes: ["claude-opus-4-6", "claude-opus-4.6", "claude-opus-4-5", "claude-opus-4.5"],
            rate: ModelPricingRate(
                inputPerMillionUSD: 5.00,
                cacheReadPerMillionUSD: 0.50,
                cacheWritePerMillionUSD: 6.25,
                outputPerMillionUSD: 25.00
            )
        ),
        Rule(
            prefixes: ["claude-opus-4", "claude-4-opus", "claude-3-opus"],
            rate: ModelPricingRate(
                inputPerMillionUSD: 15.00,
                cacheReadPerMillionUSD: 1.50,
                cacheWritePerMillionUSD: 18.75,
                outputPerMillionUSD: 75.00
            )
        ),
        Rule(
            prefixes: [
                "claude-sonnet-4", "claude-4-sonnet",
                "claude-3-7-sonnet", "claude-3.7-sonnet",
                "claude-3-5-sonnet", "claude-3.5-sonnet",
                "claude-3-sonnet",
            ],
            rate: ModelPricingRate(
                inputPerMillionUSD: 3.00,
                cacheReadPerMillionUSD: 0.30,
                cacheWritePerMillionUSD: 3.75,
                outputPerMillionUSD: 15.00
            )
        ),
        Rule(
            prefixes: ["claude-haiku-4-5", "claude-haiku-4.5"],
            rate: ModelPricingRate(
                inputPerMillionUSD: 1.00,
                cacheReadPerMillionUSD: 0.10,
                cacheWritePerMillionUSD: 1.25,
                outputPerMillionUSD: 5.00
            )
        ),
        Rule(
            prefixes: ["claude-haiku-4", "claude-3-5-haiku", "claude-3.5-haiku"],
            rate: ModelPricingRate(
                inputPerMillionUSD: 0.80,
                cacheReadPerMillionUSD: 0.08,
                cacheWritePerMillionUSD: 1.00,
                outputPerMillionUSD: 4.00
            )
        ),
        Rule(
            prefixes: ["claude-3-haiku"],
            rate: ModelPricingRate(
                inputPerMillionUSD: 0.25,
                cacheReadPerMillionUSD: 0.03,
                cacheWritePerMillionUSD: 0.30,
                outputPerMillionUSD: 1.25
            )
        ),

        // Alibaba Qwen / Bailian family
        Rule(
            prefixes: ["qwen3-coder-flash", "qwen3-flash", "qwen-flash", "qwen-turbo"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.05, cacheReadPerMillionUSD: 0.01, outputPerMillionUSD: 0.20)
        ),
        Rule(
            prefixes: ["qwen3-coder-plus", "qwen3-coder", "qwen-coder-plus", "qwen2.5-coder"],
            rate: ModelPricingRate(inputPerMillionUSD: 1.00, cacheReadPerMillionUSD: 0.20, outputPerMillionUSD: 5.00)
        ),
        Rule(
            prefixes: ["qwen3-max", "qwen-max"],
            rate: ModelPricingRate(inputPerMillionUSD: 1.20, cacheReadPerMillionUSD: 0.24, outputPerMillionUSD: 6.00)
        ),
        Rule(
            prefixes: ["qwen3.5-plus", "qwen3-plus", "qwen-plus", "qwq"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.40, cacheReadPerMillionUSD: 0.08, outputPerMillionUSD: 1.20)
        ),

        // DeepSeek family
        Rule(
            prefixes: ["deepseek-reasoner", "deepseek-r1"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.55, cacheReadPerMillionUSD: 0.14, outputPerMillionUSD: 2.19)
        ),
        Rule(
            prefixes: ["deepseek-chat", "deepseek-v3"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.27, cacheReadPerMillionUSD: 0.07, outputPerMillionUSD: 1.10)
        ),

        // Google Gemini family
        Rule(
            prefixes: ["gemini-3.1-pro", "gemini-3-pro", "gemini-2.5-pro"],
            rate: ModelPricingRate(inputPerMillionUSD: 1.25, cacheReadPerMillionUSD: 0.31, outputPerMillionUSD: 10.00)
        ),
        Rule(
            prefixes: ["gemini-2.5-flash-lite", "gemini-2.0-flash-lite"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.10, cacheReadPerMillionUSD: 0.025, outputPerMillionUSD: 0.40)
        ),
        Rule(
            prefixes: ["gemini-3-flash", "gemini-2.5-flash", "gemini-2.0-flash"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.30, cacheReadPerMillionUSD: 0.075, outputPerMillionUSD: 2.50)
        ),

        // GLM / Kimi / MiniMax (Bailian & OpenAI-compatible relays)
        Rule(
            prefixes: ["glm-5", "glm-4.7", "glm-4.6", "glm-4.5"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.60, cacheReadPerMillionUSD: 0.12, outputPerMillionUSD: 2.20)
        ),
        Rule(
            prefixes: ["kimi-k2"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.60, cacheReadPerMillionUSD: 0.15, outputPerMillionUSD: 2.50)
        ),
        Rule(
            prefixes: ["minimax-m2"],
            rate: ModelPricingRate(inputPerMillionUSD: 0.30, cacheReadPerMillionUSD: 0.03, outputPerMillionUSD: 1.20)
        ),
    ]

    public static func rate(forModel rawModel: String?) -> ModelPricingRate? {
        guard let normalized = normalizeModelName(rawModel) else { return nil }
        for rule in rules {
            for prefix in rule.prefixes {
                if matchesPrefix(normalized, prefix: prefix) {
                    return rule.rate
                }
            }
        }
        return nil
    }

    public static func resolveRate(mappedModel: String?, requestedModel: String?) -> ModelPricingRate? {
        if let mappedRate = rate(forModel: mappedModel) {
            return mappedRate
        }
        return rate(forModel: requestedModel)
    }

    public static func estimateCostUSD(
        mappedModel: String?,
        requestedModel: String?,
        usage: NormalizedTokenUsage
    ) -> Double? {
        guard let rate = resolveRate(mappedModel: mappedModel, requestedModel: requestedModel) else {
            return nil
        }
        return estimateCostUSD(rate: rate, usage: usage)
    }

    public static func estimateCostUSD(
        rate: ModelPricingRate,
        usage: NormalizedTokenUsage
    ) -> Double {
        let inputCost = Double(usage.uncachedInputTokens) * rate.inputPerMillionUSD
        let cacheReadCost = Double(usage.cacheReadTokens) * rate.cacheReadPerMillionUSD
        let cacheWriteCost = Double(usage.cacheWriteTokens) * rate.cacheWritePerMillionUSD
        let outputCost = Double(usage.outputTokens) * rate.outputPerMillionUSD
        return (inputCost + cacheReadCost + cacheWriteCost + outputCost) / 1_000_000.0
    }

    static func normalizeModelName(_ rawModel: String?) -> String? {
        guard var cleaned = rawModel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !cleaned.isEmpty
        else {
            return nil
        }
        if let slashIdx = cleaned.lastIndex(of: "/") {
            cleaned = String(cleaned[cleaned.index(after: slashIdx)...])
        }
        if let colonIdx = cleaned.firstIndex(of: ":") {
            cleaned = String(cleaned[..<colonIdx])
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func matchesPrefix(_ model: String, prefix: String) -> Bool {
        guard model.hasPrefix(prefix) else { return false }
        if model.count == prefix.count {
            return true
        }
        let nextChar = model[model.index(model.startIndex, offsetBy: prefix.count)]
        return nextChar == "-" || nextChar == "." || nextChar == "_"
    }
}
