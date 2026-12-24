import Foundation
import Testing
@testable import AspaceI

struct LiteLLMPriceParserTests {
    @Test("只留 Claude 與 GPT，其他供應商與沒有單價的略過；chatgpt/ 版本只在沒有正式版本時採用")
    func filtersModels() throws {
        let models = try LiteLLMPriceParser.parse(Data(#"""
        {
          "sample_spec": {"input_cost_per_token": "說明文字"},
          "claude-opus-5-6": {"input_cost_per_token": 4e-06, "output_cost_per_token": 2e-05, "cache_read_input_token_cost": 2e-07, "cache_creation_input_token_cost": 5e-06, "cache_creation_input_token_cost_above_1hr": 8e-06},
          "bedrock/claude-opus-5-6": {"input_cost_per_token": 9e-06, "output_cost_per_token": 9e-05},
          "gemini-4-neon": {"input_cost_per_token": 1e-06, "output_cost_per_token": 1e-06},
          "gpt-a": {"input_cost_per_token": 1e-06, "output_cost_per_token": 2e-06},
          "chatgpt/gpt-a": {"input_cost_per_token": 7e-06, "output_cost_per_token": 7e-06},
          "chatgpt/gpt-b": {"input_cost_per_token": 3e-06, "output_cost_per_token": 4e-06},
          "chatgpt/gpt-free": {}
        }
        """#.utf8))
        #expect(models == [
            "claude-opus-5-6": .init(input: 4e-6, output: 2e-5, cacheRead: 2e-7, cacheWrite: 5e-6, cacheWrite1h: 8e-6),
            "gpt-a": .init(input: 1e-6, output: 2e-6),
            "gpt-b": .init(input: 3e-6, output: 4e-6)
        ])
    }

    @Test("讀出長上下文的門檻與各項較高價格，不把 priority 當標準價")
    func readsContextTier() throws {
        let models = try LiteLLMPriceParser.parse(Data(#"""
        {"claude-haiku-5-5": {
          "input_cost_per_token": 1e-07, "output_cost_per_token": 5e-07,
          "input_cost_per_token_above_50k_tokens_priority": 9e-07,
          "input_cost_per_token_above_100k_tokens": 5e-07, "output_cost_per_token_above_100k_tokens": 2.5e-06,
          "cache_read_input_token_cost_above_100k_tokens": 5e-08, "cache_creation_input_token_cost_above_100k_tokens": 6.25e-07,
          "cache_creation_input_token_cost_above_1hr_above_100k_tokens": 1e-06
        }}
        """#.utf8))
        #expect(models["claude-haiku-5-5"] == .init(input: 1e-7, output: 5e-7, threshold: 100_000, inputAbove: 5e-7, outputAbove: 2.5e-6, cacheReadAbove: 5e-8, cacheWriteAbove: 6.25e-7, cacheWrite1hAbove: 1e-6))
    }

    @Test("單位填錯的離譜價格不收")
    func rejectsImplausiblePrices() throws {
        let models = try LiteLLMPriceParser.parse(Data(#"{"gpt-a": {"input_cost_per_token": 4, "output_cost_per_token": 20}, "gpt-b": {"input_cost_per_token": -1e-06, "output_cost_per_token": 1e-06}}"#.utf8))
        #expect(models.isEmpty)
    }
}

struct UsagePricingServiceTests {
    /// 依序回傳預先排好的回應，並記下收到的請求。
    private actor Server {
        private var responses: [(status: Int, body: Data, etag: String?)]
        private(set) var requests: [URLRequest] = []

        init(_ responses: [(status: Int, body: Data, etag: String?)]) { self.responses = responses }

        func respond(to request: URLRequest) throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            guard !responses.isEmpty, let url = request.url else { throw URLError(.notConnectedToInternet) }
            let next = responses.removeFirst()
            let response = try #require(HTTPURLResponse(url: url, statusCode: next.status, httpVersion: nil, headerFields: next.etag.map { ["ETag": $0] }))
            return (next.body, response)
        }
    }

    private let start = Date(timeIntervalSince1970: 1_798_128_000)
    private let bundled = UsagePricing.Table(source: "內建", fetchedAt: "2026-12-01", models: [
        "claude-old": .init(input: 1e-6, output: 1e-6),
        "gpt-0": .init(input: 9e-6, output: 9e-6)
    ])

    private func table(newModel: String? = nil) throws -> Data {
        var root: [String: Any] = [:]
        for index in 0..<UsagePricingService.minimumModelCount {
            root["gpt-\(index)"] = ["input_cost_per_token": 1e-6, "output_cost_per_token": 2e-6]
        }
        if let newModel { root[newModel] = ["input_cost_per_token": 4e-6, "output_cost_per_token": 2e-5] }
        return try JSONSerialization.data(withJSONObject: root)
    }

    private func withDirectory(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "UsagePricingServiceTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    private func service(_ directory: URL, _ server: Server) -> UsagePricingService {
        UsagePricingService(bundled: bundled, directory: directory) { try await server.respond(to: $0) }
    }

    @Test("抓到新表就套用，下架的舊模型保留舊價；重開 App 直接用上次抓的")
    func updatesAndPersists() async throws {
        try await withDirectory { directory in
            let server = Server([(200, try table(newModel: "claude-new"), "v1")])
            let first = service(directory, server)
            #expect(await first.current().price(for: "claude-new") == nil)
            #expect(await first.refreshIfNeeded(now: start))
            let pricing = await first.current()
            #expect(pricing.price(for: "claude-new")?.input == 4e-6)
            #expect(pricing.price(for: "claude-old")?.input == 1e-6)
            #expect(pricing.price(for: "gpt-0")?.input == 1e-6)

            let reopened = service(directory, server)
            #expect(await reopened.current().price(for: "claude-new") != nil)
            #expect(await reopened.refreshIfNeeded(now: start.addingTimeInterval(60)) == false)
            #expect(await server.requests.count == 1)
        }
    }

    @Test("間隔到了才再問；內容沒變時帶著 ETag 問，不重算、只更新日期")
    func checksPeriodically() async throws {
        try await withDirectory { directory in
            let server = Server([(200, try table(), "v1"), (304, Data(), nil)])
            let service = service(directory, server)
            #expect(await service.refreshIfNeeded(now: start))
            let before = await service.current().table
            #expect(await service.refreshIfNeeded(now: start.addingTimeInterval(UsagePricingService.checkInterval - 1)) == false)
            #expect(await server.requests.count == 1)
            #expect(await service.refreshIfNeeded(now: start.addingTimeInterval(2 * 86_400)) == false)
            #expect(await server.requests.last?.value(forHTTPHeaderField: "If-None-Match") == "v1")
            let after = await service.current().table
            #expect(after.models == before.models)
            #expect(after.fetchedAt > before.fetchedAt)
        }
    }

    @Test("斷線、伺服器錯誤或內容不完整時沿用手上的價格，半小時後再試")
    func keepsPricesOnFailure() async throws {
        try await withDirectory { directory in
            let partial = Data(#"{"gpt-0": {"input_cost_per_token": 5e-06, "output_cost_per_token": 5e-06}}"#.utf8)
            let server = Server([(500, Data(), nil), (200, partial, "壞的"), (200, Data("<html>".utf8), nil), (200, try table(), "v1")])
            let service = service(directory, server)
            for attempt in 0..<3 {
                let now = start.addingTimeInterval(Double(attempt) * UsagePricingService.retryInterval)
                #expect(await service.refreshIfNeeded(now: now) == false)
                #expect(await service.current().table == bundled)
            }
            #expect(await service.refreshIfNeeded(now: start.addingTimeInterval(3 * UsagePricingService.retryInterval)))
            #expect(await server.requests.last?.value(forHTTPHeaderField: "If-None-Match") == nil)
        }
    }

    @Test("App 更新後內建的表比較新時以內建的為準")
    func prefersNewerTable() {
        let stored = UsagePricing.Table(source: "s", fetchedAt: "2026-11-01", models: [
            "gpt-0": .init(input: 1e-6, output: 1e-6),
            "claude-gone": .init(input: 2e-6, output: 2e-6)
        ])
        let older = UsagePricingService.combining(bundled: bundled, stored: stored)
        #expect(older.fetchedAt == "2026-12-01")
        #expect(older.models["gpt-0"]?.input == 9e-6)
        #expect(older.models["claude-gone"]?.input == 2e-6)
        var newer = stored
        newer.fetchedAt = "2026-12-24"
        #expect(UsagePricingService.combining(bundled: bundled, stored: newer).models["gpt-0"]?.input == 1e-6)
    }
}
