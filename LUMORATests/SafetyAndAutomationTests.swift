//
//  SafetyAndAutomationTests.swift
//  LUMORATests
//
//  Unit tests for the rules that protect deletion, schedule computation, and
//  SQLite persistence. Destructive tests run only inside isolated temporary
//  directories created by the test itself.
//

import XCTest
@testable import LUMORA

final class PathSafetyTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LUMORA-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root, FileManager.default.fileExists(atPath: root.path) {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testAllowsChildOfExplicitRoot() throws {
        let file = root.appendingPathComponent("cache.bin")
        try Data("x".utf8).write(to: file)
        XCTAssertNoThrow(try PathSafety.validateForDeletion(file, allowedRoots: [root]))
    }

    func testRejectsCleanupRootItself() throws {
        XCTAssertThrowsError(try PathSafety.validateForDeletion(root, allowedRoots: [root])) { error in
            guard case DeletionValidationError.rootItself = error else {
                return XCTFail("Expected rootItself, got \(error)")
            }
        }
    }

    func testRejectsPathOutsideRoot() throws {
        let other = FileManager.default.temporaryDirectory
            .appendingPathComponent("LUMORA-other-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        let file = other.appendingPathComponent("file.txt")
        try Data("x".utf8).write(to: file)
        XCTAssertThrowsError(try PathSafety.validateForDeletion(file, allowedRoots: [root])) { error in
            guard case DeletionValidationError.outsideAllowedRoots = error else {
                return XCTFail("Expected outsideAllowedRoots, got \(error)")
            }
        }
    }

    func testRejectsMissingPath() {
        let missing = root.appendingPathComponent("not-there-\(UUID().uuidString)")
        XCTAssertThrowsError(try PathSafety.validateForDeletion(missing, allowedRoots: [root]))
    }

    func testProtectedSystemPrefixes() {
        XCTAssertTrue(PathSafety.isProtected("/System/Library/CoreServices"))
        XCTAssertTrue(PathSafety.isProtected("/usr/local/example"))
        XCTAssertFalse(PathSafety.isProtected("/Users/Shared/example"))
    }

    func testPersonalDataRequiresExplicitOptIn() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let mail = home.appendingPathComponent("Library/Mail").path
        XCTAssertTrue(PathSafety.isProtected(mail))
        XCTAssertFalse(PathSafety.isProtected(mail, allowPersonalData: true))
    }

    func testDescendantDetectionIsComponentAware() {
        XCTAssertTrue(PathSafety.isDescendant("/a/b/c", of: "/a/b"))
        XCTAssertFalse(PathSafety.isDescendant("/a/b", of: "/a/b"))
        XCTAssertFalse(PathSafety.isDescendant("/a/bc", of: "/a/b"))
    }

    func testPermanentDeletionRejectsOutsideRootAndKeepsFile() throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("LUMORA-keep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let keep = outside.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: keep)

        let report = CleanupEngine.deletePermanently([keep], allowedRoots: [root])

        XCTAssertEqual(report.removedItems, 0)
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
    }

    func testPermanentDeletionInsideRootRemovesOnlyThatFile() throws {
        let doomed = root.appendingPathComponent("doomed.txt")
        let sibling = root.appendingPathComponent("sibling.txt")
        try Data("x".utf8).write(to: doomed)
        try Data("y".utf8).write(to: sibling)

        let report = CleanupEngine.deletePermanently([doomed], allowedRoots: [root])

        XCTAssertEqual(report.removedItems, 1)
        XCTAssertEqual(report.failures.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: doomed.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sibling.path))
    }
}

final class AutomationSchedulerTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func schedule(
        cadence: AutomationCadence,
        hour: Int = 3,
        minute: Int = 0,
        weekday: Int? = nil,
        dayOfMonth: Int? = nil,
        intervalMinutes: Int? = nil,
        enabled: Bool = true
    ) -> AutomationSchedule {
        AutomationSchedule(
            id: "test",
            name: "Test",
            kind: .junkClean,
            cadence: cadence,
            hour: hour,
            minute: minute,
            weekday: weekday,
            dayOfMonth: dayOfMonth,
            intervalMinutes: intervalMinutes,
            enabled: enabled,
            destructive: false,
            lastRun: nil,
            nextRun: nil,
            createdAt: date(2026, 1, 1, 0, 0)
        )
    }

    func testDailyRollsToNextDayWhenTimePassed() {
        let now = date(2026, 1, 5, 12, 0)
        let next = AutomationScheduler.nextRun(
            after: now,
            for: schedule(cadence: .daily, hour: 3, minute: 30),
            calendar: calendar
        )
        XCTAssertEqual(next, date(2026, 1, 6, 3, 30))
    }

    func testDailyUsesTodayWhenTimeIsAhead() {
        let now = date(2026, 1, 5, 1, 0)
        let next = AutomationScheduler.nextRun(
            after: now,
            for: schedule(cadence: .daily, hour: 3, minute: 30),
            calendar: calendar
        )
        XCTAssertEqual(next, date(2026, 1, 5, 3, 30))
    }

    func testWeeklyFindsNextSelectedWeekday() {
        // 2026-01-05 is a Monday (weekday 2).
        let now = date(2026, 1, 5, 12, 0)
        let next = AutomationScheduler.nextRun(
            after: now,
            for: schedule(cadence: .weekly, hour: 3, weekday: 2),
            calendar: calendar
        )
        XCTAssertEqual(next, date(2026, 1, 12, 3, 0))
    }

    func testMonthlyFindsNextMonthWhenDayPassed() {
        let now = date(2026, 1, 5, 12, 0)
        let next = AutomationScheduler.nextRun(
            after: now,
            for: schedule(cadence: .monthly, hour: 3, dayOfMonth: 1),
            calendar: calendar
        )
        XCTAssertEqual(next, date(2026, 2, 1, 3, 0))
    }

    func testMonthlyFindsThisMonthWhenDayIsAhead() {
        let now = date(2026, 1, 5, 12, 0)
        let next = AutomationScheduler.nextRun(
            after: now,
            for: schedule(cadence: .monthly, hour: 3, dayOfMonth: 10),
            calendar: calendar
        )
        XCTAssertEqual(next, date(2026, 1, 10, 3, 0))
    }

    func testIntervalAddsConfiguredMinutes() {
        let now = date(2026, 1, 5, 12, 0)
        let next = AutomationScheduler.nextRun(
            after: now,
            for: schedule(cadence: .interval, intervalMinutes: 360),
            calendar: calendar
        )
        XCTAssertEqual(next, date(2026, 1, 5, 18, 0))
    }

    func testDisabledScheduleHasNoNextRun() {
        let next = AutomationScheduler.nextRun(
            after: date(2026, 1, 5, 12, 0),
            for: schedule(cadence: .daily, enabled: false),
            calendar: calendar
        )
        XCTAssertNil(next)
    }
}

final class PersistenceTests: XCTestCase {
    func testScanStoreRoundTrip() throws {
        let database = try Database.openInMemory()
        let store = ScanStore(database: database)

        let id = try store.startSession(kind: .cleanClutter, note: "unit test")
        try store.finishSession(id: id, status: .completed, itemsFound: 3, bytesFound: 1_200)

        let sessions = try store.sessions()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.id, id)
        XCTAssertEqual(sessions.first?.itemsFound, 3)
        XCTAssertEqual(sessions.first?.bytesFound, 1_200)
        XCTAssertEqual(sessions.first?.status, .completed)

        try store.deleteSession(id: id)
        XCTAssertTrue(try store.sessions().isEmpty)
    }

    func testAutomationStoreRoundTrip() throws {
        let database = try Database.openInMemory()
        let store = AutomationStore(database: database)
        let schedule = AutomationSchedule(
            id: UUID().uuidString,
            name: "Nightly junk",
            kind: .junkClean,
            cadence: .daily,
            hour: 3,
            minute: 0,
            weekday: nil,
            dayOfMonth: nil,
            intervalMinutes: nil,
            enabled: true,
            destructive: false,
            lastRun: nil,
            nextRun: nil,
            createdAt: Date()
        )

        try store.save(schedule)
        let stored = try store.all()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.name, "Nightly junk")
        XCTAssertEqual(stored.first?.kind, .junkClean)
        XCTAssertEqual(stored.first?.enabled, true)

        try store.delete(id: schedule.id)
        XCTAssertTrue(try store.all().isEmpty)
    }

    func testActivityAndExclusionsAreIndependent() throws {
        let database = try Database.openInMemory()
        let activity = ActivityRepository(database: database)
        try activity.log(category: "cleanup", message: "Moved 2 items", details: nil)

        let exclusions = ExclusionRepository(database: database)
        try exclusions.add(path: "/Users/example/Protected")
        try exclusions.add(path: "/Users/example/Protected")

        XCTAssertEqual(try exclusions.all(), ["/Users/example/Protected"])
        XCTAssertEqual(try activity.recent(limit: 10).first?.message, "Moved 2 items")

        try exclusions.remove(path: "/Users/example/Protected")
        XCTAssertTrue(try exclusions.all().isEmpty)
    }
}
