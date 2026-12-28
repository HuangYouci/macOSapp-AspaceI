import Foundation

/// 側欄上的一個對話。
struct TaskConversation: Identifiable, Equatable, Sendable {
    enum Status: Sendable {
        case working
        /// 做完了、或停下來問問題，使用者還沒看過。
        case yourTurn
        case idle
    }

    let id: String
    let title: String
    let status: Status
    /// 進行中是開始的時間，其他是停下來的時間。
    let since: Date?
    /// 點了直接開到這個對話的連結，那個 App 沒有提供時是 nil。
    let link: URL?
    /// 視窗目前開著的就是這個對話。
    var isOpen = false
}

/// 從各 App 留在本機的紀錄讀出來的原始狀態，還沒決定要不要列、算不算看過。
struct TaskConversationRecord: Equatable, Sendable {
    let id: String
    var title: String
    var isWorking = false
    /// 停下來等使用者回答問題或允許動作；看過也不算數，回答了才算。
    var isAsking = false
    var startedAt: Date?
    var finishedAt: Date?
    var seenAt: Date?
    var createdAt: Date?
    /// App 裡還開著的對話，放多久都列。
    var isLive = false
    var link: URL?
}

extension TaskConversation {
    /// 一張卡片最多列幾個，再多就只寫還有幾個。
    static let maxVisible = 5
    private static let recent: TimeInterval = 86_400

    /// 哪些對話要列、各是什麼狀態。`viewed` 是使用者在任務管理裡看著它做完的時間，App 自己不一定會記。
    static func list(
        _ records: [TaskConversationRecord],
        viewed: [String: Date] = [:],
        windowTitle: String = "",
        now: Date = .now
    ) -> (visible: [TaskConversation], hiddenCount: Int) {
        let ranked = records
            .map { (record: $0, status: status(of: $0, viewed: viewed[$0.id])) }
            .sorted { rank($0) > rank($1) }
        var kept = ranked.filter { entry in
            entry.record.isLive || entry.status == .working
                || (entry.record.finishedAt.map { now.timeIntervalSince($0) < recent } ?? false)
        }
        if kept.isEmpty {
            kept = ranked.max { ($0.record.finishedAt ?? .distantPast) < ($1.record.finishedAt ?? .distantPast) }.map { [$0] } ?? []
        }
        // 照建立時間固定排序：照狀態排的話，每做完一個整排就跳一次。
        let visible = kept.prefix(maxVisible).sorted {
            ($0.record.createdAt ?? .distantPast, $0.record.id) < ($1.record.createdAt ?? .distantPast, $1.record.id)
        }
        let openID = visible.first { isOpen($0.record.title, in: windowTitle) }?.record.id
        return (
            visible.map { entry in
                TaskConversation(
                    id: entry.record.id,
                    title: entry.record.title,
                    status: entry.status,
                    since: entry.status == .working ? entry.record.startedAt : entry.record.finishedAt,
                    link: entry.record.link,
                    isOpen: entry.record.id == openID
                )
            },
            kept.count - visible.count
        )
    }

    /// 視窗標題是「對話標題 — Claude」這種格式。
    static func isOpen(_ title: String, in windowTitle: String) -> Bool {
        guard !title.isEmpty else { return false }
        return windowTitle == title || [" — ", " - "].contains { windowTitle.hasPrefix(title + $0) }
    }

    private static func status(of record: TaskConversationRecord, viewed: Date?) -> Status {
        if record.isAsking { return .yourTurn }
        if record.isWorking { return .working }
        guard let finished = record.finishedAt else { return .idle }
        let seen = [record.seenAt, viewed].compactMap(\.self).max()
        return seen.map { $0 >= finished } ?? false ? .idle : .yourTurn
    }

    private static func rank(_ entry: (record: TaskConversationRecord, status: Status)) -> (Int, Date) {
        let level = switch entry.status {
        case .working: 2
        case .yourTurn: 1
        case .idle: 0
        }
        return (level, entry.record.finishedAt ?? entry.record.startedAt ?? .distantPast)
    }

    /// 進行中寫做了多久，其他寫多久以前停下來的。
    static func elapsedText(since: Date?, status: Status, now: Date) -> String {
        guard let since else { return "" }
        let minutes = max(Int(now.timeIntervalSince(since) / 60), 0)
        let suffix = status == .working ? "" : "前"
        switch minutes {
        case 0: return status == .working ? "剛開始" : "剛剛"
        case ..<60: return "\(minutes) 分\(suffix)"
        case ..<1440: return "\(minutes / 60) 時\(suffix)"
        default: return "\(minutes / 1440) 天\(suffix)"
        }
    }
}
