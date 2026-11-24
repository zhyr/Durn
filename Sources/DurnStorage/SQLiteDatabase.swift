import Foundation
import SQLite3

public enum SQLiteError: Error, CustomStringConvertible {
    case open(String)
    case prepare(String, String)
    case step(String, String)
    case corrupt(String)

    public var description: String {
        switch self {
        case .open(let message): return "sqlite open failed: \(message)"
        case .prepare(let sql, let message): return "sqlite prepare failed: \(message) [\(sql)]"
        case .step(let sql, let message): return "sqlite step failed: \(message) [\(sql)]"
        case .corrupt(let message): return "sqlite integrity check failed: \(message)"
        }
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class SQLiteStatement {
    private let database: OpaquePointer
    private var statement: OpaquePointer?
    private let sql: String

    init(database: OpaquePointer, sql: String) throws {
        self.database = database
        self.sql = sql
        var handle: OpaquePointer?
        let result = sqlite3_prepare_v2(database, sql, -1, &handle, nil)
        guard result == SQLITE_OK, handle != nil else {
            let message = String(cString: sqlite3_errmsg(database))
            throw SQLiteError.prepare(sql, message)
        }
        self.statement = handle
    }

    deinit {
        sqlite3_finalize(statement)
    }

    public func bind(_ index: Int32, _ value: String) {
        sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT)
    }

    public func bind(_ index: Int32, _ value: String?) {
        if let value = value {
            bind(index, value)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    public func bind(_ index: Int32, _ value: Int) {
        sqlite3_bind_int64(statement, index, Int64(value))
    }

    public func bind(_ index: Int32, _ value: Double) {
        sqlite3_bind_double(statement, index, value)
    }

    @discardableResult
    public func step() throws -> Bool {
        let result = sqlite3_step(statement)
        switch result {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default:
            let message = String(cString: sqlite3_errmsg(database))
            throw SQLiteError.step(sql, message)
        }
    }

    public func text(_ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: pointer)
    }

    public func int(_ column: Int32) -> Int {
        Int(sqlite3_column_int64(statement, column))
    }

    public func double(_ column: Int32) -> Double {
        sqlite3_column_double(statement, column)
    }
}

public final class DurnDatabase {
    public enum OpenMode {
        case readWrite
        case readOnly
    }

    public let path: String
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()

    public init(path: String, mode: OpenMode = .readWrite) throws {
        self.path = path
        let directory = (path as NSString).deletingLastPathComponent
        if mode == .readWrite {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        }

        var flags: Int32 = 0
        switch mode {
        case .readWrite:
            flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        case .readOnly:
            flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        }

        var db: OpaquePointer?
        let result = sqlite3_open_v2(path, &db, flags, nil)
        guard result == SQLITE_OK, let opened = db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let db = db { sqlite3_close(db) }
            throw SQLiteError.open("\(path): \(message)")
        }
        self.handle = opened
        sqlite3_busy_timeout(opened, 3000)

        if mode == .readWrite {
            try execute("PRAGMA journal_mode=WAL;")
            try execute("PRAGMA synchronous=NORMAL;")
        }
        try execute("PRAGMA foreign_keys=ON;")
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let handle = handle {
            sqlite3_close(handle)
            self.handle = nil
        }
    }

    public var isOpen: Bool { handle != nil }

    public func execute(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle = handle else { throw SQLiteError.open("database closed") }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        guard result == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            sqlite3_free(errorMessage)
            throw SQLiteError.step(sql, message)
        }
    }

    public func statement(_ sql: String) throws -> SQLiteStatement {
        lock.lock()
        defer { lock.unlock() }
        guard let handle = handle else { throw SQLiteError.open("database closed") }
        return try SQLiteStatement(database: handle, sql: sql)
    }

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE;")
        do {
            let value = try body()
            try execute("COMMIT;")
            return value
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    @discardableResult
    public func integrityCheck() throws -> Bool {
        let statement = try statement("PRAGMA integrity_check;")
        guard try statement.step() else { return false }
        let result = statement.text(0) ?? ""
        if result == "ok" { return true }
        throw SQLiteError.corrupt(result)
    }

    /// 生成一致性快照，用于备份与 staging，不中断当前连接。
    public func snapshot(to destinationPath: String) throws {
        let directory = (destinationPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destinationPath) {
            try FileManager.default.removeItem(atPath: destinationPath)
        }
        let escaped = destinationPath.replacingOccurrences(of: "'", with: "''")
        try execute("VACUUM INTO '\(escaped)';")
    }

    public func userVersion() throws -> Int {
        let statement = try statement("PRAGMA user_version;")
        guard try statement.step() else { return 0 }
        return statement.int(0)
    }
}
