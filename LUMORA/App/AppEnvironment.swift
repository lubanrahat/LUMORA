//
//  AppEnvironment.swift
//  LUMORA
//
//  Composition root. Services are value types constructed from the database;
//  shared observable stores are created once and injected into the view tree.
//

import Foundation
import SwiftUI
import Combine

@MainActor
final class AppEnvironment: ObservableObject {
    let database: Database
    let scanStore: ScanStore
    let settings: SettingsStore
    let permissions: PermissionsService
    let activity: ActivityCenter
    let exclusions: ExclusionStore
    let performance: PerformanceStore
    let updateHistory: UpdateHistoryStore
    let automationStore: AutomationStore
    let bookmarkSnapshots: BookmarkSnapshotStore
    let automation: AutomationService
    let initializationWarning: String?

    init() {
        var opened: Database
        var warning: String?
        do {
            opened = try Database.openDefault()
        } catch {
            if let memory = try? Database.openInMemory() {
                opened = memory
                warning = "LUMORA could not open its database, so this session is temporary. \(error.localizedDescription)"
            } else {
                fatalError("SQLite is unavailable: \(error.localizedDescription)")
            }
        }
        let scanStore = ScanStore(database: opened)
        let settings = SettingsStore()
        let activity = ActivityCenter(database: opened)
        let exclusions = ExclusionStore(database: opened)
        let automationStore = AutomationStore(database: opened)

        self.database = opened
        self.initializationWarning = warning
        self.scanStore = scanStore
        self.settings = settings
        self.permissions = PermissionsService()
        self.activity = activity
        self.exclusions = exclusions
        self.performance = PerformanceStore()
        self.updateHistory = UpdateHistoryStore(database: opened)
        self.automationStore = automationStore
        self.bookmarkSnapshots = BookmarkSnapshotStore(database: opened)
        self.automation = AutomationService(
            store: automationStore,
            scanStore: scanStore,
            settings: settings,
            exclusions: exclusions,
            activity: activity
        )
        self.automation.start()
    }

    func log(_ category: String, _ message: String, details: String? = nil) {
        activity.log(category, message, details: details)
    }
}
