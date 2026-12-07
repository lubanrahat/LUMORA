//
//  SettingsStore.swift
//  LUMORA
//
//  User preferences live in UserDefaults (the native, observable mechanism).
//  Durable records and audit history live in SQLite.
//

import Foundation
import SwiftUI
import ServiceManagement
import Combine
import os

enum AppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    private enum Key {
        static let appearance = "lumora.appearance"
        static let confirmBeforeCleaning = "lumora.confirmBeforeCleaning"
        static let launchAtLogin = "lumora.launchAtLogin"
        static let notificationsEnabled = "lumora.notificationsEnabled"
        static let sensitivity = "lumora.sensitivity"
        static let duplicateMinSize = "lumora.duplicateMinSize"
        static let largeFileMinSize = "lumora.largeFileMinSize"
        static let showTechnicalDetails = "lumora.showTechnicalDetails"
        static let photoBlurThreshold = "lumora.photoBlurThreshold"
        static let photoDarkThreshold = "lumora.photoDarkThreshold"
        static let browserCleanAfterClose = "lumora.browserCleanAfterClose"
        static let ignoredUpdates = "lumora.ignoredUpdates"
        static let hasSeenWelcome = "lumora.hasSeenWelcome"
        static let lastScanRoots = "lumora.lastScanRoots"
        static let migrationMarker = "lumora.migratedFromNOVA"
    }

    /// Preferences written by the previous NOVA build. They are copied once into
    /// the LUMORA domain. The old values and old bundle domain are left intact.
    private enum Legacy {
        static let bundleIdentifier = "app.nova.cleaner"
        static let keyPrefix = "nova."
        static let suffixes = [
            "appearance",
            "confirmBeforeCleaning",
            "notificationsEnabled",
            "sensitivity",
            "duplicateMinSize",
            "largeFileMinSize",
            "showTechnicalDetails",
            "photoBlurThreshold",
            "photoDarkThreshold",
            "browserCleanAfterClose",
            "ignoredUpdates",
            "hasSeenWelcome",
            "lastScanRoots"
            // launchAtLogin is intentionally not copied: login items are
            // registered per bundle identifier and must be enabled again.
        ]
    }

    private let defaults: UserDefaults

    @Published var appearance: AppearanceMode {
        didSet { defaults.set(appearance.rawValue, forKey: Key.appearance) }
    }
    @Published var confirmBeforeCleaning: Bool {
        didSet { defaults.set(confirmBeforeCleaning, forKey: Key.confirmBeforeCleaning) }
    }
    @Published private(set) var launchAtLogin: Bool {
        didSet { defaults.set(launchAtLogin, forKey: Key.launchAtLogin) }
    }
    @Published var notificationsEnabled: Bool {
        didSet { defaults.set(notificationsEnabled, forKey: Key.notificationsEnabled) }
    }
    @Published var sensitivity: Sensitivity {
        didSet { defaults.set(sensitivity.rawValue, forKey: Key.sensitivity) }
    }
    @Published var duplicateMinSize: Int64 {
        didSet { defaults.set(duplicateMinSize, forKey: Key.duplicateMinSize) }
    }
    @Published var largeFileMinSize: Int64 {
        didSet { defaults.set(largeFileMinSize, forKey: Key.largeFileMinSize) }
    }
    @Published var showTechnicalDetails: Bool {
        didSet { defaults.set(showTechnicalDetails, forKey: Key.showTechnicalDetails) }
    }
    @Published var photoBlurThreshold: Double {
        didSet { defaults.set(photoBlurThreshold, forKey: Key.photoBlurThreshold) }
    }
    @Published var photoDarkThreshold: Double {
        didSet { defaults.set(photoDarkThreshold, forKey: Key.photoDarkThreshold) }
    }
    @Published var browserCleanAfterClose: Bool {
        didSet { defaults.set(browserCleanAfterClose, forKey: Key.browserCleanAfterClose) }
    }
    @Published var ignoredUpdates: [String] {
        didSet { defaults.set(ignoredUpdates, forKey: Key.ignoredUpdates) }
    }
    @Published var hasSeenWelcome: Bool {
        didSet { defaults.set(hasSeenWelcome, forKey: Key.hasSeenWelcome) }
    }
    @Published var lastScanRoots: [String] {
        didSet { defaults.set(lastScanRoots, forKey: Key.lastScanRoots) }
    }

    init(defaults: UserDefaults = .standard) {
        Self.migrateLegacyPreferences(into: defaults)
        self.defaults = defaults
        self.appearance = AppearanceMode(rawValue: defaults.string(forKey: Key.appearance) ?? "") ?? .system
        self.confirmBeforeCleaning = defaults.object(forKey: Key.confirmBeforeCleaning) as? Bool ?? true
        self.launchAtLogin = defaults.object(forKey: Key.launchAtLogin) as? Bool ?? false
        self.notificationsEnabled = defaults.object(forKey: Key.notificationsEnabled) as? Bool ?? false
        self.sensitivity = Sensitivity(rawValue: defaults.string(forKey: Key.sensitivity) ?? "") ?? .balanced
        let storedDuplicate = defaults.object(forKey: Key.duplicateMinSize) as? NSNumber
        self.duplicateMinSize = storedDuplicate?.int64Value ?? 1_048_576
        let storedLarge = defaults.object(forKey: Key.largeFileMinSize) as? NSNumber
        self.largeFileMinSize = storedLarge?.int64Value ?? 100_000_000
        self.showTechnicalDetails = defaults.object(forKey: Key.showTechnicalDetails) as? Bool ?? true
        self.photoBlurThreshold = defaults.object(forKey: Key.photoBlurThreshold) as? Double ?? 60
        self.photoDarkThreshold = defaults.object(forKey: Key.photoDarkThreshold) as? Double ?? 0.18
        self.browserCleanAfterClose = defaults.object(forKey: Key.browserCleanAfterClose) as? Bool ?? false
        self.ignoredUpdates = defaults.stringArray(forKey: Key.ignoredUpdates) ?? []
        self.hasSeenWelcome = defaults.object(forKey: Key.hasSeenWelcome) as? Bool ?? false
        self.lastScanRoots = defaults.stringArray(forKey: Key.lastScanRoots) ?? []
    }

    /// Copies the previous app's preferences once. Existing LUMORA values win,
    /// and the old domain is never modified or removed.
    private static func migrateLegacyPreferences(into defaults: UserDefaults) {
        guard !defaults.bool(forKey: Key.migrationMarker) else { return }
        defer { defaults.set(true, forKey: Key.migrationMarker) }
        guard let legacy = defaults.persistentDomain(forName: Legacy.bundleIdentifier) else { return }
        for suffix in Legacy.suffixes {
            let oldKey = Legacy.keyPrefix + suffix
            let newKey = "lumora." + suffix
            guard defaults.object(forKey: newKey) == nil, let value = legacy[oldKey] else { continue }
            defaults.set(value, forKey: newKey)
        }
    }

    func toggleLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            AppLog.general.error("Launch at login failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func isUpdateIgnored(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return ignoredUpdates.contains(bundleID)
    }

    func ignoreUpdate(_ bundleID: String) {
        guard !ignoredUpdates.contains(bundleID) else { return }
        ignoredUpdates.append(bundleID)
    }

    func stopIgnoringUpdate(_ bundleID: String) {
        ignoredUpdates.removeAll { $0 == bundleID }
    }
}

@MainActor
final class ExclusionStore: ObservableObject {
    @Published private(set) var paths: [String] = []

    private let repository: ExclusionRepository

    init(database: Database) {
        self.repository = ExclusionRepository(database: database)
        reload()
    }

    func reload() {
        paths = (try? repository.all()) ?? []
    }

    func add(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !path.isEmpty else { return }
        do {
            try repository.add(path: path)
            reload()
        } catch {
            AppLog.database.error("Failed to save exclusion: \(error.localizedDescription, privacy: .public)")
        }
    }

    func remove(_ path: String) {
        try? repository.remove(path: path)
        reload()
    }

    func contains(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return paths.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
}
