import Foundation
import Testing
@testable import AspaceI

struct QuotaBackoffTests {
    private let start = Date(timeIntervalSince1970: 1_798_133_162)

    @Test("照伺服器要求的時間暫停，時間到就恢復；其他帳號照常")
    func honorsRetryAfter() {
        let limited = UUID(), other = UUID()
        var backoff = QuotaBackoff()
        #expect(!backoff.isPaused(limited, now: start))
        backoff.rateLimited(limited, retryAfter: 1_456, now: start)
        #expect(backoff.isPaused(limited, now: start.addingTimeInterval(1_456)))
        #expect(!backoff.isPaused(limited, now: start.addingTimeInterval(1_456 + QuotaBackoff.margin)))
        #expect(!backoff.isPaused(other, now: start))
    }

    @Test("Retry-After 是 0 或沒給時，連續被擋逐次拉長，有上限；問成功後從頭算")
    func growsWithoutRetryAfter() {
        let id = UUID()
        var backoff = QuotaBackoff()
        var now = start
        var delays: [TimeInterval] = []
        for _ in 0..<5 {
            backoff.rateLimited(id, retryAfter: 0, now: now)
            var delay: TimeInterval = 0
            while backoff.isPaused(id, now: now.addingTimeInterval(delay)) { delay += 1 }
            delays.append(delay - QuotaBackoff.margin)
            now = now.addingTimeInterval(delay)
        }
        #expect(delays == [600, 1_200, 2_400, 3_600, 3_600])

        backoff.reset(id)
        #expect(!backoff.isPaused(id, now: now))
        backoff.rateLimited(id, retryAfter: 0, now: now)
        #expect(!backoff.isPaused(id, now: now.addingTimeInterval(QuotaBackoff.initialDelay + QuotaBackoff.margin)))
    }

    private func response(_ status: Int, _ headers: [String: String] = [:]) throws -> HTTPURLResponse {
        let url = try #require(URL(string: "https://example.com"))
        return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
    }

    @Test("查額度與換發登入的 429 都帶出 Retry-After，其他錯誤不算限流")
    func recognizesRateLimits() throws {
        let limited = try response(429, ["Retry-After": "1456"])
        #expect(AccountManager.rateLimitDelay(QuotaService.error(for: limited)) == 1_456)
        #expect(AccountManager.rateLimitDelay(OAuthService.error(for: limited)) == 1_456)
        #expect(AccountManager.rateLimitDelay(QuotaService.error(for: try response(429))) == 0)
        #expect(AccountManager.rateLimitDelay(QuotaService.error(for: try response(500))) == nil)
        #expect(AccountManager.rateLimitDelay(OAuthService.error(for: try response(400))) == nil)
    }

    @Test("換發登入時只有憑證真的被拒才說失效，限流與伺服器故障不算")
    func tokenRequestErrors() throws {
        #expect(QuotaService.error(for: try response(400), isTokenRequest: true) == .tokenExpired)
        #expect(QuotaService.error(for: try response(401), isTokenRequest: true) == .tokenExpired)
        #expect(QuotaService.error(for: try response(429), isTokenRequest: true) == .rateLimited(retryAfter: 0))
        #expect(QuotaService.error(for: try response(503), isTokenRequest: true) == .requestFailed(503))
        #expect(QuotaService.error(for: try response(400)) == .requestFailed(400))
    }

    @Test("系統紀錄只取錯誤代碼與說明")
    func failureReason() {
        #expect(HTTPFailure.reason(Data(#"{"error":{"type":"rate_limit_error","message":"稍後再試"},"access_token":"秘密"}"#.utf8)) == "rate_limit_error：稍後再試")
        #expect(HTTPFailure.reason(Data(#"{"error":"invalid_grant","error_description":"已撤銷"}"#.utf8)) == "invalid_grant：已撤銷")
        #expect(HTTPFailure.reason(Data("<html>".utf8)).isEmpty)
    }
}
