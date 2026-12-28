import Foundation

/// Claude 桌面版的 Code 對話。每個實例的資料夾裡一個對話一個 `local_*.json`（標題、這一輪何時開始與結束、上次看是什麼時候），
/// 正在跑的對話另外在 `~/.claude/sessions/<pid>.json` 有忙碌或閒置。兩者都不是公開格式，讀不懂就跳過那個對話。
final class ClaudeConversationReader {
    struct LiveSession: Equatable {
        let isBusy: Bool
        let changedAt: Date?
    }

    private struct Entry {
        let modified: Date
        let record: TaskConversationRecord?
        let transcript: URL?
    }

    private static let questionTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]
    private static let transcriptTail: UInt64 = 256 * 1024

    private let configDirectory: URL
    private var cache: [String: Entry] = [:]

    init(configDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude")) {
        self.configDirectory = configDirectory
    }

    func read(dataDirectory: URL, live: [String: LiveSession]) -> [TaskConversationRecord] {
        let files = Self.sessionFiles(in: dataDirectory.appending(path: "claude-code-sessions"))
        let prefix = dataDirectory.path + "/"
        let current = Set(files.map(\.url.path))
        cache = cache.filter { !$0.key.hasPrefix(prefix) || current.contains($0.key) }
        return files.compactMap { file in
            let entry = entry(for: file)
            guard let record = entry.record else { return nil }
            return Self.merge(record, live: live[record.id]) {
                entry.transcript.flatMap(Self.tail).map(Self.isAsking) ?? false
            }
        }
    }

    /// 正在跑的對話，以桌面版的對話編號對應。程序已經不在的紀錄是當掉留下的，不算。
    func liveSessions() -> [String: LiveSession] {
        let directory = configDirectory.appending(path: "sessions")
        var result: [String: LiveSession] = [:]
        for name in Self.contents(of: directory) where name.hasSuffix(".json") {
            guard let pid = pid_t(name.dropLast(5)), TaskWindowService.isAlive(pid),
                  let root = Self.object(at: directory.appending(path: name)),
                  let id = root["hostSessionId"] as? String else { continue }
            result[id] = LiveSession(isBusy: root["status"] as? String == "busy", changedAt: Self.date(root["statusUpdatedAt"]))
        }
        return result
    }

    private func entry(for file: (url: URL, modified: Date)) -> Entry {
        if let cached = cache[file.url.path], cached.modified == file.modified { return cached }
        let root = Self.object(at: file.url)
        let entry = Entry(
            modified: file.modified,
            record: root.flatMap(Self.record),
            transcript: root.flatMap { transcript(of: $0) }
        )
        cache[file.url.path] = entry
        return entry
    }

    private func transcript(of root: [String: Any]) -> URL? {
        guard let session = root["cliSessionId"] as? String, let directory = root["cwd"] as? String else { return nil }
        let folder = String(directory.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return configDirectory.appending(path: "projects/\(folder)/\(session).jsonl")
    }

    // MARK: 解讀

    static func record(_ root: [String: Any]) -> TaskConversationRecord? {
        guard let id = root["sessionId"] as? String, root["isArchived"] as? Bool != true else { return nil }
        let title = (root["title"] as? String) ?? ""
        var components = URLComponents()
        components.scheme = "claude"
        components.host = "code"
        components.path = "/continue"
        components.queryItems = [URLQueryItem(name: "session", value: id)]
        return TaskConversationRecord(
            id: id,
            title: title.isEmpty ? "新對話" : title,
            startedAt: date(root["turnOpenAt"]),
            finishedAt: date(root["lastTurnEdgeAt"]) ?? date(root["lastActivityAt"]),
            seenAt: date(root["lastFocusedAt"]),
            createdAt: date(root["createdAt"]),
            link: components.url
        )
    }

    /// 這一輪開著（`turnOpenAt`）或程序說自己忙（這一輪結束了、但還在等背景工作）都算進行中；
    /// 沒有程序在跑的，紀錄停在開著也只是當掉留下的。
    static func merge(_ record: TaskConversationRecord, live: LiveSession?, isAsking: () -> Bool) -> TaskConversationRecord {
        var merged = record
        guard let live else { return merged }
        merged.isLive = true
        guard live.isBusy || record.startedAt != nil else { return merged }
        merged.startedAt = record.startedAt ?? live.changedAt
        if isAsking() {
            merged.isAsking = true
        } else {
            merged.isWorking = true
        }
        return merged
    }

    /// 最後一次提問還沒有結果，就是停在那裡等人回答。
    static func isAsking(_ tail: Data) -> Bool {
        let lines = tail.split(separator: UInt8(ascii: "\n"))
        guard let index = lines.lastIndex(where: { $0.prefix(200).range(of: Data(#""type":"call-started""#.utf8)) != nil }),
              let root = (try? JSONSerialization.jsonObject(with: Data(lines[index]))) as? [String: Any],
              let name = root["name"] as? String, questionTools.contains(name),
              let id = root["toolUseId"] as? String else { return false }
        return !lines[(index + 1)...].contains { line in
            line.range(of: Data(id.utf8)) != nil && line.range(of: Data("tool_result".utf8)) != nil
        }
    }

    // MARK: 檔案

    private static func sessionFiles(in root: URL) -> [(url: URL, modified: Date)] {
        contents(of: root).flatMap { account -> [(url: URL, modified: Date)] in
            let accountDirectory = root.appending(path: account)
            return contents(of: accountDirectory).flatMap { organization -> [(url: URL, modified: Date)] in
                let directory = accountDirectory.appending(path: organization)
                return contents(of: directory).compactMap { name in
                    guard name.hasPrefix("local_"), name.hasSuffix(".json") else { return nil }
                    let url = directory.appending(path: name)
                    guard let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return nil }
                    return (url, modified)
                }
            }
        }
    }

    /// 資料夾不存在（沒用過 Code 對話）是正常情況。
    private static func contents(of directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    private static func object(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func tail(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        guard (try? handle.seek(toOffset: size > transcriptTail ? size - transcriptTail : 0)) != nil else { return nil }
        return try? handle.readToEnd()
    }

    private static func date(_ value: Any?) -> Date? {
        guard let milliseconds = value as? Double, milliseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }
}
