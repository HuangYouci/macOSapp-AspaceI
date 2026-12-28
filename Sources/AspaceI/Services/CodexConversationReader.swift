import Foundation

/// ChatGPT 桌面版的 Codex 對話，讀 `CODEX_HOME` 底下的兩個資料庫：對話清單（標題、有沒有未讀）與每一輪的狀態。
/// 檔名帶版號，App 改版會換成新的一份，取版號最大的。
enum CodexConversationReader {
    private static let limit = 12

    static func read(home: URL, launchedAt: Date?) -> [TaskConversationRecord] {
        guard let state = newest("state", in: home).flatMap(ReadOnlyDatabase.init),
              let history = newest("thread_history", in: home).flatMap(ReadOnlyDatabase.init) else { return [] }
        return records(state: state, history: history, launchedAt: launchedAt)
    }

    static func records(state: ReadOnlyDatabase, history: ReadOnlyDatabase, launchedAt: Date?) -> [TaskConversationRecord] {
        // 分身開的子對話（有 agent_path）不列，它們算在主對話裡。
        let threads = state.rows("""
            SELECT t.id, COALESCE(NULLIF(t.name, ''), t.title), t.created_at, t.updated_at, r.first_unread_turn IS NOT NULL
            FROM threads t LEFT JOIN thread_read_receipts r ON r.thread_id = t.id
            WHERE t.archived = 0 AND t.agent_path IS NULL
            ORDER BY t.updated_at DESC LIMIT \(limit)
            """) ?? []
        return threads.compactMap { row in
            guard let id = row[0]?.string, let updated = row[3]?.date,
                  let turn = history.rows(
                    "SELECT status, started_at, completed_at FROM thread_turns WHERE thread_id = ? ORDER BY rollout_ordinal DESC LIMIT 1", [id]
                  )?.first else { return nil }
            let title = (row[1]?.string ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            // App 當掉時那一輪會永遠停在進行中；這次開啟後還有動靜的才算。
            let isWorking = turn[0]?.string == "inProgress" && (launchedAt.map { updated >= $0 } ?? true)
            return TaskConversationRecord(
                id: id,
                title: title.isEmpty ? "新對話" : title,
                isWorking: isWorking,
                startedAt: turn[1]?.date,
                finishedAt: isWorking ? nil : turn[2]?.date ?? updated,
                seenAt: row[4]?.int == 0 ? .distantFuture : nil,
                createdAt: row[2]?.date,
                link: URL(string: "codex://threads/\(id)")
            )
        }
    }

    static func newest(_ name: String, in home: URL) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        return files
            .compactMap { file -> (version: Int, file: String)? in
                guard file.hasPrefix("\(name)_"), file.hasSuffix(".sqlite"),
                      let version = Int(file.dropFirst(name.count + 1).dropLast(7)) else { return nil }
                return (version, file)
            }
            .max { $0.version < $1.version }
            .map { home.appending(path: $0.file) }
    }
}
