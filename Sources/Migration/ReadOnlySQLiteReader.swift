import Foundation
import SQLite3

/// Strictly read-only SQLite reader used for one-click migration from local dictation apps.
/// Opens databases with `SQLITE_OPEN_READONLY`, validates table/column identifiers against
/// `sqlite_master` / `PRAGMA table_info`, and explicitly ignores `SQLITE_BLOB` columns so
/// embedded audio blobs are never read into memory.
final class ReadOnlySQLiteReader {
    private var handle: OpaquePointer?

    init?(url: URL) {
        var db: OpaquePointer?
        let path = url.path(percentEncoded: false)
        let rc = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        sqlite3_busy_timeout(db, 1_500)
        self.handle = db
    }

    deinit {
        if let handle {
            sqlite3_close(handle)
        }
    }

    func tableNames() -> [String] {
        guard let handle else { return [] }
        let sql = "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%';"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var names: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let text = sqlite3_column_text(stmt, 0) {
                names.append(String(cString: text))
            }
        }
        return names
    }

    func columns(of table: String) -> [String] {
        guard let handle, tableNames().contains(table) else { return [] }
        let sql = "PRAGMA table_info(\(Self.quoteIdentifier(table)));"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var result: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let text = sqlite3_column_text(stmt, 1) {
                result.append(String(cString: text))
            }
        }
        return result
    }

    /// Reads up to `limit` rows from `table`, selecting only the requested verified columns and
    /// skipping any `SQLITE_BLOB` cell values.
    func readRows(
        from table: String,
        columns requestedColumns: [String],
        limit: Int
    ) -> [[String: String]] {
        guard let handle, limit > 0 else { return [] }
        let validColumns = Set(columns(of: table))
        let selected = requestedColumns.filter { validColumns.contains($0) }
        guard selected.isEmpty == false else { return [] }

        let columnList = selected.map(Self.quoteIdentifier).joined(separator: ", ")
        let sql = "SELECT \(columnList) FROM \(Self.quoteIdentifier(table)) LIMIT \(limit);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var rows: [[String: String]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            var row: [String: String] = [:]
            for (index, column) in selected.enumerated() {
                let colIndex = Int32(index)
                switch sqlite3_column_type(stmt, colIndex) {
                case SQLITE_TEXT:
                    if let cText = sqlite3_column_text(stmt, colIndex) {
                        row[column] = String(cString: cText)
                    }
                case SQLITE_INTEGER:
                    row[column] = String(sqlite3_column_int64(stmt, colIndex))
                case SQLITE_FLOAT:
                    row[column] = String(sqlite3_column_double(stmt, colIndex))
                case SQLITE_BLOB, SQLITE_NULL:
                    // Explicitly skip BLOB columns so embedded audio or binary data is never read.
                    continue
                default:
                    continue
                }
            }
            if row.isEmpty == false {
                rows.append(row)
            }
        }
        return rows
    }

    private static func quoteIdentifier(_ name: String) -> String {
        let escaped = name.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}
