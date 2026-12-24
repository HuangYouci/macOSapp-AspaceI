import Foundation
import os

enum UsagePricingError: Error, Equatable {
    case invalidTable, requestFailed(Int)
}

/// 讓價格表自己保持最新：App 內建一份，執行中定時向 LiteLLM 抓新的，存在 `storeDirectory`。
/// 只下載公開檔案，不送出任何用量或帳號資料。抓不到時沿用手上最新的一份。
actor UsagePricingService {
    static let shared = UsagePricingService()

    static let fileName = "model-prices.json"
    static let source = "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"
    /// 新模型上市後，LiteLLM 通常幾小時到一天內補上，一天查四次就跟得上。
    static let checkInterval: TimeInterval = 6 * 3_600
    static let retryInterval: TimeInterval = 30 * 60
    /// 少於這個數代表抓到的不是完整的表（2026-12 約 150 個）。
    static let minimumModelCount = 50

    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// 存檔內容。`etag` 用來問「有沒有變」，沒變就不重新下載。
    private struct Stored: Codable {
        var table: UsagePricing.Table
        var etag: String?
        var checkedAt: Date
    }

    private let bundled: UsagePricing.Table
    private let fetch: Fetch
    private let directory: URL?
    private let logger = Logger(subsystem: "com.huangyouci.AspaceI", category: "Pricing")
    private var table: UsagePricing.Table?
    private var etag: String?
    private var nextCheck = Date.distantPast

    init(
        bundled: UsagePricing.Table = UsagePricing.bundled.table,
        directory: URL? = UsagePricingService.defaultDirectory,
        fetch: @escaping Fetch = UsagePricingService.download
    ) {
        self.bundled = bundled
        self.directory = directory
        self.fetch = fetch
    }

    static var defaultDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "AspaceI", directoryHint: .isDirectory)
    }

    func current() -> UsagePricing {
        UsagePricing(table: loadedTable())
    }

    /// 到了該檢查的時間才連網。回傳單價有沒有變，有變才需要重算費用。
    func refreshIfNeeded(now: Date = .now) async -> Bool {
        let previous = loadedTable()
        guard now >= nextCheck else { return false }
        // 等待網路時 actor 可能被重入，先把下次時間往後推，同一時間只會有一個請求。
        nextCheck = now.addingTimeInterval(Self.retryInterval)
        do {
            guard let url = URL(string: Self.source) else { throw UsagePricingError.invalidTable }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            let (data, response) = try await fetch(request)
            var updated = previous
            switch response.statusCode {
            case 200:
                let models = try LiteLLMPriceParser.parse(data)
                guard models.count >= Self.minimumModelCount else { throw UsagePricingError.invalidTable }
                // 已從 LiteLLM 下架的舊模型保留舊價，過去的用量才算得出來。
                updated.models.merge(models) { _, new in new }
                etag = response.value(forHTTPHeaderField: "ETag")
            case 304:
                break
            default:
                throw UsagePricingError.requestFailed(response.statusCode)
            }
            updated.source = Self.source
            updated.fetchedAt = Self.day(now)
            table = updated
            nextCheck = now.addingTimeInterval(Self.checkInterval)
            save(Stored(table: updated, etag: etag, checkedAt: now))
            return updated.models != previous.models
        } catch {
            logger.error("UsagePricingService.refreshIfNeeded | 價格表更新失敗，沿用 \(previous.fetchedAt, privacy: .public) 的版本：\(String(describing: error), privacy: .public)")
            return false
        }
    }

    // MARK: - 存取

    private func loadedTable() -> UsagePricing.Table {
        if let table { return table }
        let stored = load()
        let resolved = Self.combining(bundled: bundled, stored: stored?.table)
        table = resolved
        etag = stored?.etag
        nextCheck = stored.map { $0.checkedAt.addingTimeInterval(Self.checkInterval) } ?? .distantPast
        return resolved
    }

    /// 兩份都有的模型用日期較新的那份；App 更新後內建的可能比上次抓的還新。
    static func combining(bundled: UsagePricing.Table, stored: UsagePricing.Table?) -> UsagePricing.Table {
        guard let stored else { return bundled }
        let storedIsNewer = stored.fetchedAt >= bundled.fetchedAt
        var result = storedIsNewer ? stored : bundled
        result.models.merge(storedIsNewer ? bundled.models : stored.models) { newer, _ in newer }
        return result
    }

    /// 讀不出來就當作沒有：這份檔案隨時可以重新下載。
    private func load() -> Stored? {
        guard let url = directory?.appending(path: Self.fileName), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Stored.self, from: data)
    }

    private func save(_ stored: Stored) {
        guard let directory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(stored).write(to: directory.appending(path: Self.fileName), options: [.atomic])
        } catch {
            logger.error("UsagePricingService.save | 價格表存檔失敗：\(error.localizedDescription, privacy: .public)")
        }
    }

    private static func day(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    /// 開壓縮後約 350 KB。用不留快取的 session，磁碟上不多存一份。
    static func download(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UsagePricingError.invalidTable }
        return (data, http)
    }
}
