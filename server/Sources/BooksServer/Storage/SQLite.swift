import Foundation
import SwiftToolchainCSQLite

enum SQLValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

protocol SQLConvertible {
    var sqlValue: SQLValue { get }
}

extension String: SQLConvertible { var sqlValue: SQLValue { .text(self) } }
extension Int: SQLConvertible { var sqlValue: SQLValue { .integer(Int64(self)) } }
extension Int64: SQLConvertible { var sqlValue: SQLValue { .integer(self) } }
extension Double: SQLConvertible { var sqlValue: SQLValue { .real(self) } }
extension Bool: SQLConvertible { var sqlValue: SQLValue { .integer(self ? 1 : 0) } }
extension Data: SQLConvertible { var sqlValue: SQLValue { .blob(self) } }
extension Date: SQLConvertible { var sqlValue: SQLValue { .real(timeIntervalSince1970) } }
extension Optional: SQLConvertible where Wrapped: SQLConvertible {
    var sqlValue: SQLValue { self?.sqlValue ?? .null }
}

struct SQLRow: Sendable {
    fileprivate let values: [String: SQLValue]

    func string(_ column: String) -> String? {
        switch values[column] {
        case let .text(value): return value
        case let .integer(value): return String(value)
        case let .real(value): return String(value)
        default: return nil
        }
    }

    func int(_ column: String) -> Int64? {
        switch values[column] {
        case let .integer(value): return value
        case let .real(value): return Int64(value)
        default: return nil
        }
    }

    func double(_ column: String) -> Double? {
        switch values[column] {
        case let .real(value): return value
        case let .integer(value): return Double(value)
        default: return nil
        }
    }

    func bool(_ column: String) -> Bool { (int(column) ?? 0) != 0 }

    func date(_ column: String) -> Date? { double(column).map(Date.init(timeIntervalSince1970:)) }

    func data(_ column: String) -> Data? {
        if case let .blob(value) = values[column] { return value }
        return nil
    }
}

struct SQLiteError: Error, CustomStringConvertible {
    let code: Int32
    let message: String
    var description: String { "SQLite error \(code): \(message)" }
}

/// A single SQLite connection. Not thread-safe on its own: `LibraryStore` (an actor) owns it.
final class SQLiteConnection: @unchecked Sendable {
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(path, &handle, flags, nil)
        guard status == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open \(path)"
            sqlite3_close(handle)
            throw SQLiteError(code: status, message: message)
        }
        sqlite3_busy_timeout(handle, 5_000)
        try execute("PRAGMA journal_mode = WAL")
        try execute("PRAGMA foreign_keys = ON")
        try execute("PRAGMA synchronous = NORMAL")
    }

    deinit { sqlite3_close(handle) }

    func execute(_ sql: String, _ parameters: [any SQLConvertible] = []) throws {
        _ = try run(sql, parameters, collect: false)
    }

    func query(_ sql: String, _ parameters: [any SQLConvertible] = []) throws -> [SQLRow] {
        try run(sql, parameters, collect: true)
    }

    var changes: Int { Int(sqlite3_changes(handle)) }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func run(_ sql: String, _ parameters: [any SQLConvertible], collect: Bool) throws -> [SQLRow] {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
        defer { sqlite3_finalize(statement) }

        for (index, parameter) in parameters.enumerated() {
            let position = Int32(index + 1)
            switch parameter.sqlValue {
            case .null: sqlite3_bind_null(statement, position)
            case let .integer(value): sqlite3_bind_int64(statement, position, value)
            case let .real(value): sqlite3_bind_double(statement, position, value)
            case let .text(value): sqlite3_bind_text(statement, position, value, -1, Self.transient)
            case let .blob(value):
                _ = value.withUnsafeBytes { sqlite3_bind_blob(statement, position, $0.baseAddress, Int32($0.count), Self.transient) }
            }
        }

        var rows: [SQLRow] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { try check(status); break }
            guard collect else { continue }
            var values: [String: SQLValue] = [:]
            for column in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, column))
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: values[name] = .integer(sqlite3_column_int64(statement, column))
                case SQLITE_FLOAT: values[name] = .real(sqlite3_column_double(statement, column))
                case SQLITE_TEXT: values[name] = .text(String(cString: sqlite3_column_text(statement, column)))
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(statement, column))
                    values[name] = .blob(count > 0 ? Data(bytes: sqlite3_column_blob(statement, column), count: count) : Data())
                default: values[name] = .null
                }
            }
            rows.append(SQLRow(values: values))
        }
        return rows
    }

    private func check(_ status: Int32) throws {
        guard status == SQLITE_OK || status == SQLITE_ROW || status == SQLITE_DONE else {
            throw SQLiteError(code: status, message: String(cString: sqlite3_errmsg(handle)))
        }
    }
}
