import Foundation

/// 被伺服器限流（429）的帳號，記住多久以後才能再問；其他帳號不受影響。
/// 伺服器給的 Retry-After 有時是 0 或沒給，所以連續被擋時自己也逐次拉長間隔，兩者取較長的。
struct QuotaBackoff: Sendable {
    static let initialDelay: TimeInterval = 10 * 60
    /// 自己拉長的上限。再久的話，使用者在官方 App 重新登入後要等太久才看得到額度。
    static let maximumDelay: TimeInterval = 3_600
    /// Retry-After 只到整秒，剛好踩在邊界上會再被擋一次。
    static let margin: TimeInterval = 5

    private struct Entry {
        var until: Date
        var failures: Int
    }

    private var entries: [UUID: Entry] = [:]

    func isPaused(_ id: UUID, now: Date = .now) -> Bool {
        entries[id].map { now < $0.until } ?? false
    }

    mutating func rateLimited(_ id: UUID, retryAfter: TimeInterval, now: Date = .now) {
        let failures = (entries[id]?.failures ?? 0) + 1
        let own = min(Self.initialDelay * pow(2, Double(failures - 1)), Self.maximumDelay)
        entries[id] = Entry(until: now.addingTimeInterval(max(own, retryAfter) + Self.margin), failures: failures)
    }

    /// 問得到了，或換了一份登入，就從頭算。
    mutating func reset(_ id: UUID) {
        entries[id] = nil
    }
}
