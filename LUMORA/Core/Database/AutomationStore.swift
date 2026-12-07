//
//  AutomationStore.swift
//  LUMORA
//
//  Persistence for scheduled maintenance. Schedules only run while LUMORA is
//  running (or resumes at next launch); LUMORA never installs hidden privileged
//  helpers to perform background deletions.
//

import Foundation

enum AutomationKind: String, CaseIterable, Sendable, Codable, Identifiable {
    case smartScan
    case junkClean
    case browserClean
    case trashEmpty
    case healthCheck
    case storageReport
    case duplicateScan

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smartScan: return "Smart Scan"
        case .junkClean: return "Clean junk files"
        case .browserClean: return "Clean browser caches"
        case .trashEmpty: return "Empty Trash"
        case .healthCheck: return "Health check"
        case .storageReport: return "Storage report"
        case .duplicateScan: return "Scan for duplicates"
        }
    }

    var detail: String {
        switch self {
        case .smartScan: return "Runs a full Smart Scan and records the findings."
        case .junkClean: return "Moves eligible caches, logs, and crash reports to the Trash."
        case .browserClean: return "Clears caches and history for browsers that are closed."
        case .trashEmpty: return "Permanently deletes Trash contents. Cannot be undone."
        case .healthCheck: return "Samples CPU, memory, disk, battery, and startup items."
        case .storageReport: return "Measures free space and the largest files."
        case .duplicateScan: return "Finds duplicate files in your selected folders."
        }
    }

    var isDestructive: Bool {
        switch self {
        case .trashEmpty: return true
        default: return false
        }
    }

    var icon: String {
        switch self {
        case .smartScan: return "sparkles"
        case .junkClean: return "trash.slash"
        case .browserClean: return "safari"
        case .trashEmpty: return "trash"
        case .healthCheck: return "waveform.path.ecg"
        case .storageReport: return "internaldrive"
        case .duplicateScan: return "doc.on.doc"
        }
    }
}

enum AutomationCadence: String, CaseIterable, Sendable, Codable, Identifiable {
    case daily
    case weekly
    case monthly
    case interval

    var id: String { rawValue }

    var title: String {
        switch self {
        case .daily: return "Daily"
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        case .interval: return "Every few hours"
        }
    }
}

struct AutomationSchedule: Identifiable, Sendable, Equatable {
    var id: String
    var name: String
    var kind: AutomationKind
    var cadence: AutomationCadence
    var hour: Int
    var minute: Int
    var weekday: Int?
    var dayOfMonth: Int?
    var intervalMinutes: Int?
    var enabled: Bool
    var destructive: Bool
    var lastRun: Date?
    var nextRun: Date?
    var createdAt: Date

    var cadenceDescription: String {
        switch cadence {
        case .daily:
            return String(format: "Every day at %02d:%02d", hour, minute)
        case .weekly:
            let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
            let day = names[max(0, min(6, (weekday ?? 1) - 1))]
            return String(format: "Every %@ at %02d:%02d", day, hour, minute)
        case .monthly:
            return String(format: "Day %d of each month at %02d:%02d", dayOfMonth ?? 1, hour, minute)
        case .interval:
            let minutes = intervalMinutes ?? 360
            if minutes % 60 == 0 {
                let hours = minutes / 60
                return "Every \(hours) hour\(hours == 1 ? "" : "s")"
            }
            return "Every \(minutes) minutes"
        }
    }
}

struct AutomationStore: Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    func all() throws -> [AutomationSchedule] {
        try database.query("SELECT * FROM automation_schedules ORDER BY created_at ASC;").compactMap(Self.schedule(from:))
    }

    func save(_ schedule: AutomationSchedule) throws {
        try database.execute(
            """
            INSERT INTO automation_schedules
                (id, name, kind, cadence, hour, minute, weekday, day_of_month, interval_minutes,
                 enabled, destructive, config_json, last_run, next_run, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                kind = excluded.kind,
                cadence = excluded.cadence,
                hour = excluded.hour,
                minute = excluded.minute,
                weekday = excluded.weekday,
                day_of_month = excluded.day_of_month,
                interval_minutes = excluded.interval_minutes,
                enabled = excluded.enabled,
                destructive = excluded.destructive,
                next_run = excluded.next_run;
            """,
            [
                .text(schedule.id), .text(schedule.name), .text(schedule.kind.rawValue),
                .text(schedule.cadence.rawValue), .int(Int64(schedule.hour)), .int(Int64(schedule.minute)),
                schedule.weekday.map { SQLValue.int(Int64($0)) } ?? .null,
                schedule.dayOfMonth.map { SQLValue.int(Int64($0)) } ?? .null,
                schedule.intervalMinutes.map { SQLValue.int(Int64($0)) } ?? .null,
                .int(schedule.enabled ? 1 : 0), .int(schedule.destructive ? 1 : 0),
                schedule.lastRun.map { SQLValue.double($0.timeIntervalSince1970) } ?? .null,
                schedule.nextRun.map { SQLValue.double($0.timeIntervalSince1970) } ?? .null,
                .double(schedule.createdAt.timeIntervalSince1970)
            ]
        )
    }

    func delete(id: String) throws {
        try database.execute("DELETE FROM automation_schedules WHERE id = ?;", [.text(id)])
    }

    func markRun(id: String, at date: Date, nextRun: Date?) throws {
        try database.execute(
            "UPDATE automation_schedules SET last_run = ?, next_run = ? WHERE id = ?;",
            [.double(date.timeIntervalSince1970), nextRun.map { SQLValue.double($0.timeIntervalSince1970) } ?? .null, .text(id)]
        )
    }

    private static func schedule(from row: DBRow) -> AutomationSchedule? {
        guard let id = row.string("id"),
              let name = row.string("name"),
              let kind = AutomationKind(rawValue: row.string("kind") ?? ""),
              let cadence = AutomationCadence(rawValue: row.string("cadence") ?? "") else { return nil }
        return AutomationSchedule(
            id: id,
            name: name,
            kind: kind,
            cadence: cadence,
            hour: Int(row.int("hour") ?? 3),
            minute: Int(row.int("minute") ?? 0),
            weekday: row.int("weekday").map(Int.init),
            dayOfMonth: row.int("day_of_month").map(Int.init),
            intervalMinutes: row.int("interval_minutes").map(Int.init),
            enabled: row.bool("enabled"),
            destructive: row.bool("destructive"),
            lastRun: row.date("last_run"),
            nextRun: row.date("next_run"),
            createdAt: row.date("created_at") ?? Date()
        )
    }
}
