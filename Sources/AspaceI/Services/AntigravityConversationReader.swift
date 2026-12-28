import Foundation

/// Antigravity 的對話，讀 `~/.gemini/antigravity`：摘要資料庫有標題與執行狀態，`annotations` 有上次看是什麼時候、有沒有封存。
enum AntigravityConversationReader {
    private static let limit = 12
    private static let runningStatuses: Set<String> = ["CASCADE_RUN_STATUS_RUNNING", "CASCADE_RUN_STATUS_BUSY", "CASCADE_RUN_STATUS_CANCELING"]

    static func read(directory: URL) -> [TaskConversationRecord] {
        guard let database = ReadOnlyDatabase(url: directory.appending(path: "conversation_summaries.db")) else { return [] }
        return records(database) { id in
            (try? String(contentsOf: directory.appending(path: "annotations/\(id).pbtxt"), encoding: .utf8)) ?? ""
        }
    }

    static func records(_ database: ReadOnlyDatabase, annotation: (String) -> String) -> [TaskConversationRecord] {
        let rows = database.rows("""
            SELECT conversation_id, title, status, not_fully_idle, last_modified_time, last_user_input_time
            FROM conversation_summaries WHERE killed = 0 AND parent_conversation_id = ''
            ORDER BY last_modified_time DESC LIMIT \(limit)
            """) ?? []
        return rows.compactMap { row in
            guard let id = row[0]?.string else { return nil }
            let note = annotation(id)
            guard !note.contains("archived:true") else { return nil }
            let isWorking = runningStatuses.contains(row[2]?.string ?? "") || row[3]?.int == 1
            let title = row[1]?.string ?? ""
            return TaskConversationRecord(
                id: id,
                title: title.isEmpty ? "新對話" : title,
                isWorking: isWorking,
                startedAt: row[5]?.string.flatMap(date),
                finishedAt: isWorking ? nil : row[4]?.string.flatMap(date),
                seenAt: viewedAt(note)
            )
        }
    }

    static func viewedAt(_ annotation: String) -> Date? {
        guard let match = annotation.firstMatch(of: /last_user_view_time:\s*\{\s*seconds:\s*(\d+)/),
              let seconds = TimeInterval(match.1) else { return nil }
        // 只取到秒，補滿這一秒，免得看著它做完還被當成沒看過。
        return Date(timeIntervalSince1970: seconds + 1)
    }

    /// 格式是 `2026-12-27 14:01:51.056941+00:00`，小數位數不固定。
    static func date(_ text: String) -> Date? {
        guard let match = text.firstMatch(of: /^(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2}:\d{2})(?:\.\d+)?(Z|[+-]\d{2}:\d{2})?/) else { return nil }
        return try? Date("\(match.1)T\(match.2)\(match.3 ?? "Z")", strategy: .iso8601)
    }
}
