import Foundation
import SQLite3
import Testing
@testable import AspaceI

struct TaskConversationTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func record(_ id: String, finished: TimeInterval? = nil, seen: TimeInterval? = nil, created: TimeInterval = 0) -> TaskConversationRecord {
        TaskConversationRecord(
            id: id, title: id,
            finishedAt: finished.map { now.addingTimeInterval(-$0) },
            seenAt: seen.map { now.addingTimeInterval(-$0) },
            createdAt: now.addingTimeInterval(-created)
        )
    }

    // MARK: 要列哪些、各是什麼狀態

    @Test("做完還沒看是輪到你；做完之後看過、或在任務管理裡看著它做完就是已看過")
    func seenOrNot() {
        let unseen = record("a", finished: 60, seen: 120)
        let seen = record("b", finished: 60, seen: 30)
        #expect(TaskConversation.list([unseen], now: now).visible.first?.status == .yourTurn)
        #expect(TaskConversation.list([seen], now: now).visible.first?.status == .idle)
        #expect(TaskConversation.list([unseen], viewed: ["a": now], now: now).visible.first?.status == .idle)
    }

    @Test("停下來問問題的看過也不算數，回答了才算")
    func askingStaysYourTurn() {
        var asking = record("a", finished: 60, seen: 0)
        asking.isAsking = true
        #expect(TaskConversation.list([asking], viewed: ["a": now], now: now).visible.first?.status == .yourTurn)
    }

    @Test("一天沒動靜的不列，但還開著的照列，全部都舊時留最近的一個")
    func recency() {
        var live = record("live", finished: 200_000, seen: 0, created: 3)
        live.isLive = true
        let recent = record("recent", finished: 600, seen: 0, created: 2)
        let old = record("old", finished: 100_000, seen: 0, created: 1)
        #expect(TaskConversation.list([old, recent, live], now: now).visible.map(\.id) == ["live", "recent"])
        #expect(TaskConversation.list([record("older", finished: 300_000), old], now: now).visible.map(\.id) == ["old"])
    }

    @Test("太多時先留進行中與輪到你的，其餘寫還有幾個；順序照建立時間，狀態變了也不跳")
    func limit() {
        var working = record("working", created: 1)
        working.isWorking = true
        working.startedAt = now
        let waiting = record("waiting", finished: 5000, created: 2)
        let seen = (0..<5).map { record("seen\($0)", finished: 100 + Double($0), seen: 0, created: 10 + Double($0)) }
        let list = TaskConversation.list([working, waiting] + seen, now: now)
        #expect(list.visible.map(\.id) == ["seen2", "seen1", "seen0", "waiting", "working"])
        #expect(list.hiddenCount == 2)
    }

    @Test("用視窗標題認出目前開著哪個對話，標題只是開頭相同的不算")
    func openConversation() {
        let list = TaskConversation.list(
            [record("捷運", finished: 1), record("捷運規劃", finished: 1)], windowTitle: "捷運規劃 — Claude", now: now
        )
        #expect(list.visible.filter(\.isOpen).map(\.id) == ["捷運規劃"])
        #expect(!TaskConversation.isOpen("", in: " — Claude"))
    }

    @Test("時間只寫最大的單位，進行中與停下來的寫法不同")
    func elapsed() {
        func text(_ seconds: TimeInterval, _ status: TaskConversation.Status) -> String {
            TaskConversation.elapsedText(since: now.addingTimeInterval(-seconds), status: status, now: now)
        }
        #expect(text(20, .working) == "剛開始")
        #expect(text(20, .yourTurn) == "剛剛")
        #expect(text(300, .working) == "5 分")
        #expect(text(7300, .idle) == "2 時前")
        #expect(text(200_000, .idle) == "2 天前")
        #expect(TaskConversation.elapsedText(since: nil, status: .idle, now: now) == "")
    }

    // MARK: Claude

    @Test("Claude：這一輪開著或程序忙碌是進行中，沒有程序在跑的當成停了；問問題時輪到你")
    func claudeStates() throws {
        let base: [String: Any] = ["sessionId": "local_1", "title": "標題", "lastTurnEdgeAt": 1000.0, "lastFocusedAt": 2000.0, "createdAt": 500.0]
        let idle = try #require(ClaudeConversationReader.record(base))
        #expect(idle.finishedAt == Date(timeIntervalSince1970: 1))
        #expect(idle.seenAt == Date(timeIntervalSince1970: 2))
        #expect(idle.link?.absoluteString == "claude://code/continue?session=local_1")
        let open = try #require(ClaudeConversationReader.record(base.merging(["turnOpenAt": 3000.0]) { $1 }))
        typealias Live = ClaudeConversationReader.LiveSession

        let background = ClaudeConversationReader.merge(idle, live: Live(isBusy: true, changedAt: now), isAsking: { false })
        #expect(background.isWorking)
        #expect(background.startedAt == now)
        #expect(ClaudeConversationReader.merge(open, live: Live(isBusy: false, changedAt: nil), isAsking: { false }).isWorking)
        #expect(ClaudeConversationReader.merge(open, live: nil, isAsking: { false }).isWorking == false)
        let asking = ClaudeConversationReader.merge(open, live: Live(isBusy: true, changedAt: nil), isAsking: { true })
        #expect(asking.isAsking && !asking.isWorking)
        #expect(ClaudeConversationReader.merge(idle, live: Live(isBusy: false, changedAt: nil), isAsking: { true }).isAsking == false)

        #expect(ClaudeConversationReader.record(base.merging(["isArchived": true]) { $1 }) == nil)
        #expect(ClaudeConversationReader.record(["title": "沒有編號"]) == nil)
    }

    @Test("Claude：最後一次呼叫是提問、而且還沒有結果，才算停下來問")
    func claudeAsking() {
        let question = #"{"type":"call-started","toolUseId":"t1","name":"AskUserQuestion"}"#
        let answer = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1"}]}}"#
        let other = #"{"type":"call-started","toolUseId":"t2","name":"Bash"}"#
        func isAsking(_ lines: String...) -> Bool {
            ClaudeConversationReader.isAsking(Data(lines.joined(separator: "\n").utf8))
        }
        #expect(isAsking(other, question))
        #expect(!isAsking(question, answer))
        #expect(!isAsking(question, answer, other))
        #expect(!isAsking(other))
        #expect(!isAsking())
    }

    // MARK: ChatGPT、Antigravity

    private func database(_ sql: String) throws -> (url: URL, database: ReadOnlyDatabase) {
        let url = FileManager.default.temporaryDirectory.appending(path: "aspacei-\(UUID().uuidString).sqlite")
        var handle: OpaquePointer?
        #expect(sqlite3_open(url.path, &handle) == SQLITE_OK)
        #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)
        return (url, try #require(ReadOnlyDatabase(url: url)))
    }

    @Test("ChatGPT：進行中、未讀、已讀分得出來；當掉留下的進行中、分身與封存的不列入")
    func codex() throws {
        let state = try database("""
            CREATE TABLE threads (id TEXT, name TEXT, title TEXT, created_at INTEGER, updated_at INTEGER, archived INTEGER, agent_path TEXT);
            CREATE TABLE thread_read_receipts (thread_id TEXT, first_unread_turn TEXT);
            INSERT INTO threads VALUES
              ('run', '', '跑著的\n第二行', 1, 2000, 0, NULL), ('crash', '當掉的', '', 2, 900, 0, NULL),
              ('unread', '未讀', '', 3, 1500, 0, NULL), ('read', '已讀', '', 4, 1400, 0, NULL),
              ('child', '分身', '', 5, 2000, 0, '/a'), ('gone', '封存', '', 6, 2000, 1, NULL);
            INSERT INTO thread_read_receipts VALUES ('unread', 't9'), ('read', NULL);
            """)
        let history = try database("""
            CREATE TABLE thread_turns (thread_id TEXT, rollout_ordinal INTEGER, status TEXT, started_at INTEGER, completed_at INTEGER);
            INSERT INTO thread_turns VALUES
              ('run', 1, 'completed', 100, 200), ('run', 2, 'inProgress', 1900, NULL), ('crash', 1, 'inProgress', 800, NULL),
              ('unread', 1, 'completed', 1400, 1500), ('read', 1, 'interrupted', 1300, 1400), ('child', 1, 'inProgress', 1, NULL), ('gone', 1, 'completed', 1, 2);
            """)
        defer { for url in [state.url, history.url] { try? FileManager.default.removeItem(at: url) } }
        let records = CodexConversationReader.records(state: state.database, history: history.database, launchedAt: Date(timeIntervalSince1970: 1000))
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        #expect(Set(byID.keys) == ["run", "crash", "unread", "read"])
        #expect(byID["run"]?.isWorking == true)
        #expect(byID["run"]?.title == "跑著的")
        #expect(byID["run"]?.startedAt == Date(timeIntervalSince1970: 1900))
        #expect(byID["crash"]?.isWorking == false)
        let list = TaskConversation.list(records, now: Date(timeIntervalSince1970: 2000)).visible
        #expect(list.first { $0.id == "unread" }?.status == .yourTurn)
        #expect(list.first { $0.id == "read" }?.status == .idle)
    }

    @Test("ChatGPT：資料庫檔名的版號照數字比，10 比 9 新")
    func newestDatabase() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "aspacei-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        for name in ["state_9.sqlite", "state_10.sqlite", "state_10.sqlite-wal", "state_old.sqlite"] {
            try Data().write(to: home.appending(path: name))
        }
        #expect(CodexConversationReader.newest("state", in: home)?.lastPathComponent == "state_10.sqlite")
        #expect(CodexConversationReader.newest("thread_history", in: home) == nil)
    }

    @Test("Antigravity：執行中、看過沒有、封存與子對話")
    func antigravity() throws {
        let source = try database("""
            CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, status TEXT, not_fully_idle INTEGER, killed INTEGER,
              last_modified_time TEXT, last_user_input_time TEXT, parent_conversation_id TEXT);
            INSERT INTO conversation_summaries VALUES
              ('run', '跑著的', 'CASCADE_RUN_STATUS_RUNNING', 1, 0, '2026-12-27 14:01:51.056941+00:00', '2026-12-27 14:00:00+00:00', ''),
              ('done', '做完的', 'CASCADE_RUN_STATUS_IDLE', 0, 0, '2026-12-27 14:01:51.056941+00:00', '2026-12-27 14:00:00+00:00', ''),
              ('child', '子對話', 'CASCADE_RUN_STATUS_IDLE', 0, 0, '2026-12-27 14:01:51+00:00', '', 'run'),
              ('archived', '封存', 'CASCADE_RUN_STATUS_IDLE', 0, 0, '2026-12-27 14:01:51+00:00', '', '');
            """)
        defer { try? FileManager.default.removeItem(at: source.url) }
        let records = AntigravityConversationReader.records(source.database) { id in
            id == "archived" ? "archived:true" : "last_user_view_time:{seconds:1798380111  nanos:5}"
        }
        #expect(records.map(\.id).sorted() == ["done", "run"])
        #expect(records.first { $0.id == "run" }?.isWorking == true)
        let done = try #require(records.first { $0.id == "done" })
        #expect(done.finishedAt == Date(timeIntervalSince1970: 1_798_380_111))
        #expect(TaskConversation.list([done], now: Date(timeIntervalSince1970: 1_798_380_200)).visible.first?.status == .idle)
    }

    @Test("資料庫不在、或 App 改版換了欄位時當成沒有資料，不出錯")
    func unreadableDatabase() throws {
        #expect(ReadOnlyDatabase(url: URL(fileURLWithPath: "/nonexistent.sqlite")) == nil)
        let source = try database("CREATE TABLE other (id TEXT);")
        defer { try? FileManager.default.removeItem(at: source.url) }
        #expect(AntigravityConversationReader.records(source.database) { _ in "" }.isEmpty)
        #expect(CodexConversationReader.records(state: source.database, history: source.database, launchedAt: nil).isEmpty)
    }
}
