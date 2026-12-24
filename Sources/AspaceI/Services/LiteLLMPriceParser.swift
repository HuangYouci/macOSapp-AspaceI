import Foundation

/// 把 LiteLLM 的公開價格表轉成 AspaceI 的格式，只留 Claude 與 GPT。
/// 規則與 `dev-only/usage-stats/update-pricing.py`（產生內建價格表）相同，改一邊要一起改。
enum LiteLLMPriceParser {
    /// 每個 token 超過這個美元數就不是合理的牌價（等於每百萬 token 一千美元）。
    /// 社群維護的表偶爾會把單位填錯，這種列寧可不收，沿用手上的舊價。
    static let maximumPrice = 1e-3

    static func parse(_ data: Data) throws -> [String: UsagePricing.Price] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw UsagePricingError.invalidTable }
        var models: [String: UsagePricing.Price] = [:]
        var chatGPTOnly: [String: UsagePricing.Price] = [:]
        for (key, value) in root {
            let hasPrefix = key.hasPrefix("chatgpt/")
            let name = hasPrefix ? String(key.dropFirst("chatgpt/".count)) : key
            guard !name.contains("/"), name.hasPrefix("claude-") || name.hasPrefix("gpt-"),
                  let entry = value as? [String: Any], let price = price(entry) else { continue }
            if hasPrefix { chatGPTOnly[name] = price } else { models[name] = price }
        }
        // 沒有前綴的版本優先；只有 chatgpt/ 版本的才用它。
        return models.merging(chatGPTOnly) { direct, _ in direct }
    }

    private static func price(_ entry: [String: Any]) -> UsagePricing.Price? {
        func value(_ field: String) -> Double? {
            guard let number = (entry[field] as? NSNumber)?.doubleValue, (0...maximumPrice).contains(number) else { return nil }
            return number
        }
        guard let input = value("input_cost_per_token"), let output = value("output_cost_per_token") else { return nil }
        var price = UsagePricing.Price(
            input: input,
            output: output,
            cacheRead: value("cache_read_input_token_cost"),
            cacheWrite: value("cache_creation_input_token_cost"),
            cacheWrite1h: value("cache_creation_input_token_cost_above_1hr")
        )
        if let threshold = entry.keys.compactMap(contextThreshold(fromKey:)).min() {
            price.threshold = threshold * 1_000
            price.inputAbove = value("input_cost_per_token_above_\(threshold)k_tokens")
            price.outputAbove = value("output_cost_per_token_above_\(threshold)k_tokens")
            price.cacheReadAbove = value("cache_read_input_token_cost_above_\(threshold)k_tokens")
            price.cacheWriteAbove = value("cache_creation_input_token_cost_above_\(threshold)k_tokens")
            price.cacheWrite1hAbove = value("cache_creation_input_token_cost_above_1hr_above_\(threshold)k_tokens")
        }
        return price
    }

    /// `input_cost_per_token_above_272k_tokens` → 272；帶 `_priority`、`_batches` 等尾碼的不是標準價，不算。
    private static func contextThreshold(fromKey key: String) -> Int? {
        let prefix = "input_cost_per_token_above_", suffix = "k_tokens"
        guard key.hasPrefix(prefix), key.hasSuffix(suffix), key.count > prefix.count + suffix.count else { return nil }
        return Int(key.dropFirst(prefix.count).dropLast(suffix.count))
    }
}
