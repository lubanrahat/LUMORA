//
//  AutomationService.swift
//  LUMORA
//
//  Scheduled maintenance that runs only while LUMORA is open. There is no
//  privileged helper and no hidden background daemon. Destructive schedules
//  never run unattended; they require an explicit manual confirmation.
//

import Foundation
import Combine
import UserNotifications
import os

enum AutomationTrigger: Sendable {
    case scheduled
    case manual
}

struct AutomationRunResult: Identifiable, Sendable {
    let id: String
    let date: Date
    let succeeded: Bool
    let message: String
    let details: String
    let items: Int
    let bytes: Int64
}

enum AutomationScheduler {
    static func nextRun(
        after date: Date,
        for schedule: AutomationSchedule,
        calendar: Calendar = .current
    ) -> Date? {
        guard schedule.enabled else { return nil }
        switch schedule.cadence {
        case .interval:
            let minutes = max(15, schedule.intervalMinutes ?? 360)
            return date.addingTimeInterval(TimeInterval(minutes * 60))
        case .daily:
            return nextMatching(
                after: date,
                hour: schedule.hour,
                minute: schedule.minute,
                weekday: nil,
                dayOfMonth: nil,
                calendar: calendar
            )
        case .weekly:
            return nextMatching(
                after: date,
                hour: schedule.hour,
                minute: schedule.minute,
                weekday: schedule.weekday ?? 2,
                dayOfMonth: nil,
                calendar: calendar
            )
        case .monthly:
            return nextMatching(
                after: date,
                hour: schedule.hour,
                minute: schedule.minute,
                weekday: nil,
                dayOfMonth: schedule.dayOfMonth ?? 1,
                calendar: calendar
            )
        }
    }

    private static func nextMatching(
        after date: Date,
        hour: Int,
        minute: Int,
        weekday: Int?,
        dayOfMonth: Int?,
        calendar: Calendar
    ) -> Date? {
        let start = calendar.startOfDay(for: date)
        let clampedHour = min(23, max(0, hour))
        let clampedMinute = min(59, max(0, minute))
        for offset in 0...370 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: start) else { continue }
            let components = calendar.dateComponents([.day, .weekday], from: day)
            if let weekday, components.weekday != weekday { continue }
            if let dayOfMonth, components.day != dayOfMonth { continue }
            guard let target = calendar.date(
                bySettingHour: clampedHour,
                minute: clampedMinute,
                second: 0,
                of: day
            ) else { continue }
            if target > date { return target }
        }
        return nil
    }
}

@MainActor
final class AutomationService: ObservableObject {
    @Published private(set) var schedules: [AutomationSchedule] = []
    @Published private(set) var runningScheduleID: String?
    @Published private(set) var lastResults: [String: AutomationRunResult] = [:]
    @Published private(set) var errorMessage: String?

    private let store: AutomationStore
    private let scanStore: ScanStore
    private let settings: SettingsStore
    private let exclusions: ExclusionStore
    private let activity: ActivityCenter

    private var loopTask: Task<Void, Never>?

    init(
        store: AutomationStore,
        scanStore: ScanStore,
        settings: SettingsStore,
        exclusions: ExclusionStore,
        activity: ActivityCenter
    ) {
        self.store = store
        self.scanStore = scanStore
        self.settings = settings
        self.exclusions = exclusions
        self.activity = activity
        reload()
    }

    // MARK: - Lifecycle

    func start() {
        guard loopTask == nil else { return }
        loopTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                self.tick()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
    }

    deinit {
        loopTask?.cancel()
    }

    func reload() {
        do {
            schedules = try store.all()
            errorMessage = nil
        } catch {
            errorMessage = "Could not read automations: \(error.localizedDescription)"
            AppLog.automation.error("Automation load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func tick() {
        guard runningScheduleID == nil else { return }
        let now = Date()
        guard let due = schedules
            .filter({ $0.enabled })
            .filter({ $0.nextRun.map { $0 <= now } ?? false })
            .sorted(by: { ($0.nextRun ?? .distantFuture) < ($1.nextRun ?? .distantFuture) })
            .first else { return }

        if due.kind.isDestructive {
            let next = AutomationScheduler.nextRun(after: now, for: due)
            try? store.markRun(id: due.id, at: now, nextRun: next)
            lastResults[due.id] = AutomationRunResult(
                id: due.id,
                date: now,
                succeeded: false,
                message: "Skipped: permanent deletion needs confirmation",
                details: "LUMORA does not empty the Trash unattended. Run this automation manually and confirm.",
                items: 0,
                bytes: 0
            )
            activity.log(
                "automation",
                "Skipped destructive automation",
                details: "\(due.name) needs a manual confirmation."
            )
            reload()
            return
        }

        Task { await run(due, trigger: .scheduled) }
    }

    // MARK: - Mutations

    func save(_ schedule: AutomationSchedule) {
        var updated = schedule
        updated.nextRun = updated.enabled ? AutomationScheduler.nextRun(after: Date(), for: updated) : nil
        do {
            try store.save(updated)
            reload()
        } catch {
            errorMessage = "Could not save this automation: \(error.localizedDescription)"
            AppLog.automation.error("Automation save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setEnabled(_ schedule: AutomationSchedule, enabled: Bool) {
        var updated = schedule
        updated.enabled = enabled
        updated.nextRun = enabled ? AutomationScheduler.nextRun(after: Date(), for: updated) : nil
        do {
            try store.save(updated)
            reload()
        } catch {
            errorMessage = "Could not update this automation: \(error.localizedDescription)"
        }
    }

    func delete(_ schedule: AutomationSchedule) {
        do {
            try store.delete(id: schedule.id)
            lastResults[schedule.id] = nil
            reload()
            activity.log("automation", "Deleted automation", details: schedule.name)
        } catch {
            errorMessage = "Could not delete this automation: \(error.localizedDescription)"
        }
    }

    // MARK: - Execution

    func run(_ schedule: AutomationSchedule, trigger: AutomationTrigger, allowDestructive: Bool = false) async {
        guard runningScheduleID == nil else { return }
        if schedule.kind.isDestructive && !allowDestructive {
            lastResults[schedule.id] = AutomationRunResult(
                id: schedule.id,
                date: Date(),
                succeeded: false,
                message: "Needs confirmation",
                details: "This automation permanently deletes Trash contents, so LUMORA only runs it when you confirm.",
                items: 0,
                bytes: 0
            )
            return
        }

        runningScheduleID = schedule.id
        let started = Date()
        activity.log(
            "automation",
            trigger == .manual ? "Ran automation manually" : "Started scheduled automation",
            details: schedule.name
        )

        do {
            let outcome = try await execute(schedule)
            let elapsed = Date().timeIntervalSince(started)
            lastResults[schedule.id] = AutomationRunResult(
                id: schedule.id,
                date: Date(),
                succeeded: true,
                message: outcome.title,
                details: outcome.details,
                items: outcome.items,
                bytes: outcome.bytes
            )
            activity.log(
                "automation",
                outcome.title,
                details: "\(schedule.name) · \(Format.duration(elapsed))"
            )
            if trigger == .scheduled {
                await postNotification(title: schedule.name, body: outcome.title)
            }
        } catch is CancellationError {
            lastResults[schedule.id] = AutomationRunResult(
                id: schedule.id,
                date: Date(),
                succeeded: false,
                message: "Cancelled",
                details: "The automation was interrupted.",
                items: 0,
                bytes: 0
            )
        } catch {
            lastResults[schedule.id] = AutomationRunResult(
                id: schedule.id,
                date: Date(),
                succeeded: false,
                message: "Automation failed",
                details: error.localizedDescription,
                items: 0,
                bytes: 0
            )
            activity.log("automation", "Automation failed", details: "\(schedule.name): \(error.localizedDescription)")
            AppLog.automation.error("Automation failed: \(error.localizedDescription, privacy: .public)")
        }

        runningScheduleID = nil
        let next = AutomationScheduler.nextRun(after: Date(), for: schedule)
        try? store.markRun(id: schedule.id, at: Date(), nextRun: next)
        reload()
    }

    private struct Outcome: Sendable {
        var title: String
        var details: String
        var items: Int
        var bytes: Int64
    }

    private func execute(_ schedule: AutomationSchedule) async throws -> Outcome {
        switch schedule.kind {
        case .smartScan:
            return try await runSmartScan(schedule)
        case .junkClean:
            return try await runJunkClean(schedule)
        case .browserClean:
            return try await runBrowserClean(schedule)
        case .trashEmpty:
            return try await runTrashEmpty(schedule)
        case .healthCheck:
            return try await runHealthCheck(schedule)
        case .storageReport:
            return try await runStorageReport(schedule)
        case .duplicateScan:
            return try await runDuplicateScan(schedule)
        }
    }

    // MARK: - Smart scan

    private func runSmartScan(_ schedule: AutomationSchedule) async throws -> Outcome {
        let sensitivity = settings.sensitivity
        let exclusionsSnapshot = exclusions.paths
        let running = BrowserService.runningBrowsers()
        let note = "Automation: \(schedule.name)"

        let junkTask = Task.detached(priority: .utility) {
            try JunkScanner.scan(sensitivity: sensitivity, exclusions: exclusionsSnapshot) { _ in }
        }
        let browserTask = Task.detached(priority: .utility) {
            try BrowserService.scan(running: running) { _ in }
        }
        let trashTask = Task.detached(priority: .utility) {
            try TrashService.snapshot { _ in }
        }
        let startupTask = Task.detached(priority: .utility) {
            try StartupService.scan { _ in }
        }

        let junk = try await junkTask.value
        let browser = try await browserTask.value
        let trash = try await trashTask.value
        let startup = try await startupTask.value
        let items = junk.items.count + browser.artifacts.count + trash.items.count + startup.items.count
        let bytes = junk.totalBytes + browser.totalBytes + trash.totalBytes

        var findings: [ScanResultRecord] = []
        if let session = try? scanStore.startSession(kind: .smartQuick, note: note) {
            for item in junk.items.prefix(120) {
                findings.append(ScanResultRecord(
                    id: UUID().uuidString,
                    sessionID: session,
                    category: .junk,
                    title: item.name,
                    detail: item.category.title,
                    path: item.path,
                    sizeBytes: item.size,
                    risk: item.risk,
                    actionable: true
                ))
            }
            for artifact in browser.artifacts.prefix(80) where artifact.size > 0 {
                findings.append(ScanResultRecord(
                    id: UUID().uuidString,
                    sessionID: session,
                    category: .privacy,
                    title: artifact.name,
                    detail: "\(artifact.browser.shortTitle) · \(artifact.category.title)",
                    path: artifact.path,
                    sizeBytes: artifact.size,
                    risk: artifact.category.risk,
                    actionable: true
                ))
            }
            try? scanStore.addResults(findings, sessionID: session)
            try? scanStore.finishSession(
                id: session,
                status: .completed,
                itemsFound: items,
                bytesFound: bytes,
                note: note
            )
        }

        return Outcome(
            title: "Smart Scan found \(Format.bytes(bytes))",
            details: "\(Format.number(junk.items.count)) junk · \(Format.number(browser.artifacts.count)) browser · \(Format.number(trash.items.count)) Trash · \(Format.number(startup.items.count)) startup items",
            items: items,
            bytes: bytes
        )
    }

    // MARK: - Junk clean

    private func runJunkClean(_ schedule: AutomationSchedule) async throws -> Outcome {
        let sensitivity = settings.sensitivity
        let exclusionsSnapshot = exclusions.paths
        let note = "Automation: \(schedule.name)"
        let result = try await Task.detached(priority: .utility) {
            try JunkScanner.scan(sensitivity: sensitivity, exclusions: exclusionsSnapshot) { _ in }
        }.value

        let targets = result.items.filter(\.defaultSelected)
        guard !targets.isEmpty else {
            try recordSession(
                kind: .cleanClutter,
                note: note,
                itemsFound: 0,
                bytesFound: 0,
                findings: []
            )
            return Outcome(
                title: "Nothing to clean",
                details: "No default junk files were found.",
                items: 0,
                bytes: 0
            )
        }

        let roots = Array(Set(targets.flatMap { $0.category.allowedRoots.map(\.standardizedFileURL) }))
        let report = await Task.detached(priority: .utility) {
            CleanupEngine.trash(targets.map(\.url), allowedRoots: roots, allowPersonalData: false)
        }.value

        let session = try? scanStore.startSession(kind: .cleanClutter, note: note)
        if let session {
            let records = targets.prefix(200).map { item in
                ScanResultRecord(
                    id: UUID().uuidString,
                    sessionID: session,
                    category: .junk,
                    title: item.name,
                    detail: item.category.title,
                    path: item.path,
                    sizeBytes: item.size,
                    risk: item.risk,
                    actionable: true
                )
            }
            try? scanStore.addResults(Array(records), sessionID: session)
            try? scanStore.finishSession(
                id: session,
                status: .completed,
                itemsFound: targets.count,
                bytesFound: result.totalBytes
            )
            try? scanStore.recordCleanup(
                sessionID: session,
                items: report.removedItems,
                bytes: report.freedBytes,
                status: .cleaned,
                details: report.failures.isEmpty ? nil : "\(report.failures.count) items could not be removed."
            )
        }

        return Outcome(
            title: "Cleaned \(Format.bytes(report.freedBytes)) of junk",
            details: "\(Format.number(report.removedItems)) item\(report.removedItems == 1 ? "" : "s") moved to the Trash\(report.failures.isEmpty ? "" : " · \(report.failures.count) skipped")",
            items: report.removedItems,
            bytes: report.freedBytes
        )
    }

    // MARK: - Browser clean

    private func runBrowserClean(_ schedule: AutomationSchedule) async throws -> Outcome {
        let running = BrowserService.runningBrowsers()
        let note = "Automation: \(schedule.name)"
        let result = try await Task.detached(priority: .utility) {
            try BrowserService.scan(running: running) { _ in }
        }.value

        let targets = result.artifacts.filter {
            $0.category == .cache && $0.size > 0 && !running.contains($0.browser)
        }
        guard !targets.isEmpty else {
            try recordSession(
                kind: .browserCleaner,
                note: note,
                itemsFound: 0,
                bytesFound: 0,
                findings: []
            )
            return Outcome(
                title: "Browser caches already clear",
                details: running.isEmpty
                    ? "No browser cache files were found."
                    : "Browsers that are running are left untouched.",
                items: 0,
                bytes: 0
            )
        }

        let roots = BrowserService.allowedRoots(for: targets)
        let report = await Task.detached(priority: .utility) {
            CleanupEngine.trash(targets.map(\.url), allowedRoots: roots, allowPersonalData: false)
        }.value

        let session = try? scanStore.startSession(kind: .browserCleaner, note: note)
        if let session {
            let records = targets.prefix(120).map { artifact in
                ScanResultRecord(
                    id: UUID().uuidString,
                    sessionID: session,
                    category: .privacy,
                    title: artifact.name,
                    detail: "\(artifact.browser.shortTitle) · \(artifact.category.title)",
                    path: artifact.path,
                    sizeBytes: artifact.size,
                    risk: artifact.category.risk,
                    actionable: true
                )
            }
            try? scanStore.addResults(Array(records), sessionID: session)
            try? scanStore.finishSession(
                id: session,
                status: .completed,
                itemsFound: targets.count,
                bytesFound: result.totalBytes
            )
            try? scanStore.recordCleanup(
                sessionID: session,
                items: report.removedItems,
                bytes: report.freedBytes,
                status: .cleaned
            )
        }

        return Outcome(
            title: "Cleared \(Format.bytes(report.freedBytes)) of browser cache",
            details: "\(Format.number(report.removedItems)) cache item\(report.removedItems == 1 ? "" : "s") moved to the Trash. History and cookies were not touched.",
            items: report.removedItems,
            bytes: report.freedBytes
        )
    }

    // MARK: - Trash

    private func runTrashEmpty(_ schedule: AutomationSchedule) async throws -> Outcome {
        let note = "Automation: \(schedule.name)"
        let snapshot = try await Task.detached(priority: .utility) {
            try TrashService.snapshot { _ in }
        }.value
        guard !snapshot.items.isEmpty else {
            try recordSession(
                kind: .trashManager,
                note: note,
                itemsFound: 0,
                bytesFound: 0,
                findings: []
            )
            return Outcome(title: "Trash is empty", details: "Nothing to erase.", items: 0, bytes: 0)
        }

        let report = await Task.detached(priority: .utility) {
            TrashService.removePermanently(snapshot.items)
        }.value

        let session = try? scanStore.startSession(kind: .trashManager, note: note)
        if let session {
            try? scanStore.finishSession(
                id: session,
                status: .completed,
                itemsFound: snapshot.items.count,
                bytesFound: snapshot.totalBytes
            )
            try? scanStore.recordCleanup(
                sessionID: session,
                items: report.removedItems,
                bytes: report.freedBytes,
                status: .cleaned
            )
        }

        return Outcome(
            title: "Erased \(Format.bytes(report.freedBytes)) from the Trash",
            details: "\(Format.number(report.removedItems)) item\(report.removedItems == 1 ? "" : "s") permanently deleted.",
            items: report.removedItems,
            bytes: report.freedBytes
        )
    }

    // MARK: - Health

    private func runHealthCheck(_ schedule: AutomationSchedule) async throws -> Outcome {
        let note = "Automation: \(schedule.name)"
        let sampler = PerformanceSampler()
        _ = await sampler.sample()
        try? await Task.sleep(nanoseconds: 350_000_000)
        let metrics = await sampler.sample()
        let volume = DiskInfo.mainVolume()
        let startup = try await Task.detached(priority: .utility) {
            try StartupService.scan { _ in }
        }.value
        let system = SystemSnapshot.current()

        var findings: [ScanResultRecord] = []
        if let session = try? scanStore.startSession(kind: .automation, note: note) {
            findings.append(ScanResultRecord(
                id: UUID().uuidString,
                sessionID: session,
                category: .performance,
                title: "CPU at \(Format.percent(metrics.cpuPercent / 100))",
                detail: "\(Format.percent(metrics.cpuUserPercent / 100)) user · \(Format.percent(metrics.cpuSystemPercent / 100)) system",
                path: nil,
                sizeBytes: 0,
                risk: metrics.cpuPercent > 85 ? .medium : .low,
                actionable: false
            ))
            findings.append(ScanResultRecord(
                id: UUID().uuidString,
                sessionID: session,
                category: .performance,
                title: "Memory at \(Format.percent(metrics.memoryUsedFraction))",
                detail: "\(Format.bytes(Int64(metrics.memoryTotal - metrics.memoryFree))) of \(Format.bytes(Int64(metrics.memoryTotal))) in use",
                path: nil,
                sizeBytes: 0,
                risk: metrics.memoryUsedFraction > 0.9 ? .medium : .low,
                actionable: false
            ))
            findings.append(ScanResultRecord(
                id: UUID().uuidString,
                sessionID: session,
                category: .storage,
                title: "\(Format.bytes(volume.availableBytes)) free",
                detail: "\(volume.name) · \(Format.percent(volume.usedFraction)) used",
                path: volume.path,
                sizeBytes: volume.availableBytes,
                risk: volume.usedFraction > 0.9 ? .medium : .low,
                actionable: false
            ))
            if metrics.battery.isPresent, let charge = metrics.battery.chargeFraction {
                findings.append(ScanResultRecord(
                    id: UUID().uuidString,
                    sessionID: session,
                    category: .performance,
                    title: "Battery at \(Format.percent(charge))",
                    detail: metrics.battery.condition ?? (metrics.battery.isCharging ? "Charging" : "On battery"),
                    path: nil,
                    sizeBytes: 0,
                    risk: charge < 0.15 ? .medium : .low,
                    actionable: false
                ))
            }
            try? scanStore.addResults(findings, sessionID: session)
            try? scanStore.finishSession(
                id: session,
                status: .completed,
                itemsFound: startup.items.count,
                bytesFound: 0,
                note: note
            )
        }

        return Outcome(
            title: "Health check complete",
            details: "CPU \(Format.percent(metrics.cpuPercent / 100)) · RAM \(Format.percent(metrics.memoryUsedFraction)) · \(Format.bytes(volume.availableBytes)) free · \(Format.number(startup.items.count)) startup items on \(system.chipName)",
            items: startup.items.count,
            bytes: 0
        )
    }

    // MARK: - Storage

    private func runStorageReport(_ schedule: AutomationSchedule) async throws -> Outcome {
        let roots = userRoots(["Desktop", "Documents", "Downloads", "Movies", "Pictures", "Music"])
        let exclusionsSnapshot = exclusions.paths
        let note = "Automation: \(schedule.name)"
        guard !roots.isEmpty else {
            throw PlaybookError(message: "No user folders are available to measure.")
        }
        let listing = try await Task.detached(priority: .utility) {
            try FileScanner.scan(
                options: FileScanOptions(
                    roots: roots,
                    minSize: 0,
                    skipHidden: true,
                    skipPackages: true,
                    maxItems: 120_000,
                    exclusions: exclusionsSnapshot,
                    includeDirectories: false
                ),
                progress: { _ in }
            )
        }.value

        let total = listing.files.reduce(Int64(0)) { $0 + $1.size }
        let largest = listing.files.sorted { $0.size > $1.size }.prefix(25)

        if let session = try? scanStore.startSession(kind: .largeFiles, note: note) {
            let records = largest.map { file in
                ScanResultRecord(
                    id: UUID().uuidString,
                    sessionID: session,
                    category: .storage,
                    title: file.name,
                    detail: Format.abbreviatedPath(file.path),
                    path: file.path,
                    sizeBytes: file.size,
                    risk: .low,
                    actionable: true
                )
            }
            try? scanStore.addResults(Array(records), sessionID: session)
            try? scanStore.finishSession(
                id: session,
                status: .completed,
                itemsFound: listing.files.count,
                bytesFound: total,
                note: note
            )
        }

        let top = largest.first
        return Outcome(
            title: "Measured \(Format.bytes(total)) of files",
            details: "\(Format.number(listing.files.count)) files\(top.map { " · largest \($0.name) at \(Format.bytes($0.size))" } ?? "")",
            items: listing.files.count,
            bytes: total
        )
    }

    // MARK: - Duplicates

    private func runDuplicateScan(_ schedule: AutomationSchedule) async throws -> Outcome {
        let roots = userRoots(["Desktop", "Documents", "Downloads", "Pictures", "Movies"])
        let exclusionsSnapshot = exclusions.paths
        let minSize = settings.duplicateMinSize
        let note = "Automation: \(schedule.name)"
        guard !roots.isEmpty else {
            throw PlaybookError(message: "No user folders are available to scan.")
        }
        let result = try await Task.detached(priority: .utility) {
            try DuplicateService.scan(
                roots: roots,
                minSize: minSize,
                exclusions: exclusionsSnapshot,
                progress: { _ in }
            )
        }.value

        if let session = try? scanStore.startSession(kind: .duplicateFinder, note: note) {
            let records = result.groups.prefix(150).map { group in
                ScanResultRecord(
                    id: UUID().uuidString,
                    sessionID: session,
                    category: .storage,
                    title: group.name,
                    detail: "\(group.files.count) identical copies · \(Format.bytes(group.wastedBytes)) recoverable",
                    path: group.files.first?.path,
                    sizeBytes: group.wastedBytes,
                    risk: .medium,
                    actionable: false
                )
            }
            try? scanStore.addResults(Array(records), sessionID: session)
            try? scanStore.finishSession(
                id: session,
                status: .completed,
                itemsFound: result.duplicateFiles,
                bytesFound: result.wastedBytes,
                note: note
            )
        }

        return Outcome(
            title: "Found \(Format.bytes(result.wastedBytes)) of duplicates",
            details: "\(Format.number(result.duplicateFiles)) extra copies in \(Format.number(result.groups.count)) groups. Nothing was removed.",
            items: result.duplicateFiles,
            bytes: result.wastedBytes
        )
    }

    // MARK: - Helpers

    private func userRoots(_ names: [String]) -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return names
            .map { home.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func recordSession(
        kind: ScanKind,
        note: String,
        itemsFound: Int,
        bytesFound: Int64,
        findings: [ScanResultRecord]
    ) throws {
        guard let session = try? scanStore.startSession(kind: kind, note: note) else { return }
        if !findings.isEmpty {
            let rewritten = findings.map { record in
                ScanResultRecord(
                    id: record.id,
                    sessionID: session,
                    category: record.category,
                    title: record.title,
                    detail: record.detail,
                    path: record.path,
                    sizeBytes: record.sizeBytes,
                    risk: record.risk,
                    actionable: record.actionable
                )
            }
            try? scanStore.addResults(rewritten, sessionID: session)
        }
        try scanStore.finishSession(
            id: session,
            status: .completed,
            itemsFound: itemsFound,
            bytesFound: bytesFound,
            note: note
        )
    }

    private func postNotification(title: String, body: String) async {
        guard settings.notificationsEnabled else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }
}
