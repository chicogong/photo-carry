import Foundation
import SQLite3

public struct CarryError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

enum SQL: Equatable {
    case text(String)
    case int(Int64)
    case real(Double)
    case null
    var string: String {
        if case .text(let v) = self { return v }
        return ""
    }
    var integer: Int64 {
        if case .int(let v) = self { return v }
        return 0
    }
    var double: Double {
        switch self {
        case .real(let v): return v
        case .int(let v): return Double(v)
        default: return 0
        }
    }
}
typealias Row = [SQL]

final class Database: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var handle: OpaquePointer?
    private var statements = [String: OpaquePointer]()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private struct PageKey: Hashable {
        let selection: Selection
        let offset, limit: Int
    }
    private var pages = [PageKey: [Asset]]()
    private var counts = [Selection: Int]()
    private var version: (Int64, Int64) = (-1, -1)

    // data_version changes on another connection's commit. total_changes covers in-memory catalogs.
    private func validateCache() throws {
        let current = (try run("PRAGMA data_version")[0][0].integer, sqlite3_total_changes64(handle))
        if version != current {
            pages.removeAll(keepingCapacity: true)
            counts.removeAll(keepingCapacity: true)
            version = current
        }
    }
    func cachedPage(_ s: Selection, offset: Int, limit: Int, fetch: () throws -> [Asset]) throws -> [Asset] {
        lock.lock()
        defer { lock.unlock() }
        try validateCache()
        let key = PageKey(selection: s, offset: offset, limit: limit)
        if let hit = pages[key] { return hit }
        let result = try fetch()
        if pages.count >= 16, let first = pages.keys.first { pages.removeValue(forKey: first) }
        pages[key] = result
        return result
    }
    func cachedCount(_ s: Selection, fetch: () throws -> Int) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        try validateCache()
        if let hit = counts[s] { return hit }
        let result = try fetch()
        if counts.count >= 64 { counts.removeAll(keepingCapacity: true) }
        counts[s] = result
        return result
    }
    init(_ path: String, readOnly: Bool = false) throws {
        let mode = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        // SQLite NOFOLLOW also checks ancestors. Darwin exposes /private/var via the system /var alias.
        var canonical = path
        if path != ":memory:", let parent = realpath((path as NSString).deletingLastPathComponent, nil) {
            canonical = String(cString: parent) + "/" + (path as NSString).lastPathComponent
            free(parent)
        }
        guard sqlite3_open_v2(canonical, &handle, mode | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK
        else {
            let error = CarryError("无法打开索引（\(sqlite3_extended_errcode(handle))）：\(path) · \(failure().message)")
            sqlite3_close(handle)
            handle = nil
            throw error
        }
        sqlite3_busy_timeout(handle, 2500)
        try script("PRAGMA foreign_keys=ON; PRAGMA trusted_schema=OFF;")
    }
    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close_v2(handle)
    }
    private func failure() -> CarryError {
        guard let handle else { return CarryError("无法打开索引。") }
        let code = sqlite3_extended_errcode(handle)
        return CarryError(String(cString: sqlite3_errmsg(handle)) + " (SQLite " + String(code) + ")")
    }
    func script(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }
    @discardableResult func run(_ sql: String, _ args: [SQL] = []) throws -> [Row] {
        lock.lock()
        defer { lock.unlock() }
        let statement: OpaquePointer
        if let cached = statements[sql] {
            statement = cached
        } else {
            var raw: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &raw, nil) == SQLITE_OK, let raw else { throw failure() }
            statement = raw
            statements[sql] = raw
        }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (position, value) in args.enumerated() {
            let i = Int32(position + 1)
            let result: Int32
            switch value {
            case .text(let s): result = s.withCString { sqlite3_bind_text(statement, i, $0, -1, transient) }
            case .int(let n): result = sqlite3_bind_int64(statement, i, n)
            case .real(let d): result = sqlite3_bind_double(statement, i, d)
            case .null: result = sqlite3_bind_null(statement, i)
            }
            guard result == SQLITE_OK else { throw failure() }
        }
        var rows = [Row]()
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return rows }
            guard code == SQLITE_ROW else { throw failure() }
            rows.append(
                (0..<sqlite3_column_count(statement)).map { i in
                    switch sqlite3_column_type(statement, i) {
                    case SQLITE_TEXT: return .text(String(cString: sqlite3_column_text(statement, i)))
                    case SQLITE_INTEGER: return .int(sqlite3_column_int64(statement, i))
                    case SQLITE_FLOAT: return .real(sqlite3_column_double(statement, i))
                    default: return .null
                    }
                })
        }
    }
    func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try script("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try script("COMMIT")
            return result
        } catch {
            try? script("ROLLBACK")
            throw error
        }
    }
    func snapshot(to url: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        let target = try Database(url.path)
        guard let backup = sqlite3_backup_init(target.handle, "main", handle, "main") else { throw target.failure() }
        let result = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE, finish == SQLITE_OK else { throw target.failure() }
    }
}
