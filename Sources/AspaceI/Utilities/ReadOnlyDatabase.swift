import Foundation
import SQLite3

/// 唯讀打開別的 App 正在用的 SQLite。不會建檔、不會寫入，讀不到就回 nil，由呼叫端當成沒有資料。
final class ReadOnlyDatabase {
    enum Value: Equatable {
        case integer(Int64)
        case text(String)

        var date: Date? {
            guard case .integer(let seconds) = self else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(seconds))
        }

        var string: String? {
            guard case .text(let text) = self else { return nil }
            return text
        }

        var int: Int64? {
            guard case .integer(let value) = self else { return nil }
            return value
        }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let handle: OpaquePointer

    /// App 沒開時 WAL 的共用檔不在，唯讀模式會打不開；那時沒有人在寫，可以當成不會變的檔案讀。
    init?(url: URL) {
        guard let handle = Self.open(url, mode: "mode=ro") ?? Self.open(url, mode: "immutable=1") else { return nil }
        self.handle = handle
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    private static func open(_ url: URL, mode: String) -> OpaquePointer? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2("\(url.absoluteString)?\(mode)", &handle, flags, nil) == SQLITE_OK,
              sqlite3_busy_timeout(handle, 100) == SQLITE_OK,
              sqlite3_exec(handle, "SELECT 1 FROM sqlite_master LIMIT 1", nil, nil, nil) == SQLITE_OK else {
            sqlite3_close_v2(handle)
            return nil
        }
        return handle
    }

    /// 欄位是 NULL 時那格是 nil。資料表或欄位不存在（App 改版）時整個回 nil。
    func rows(_ sql: String, _ arguments: [String] = []) -> [[Value?]]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        for (index, argument) in arguments.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), argument, -1, Self.transient)
        }
        var result: [[Value?]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                result.append((0..<sqlite3_column_count(statement)).map { column in
                    switch sqlite3_column_type(statement, column) {
                    case SQLITE_INTEGER: .integer(sqlite3_column_int64(statement, column))
                    case SQLITE_TEXT: sqlite3_column_text(statement, column).map { .text(String(cString: $0)) }
                    default: nil
                    }
                })
            case SQLITE_DONE:
                return result
            default:
                return nil
            }
        }
    }
}
