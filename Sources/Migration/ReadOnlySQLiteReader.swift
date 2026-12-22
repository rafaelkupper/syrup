import Foundation
import SQLite3

/// Strictly read-only SQLite reader used for one-click migration from local dictation apps.
/// Opens databases with `SQLITE_OPEN_READONLY`, validates table/column identifiers against
/// `sqlite_master` / `PRAGMA table_info`, and explicitly ignores `SQLITE_BLOB` columns so
/// embedded audio blobs are never read into memory. Every read throws when SQLite reports a failure,
/// so a database that cannot be read is never mistaken for an empty one.
final class ReadOnlySQLiteReader {
    struct Failure: Error, Equatable {
        let code: Int32
    }

    enum RowOrder {
        case stored
        /// By this column, largest first, then by row ID. Without a column, by row ID alone.
        case newestFirst(by: String?)
    }

    private let handle: OpaquePointer

    /// Waits up to `lockTimeout` milliseconds for another app to release its lock.
    init(url: URL, lockTimeout: Int32 = 1_500) throws {
        let path = url.path(percentEncoded: false)
        do {
            handle = try Self.open(path, flags: SQLITE_OPEN_READONLY, lockTimeout: lockTimeout)
        } catch let failure as Failure
            where failure.code != SQLITE_BUSY && failure.code != SQLITE_LOCKED && Self.hasPendingWrites(path) == false {
            // An app that quits cleanly leaves its WAL database without the -wal file, and a read-only
            // connection cannot create one. Nothing waits to be merged, so the file is complete.
            handle = try Self.open(
                url.absoluteString + "?immutable=1", flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, lockTimeout: lockTimeout
            )
        }
    }

    deinit {
        sqlite3_close(handle)
    }

    /// The tables that hold rows of their own. Virtual ones, such as search indexes, repeat another's.
    func tableNames() throws -> [String] {
        var names: [String] = []
        let sql = "SELECT name FROM sqlite_master WHERE type = 'table' AND rootpage > 0 AND name NOT LIKE 'sqlite_%';"
        try forEachRow(of: sql) { statement in
            if let text = sqlite3_column_text(statement, 0) {
                names.append(String(cString: text))
            }
        }
        return names
    }

    func columns(of table: String) throws -> [String] {
        guard try tableNames().contains(table) else { return [] }
        var names: [String] = []
        try forEachRow(of: "PRAGMA table_info(\(Self.quoteIdentifier(table)));") { statement in
            if let text = sqlite3_column_text(statement, 1) {
                names.append(String(cString: text))
            }
        }
        return names
    }

    /// Reads up to `limit` rows from `table`, selecting only the requested verified columns and
    /// skipping any `SQLITE_BLOB` cell values.
    func readRows(
        from table: String,
        columns requestedColumns: [String],
        order: RowOrder = .stored,
        limit: Int
    ) throws -> [[String: String]] {
        guard limit > 0 else { return [] }
        let validColumns = Set(try columns(of: table))
        let selected = requestedColumns.filter { validColumns.contains($0) }
        guard selected.isEmpty == false else { return [] }

        var sorting: [String] = []
        if case .newestFirst(let column) = order {
            if let column, validColumns.contains(column) {
                sorting.append("\(Self.quoteIdentifier(column)) DESC")
            }
            if hasRowID(table) {
                sorting.append("rowid DESC")
            }
        }
        let columnList = selected.map(Self.quoteIdentifier).joined(separator: ", ")
        let orderBy = sorting.isEmpty ? "" : " ORDER BY " + sorting.joined(separator: ", ")
        let sql = "SELECT \(columnList) FROM \(Self.quoteIdentifier(table))\(orderBy) LIMIT \(limit);"

        var rows: [[String: String]] = []
        try forEachRow(of: sql) { statement in
            var row: [String: String] = [:]
            for (index, column) in selected.enumerated() {
                let colIndex = Int32(index)
                switch sqlite3_column_type(statement, colIndex) {
                case SQLITE_TEXT:
                    if let cText = sqlite3_column_text(statement, colIndex) {
                        row[column] = String(cString: cText)
                    }
                case SQLITE_INTEGER:
                    row[column] = String(sqlite3_column_int64(statement, colIndex))
                case SQLITE_FLOAT:
                    row[column] = String(sqlite3_column_double(statement, colIndex))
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

    /// Opens a database and reads its schema, because SQLite reports most problems on the first read.
    private static func open(_ name: String, flags: Int32, lockTimeout: Int32) throws -> OpaquePointer {
        var db: OpaquePointer?
        var code = sqlite3_open_v2(name, &db, flags, nil)
        if code == SQLITE_OK {
            sqlite3_busy_timeout(db, lockTimeout)
            code = sqlite3_exec(db, "SELECT count(*) FROM sqlite_master;", nil, nil, nil)
        }
        guard code == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw Failure(code: code)
        }
        return db
    }

    /// Whether a file next to the database holds writes that reading the database alone would miss.
    private static func hasPendingWrites(_ path: String) -> Bool {
        ["-wal", "-journal"].contains { suffix in
            let attributes = try? FileManager.default.attributesOfItem(atPath: path + suffix)
            return (attributes?[.size] as? Int ?? 0) > 0
        }
    }

    /// Tables created `WITHOUT ROWID` have no row ID to sort by.
    private func hasRowID(_ table: String) -> Bool {
        (try? forEachRow(of: "SELECT rowid FROM \(Self.quoteIdentifier(table)) LIMIT 0;") { _ in }) != nil
    }

    private func forEachRow(of sql: String, _ body: (OpaquePointer) -> Void) throws {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else { throw Failure(code: prepared) }
        defer { sqlite3_finalize(statement) }

        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            body(statement)
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { throw Failure(code: step) }
    }

    private static func quoteIdentifier(_ name: String) -> String {
        let escaped = name.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}
