import Foundation
import os

/// 各平台登入與額度服務共用的失敗處理。
enum HTTPFailure {
    private static let logger = Logger(subsystem: "com.huangyouci.AspaceI", category: "Quota")

    /// 伺服器要求等的秒數；沒給或看不懂時為 0，由 `QuotaBackoff` 自己決定間隔。
    static func retryAfter(_ response: HTTPURLResponse) -> TimeInterval {
        response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init).map { max($0, 0) } ?? 0
    }

    /// 畫面上只有狀態碼，分不出是帳號、方案還是頻率的問題；伺服器給的原因記進系統紀錄。
    static func log(_ caller: String, request: URLRequest, response: HTTPURLResponse, body: Data) {
        let retryAfter = response.value(forHTTPHeaderField: "Retry-After") ?? "–"
        logger.error("\(caller, privacy: .public) | \(request.url?.host() ?? "", privacy: .public)\(request.url?.path() ?? "", privacy: .public) 回 \(response.statusCode)，Retry-After \(retryAfter, privacy: .public)，\(reason(body), privacy: .public)")
    }

    /// 只取錯誤代碼與說明，不記整份回應。Anthropic 與 Google API 的 `error` 是物件，OAuth 標準格式是字串。
    static func reason(_ body: Data) -> String {
        let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let error = root?["error"] as? [String: Any]
        let parts = [
            root?["error"] as? String ?? error?["type"] as? String ?? error?["status"] as? String,
            error?["message"] as? String ?? root?["error_description"] as? String
        ]
        return String(parts.compactMap { $0 }.joined(separator: "：").prefix(200))
    }
}
