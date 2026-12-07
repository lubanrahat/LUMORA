//
//  Database.swift
//  LUMORA
//
//  A small, dependency-free SQLite layer. One connection guarded by a recursive
//  lock and opened in serialized mode. All durable LUMORA state — scan history,
//  results, cleanup records, activity, automations, cloud connection metadata —
//  lives here. User-facing preferences use UserDefaults, the native mechanism.
//

import Foundation
import SQLite3
import os

enum SQLValue: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    var intValue: Int64? {
        switch self {
        case .int(let value): return value
        case .double(let value): return Int64(value)
        case .text(let value): return Int64(value)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        case .text(let value): return Double(value)
        default: return nil
        }
    }

    var stringValue: String? {
        switch self {
        case .text(let value): return value
        case .int(let value): return String(value)
        case .double(let value): return String(value)
        default: return nil
        }
    }
}

struct DBRow: Sendable {
    private let storage: [String: SQLValue]

    init(storage: [String: SQLValue]) {
        self.storage = storage
    }

    subscript(_ key: String) -> SQLValue {
        storage[key] ?? .null
    }

    func string(_ key: String) -> String? { self[key].stringValue }
    func int(_ key: String) -> Int64? { self[key].intValue }
    func double(_ key: String) -> Double? { self[key].doubleValue }
    func bool(_ key: String) -> Bool { (self[key].intValue ?? 0) != 0 }
    func date(_ key: String) -> Date? {
        guard let value = self[key].doubleValue else { return nil }
        return Date(timeIntervalSince1970: value)
    }
}

struct DatabaseError: LocalizedError, Sendable {
    let code: Int32
    let message: String
    var errorDescription: String? { "Database error \(code): \(message)" }
}

final class Database: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    let path: String

    // MARK: Init

    init(url: URL) throws {
        self.path = url.path
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try open(path: url.path)
    }

    init(inMemory: Bool) throws {
        self.path = ":memory:"
        try open(path: ":memory:")
    }

    private func open(path: String) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(path, &db, flags, nil)
        guard result == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open database"
            if let db { sqlite3_close(db) }
            throw DatabaseError(code: result, message: message)
        }
        handle = db
        sqlite3_busy_timeout(db, 5_000)
        try executeScript("PRAGMA foreign_keys = ON;")
        try executeScript("PRAGMA synchronous = NORMAL;")
        if path != ":memory:" {
            try executeScript("PRAGMA journal_mode = WAL;")
        }
        try migrate()
    }

    deinit {
        if let handle { sqlite3_close(handle) }
    }

    // MARK: Public API

    func executeScript(_ sql: String) throws {
        try withLock {
            guard let handle else { throw DatabaseError(code: SQLITE_MISUSE, message: "Database is closed") }
            var errorPointer: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(handle, sql, nil, nil, &errorPointer)
            if result != SQLITE_OK {
                let message = errorPointer.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
                sqlite3_free(errorPointer)
                throw DatabaseError(code: result, message: message)
            }
        }
    }

    @discardableResult
    func execute(_ sql: String, _ binds: [SQLValue] = []) throws -> Int {
        try withLock {
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            try bind(statement, binds)
            let result = sqlite3_step(statement)
            guard result == SQLITE_DONE || result == SQLITE_ROW else {
                throw currentError(code: result)
            }
            return Int(sqlite3_changes(handle))
        }
    }

    func query(_ sql: String, _ binds: [SQLValue] = []) throws -> [DBRow] {
        try withLock {
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            try bind(statement, binds)
            var rows: [DBRow] = []
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_ROW {
                    rows.append(readRow(statement))
                } else if result == SQLITE_DONE {
                    break
                } else {
                    throw currentError(code: result)
                }
            }
            return rows
        }
    }

    func scalarInt(_ sql: String, _ binds: [SQLValue] = []) throws -> Int64? {
        try withLock {
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            try bind(statement, binds)
            let result = sqlite3_step(statement)
            if result == SQLITE_ROW { return sqlite3_column_int64(statement, 0) }
            if result == SQLITE_DONE { return nil }
            throw currentError(code: result)
        }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try withLock {
            try executeScript("BEGIN IMMEDIATE;")
            do {
                let value = try body()
                try executeScript("COMMIT;")
                return value
            } catch {
                try? executeScript("ROLLBACK;")
                throw error
            }
        }
    }

    func integrityCheck() throws -> Bool {
        let rows = try query("PRAGMA integrity_check;")
        return rows.first?.string("integrity_check") == "ok"
    }

    var fileSize: Int64 {
        guard path != ":memory:" else { return 0 }
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    func checkpoint() {
        try? executeScript("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    // MARK: Internals

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let handle else { throw DatabaseError(code: SQLITE_MISUSE, message: "Database is closed") }
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else {
            throw currentError(code: result)
        }
        return statement
    }

    private func bind(_ statement: OpaquePointer, _ values: [SQLValue]) throws {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .null:
                result = sqlite3_bind_null(statement, index)
            case .int(let int):
                result = sqlite3_bind_int64(statement, index, int)
            case .double(let double):
                result = sqlite3_bind_double(statement, index, double)
            case .text(let string):
                result = sqlite3_bind_text(statement, index, string, -1, Self.transient)
            case .blob(let data):
                result = data.withUnsafeBytes { buffer in
                    sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(buffer.count), Self.transient)
                }
            }
            guard result == SQLITE_OK else { throw currentError(code: result) }
        }
    }

    private func readRow(_ statement: OpaquePointer) -> DBRow {
        var storage: [String: SQLValue] = [:]
        let count = sqlite3_column_count(statement)
        for index in 0..<count {
            let name = String(cString: sqlite3_column_name(statement, index))
            let type = sqlite3_column_type(statement, index)
            let value: SQLValue
            switch type {
            case SQLITE_INTEGER:
                value = .int(sqlite3_column_int64(statement, index))
            case SQLITE_FLOAT:
                value = .double(sqlite3_column_double(statement, index))
            case SQLITE_TEXT:
                if let pointer = sqlite3_column_text(statement, index) {
                    value = .text(String(cString: pointer))
                } else {
                    value = .null
                }
            case SQLITE_BLOB:
                if let pointer = sqlite3_column_blob(statement, index) {
                    let length = sqlite3_column_bytes(statement, index)
                    value = .blob(Data(bytes: pointer, count: Int(length)))
                } else {
                    value = .null
                }
            default:
                value = .null
            }
            storage[name] = value
        }
        return DBRow(storage: storage)
    }

    private func currentError(code: Int32) -> DatabaseError {
        let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
        return DatabaseError(code: code, message: message)
    }

    private func migrate() throws {
        let version = Int(try scalarInt("PRAGMA user_version;") ?? 0)
        guard version < Schema.latestVersion else { return }
        try transaction {
            for index in version..<Schema.latestVersion {
                try executeScript(Schema.migrations[index])
            }
            try executeScript("PRAGMA user_version = \(Schema.latestVersion);")
        }
        AppLog.database.info("Database migrated to version \(Schema.latestVersion, privacy: .public)")
    }

    private static var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }
}

// MARK: - Helpers

extension Database {
    static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("LUMORA", isDirectory: true)
    }

    /// The support folder used by the previous NOVA build. It is only read for a
    /// one-time copy and is never deleted by the migration.
    static var legacyAppSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("NOVA", isDirectory: true)
    }

    static func defaultURL() -> URL {
        appSupportDirectory.appendingPathComponent("LUMORA.sqlite")
    }

    static func legacyURL() -> URL {
        legacyAppSupportDirectory.appendingPathComponent("NOVA.sqlite")
    }

    static func openDefault() throws -> Database {
        try migrateLegacyDatabaseIfNeeded()
        return try Database(url: defaultURL())
    }

    static func openInMemory() throws -> Database {
        try Database(inMemory: true)
    }

    /// Copies the old database into LUMORA's support folder with SQLite's
    /// backup API. The original database, WAL, and support folder stay in place
    /// so nothing is lost if the user wants to keep or archive the old build.
    /// A failed copy throws so the caller can fall back to a temporary session
    /// instead of creating an empty database that would block a retry.
    static func migrateLegacyDatabaseIfNeeded() throws {
        let fileManager = FileManager.default
        let destination = defaultURL()
        let source = legacyURL()
        guard !fileManager.fileExists(atPath: destination.path),
              fileManager.fileExists(atPath: source.path) else { return }
        do {
            try fileManager.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
            try copyDatabase(from: source, to: destination)
            AppLog.database.info("Copied the previous NOVA database to LUMORA; the original was left untouched.")
        } catch {
            for suffix in ["", "-wal", "-shm"] {
                try? fileManager.removeItem(at: URL(fileURLWithPath: destination.path + suffix))
            }
            AppLog.database.error("Previous database migration failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    private static func copyDatabase(from sourceURL: URL, to destinationURL: URL) throws {
        var source: OpaquePointer?
        var destination: OpaquePointer?
        defer {
            if let destination { sqlite3_close(destination) }
            if let source { sqlite3_close(source) }
        }

        let sourceStatus = sqlite3_open_v2(sourceURL.path, &source, SQLITE_OPEN_READONLY, nil)
        guard sourceStatus == SQLITE_OK, let source else {
            throw DatabaseError(code: sourceStatus, message: "Could not read the previous database at \(sourceURL.path)")
        }

        let destinationStatus = sqlite3_open_v2(
            destinationURL.path,
            &destination,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
            nil
        )
        guard destinationStatus == SQLITE_OK, let destination else {
            throw DatabaseError(code: destinationStatus, message: "Could not create the new database at \(destinationURL.path)")
        }

        guard let backup = sqlite3_backup_init(destination, "main", source, "main") else {
            throw DatabaseError(code: sqlite3_errcode(destination), message: String(cString: sqlite3_errmsg(destination)))
        }
        let step = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finish == SQLITE_OK else {
            throw DatabaseError(
                code: finish == SQLITE_OK ? step : finish,
                message: "Could not copy the previous database"
            )
        }
    }
}
