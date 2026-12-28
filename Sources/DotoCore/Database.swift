import Foundation
import SQLite3

public struct DatabaseError: Error, LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

/// The few lines of SQLite that doto needs. Not a general wrapper.
final class Database {
    private var handle: OpaquePointer?

    init(path: String, create: Bool = true) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | (create ? SQLITE_OPEN_CREATE : 0)
        let status = sqlite3_open_v2(path, &handle, flags, nil)
        guard status == SQLITE_OK else {
            let error = DatabaseError(message: message)
            sqlite3_close_v2(handle)
            throw error
        }
        sqlite3_busy_timeout(handle, 2000)
    }

    deinit { sqlite3_close_v2(handle) }

    private var message: String { handle.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory" }

    /// Number of rows changed by the last statement.
    var changes: Int { Int(sqlite3_changes(handle)) }

    func script(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw DatabaseError(message: message) }
    }

    func run(_ sql: String, _ values: Value...) throws {
        _ = try query(sql, values) { _ in }
    }

    func run(_ sql: String, _ values: [Value]) throws {
        _ = try query(sql, values) { _ in }
    }

    func rows<T>(_ sql: String, _ values: Value..., read: (Row) throws -> T) throws -> [T] {
        try query(sql, values, read: read)
    }

    private func query<T>(_ sql: String, _ values: [Value], read: (Row) throws -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError(message: message)
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            // Text ends at the first NUL for SQLite, which would drop the rest without a word.
            let status = switch value {
            case .text(let text): sqlite3_bind_text(statement, position, text.replacing("\0", with: ""), -1, Self.copy)
            case .real(let number): sqlite3_bind_double(statement, position, number)
            case .null: sqlite3_bind_null(statement, position)
            }
            guard status == SQLITE_OK else { throw DatabaseError(message: message) }
        }
        var result: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: result.append(try read(Row(statement: statement)))
            case SQLITE_DONE: return result
            default: throw DatabaseError(message: message)
            }
        }
    }

    func transaction<T>(_ work: () throws -> T) throws -> T {
        try script("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try script("COMMIT")
            return result
        } catch {
            try? script("ROLLBACK")
            throw error
        }
    }

    /// Tells SQLite to copy bound text, because Swift frees its buffer when the call returns.
    private static let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    enum Value {
        case text(String)
        case real(Double)
        case null

        static func id(_ id: UUID) -> Value { .text(id.uuidString) }
        static func date(_ date: Date?) -> Value { date.map { .real($0.timeIntervalSince1970) } ?? .null }
    }

    struct Row {
        fileprivate let statement: OpaquePointer

        func text(_ column: Int32) -> String { sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "" }
        func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
        func real(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func date(_ column: Int32) -> Date? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(statement, column))
        }
        func id(_ column: Int32) throws -> UUID {
            guard let id = UUID(uuidString: text(column)) else { throw DatabaseError(message: "Unreadable id in column \(column)") }
            return id
        }
    }
}
