//
//  ScanStore.swift
//  LUMORA
//
//  Durable scan sessions and findings. Sessions are created before work starts
//  so a crash leaves a recoverable record rather than a silent gap.
//

import Foundation

struct ScanSessionRecord: Identifiable, Sendable {
    let id: String
    let kindRaw: String
    let startedAt: Date
    var finishedAt: Date?
    var status: ScanStatus
    var itemsFound: Int
    var bytesFound: Int64
    var itemsCleaned: Int
    var bytesCleaned: Int64
    var note: String?

    var kind: ScanKind? { ScanKind(rawValue: kindRaw) }
    var title: String { kind?.title ?? kindRaw }
    var isComplete: Bool { status != .running }
}

struct ScanResultRecord: Identifiable, Sendable {
    let id: String
    let sessionID: String
    let category: ScanCategory
    let title: String
    let detail: String
    let path: String?
    let sizeBytes: Int64
    let risk: RiskLevel
    let actionable: Bool
}

struct ScanStore: Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    @discardableResult
    func startSession(kind: ScanKind, note: String? = nil) throws -> String {
        let id = UUID().uuidString
        try database.execute(
            """
            INSERT INTO scan_sessions (id, kind, started_at, status, note)
            VALUES (?, ?, ?, ?, ?);
            """,
            [.text(id), .text(kind.rawValue), .double(Date().timeIntervalSince1970), .text(ScanStatus.running.rawValue), note.map(SQLValue.text) ?? .null]
        )
        return id
    }

    func finishSession(
        id: String,
        status: ScanStatus,
        itemsFound: Int,
        bytesFound: Int64,
        note: String? = nil
    ) throws {
        try database.execute(
            """
            UPDATE scan_sessions
            SET status = ?, finished_at = ?, items_found = ?, bytes_found = ?, note = COALESCE(?, note)
            WHERE id = ?;
            """,
            [
                .text(status.rawValue),
                .double(Date().timeIntervalSince1970),
                .int(Int64(itemsFound)),
                .int(bytesFound),
                note.map(SQLValue.text) ?? .null,
                .text(id)
            ]
        )
    }

    func recordCleanup(sessionID: String?, items: Int, bytes: Int64, status: ScanStatus, details: String? = nil) throws {
        let id = UUID().uuidString
        let now = Date().timeIntervalSince1970
        try database.execute(
            """
            INSERT INTO cleanup_operations (id, session_id, started_at, finished_at, mode, items_removed, bytes_freed, status, details_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            [
                .text(id), sessionID.map(SQLValue.text) ?? .null,
                .double(now), .double(now), .text("trash"),
                .int(Int64(items)), .int(bytes), .text(status.rawValue),
                details.map(SQLValue.text) ?? .null
            ]
        )
        guard let sessionID else { return }
        try database.execute(
            "UPDATE scan_sessions SET items_cleaned = items_cleaned + ?, bytes_cleaned = bytes_cleaned + ?, status = ? WHERE id = ?;",
            [.int(Int64(items)), .int(bytes), .text(ScanStatus.cleaned.rawValue), .text(sessionID)]
        )
    }

    func addResults(_ results: [ScanResultRecord], sessionID: String) throws {
        guard !results.isEmpty else { return }
        try database.transaction {
            for result in results {
                try database.execute(
                    """
                    INSERT INTO scan_results (id, session_id, category, title, detail, path, size_bytes, risk, actionable)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    [
                        .text(result.id), .text(sessionID), .text(result.category.rawValue),
                        .text(result.title), .text(result.detail),
                        result.path.map(SQLValue.text) ?? .null,
                        .int(result.sizeBytes), .text(result.risk.rawValue),
                        .int(result.actionable ? 1 : 0)
                    ]
                )
            }
        }
    }

    func sessions(limit: Int = 60) throws -> [ScanSessionRecord] {
        try database.query(
            "SELECT * FROM scan_sessions ORDER BY started_at DESC LIMIT ?;",
            [.int(Int64(limit))]
        ).map(Self.session(from:))
    }

    func session(id: String) throws -> ScanSessionRecord? {
        try database.query("SELECT * FROM scan_sessions WHERE id = ?;", [.text(id)]).first.map(Self.session(from:))
    }

    func results(sessionID: String) throws -> [ScanResultRecord] {
        try database.query(
            "SELECT * FROM scan_results WHERE session_id = ? ORDER BY size_bytes DESC;",
            [.text(sessionID)]
        ).compactMap { row in
            guard let id = row.string("id"),
                  let categoryRaw = row.string("category"),
                  let category = ScanCategory(rawValue: categoryRaw),
                  let title = row.string("title"),
                  let riskRaw = row.string("risk"),
                  let risk = RiskLevel(rawValue: riskRaw) else { return nil }
            return ScanResultRecord(
                id: id,
                sessionID: sessionID,
                category: category,
                title: title,
                detail: row.string("detail") ?? "",
                path: row.string("path"),
                sizeBytes: row.int("size_bytes") ?? 0,
                risk: risk,
                actionable: row.bool("actionable")
            )
        }
    }

    func deleteSession(id: String) throws {
        try database.execute("DELETE FROM scan_sessions WHERE id = ?;", [.text(id)])
    }

    func clearSessions() throws {
        try database.execute("DELETE FROM scan_sessions;")
        try database.execute("DELETE FROM cleanup_operations;")
    }

    func lastRecoverableBytes() throws -> Int64? {
        let rows = try database.query(
            "SELECT bytes_found FROM scan_sessions WHERE status IN ('completed','cleaned') ORDER BY started_at DESC LIMIT 1;"
        )
        return rows.first?.int("bytes_found")
    }

    func lastSessionDate() throws -> Date? {
        try database.query("SELECT started_at FROM scan_sessions ORDER BY started_at DESC LIMIT 1;").first?.date("started_at")
    }

    func countCompletedSessions() throws -> Int {
        Int(try database.scalarInt("SELECT COUNT(*) FROM scan_sessions WHERE status IN ('completed','cleaned');") ?? 0)
    }

    private static func session(from row: DBRow) -> ScanSessionRecord {
        ScanSessionRecord(
            id: row.string("id") ?? UUID().uuidString,
            kindRaw: row.string("kind") ?? "smartCustom",
            startedAt: row.date("started_at") ?? Date(),
            finishedAt: row.date("finished_at"),
            status: ScanStatus(rawValue: row.string("status") ?? "completed") ?? .completed,
            itemsFound: Int(row.int("items_found") ?? 0),
            bytesFound: row.int("bytes_found") ?? 0,
            itemsCleaned: Int(row.int("items_cleaned") ?? 0),
            bytesCleaned: row.int("bytes_cleaned") ?? 0,
            note: row.string("note")
        )
    }
}
