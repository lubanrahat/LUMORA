//
//  SidebarModule.swift
//  LUMORA
//
//  The navigable surface of the application. Every case is a real module.
//

import SwiftUI

enum SidebarGroup: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case cleanup = "Cleanup"
    case storage = "Storage"
    case applications = "Applications"
    case system = "System"
    case data = "Data"

    var id: String { rawValue }
    var title: String { rawValue }
}

enum SidebarModule: String, CaseIterable, Identifiable, Hashable {
    case dashboard
    case smartScan
    case cleanClutter
    case browserCleaner
    case trashManager
    case duplicateFinder
    case largeFiles
    case diskAnalyzer
    case photoAnalyzer
    case appUninstaller
    case startupManager
    case softwareUpdater
    case performanceMonitor
    case automation
    case scanHistory
    case cloudCleaner
    case bookmarkManager
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return "Dashboard"
        case .smartScan: return "Smart Scan"
        case .cleanClutter: return "Clean Clutter"
        case .browserCleaner: return "Browser Cleaner"
        case .trashManager: return "Trash Manager"
        case .duplicateFinder: return "Duplicate Finder"
        case .largeFiles: return "Large File Finder"
        case .diskAnalyzer: return "Disk Analyzer"
        case .photoAnalyzer: return "Analyze Photos"
        case .appUninstaller: return "App Uninstaller"
        case .startupManager: return "Startup Manager"
        case .softwareUpdater: return "Software Updater"
        case .performanceMonitor: return "Performance Monitor"
        case .automation: return "Automation"
        case .scanHistory: return "Scan History"
        case .cloudCleaner: return "Cloud Cleaner"
        case .bookmarkManager: return "Bookmark Manager"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "rectangle.grid.2x2"
        case .smartScan: return "sparkles"
        case .cleanClutter: return "sparkle.magnifyingglass"
        case .browserCleaner: return "safari"
        case .trashManager: return "trash"
        case .duplicateFinder: return "doc.on.doc"
        case .largeFiles: return "externaldrive.badge.exclamationmark"
        case .diskAnalyzer: return "chart.bar.doc.horizontal"
        case .photoAnalyzer: return "photo.on.rectangle.angled"
        case .appUninstaller: return "xmark.app"
        case .startupManager: return "power"
        case .softwareUpdater: return "arrow.triangle.2.circlepath"
        case .performanceMonitor: return "waveform.path.ecg"
        case .automation: return "clock.arrow.circlepath"
        case .scanHistory: return "clock"
        case .cloudCleaner: return "cloud"
        case .bookmarkManager: return "book"
        case .settings: return "gearshape"
        }
    }

    var subtitle: String {
        switch self {
        case .dashboard: return "A live view of your Mac"
        case .smartScan: return "One scan for junk, privacy, storage, and health"
        case .cleanClutter: return "Safe, reversible cleanup of caches and logs"
        case .browserCleaner: return "Clear browsing traces without losing passwords"
        case .trashManager: return "Inspect and control what you throw away"
        case .duplicateFinder: return "Find byte-identical copies with SHA-256"
        case .largeFiles: return "Understand what is using your disk"
        case .diskAnalyzer: return "Explore storage as an interactive treemap"
        case .photoAnalyzer: return "Find duplicates, near-duplicates, blur, and poor light"
        case .appUninstaller: return "Remove apps and their leftovers safely"
        case .startupManager: return "Control what runs when you log in"
        case .softwareUpdater: return "Discover updates from trusted vendor feeds"
        case .performanceMonitor: return "Real CPU, memory, network, and battery data"
        case .automation: return "Schedule maintenance on your terms"
        case .scanHistory: return "Every scan and cleanup, recorded locally"
        case .cloudCleaner: return "Analyze synced cloud folders on-device"
        case .bookmarkManager: return "Move bookmarks between browsers"
        case .settings: return "Preferences, permissions, and privacy"
        }
    }

    var group: SidebarGroup {
        switch self {
        case .dashboard, .smartScan:
            return .overview
        case .cleanClutter, .browserCleaner, .trashManager:
            return .cleanup
        case .duplicateFinder, .largeFiles, .diskAnalyzer, .photoAnalyzer:
            return .storage
        case .appUninstaller, .startupManager, .softwareUpdater:
            return .applications
        case .performanceMonitor, .automation, .scanHistory:
            return .system
        case .cloudCleaner, .bookmarkManager:
            return .data
        case .settings:
            return .system
        }
    }

    var searchKeywords: [String] {
        [title, subtitle, rawValue] + subtitle.lowercased().split(separator: " ").map(String.init)
    }

    /// Modules shown in the primary sidebar, in product order.
    static var sidebarOrder: [SidebarModule] {
        [
            .dashboard, .smartScan,
            .cleanClutter, .browserCleaner, .trashManager,
            .duplicateFinder, .largeFiles, .diskAnalyzer, .photoAnalyzer,
            .appUninstaller, .startupManager, .softwareUpdater,
            .performanceMonitor, .automation, .scanHistory,
            .cloudCleaner, .bookmarkManager
        ]
    }
}
