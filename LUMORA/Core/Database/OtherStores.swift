//
//  OtherStores.swift
//  LUMORA
//
//  Small persistence surfaces: cloud connection metadata (tokens live in the
//  Keychain), update history, bookmark backups, and user exclusions.
//

import Foundation

// MARK: - Cloud connections

struct CloudConnectionRecord: Identifiable, Sendable {
    let id: String
    let provider: String
    let displayName: String
    let account: String?
    let keychainRef: String
    let scopes: String?
    let createdAt: Date
    var lastSync: Date?
}

struct CloudConnectionStore: Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    func all() throws -> [CloudConnectionRecord] {
        try database.query("SELECT * FROM cloud_connections ORDER BY created_at DESC;").map { row in
            CloudConnectionRecord(
                id: row.string("id") ?? UUID().uuidString,
                provider: row.string("provider") ?? "",
                displayName: row.string("display_name") ?? "",
                account: row.string("account"),
                keychainRef: row.string("keychain_ref") ?? "",
                scopes: row.string("scopes"),
                createdAt: row.date("created_at") ?? Date(),
                lastSync: row.date("last_sync")
            )
        }
    }

    func save(_ record: CloudConnectionRecord) throws {
        try database.execute(
            """
            INSERT INTO cloud_connections (id, provider, display_name, account, keychain_ref, scopes, created_at, last_sync)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET account = excluded.account, last_sync = excluded.last_sync;
            """,
            [
                .text(record.id), .text(record.provider), .text(record.displayName),
                record.account.map(SQLValue.text) ?? .null, .text(record.keychainRef),
                record.scopes.map(SQLValue.text) ?? .null,
                .double(record.createdAt.timeIntervalSince1970),
                record.lastSync.map { SQLValue.double($0.timeIntervalSince1970) } ?? .null
            ]
        )
    }

    func delete(id: String) throws {
        try database.execute("DELETE FROM cloud_connections WHERE id = ?;", [.text(id)])
    }
}

// MARK: - Update history

struct UpdateRecord: Identifiable, Sendable {
    let id: String
    let appPath: String
    let appName: String
    let fromVersion: String?
    let toVersion: String?
    let source: String?
    let action: String
    let date: Date
}

struct UpdateHistoryStore: Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    func all(limit: Int = 100) throws -> [UpdateRecord] {
        try database.query("SELECT * FROM update_history ORDER BY date DESC LIMIT ?;", [.int(Int64(limit))]).map { row in
            UpdateRecord(
                id: row.string("id") ?? UUID().uuidString,
                appPath: row.string("app_path") ?? "",
                appName: row.string("app_name") ?? "",
                fromVersion: row.string("from_version"),
                toVersion: row.string("to_version"),
                source: row.string("source"),
                action: row.string("action") ?? "",
                date: row.date("date") ?? Date()
            )
        }
    }

    func record(_ record: UpdateRecord) throws {
        try database.execute(
            """
            INSERT INTO update_history (id, app_path, app_name, from_version, to_version, source, action, date)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            [
                .text(record.id), .text(record.appPath), .text(record.appName),
                record.fromVersion.map(SQLValue.text) ?? .null,
                record.toVersion.map(SQLValue.text) ?? .null,
                record.source.map(SQLValue.text) ?? .null,
                .text(record.action), .double(record.date.timeIntervalSince1970)
            ]
        )
    }
}

// MARK: - Bookmark snapshots

struct BookmarkSnapshot: Identifiable, Sendable {
    let id: String
    let browser: String
    let sourcePath: String
    let backupPath: String
    let itemCount: Int
    let createdAt: Date
}

struct BookmarkSnapshotStore: Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    func all() throws -> [BookmarkSnapshot] {
        try database.query("SELECT * FROM bookmark_snapshots ORDER BY created_at DESC;").map { row in
            BookmarkSnapshot(
                id: row.string("id") ?? UUID().uuidString,
                browser: row.string("browser") ?? "",
                sourcePath: row.string("source_path") ?? "",
                backupPath: row.string("backup_path") ?? "",
                itemCount: Int(row.int("item_count") ?? 0),
                createdAt: row.date("created_at") ?? Date()
            )
        }
    }

    func add(_ snapshot: BookmarkSnapshot) throws {
        try database.execute(
            "INSERT INTO bookmark_snapshots (id, browser, source_path, backup_path, item_count, created_at) VALUES (?, ?, ?, ?, ?, ?);",
            [
                .text(snapshot.id), .text(snapshot.browser), .text(snapshot.sourcePath),
                .text(snapshot.backupPath), .int(Int64(snapshot.itemCount)),
                .double(snapshot.createdAt.timeIntervalSince1970)
            ]
        )
    }

    func delete(id: String) throws {
        try database.execute("DELETE FROM bookmark_snapshots WHERE id = ?;", [.text(id)])
    }
}

// MARK: - Exclusions

struct ExclusionRepository: Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    func all() throws -> [String] {
        try database.query("SELECT path FROM exclusion_rules ORDER BY path;").compactMap { $0.string("path") }
    }

    func add(path: String) throws {
        try database.execute(
            "INSERT OR IGNORE INTO exclusion_rules (id, path, created_at) VALUES (?, ?, ?);",
            [.text(UUID().uuidString), .text(path), .double(Date().timeIntervalSince1970)]
        )
    }

    func remove(path: String) throws {
        try database.execute("DELETE FROM exclusion_rules WHERE path = ?;", [.text(path)])
    }
}
