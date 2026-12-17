import Foundation
import SQLite3

/// A read-only connection to another program's SQLite database.
final class SQLiteReader {
    private let db: OpaquePointer

    /// A closed app may have removed its `-wal`/`-shm` files, and then a plain read-only open of a WAL
    /// database fails on the first read. `immutable=1` reads the main file directly in that case, which
    /// is safe because nobody is writing.
    init?(path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var handle: OpaquePointer?
        if sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle, Self.canRead(handle) {
            db = handle
        } else {
            if let handle { sqlite3_close(handle) }
            handle = nil
            guard let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  sqlite3_open_v2("file:\(encoded)?immutable=1", &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
                  let handle else {
                if let handle { sqlite3_close(handle) }
                return nil
            }
            db = handle
        }
        sqlite3_busy_timeout(db, 200)
    }

    deinit { sqlite3_close(db) }

    private static func canRead(_ db: OpaquePointer) -> Bool {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        return sqlite3_prepare_v2(db, "SELECT count(*) FROM sqlite_master", -1, &statement, nil) == SQLITE_OK
            && sqlite3_step(statement) == SQLITE_ROW
    }

    enum Value { case int(Int64), text(String) }

    struct Row {
        fileprivate let statement: OpaquePointer
        func string(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }
        func double(_ column: Int32) -> Double? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_double(statement, column)
        }
        func int(_ column: Int32) -> Int? { double(column).map { Int($0) } }
    }

    /// Runs a query. Any error (a column this version doesn't have) simply yields no rows.
    func query<T>(_ sql: String, _ arguments: [Value] = [], _ map: (Row) -> T?) -> [T] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        for (index, value) in arguments.enumerated() {
            switch value {
            case .int(let number): sqlite3_bind_int64(statement, Int32(index + 1), number)
            case .text(let text):
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                sqlite3_bind_text(statement, Int32(index + 1), text, -1, transient)
            }
        }
        var rows: [T] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let row = map(Row(statement: statement)) { rows.append(row) }
        }
        return rows
    }
}
