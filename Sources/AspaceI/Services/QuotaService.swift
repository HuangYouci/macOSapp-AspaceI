import Foundation
import os

final class QuotaService: Sendable {
    static let shared = QuotaService()
    private static let logger = Logger(subsystem: "com.huangyouci.AspaceI", category: "Quota")
    private init() {}

    func fetch(for account: Account, credentialData: Data) async throws -> QuotaSnapshot {
        switch account.platform {
        case .codex:
            return try await fetchCodex(data: credentialData)
        case .claude:
            return try await fetchClaude(data: credentialData, account: account)
        case .antigravity:
            return try await fetchAntigravity(data: credentialData, account: account)
        }
    }

    // MARK: Antigravity

    /// Antigravity 的 cloud code 後端有兩個：GCP ToS 帳號走 prod，其餘（含所有消費者方案）走 daily。
    /// 問錯後端不會報錯，只會回一份沒有任何使用紀錄的額度（永遠 100%、重置時間是「現在 + 視窗長度」）。
    /// 判定順序沿用 cockpit-tools 的 `resolve_cloud_code_base_url` 與 `create_oauth_info_with_metadata`。
    static let antigravityProdHost = "https://cloudcode-pa.googleapis.com"
    static let antigravityDailyHost = "https://daily-cloudcode-pa.googleapis.com"

    /// `standard-tier` 才是 GCP ToS；gmail／googlemail 位址一律不是，即使 tier 對得上。
    static func antigravityHost(tierID: String?, email: String?) -> String {
        if let email = email?.lowercased(), email.hasSuffix("@gmail.com") || email.hasSuffix("@googlemail.com") {
            return antigravityDailyHost
        }
        return tierID?.lowercased() == "standard-tier" ? antigravityProdHost : antigravityDailyHost
    }

    private func fetchAntigravity(data: Data, account: Account) async throws -> QuotaSnapshot {
        let root = try jsonObject(data)
        let token: String
        if let refreshToken = string(in: root, paths: [["refresh_token"], ["token", "refresh_token"], ["refreshToken"]]) {
            token = try await refreshGoogleAccessToken(refreshToken)
        } else if let accessToken = string(in: root, paths: [["access_token"], ["token", "access_token"], ["accessToken"]]) {
            token = accessToken
        } else {
            throw QuotaError.missingToken
        }
        let identity = try? await requestJSON(url: try endpoint("https://www.googleapis.com/oauth2/v2/userinfo"), token: token)["email"] as? String
        let email = identity ?? account.email
        // tier 每輪都查：它同時決定後端與方案，而帳號第一次出現時手上還沒有 tier。
        let assist = await antigravityCodeAssist(token: token, host: Self.antigravityHost(tierID: account.tierID, email: email))
        let tierID = assist.flatMap(Self.parseAntigravityTierID)
        let host = Self.antigravityHost(tierID: tierID ?? account.tierID, email: email)
        let project = string(in: root, paths: [["project_id"], ["token", "project_id"], ["projectId"]])
            ?? assist?["cloudaicompanionProject"] as? String
        let body = try JSONSerialization.data(withJSONObject: project.map { ["project": $0] } ?? [:])
        let summary = try await sendJSON(antigravityRequest(host: host, method: "retrieveUserQuotaSummary", token: token, body: body))
        // 摘要沒有 Gemini 群組的帳號，Gemini 額度只剩逐模型的比例，要另外問。
        let modelQuota = Self.antigravitySummaryHasGemini(summary)
            ? nil
            : try await sendJSON(antigravityRequest(host: host, method: "retrieveUserQuota", token: token, body: body))
        var snapshot = try Self.parseAntigravityQuota(summary, modelQuota: modelQuota)
        snapshot.identity = identity
        snapshot.tierID = tierID
        snapshot.plan = assist.flatMap(Self.parseAntigravityPlan) ?? account.planName
        return snapshot
    }

    private func antigravityRequest(host: String, method: String, token: String, body: Data) throws -> URLRequest {
        var request = URLRequest(url: try endpoint("\(host)/v1internal:\(method)"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("antigravity", forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        return request
    }

    private func antigravityCodeAssist(token: String, host: String) async -> [String: Any]? {
        guard let url = URL(string: "\(host)/v1internal:loadCodeAssist") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("antigravity", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(#"{"metadata":{"ideType":"ANTIGRAVITY","platform":"PLATFORM_UNSPECIFIED","pluginType":"GEMINI"}}"#.utf8)
        return try? await sendJSON(request)
    }

    static func parseAntigravityTierID(_ value: [String: Any]) -> String? {
        let id = ((value["paidTier"] as? [String: Any])?["id"] ?? (value["currentTier"] as? [String: Any])?["id"]) as? String
        guard let id, !id.isEmpty else { return nil }
        return id
    }

    /// 付費方案優先；tier id 例如 `free-tier`、`g1-pro-tier`、`g1-ultra-tier`。
    static func parseAntigravityPlan(_ value: [String: Any]) -> String? {
        let id = ((value["paidTier"] as? [String: Any])?["id"] ?? (value["currentTier"] as? [String: Any])?["id"]) as? String
        guard let id = id?.lowercased() else { return nil }
        if id.contains("ultra") { return "Ultra" }
        if id.contains("pro") { return "Pro" }
        if id.contains("free") { return "Free" }
        if id.contains("standard") { return "Standard" }
        return nil
    }

    private func refreshGoogleAccessToken(_ refreshToken: String) async throws -> String {
        var request = URLRequest(url: try endpoint("https://oauth2.googleapis.com/token"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "client_id", value: OAuthClient.antigravityID),
            URLQueryItem(name: "client_secret", value: OAuthClient.antigravitySecret),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        request.httpBody = Data((components.percentEncodedQuery ?? "").utf8)
        let value = try await sendJSON(request, failure: .tokenExpired)
        guard let token = value["access_token"] as? String, !token.isEmpty else { throw QuotaError.tokenExpired }
        return token
    }

    static func antigravitySummaryHasGemini(_ summary: [String: Any]) -> Bool {
        antigravityGroup(in: summary, prefix: "gemini") != nil
    }

    private static func antigravityGroup(in summary: [String: Any], prefix: String) -> [String: Any]? {
        (summary["groups"] as? [[String: Any]] ?? []).first { group in
            (group["buckets"] as? [[String: Any]] ?? []).contains { ($0["bucketId"] as? String)?.hasPrefix(prefix) == true }
        }
    }

    /// 這一欄一律是 Gemini 的額度，來源依序為：
    /// 1. 摘要的 Gemini 群組（段＋週）。
    /// 2. 摘要沒有 Gemini 群組時，`retrieveUserQuota` 逐模型的單一比例。2026-12 起部分 Pro 帳號如此，
    ///    官方 App 的額度頁也只剩 Claude／GPT 一組，Gemini 只在模型選單顯示。
    /// 3. 兩者都沒有 Gemini 時才用 Claude／GPT 群組（`3p-*`），不退回其他不認得的群組。
    static func parseAntigravityQuota(_ summary: [String: Any], modelQuota: [String: Any]? = nil, now: Date = .now) throws -> QuotaSnapshot {
        let windows: [QuotaWindow]
        if let group = antigravityGroup(in: summary, prefix: "gemini") {
            windows = antigravityBucketWindows(group)
        } else if let window = antigravityGeminiModelWindow(modelQuota, now: now) {
            windows = [window]
        } else if let group = antigravityGroup(in: summary, prefix: "3p") {
            windows = antigravityBucketWindows(group)
        } else {
            windows = []
        }
        guard !windows.isEmpty else { throw QuotaError.invalidResponse }
        return QuotaSnapshot(windows: Self.normalisingCappedFiveHour(windows, now: now), fetchedAt: .now)
    }

    private static func antigravityBucketWindows(_ group: [String: Any]) -> [QuotaWindow] {
        var windows: [QuotaWindow] = []
        for bucket in group["buckets"] as? [[String: Any]] ?? [] {
            guard let id = bucket["bucketId"] as? String,
                  let fraction = bucket["remainingFraction"] as? NSNumber,
                  bucket["disabled"] as? Bool != true else { continue }
            let kind: QuotaWindow.Kind = switch bucket["window"] as? String ?? "" {
            case "5h": .fiveHour
            case "weekly": .week
            default: id.hasSuffix("5h") ? .fiveHour : id.hasSuffix("weekly") ? .week : .other
            }
            guard kind != .other else { continue }
            windows.append(QuotaWindow(
                id: id,
                title: kind.shortTitle,
                remainingPercentage: Int((fraction.doubleValue * 100).rounded()),
                resetsAt: (bucket["resetTime"] as? String).flatMap(parseISODate),
                kind: kind
            ))
        }
        return windows
    }

    /// 逐模型的比例沒有標時窗。2026-12-03 實測 Pro 帳號：Gemini 各模型同一個比例，重置時間正好是
    /// 該段第一次使用加 5 小時，沒用過時是「現在 + 5 小時」，所以重置在五小時內（含誤差）算段，更遠才算週。
    private static func antigravityGeminiModelWindow(_ modelQuota: [String: Any]?, now: Date) -> QuotaWindow? {
        let buckets = (modelQuota?["buckets"] as? [[String: Any]] ?? []).filter {
            ($0["modelId"] as? String)?.hasPrefix("gemini-") == true && $0["remainingFraction"] is NSNumber
        }
        guard let tightest = buckets.min(by: {
            ($0["remainingFraction"] as? NSNumber)?.doubleValue ?? 1 < ($1["remainingFraction"] as? NSNumber)?.doubleValue ?? 1
        }), let fraction = tightest["remainingFraction"] as? NSNumber else { return nil }
        let resetsAt = (tightest["resetTime"] as? String).flatMap(parseISODate)
        let kind: QuotaWindow.Kind = (resetsAt.map { $0.timeIntervalSince(now) <= 5 * 3_600 + 600 } ?? true) ? .fiveHour : .week
        return QuotaWindow(
            id: "gemini-models-\(kind.rawValue)",
            title: kind.shortTitle,
            remainingPercentage: Int((fraction.doubleValue * 100).rounded()),
            resetsAt: resetsAt,
            kind: kind
        )
    }

    /// 週限額用完時，5h 桶會回週的重置時間與被壓住的比例，照抄會讓「段」欄倒數好幾天。
    /// 判定沿用 cockpit-tools 的 `getAntigravityQuotaDisplayItems`，但多要求 5h 的重置時間不早於週的：
    /// 沒用過的 5h 視窗本來就會回「現在 + 5 小時」，單看「距今超過五小時」會在邊界上誤判，
    /// 把還在走的倒數抹掉（2026-09-18 實測：5h 重置 5.08 小時後、週重置 6.2 小時後，兩個都還沒被壓住）。
    static func normalisingCappedFiveHour(_ windows: [QuotaWindow], now: Date) -> [QuotaWindow] {
        guard let weeklyReset = windows.first(where: { $0.kind == .week })?.resetsAt else { return windows }
        return windows.map { window in
            guard window.kind == .fiveHour,
                  let resetsAt = window.resetsAt,
                  resetsAt.timeIntervalSince(now) > 5 * 3_600,
                  resetsAt >= weeklyReset else { return window }
            return QuotaWindow(
                id: window.id,
                title: window.title,
                remainingPercentage: 100,
                resetsAt: nil,
                kind: window.kind,
                group: window.group
            )
        }
    }

    // MARK: Codex

    private func fetchCodex(data: Data) async throws -> QuotaSnapshot {
        let root = try jsonObject(data)
        guard let token = string(in: root, paths: [["tokens", "access_token"], ["access_token"]]) else { throw QuotaError.missingToken }
        let value = try await requestJSON(url: try endpoint("https://chatgpt.com/backend-api/wham/usage"), token: token)
        return try Self.parseCodexQuota(value)
    }

    static func parseCodexQuota(_ value: [String: Any]) throws -> QuotaSnapshot {
        let rate = value["rate_limit"] as? [String: Any]
        let windows = [
            parseCodexWindow(rate?["primary_window"], fallback: .fiveHour),
            parseCodexWindow(rate?["secondary_window"], fallback: .week)
        ].compactMap { $0 }
        guard !windows.isEmpty else { throw QuotaError.invalidResponse }
        return QuotaSnapshot(windows: windows, fetchedAt: .now, identity: value["email"] as? String, plan: (value["plan_type"] as? String).flatMap(codexPlanName))
    }

    /// Pro 分 5x（prolite）與 20x（promax）；API 只回 `pro` 時沿用 cockpit-tools 的判定視為 20x。
    static func codexPlanName(_ raw: String) -> String? {
        switch raw.lowercased().replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-") {
        case "free": "Free"
        case "go": "Go"
        case "plus": "Plus"
        case "prolite", "pro-lite", "pro-5x", "codex-pro-5x": "Pro 5x"
        case "pro", "promax", "pro-max", "pro-20x", "codex-pro-20x": "Pro 20x"
        case "team": "Team"
        case "business": "Business"
        case "enterprise": "Enterprise"
        case "edu", "education": "Edu"
        default: nil
        }
    }

    private static func parseCodexWindow(_ raw: Any?, fallback: QuotaWindow.Kind) -> QuotaWindow? {
        guard let value = raw as? [String: Any], let used = value["used_percent"] as? NSNumber else { return nil }
        let kind = (value["limit_window_seconds"] as? NSNumber).map { QuotaWindow.Kind.from(seconds: $0.doubleValue) } ?? fallback
        guard kind != .other else { return nil }
        let reset = (value["reset_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        return QuotaWindow(id: kind.rawValue, title: kind.shortTitle, remainingPercentage: 100 - used.intValue, resetsAt: reset, kind: kind)
    }

    // MARK: Claude

    private func fetchClaude(data: Data, account: Account) async throws -> QuotaSnapshot {
        let root = try jsonObject(data)
        guard let token = string(in: root, paths: [["claudeAiOauth", "accessToken"], ["accessToken"], ["access_token"]]) else { throw QuotaError.missingToken }
        var request = URLRequest(url: try endpoint("https://api.anthropic.com/api/oauth/usage"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        var snapshot = try Self.parseClaudeQuota(try await sendJSON(request))
        if account.planName == nil || account.email == nil || account.accountUUID == nil {
            var profileRequest = request
            profileRequest.url = URL(string: "https://api.anthropic.com/api/oauth/profile")
            if let profile = try? await sendJSON(profileRequest) {
                snapshot.plan = Self.parseClaudePlan(profile) ?? account.planName
                snapshot.identity = (profile["account"] as? [String: Any])?["email"] as? String
                    ?? (profile["account"] as? [String: Any])?["email_address"] as? String
                snapshot.accountUUID = Self.parseClaudeAccountUUID(profile)
            }
        }
        return snapshot
    }

    static func parseClaudeAccountUUID(_ profile: [String: Any]) -> String? {
        guard let value = (profile["account"] as? [String: Any])?["uuid"] as? String, UUID(uuidString: value) != nil else { return nil }
        return value.lowercased()
    }

    static func parseClaudePlan(_ profile: [String: Any]) -> String? {
        let organization = profile["organization"] as? [String: Any]
        let tier = (organization?["rate_limit_tier"] as? String)?.lowercased() ?? ""
        if tier.contains("max_20x") { return "Max 20x" }
        if tier.contains("max_5x") { return "Max 5x" }
        switch organization?["organization_type"] as? String {
        case "claude_max": return "Max"
        case "claude_pro": return "Pro"
        case "claude_team": return "Team"
        case "claude_enterprise": return "Enterprise"
        default: return nil
        }
    }

    static func parseClaudeQuota(_ value: [String: Any]) throws -> QuotaSnapshot {
        let windows = [
            parseUtilizationWindow(value["five_hour"], kind: .fiveHour),
            parseUtilizationWindow(value["seven_day"], kind: .week)
        ].compactMap { $0 }
        guard !windows.isEmpty else { throw QuotaError.invalidResponse }
        return QuotaSnapshot(windows: windows, fetchedAt: .now)
    }

    private static func parseUtilizationWindow(_ raw: Any?, kind: QuotaWindow.Kind) -> QuotaWindow? {
        guard let value = raw as? [String: Any], let used = value["utilization"] as? NSNumber else { return nil }
        let reset = (value["resets_at"] as? String).flatMap(parseISODate)
        return QuotaWindow(id: kind.rawValue, title: kind.shortTitle, remainingPercentage: 100 - Int(used.doubleValue.rounded()), resetsAt: reset, kind: kind)
    }

    // MARK: Helpers

    private func requestJSON(url: URL, token: String) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await sendJSON(request)
    }

    private func endpoint(_ value: String) throws -> URL {
        guard let url = URL(string: value) else { throw QuotaError.invalidEndpoint }
        return url
    }

    private func sendJSON(_ request: URLRequest, failure: QuotaError? = nil) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard !Task.isCancelled else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw QuotaError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            Self.logFailure(request, response: http, body: data)
            if let failure { throw failure }
            throw http.statusCode == 401 || http.statusCode == 403 ? QuotaError.tokenExpired : QuotaError.requestFailed(http.statusCode)
        }
        return try jsonObject(data)
    }

    /// 畫面上只有狀態碼，分不出是帳號、方案還是頻率的問題；伺服器給的原因記進系統紀錄。
    private static func logFailure(_ request: URLRequest, response: HTTPURLResponse, body: Data) {
        let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let error = root?["error"] as? [String: Any]
        let reason = [error?["type"] ?? error?["status"], error?["message"] ?? root?["error_description"]]
            .compactMap { $0 as? String }
            .joined(separator: "：")
        let retryAfter = response.value(forHTTPHeaderField: "Retry-After") ?? "–"
        logger.error("QuotaService.sendJSON | \(request.url?.path() ?? "", privacy: .public) 回 \(response.statusCode)，Retry-After \(retryAfter, privacy: .public)，\(reason.prefix(200), privacy: .public)")
    }

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw QuotaError.invalidResponse }
        return value
    }

    private func string(in root: [String: Any], paths: [[String]]) -> String? {
        for path in paths {
            var value: Any = root
            for key in path { guard let object = value as? [String: Any], let next = object[key] else { value = NSNull(); break }; value = next }
            if let result = value as? String, !result.isEmpty { return result }
        }
        return nil
    }

    private static func parseISODate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }
}

enum QuotaError: LocalizedError {
    case missingToken, invalidResponse, invalidEndpoint, tokenExpired, tokenCannotReadUsage, requestFailed(Int)
    case instanceSignedOut, instanceTokenExpired
    var errorDescription: String? {
        switch self {
        case .instanceSignedOut: "實例未登入"
        case .instanceTokenExpired: "實例登入已過期"
        case .missingToken: "找不到可用的登入憑證"
        case .invalidResponse: "額度回應格式無法識別"
        case .invalidEndpoint: "額度服務網址無效"
        case .tokenExpired: "憑證已失效，請重新登入後再匯入"
        case .tokenCannotReadUsage: "這個 token 沒有讀取額度的權限，請改用瀏覽器登入"
        case .requestFailed(let status): "額度服務拒絕請求（\(status)）"
        }
    }
}
