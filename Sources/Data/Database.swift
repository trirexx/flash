import Foundation
import SQLite3

/// Errors thrown by the small SQLite wrapper.
enum DBError: Error, LocalizedError {
    case open(String)
    case prepare(String, String)
    case step(String)

    var errorDescription: String? {
        switch self {
        case .open(let m): return "Could not open database: \(m)"
        case .prepare(let m, let sql): return "SQL error: \(m) in \(sql)"
        case .step(let m): return "SQL error: \(m)"
        }
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A value that can be bound to a statement parameter.
enum SQLValue {
    case int(Int64)
    case double(Double)
    case text(String)
    case null
}

protocol SQLBindable { var sqlValue: SQLValue { get } }
extension Int: SQLBindable { var sqlValue: SQLValue { .int(Int64(self)) } }
extension Int64: SQLBindable { var sqlValue: SQLValue { .int(self) } }
extension Double: SQLBindable { var sqlValue: SQLValue { .double(self) } }
extension String: SQLBindable { var sqlValue: SQLValue { .text(self) } }
extension Bool: SQLBindable { var sqlValue: SQLValue { .int(self ? 1 : 0) } }
extension Optional: SQLBindable where Wrapped: SQLBindable {
    var sqlValue: SQLValue {
        switch self {
        case .some(let v): return v.sqlValue
        case .none: return .null
        }
    }
}

/// One result row, read by column index.
struct Row {
    fileprivate let stmt: OpaquePointer

    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(stmt, i)) }
    func int64(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
    func string(_ i: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, i) else { return "" }
        return String(cString: c)
    }
    func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
}

/// Minimal thread-confined SQLite connection.
final class Database {
    private var handle: OpaquePointer?

    init(path: String, readOnly: Bool = false) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        if sqlite3_open_v2(path, &handle, flags | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(handle)
            throw DBError.open(msg)
        }
        sqlite3_busy_timeout(handle, 3000)
    }

    deinit { sqlite3_close(handle) }

    private var lastError: String { String(cString: sqlite3_errmsg(handle)) }

    private func prepare(_ sql: String, _ args: [SQLBindable]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw DBError.prepare(lastError, sql)
        }
        for (idx, arg) in args.enumerated() {
            let pos = Int32(idx + 1)
            switch arg.sqlValue {
            case .int(let v): sqlite3_bind_int64(s, pos, v)
            case .double(let v): sqlite3_bind_double(s, pos, v)
            case .text(let v): sqlite3_bind_text(s, pos, v, -1, SQLITE_TRANSIENT)
            case .null: sqlite3_bind_null(s, pos)
            }
        }
        return s
    }

    /// Run a statement that returns no rows.
    func execute(_ sql: String, _ args: SQLBindable...) throws {
        try execute(sql, args: args)
    }

    func execute(_ sql: String, args: [SQLBindable]) throws {
        let s = try prepare(sql, args)
        defer { sqlite3_finalize(s) }
        let rc = sqlite3_step(s)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw DBError.step(lastError) }
    }

    /// Run several semicolon-separated statements with no parameters.
    func executeScript(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? lastError
            sqlite3_free(err)
            throw DBError.step(msg)
        }
    }

    /// Run a query and map every row.
    func query<T>(_ sql: String, _ args: SQLBindable..., map: (Row) throws -> T) throws -> [T] {
        try query(sql, args: args, map: map)
    }

    func query<T>(_ sql: String, args: [SQLBindable], map: (Row) throws -> T) throws -> [T] {
        let s = try prepare(sql, args)
        defer { sqlite3_finalize(s) }
        var out: [T] = []
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_ROW {
                out.append(try map(Row(stmt: s)))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw DBError.step(lastError)
            }
        }
        return out
    }

    func scalarInt(_ sql: String, _ args: SQLBindable...) throws -> Int {
        try query(sql, args: args) { $0.int(0) }.first ?? 0
    }

    func scalarString(_ sql: String, _ args: SQLBindable...) throws -> String? {
        try query(sql, args: args) { $0.string(0) }.first
    }

    func transaction(_ body: () throws -> Void) throws {
        try executeScript("BEGIN")
        do {
            try body()
            try executeScript("COMMIT")
        } catch {
            try? executeScript("ROLLBACK")
            throw error
        }
    }

    func tableExists(_ name: String) throws -> Bool {
        try scalarInt("SELECT count(*) FROM sqlite_master WHERE type='table' AND name=?", name) > 0
    }
}
