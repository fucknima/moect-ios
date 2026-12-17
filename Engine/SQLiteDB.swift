//
//  SQLiteDB.swift
//  Moect
//
//  Minimal sqlite3 wrapper: read-only queries for WeChat databases.
//

import Foundation
import SQLite3

private let sqlValueTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum SQLiteError: LocalizedError {
    case open(String, String)
    case prepare(String, String)
    case step(String)

    var errorDescription: String? {
        switch self {
        case .open(let path, let message):
            return "打开数据库失败：\(path)（\(message)）"
        case .prepare(let sql, let message):
            return "SQL 准备失败：\(message) [\(sql.prefix(80))]"
        case .step(let message):
            return "SQL 读取失败：\(message)"
        }
    }
}

enum SQLValue: Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    var intValue: Int64? {
        switch self {
        case .integer(let value): return value
        case .real(let value): return Int64(value)
        case .text(let value): return Int64(value)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .real(let value): return value
        case .integer(let value): return Double(value)
        case .text(let value): return Double(value)
        default: return nil
        }
    }

    var stringValue: String? {
        switch self {
        case .text(let value): return value
        case .integer(let value): return String(value)
        case .real(let value): return String(value)
        case .blob(let data): return String(data: data, encoding: .utf8)
        case .null: return nil
        }
    }

    var dataValue: Data? {
        switch self {
        case .blob(let data): return data
        case .text(let value): return value.data(using: .utf8)
        default: return nil
        }
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }
}

final class SQLiteDB {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    let path: String

    init(path: String, readonly: Bool = true) throws {
        self.path = path
        var db: OpaquePointer?
        let flags = readonly
            ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
            : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_URI)
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let db { sqlite3_close(db) }
            throw SQLiteError.open(path, message)
        }
        self.handle = db
        sqlite3_busy_timeout(db, 1500)
    }

    deinit {
        if let handle {
            sqlite3_close(handle)
        }
    }

    func close() {
        lock.lock()
        if let handle {
            sqlite3_close(handle)
            self.handle = nil
        }
        lock.unlock()
    }

    func exec(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw SQLiteError.step("数据库已关闭") }
        var error: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &error)
        if rc != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "code \(rc)"
            if let error { sqlite3_free(error) }
            throw SQLiteError.step(message)
        }
    }

    func query(_ sql: String, _ bind: [SQLValue] = []) throws -> [[SQLValue]] {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { throw SQLiteError.step("数据库已关闭") }

        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            let message = String(cString: sqlite3_errmsg(handle))
            if let stmt { sqlite3_finalize(stmt) }
            throw SQLiteError.prepare(sql, message)
        }
        defer { sqlite3_finalize(stmt) }

        for (offset, value) in bind.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .null:
                sqlite3_bind_null(stmt, index)
            case .integer(let v):
                sqlite3_bind_int64(stmt, index, v)
            case .real(let v):
                sqlite3_bind_double(stmt, index, v)
            case .text(let s):
                sqlite3_bind_text(stmt, index, s, -1, sqlValueTransient)
            case .blob(let data):
                if data.isEmpty {
                    sqlite3_bind_zeroblob(stmt, index, 0)
                } else {
                    _ = data.withUnsafeBytes { raw in
                        sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(data.count), sqlValueTransient)
                    }
                }
            }
        }

        var rows: [[SQLValue]] = []
        let columns = Int(sqlite3_column_count(stmt))
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW {
                var row: [SQLValue] = []
                row.reserveCapacity(columns)
                for column in 0..<columns {
                    let index = Int32(column)
                    switch sqlite3_column_type(stmt, index) {
                    case SQLITE_INTEGER:
                        row.append(.integer(sqlite3_column_int64(stmt, index)))
                    case SQLITE_FLOAT:
                        row.append(.real(sqlite3_column_double(stmt, index)))
                    case SQLITE_TEXT:
                        if let pointer = sqlite3_column_text(stmt, index) {
                            let count = Int(sqlite3_column_bytes(stmt, index))
                            let data = Data(bytes: pointer, count: count)
                            if let text = String(data: data, encoding: .utf8) {
                                row.append(.text(text))
                            } else {
                                row.append(.blob(data))
                            }
                        } else {
                            row.append(.null)
                        }
                    case SQLITE_BLOB:
                        if let pointer = sqlite3_column_blob(stmt, index) {
                            let count = Int(sqlite3_column_bytes(stmt, index))
                            row.append(.blob(Data(bytes: pointer, count: count)))
                        } else {
                            row.append(.null)
                        }
                    default:
                        row.append(.null)
                    }
                }
                rows.append(row)
            } else if step == SQLITE_DONE {
                break
            } else {
                let message = String(cString: sqlite3_errmsg(handle))
                throw SQLiteError.step(message)
            }
        }
        return rows
    }

    func scalarInt(_ sql: String, _ bind: [SQLValue] = []) -> Int64 {
        (try? query(sql, bind))?.first?.first?.intValue ?? 0
    }

    func scalarString(_ sql: String, _ bind: [SQLValue] = []) -> String? {
        (try? query(sql, bind))?.first?.first?.stringValue
    }

    func tableNames() -> [String] {
        let rows = (try? query("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name")) ?? []
        return rows.compactMap { $0.first?.stringValue }
    }

    func hasTable(_ name: String) -> Bool {
        let rows = (try? query("SELECT 1 FROM sqlite_master WHERE type='table' AND name=? LIMIT 1", [.text(name)])) ?? []
        return !rows.isEmpty
    }

    func columnNames(of table: String) -> [String] {
        let rows = (try? query("PRAGMA table_info(\(quoteIdentifier(table)))")) ?? []
        return rows.compactMap { $0.count > 1 ? $0[1].stringValue : nil }
    }

    private func quoteIdentifier(_ name: String) -> String {
        let escaped = name.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}
