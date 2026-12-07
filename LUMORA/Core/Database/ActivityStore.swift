//
//  ActivityStore.swift
//  LUMORA
//
//  Local activity history shown on the dashboard and in Settings. This is an
//  audit trail, not telemetry: it never leaves the Mac.
//

import Foundation
import Combine
import os

struct ActivityRecord: Identifiable, Sendable {
    let id: Int64
    let date: Date
    let category: String
    let message: String
    let details: String?
}

struct ActivityRepository: Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    func log(category: String, message: String, details: String? = nil) throws {
        try database.execute(
            "INSERT INTO activity_log (date, category, message, details) VALUES (?, ?, ?, ?);",
            [.double(Date().timeIntervalSince1970), .text(category), .text(message), details.map(SQLValue.text) ?? .null]
        )
    }

    func recent(limit: Int = 50) throws -> [ActivityRecord] {
        try database.query(
            "SELECT * FROM activity_log ORDER BY date DESC LIMIT ?;",
            [.int(Int64(limit))]
        ).compactMap { row in
            guard let id = row.int("id"), let message = row.string("message") else { return nil }
            return ActivityRecord(
                id: id,
                date: row.date("date") ?? Date(),
                category: row.string("category") ?? "activity",
                message: message,
                details: row.string("details")
            )
        }
    }

    func clear() throws {
        try database.execute("DELETE FROM activity_log;")
    }
}

@MainActor
final class ActivityCenter: ObservableObject {
    @Published private(set) var recent: [ActivityRecord] = []

    private let repository: ActivityRepository

    init(database: Database) {
        self.repository = ActivityRepository(database: database)
        refresh()
    }

    func log(_ category: String, _ message: String, details: String? = nil) {
        do {
            try repository.log(category: category, message: message, details: details)
            refresh()
        } catch {
            AppLog.database.error("Failed to write activity: \(error.localizedDescription, privacy: .public)")
        }
    }

    func refresh() {
        recent = (try? repository.recent(limit: 40)) ?? []
    }

    func clear() {
        try? repository.clear()
        recent = []
    }
}
