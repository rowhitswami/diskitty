import Foundation
import SQLite3

/// A small wrapper around the SQLite that ships with macOS.
public final class Database: @unchecked Sendable {
    public enum Value: Sendable, Equatable {
        case int(Int64), real(Double), text(String), null
        public static func optional(_ s: String?) -> Value { s.map(Value.text) ?? .null }
        public static func optional(_ i: Int64?) -> Value { i.map(Value.int) ?? .null }
        public static func date(_ d: Date) -> Value { .real(d.timeIntervalSince1970) }
    }

    public struct Failure: Error, CustomStringConvertible { public let description: String }

    public struct Row: Sendable {
        fileprivate let values: [Value]
        public func int(_ i: Int) -> Int64 { if case .int(let v) = values[i] { v } else { 0 } }
        public func optionalInt(_ i: Int) -> Int64? { if case .int(let v) = values[i] { v } else { nil } }
        public func text(_ i: Int) -> String? { if case .text(let v) = values[i] { v } else { nil } }
        public func date(_ i: Int) -> Date {
            switch values[i] {
            case .real(let v): Date(timeIntervalSince1970: v)
            case .int(let v): Date(timeIntervalSince1970: Double(v))
            default: .distantPast
            }
        }
    }

    /// A row while it is being read, without a copy of anything. For when there are very many.
    public struct Cursor {
        fileprivate let statement: OpaquePointer
        public func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
        public func text(_ i: Int32) -> String? { sqlite3_column_text(statement, i).map { String(cString: $0) } }
        fileprivate var row: Row {
            Row(values: (0..<sqlite3_column_count(statement)).map { i in
                switch sqlite3_column_type(statement, i) {
                case SQLITE_INTEGER: .int(int(i))
                case SQLITE_FLOAT: .real(sqlite3_column_double(statement, i))
                case SQLITE_TEXT: .optional(text(i))
                default: .null
                }
            })
        }
    }

    public let url: URL
    private var handle: OpaquePointer?
    private var prepared: [String: OpaquePointer] = [:]
    private let lock = NSRecursiveLock()

    /// `migrations` run once each, in order. Never edit one that has shipped; add another.
    public init(_ url: URL, migrations: [String]) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw failure() }
        sqlite3_busy_timeout(handle, 5000)
        try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
        let version = Int(try rows("PRAGMA user_version").first?.int(0) ?? 0)
        guard version <= migrations.count else { throw Failure(description: "Made by a newer version of \(Product.name)") }
        for (i, sql) in migrations.enumerated().dropFirst(version) {
            try transaction { try execute(sql); try execute("PRAGMA user_version = \(i + 1)") }
        }
    }

    deinit {
        prepared.values.forEach { sqlite3_finalize($0) }
        sqlite3_close_v2(handle)
    }

    private func failure() -> Failure { Failure(description: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Couldn't open the database") }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try execute("SAVEPOINT s")
        do {
            let result = try body()
            try execute("RELEASE s")
            return result
        } catch {
            try? execute("ROLLBACK TO s; RELEASE s")
            throw error
        }
    }

    public func run(_ sql: String, _ values: [Value] = []) throws { _ = try rows(sql, values) }

    @discardableResult
    public func insert(_ sql: String, _ values: [Value] = []) throws -> Int64 {
        lock.lock(); defer { lock.unlock() }
        try run(sql, values)
        return sqlite3_last_insert_rowid(handle)
    }

    public func rows(_ sql: String, _ values: [Value] = []) throws -> [Row] {
        var result: [Row] = []
        try each(sql, values) { result.append($0.row) }
        return result
    }

    /// `body` must not ask the same question again.
    public func each(_ sql: String, _ values: [Value] = [], _ body: (Cursor) throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        let statement: OpaquePointer
        if let known = prepared[sql] { statement = known } else {
            var fresh: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &fresh, nil) == SQLITE_OK, let fresh else { throw failure() }
            prepared[sql] = fresh
            statement = fresh
        }
        defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            let n = Int32(i + 1)
            let status = switch value {
            case .int(let v): sqlite3_bind_int64(statement, n, v)
            case .real(let v): sqlite3_bind_double(statement, n, v)
            case .text(let v): sqlite3_bind_text(statement, n, v, -1, copy)
            case .null: sqlite3_bind_null(statement, n)
            }
            guard status == SQLITE_OK else { throw failure() }
        }
        let cursor = Cursor(statement: statement)
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try body(cursor)
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }
}
