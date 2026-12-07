//
//  BrowserService.swift
//  LUMORA
//
//  Discovers browser profiles and classifies their on-disk artifacts. Only
//  caches are selected by default. Passwords, keychains, payment data, and
//  extension state are never offered for removal.
//

import Foundation
import AppKit
import SwiftUI
import Combine

enum BrowserKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case safari
    case chrome
    case firefox
    case edge
    case brave
    case arc
    case opera
    case vivaldi
    case chromium

    var id: String { rawValue }

    var title: String {
        switch self {
        case .safari: return "Safari"
        case .chrome: return "Google Chrome"
        case .firefox: return "Firefox"
        case .edge: return "Microsoft Edge"
        case .brave: return "Brave"
        case .arc: return "Arc"
        case .opera: return "Opera"
        case .vivaldi: return "Vivaldi"
        case .chromium: return "Chromium"
        }
    }

    var shortTitle: String {
        switch self {
        case .safari: return "Safari"
        case .chrome: return "Chrome"
        case .firefox: return "Firefox"
        case .edge: return "Edge"
        case .brave: return "Brave"
        case .arc: return "Arc"
        case .opera: return "Opera"
        case .vivaldi: return "Vivaldi"
        case .chromium: return "Chromium"
        }
    }

    var icon: String {
        switch self {
        case .safari: return "safari"
        case .chrome: return "globe.americas"
        case .firefox: return "flame"
        case .edge: return "circle.grid.cross"
        case .brave: return "shield.lefthalf.filled"
        case .arc: return "triangle.circle"
        case .opera: return "o.circle"
        case .vivaldi: return "v.circle"
        case .chromium: return "circle.hexagongrid"
        }
    }

    var bundleIdentifiers: [String] {
        switch self {
        case .safari: return ["com.apple.Safari"]
        case .chrome: return ["com.google.Chrome"]
        case .firefox: return ["org.mozilla.firefox"]
        case .edge: return ["com.microsoft.edgemac"]
        case .brave: return ["com.brave.Browser"]
        case .arc: return ["company.thebrowser.Browser"]
        case .opera: return ["com.operasoftware.Opera"]
        case .vivaldi: return ["com.vivaldi.Vivaldi"]
        case .chromium: return ["org.chromium.Chromium"]
        }
    }

    var applicationPaths: [String] {
        let name: String
        switch self {
        case .safari: name = "Safari.app"
        case .chrome: name = "Google Chrome.app"
        case .firefox: name = "Firefox.app"
        case .edge: name = "Microsoft Edge.app"
        case .brave: name = "Brave Browser.app"
        case .arc: name = "Arc.app"
        case .opera: name = "Opera.app"
        case .vivaldi: name = "Vivaldi.app"
        case .chromium: name = "Chromium.app"
        }
        return ["/Applications/" + name, "/System/Applications/" + name]
    }

    var dataRelativePath: [String]? {
        switch self {
        case .safari: return nil
        case .chrome: return ["Google", "Chrome"]
        case .firefox: return ["Firefox"]
        case .edge: return ["Microsoft Edge"]
        case .brave: return ["BraveSoftware", "Brave-Browser"]
        case .arc: return ["Arc"]
        case .opera: return ["com.operasoftware.Opera"]
        case .vivaldi: return ["Vivaldi"]
        case .chromium: return ["Chromium"]
        }
    }

    var accent: SwiftUI.Color {
        switch self {
        case .safari: return Palette.sky
        case .chrome: return Palette.amber
        case .firefox: return Palette.coral
        case .edge: return Palette.cyan
        case .brave: return Palette.amber
        case .arc: return Palette.violet
        case .opera: return Palette.coral
        case .vivaldi: return Palette.coral
        case .chromium: return Palette.secondaryText
        }
    }
}

enum BrowserArtifactCategory: String, CaseIterable, Identifiable, Sendable {
    case cache
    case history
    case cookies
    case sessions
    case storage
    case downloads
    case formData
    case permissions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cache: return "Cache"
        case .history: return "History"
        case .cookies: return "Cookies"
        case .sessions: return "Open tabs and sessions"
        case .storage: return "Website storage"
        case .downloads: return "Download list"
        case .formData: return "Autofill data"
        case .permissions: return "Site permissions"
        }
    }

    var detail: String {
        switch self {
        case .cache: return "Cached images, scripts, and pages. Rebuilt automatically and safe to remove."
        case .history: return "Pages you visited. Removing this clears your local browsing history."
        case .cookies: return "Sign-in cookies and site preferences. Removing them signs you out of websites."
        case .sessions: return "Restorable tabs and windows. Removing them closes restore state, not the pages themselves."
        case .storage: return "Local website storage such as IndexedDB and service workers."
        case .downloads: return "A list of downloaded files. The files themselves are untouched."
        case .formData: return "Saved form and address entries. You may need to retype them."
        case .permissions: return "Per-site camera, microphone, and notification choices."
        }
    }

    var risk: RiskLevel {
        switch self {
        case .cache: return .low
        case .history, .sessions, .downloads, .formData: return .medium
        case .cookies, .storage, .permissions: return .high
        }
    }

    var defaultSelected: Bool { self == .cache }

    var icon: String {
        switch self {
        case .cache: return "shippingbox"
        case .history: return "clock.arrow.circlepath"
        case .cookies: return "circle.grid.cross"
        case .sessions: return "macwindow.on.rectangle"
        case .storage: return "externaldrive"
        case .downloads: return "arrow.down.circle"
        case .formData: return "text.cursor"
        case .permissions: return "lock.shield"
        }
    }
}

struct BrowserArtifact: Identifiable, Hashable, Sendable {
    let path: String
    let browser: BrowserKind
    let profile: String
    let category: BrowserArtifactCategory
    let size: Int64
    let isDirectory: Bool

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }

    var defaultSelected: Bool {
        category.defaultSelected && size > 0
    }
}

struct BrowserScanResult: Sendable {
    var artifacts: [BrowserArtifact]
    var installed: Set<BrowserKind>
    var running: Set<BrowserKind>
    var inaccessible: Int

    var totalBytes: Int64 { artifacts.reduce(0) { $0 + $1.size } }
}

enum BrowserService {
    @MainActor
    static func runningBrowsers() -> Set<BrowserKind> {
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        return Set(BrowserKind.allCases.filter { browser in
            browser.bundleIdentifiers.contains(where: running.contains)
        })
    }

    static func scan(running: Set<BrowserKind>, progress: @Sendable (ScanProgress) -> Void) throws -> BrowserScanResult {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let appSupport = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        let fileManager = FileManager.default
        var artifacts: [BrowserArtifact] = []
        var installed: Set<BrowserKind> = []
        var inaccessible = 0

        for browser in BrowserKind.allCases {
            try Task.checkCancellation()
            let appExists = browser.applicationPaths.contains { fileManager.fileExists(atPath: $0) }
            let hasData: Bool
            if let relative = browser.dataRelativePath {
                hasData = fileManager.fileExists(atPath: appSupport.appendingPathComponent(relative.joined(separator: "/")).path)
            } else {
                hasData = fileManager.fileExists(atPath: home.appendingPathComponent("Library/Safari").path)
            }
            guard appExists || hasData else { continue }
            if appExists { installed.insert(browser) }

            let profileArtifacts: [(String, URL, [String], Bool?)] = specifiers(for: browser, home: home, appSupport: appSupport)
            for (index, spec) in profileArtifacts.enumerated() {
                try Task.checkCancellation()
                let (profileName, directory, relatives, directoryFlag) = spec
                progress(ScanProgress(
                    phase: "Measuring \(browser.shortTitle)",
                    itemsScanned: index,
                    currentPath: directory.path
                ))
                for relative in relatives {
                    let url = directory.appendingPathComponent(relative)
                    guard fileManager.fileExists(atPath: url.path) else { continue }
                    let values: URLResourceValues
                    do {
                        values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                    } catch {
                        inaccessible += 1
                        continue
                    }
                    if values.isSymbolicLink == true { continue }
                    let isDirectory = directoryFlag ?? values.isDirectory ?? false
                    let size: Int64
                    if isDirectory {
                        size = FileScanner.directorySize(at: url)
                    } else {
                        size = Int64(values.fileSize ?? 0)
                    }
                    guard size > 0 else { continue }
                    let category = categoryFor(relative: relative)
                    artifacts.append(BrowserArtifact(
                        path: url.standardizedFileURL.path,
                        browser: browser,
                        profile: profileName,
                        category: category,
                        size: size,
                        isDirectory: isDirectory
                    ))
                }
            }
        }

        artifacts.sort { lhs, rhs in
            if lhs.browser != rhs.browser { return lhs.browser.rawValue < rhs.browser.rawValue }
            if lhs.category != rhs.category { return lhs.category.rawValue < rhs.category.rawValue }
            return lhs.size > rhs.size
        }
        progress(ScanProgress(phase: "Finished", itemsScanned: artifacts.count, bytesFound: artifacts.reduce(0) { $0 + $1.size }, fraction: 1))
        return BrowserScanResult(artifacts: artifacts, installed: installed, running: running, inaccessible: inaccessible)
    }

    static func allowedRoots(for artifacts: [BrowserArtifact]) -> [URL] {
        Array(Set(artifacts.map { $0.url.deletingLastPathComponent().standardizedFileURL }))
    }

    // MARK: - Profiles

    private static func specifiers(
        for browser: BrowserKind,
        home: URL,
        appSupport: URL
    ) -> [(String, URL, [String], Bool?)] {
        switch browser {
        case .safari:
            return safariSpecifiers(home: home)
        case .firefox:
            return firefoxSpecifiers(appSupport: appSupport)
        default:
            return chromiumSpecifiers(browser: browser, appSupport: appSupport)
        }
    }

    private static func safariSpecifiers(home: URL) -> [(String, URL, [String], Bool?)] {
        let library = home.appendingPathComponent("Library", isDirectory: true)
        let safari = library.appendingPathComponent("Safari", isDirectory: true)
        let containers = library.appendingPathComponent("Containers/com.apple.Safari/Data/Library", isDirectory: true)
        return [
            ("Safari", library.appendingPathComponent("Caches", isDirectory: true), [
                "com.apple.Safari",
                "com.apple.Safari.SafeBrowsing",
                "com.apple.Safari.ImageCache"
            ], true),
            ("Safari", library.appendingPathComponent("WebKit", isDirectory: true), [
                "com.apple.Safari"
            ], true),
            ("Safari", library.appendingPathComponent("HTTPStorages", isDirectory: true), [
                "com.apple.Safari"
            ], true),
            ("Safari", safari, [
                "History.db",
                "History.db-shm",
                "History.db-wal",
                "Downloads.plist",
                "LastSession.plist",
                "RecentlyClosedTabs.plist",
                "CloudTabs.db",
                "LocalStorage",
                "Databases",
                "PerSitePreferences.db"
            ], nil),
            ("Safari", containers.appendingPathComponent("Cookies", isDirectory: true), [
                "Cookies.binarycookies"
            ], false),
            ("Safari", containers.appendingPathComponent("Caches", isDirectory: true), [
                "com.apple.Safari"
            ], true)
        ]
    }

    private static func chromiumSpecifiers(browser: BrowserKind, appSupport: URL) -> [(String, URL, [String], Bool?)] {
        guard let relative = browser.dataRelativePath else { return [] }
        var base = appSupport.appendingPathComponent(relative.joined(separator: "/"), isDirectory: true)
        if browser == .arc {
            let userData = base.appendingPathComponent("User Data", isDirectory: true)
            if FileManager.default.fileExists(atPath: userData.path) { base = userData }
        }
        let profiles = chromiumProfiles(at: base)
        guard !profiles.isEmpty else { return [] }

        let cachePaths = [
            "Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache",
            "ShaderCache", "GrShaderCache", "GpuCache"
        ]
        let historyPaths = ["History"]
        let cookiePaths = ["Cookies", "Network/Cookies"]
        let sessionPaths = [
            "Sessions", "Session Storage", "Current Session", "Current Tabs",
            "Last Session", "Last Tabs"
        ]
        let storagePaths = [
            "Local Storage", "IndexedDB", "Service Worker", "WebStorage",
            "File System", "databases", "blob_storage"
        ]
        let formPaths = ["Web Data"]

        var result: [(String, URL, [String], Bool?)] = []
        for profile in profiles {
            let name = profile.lastPathComponent
            result.append((name, profile, cachePaths, true))
            result.append((name, profile, historyPaths, false))
            result.append((name, profile, cookiePaths, nil))
            result.append((name, profile, sessionPaths, nil))
            result.append((name, profile, storagePaths, true))
            result.append((name, profile, formPaths, false))
        }
        return result
    }

    private static func chromiumProfiles(at base: URL) -> [URL] {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: base,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return fileManager.fileExists(atPath: base.appendingPathComponent("Preferences").path) ? [base] : []
        }
        var profiles: [URL] = []
        for entry in entries {
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let name = entry.lastPathComponent
            if name == "Guest Profile" || name == "System Profile" || name == "Snapshots" { continue }
            let isProfile = fileManager.fileExists(atPath: entry.appendingPathComponent("Preferences").path)
                || name == "Default"
                || name.hasPrefix("Profile ")
            if isProfile { profiles.append(entry) }
        }
        if profiles.isEmpty && fileManager.fileExists(atPath: base.appendingPathComponent("Preferences").path) {
            profiles = [base]
        }
        return profiles.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private static func firefoxSpecifiers(appSupport: URL) -> [(String, URL, [String], Bool?)] {
        let base = appSupport.appendingPathComponent("Firefox/Profiles", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: base,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let cachePaths = ["cache2", "startupCache", "shader-cache", "thumbnails", "OfflineCache"]
        let historyPaths = ["places.sqlite"]
        let cookiePaths = ["cookies.sqlite"]
        let sessionPaths = ["sessionstore-backups", "sessionstore.jsonlz4"]
        let storagePaths = ["storage", "indexedDB", "webappsstore.sqlite"]
        let formPaths = ["formhistory.sqlite"]
        let downloadPaths = ["downloads.sqlite"]
        let permissionPaths = ["permissions.sqlite"]

        var result: [(String, URL, [String], Bool?)] = []
        for profile in entries where (try? profile.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            let name = profile.lastPathComponent
            result.append((name, profile, cachePaths, true))
            result.append((name, profile, historyPaths, false))
            result.append((name, profile, cookiePaths, false))
            result.append((name, profile, sessionPaths, nil))
            result.append((name, profile, storagePaths, true))
            result.append((name, profile, formPaths, false))
            result.append((name, profile, downloadPaths, false))
            result.append((name, profile, permissionPaths, false))
        }
        return result
    }

    private static func categoryFor(relative: String) -> BrowserArtifactCategory {
        let lower = relative.lowercased()
        if lower.contains("cache") { return .cache }
        if lower.contains("history") || lower.contains("places.sqlite") { return .history }
        if lower.contains("cookie") { return .cookies }
        if lower.contains("session") || lower.contains("tabs") { return .sessions }
        if lower.contains("local storage") || lower.contains("indexeddb") || lower.contains("service worker")
            || lower.contains("webstorage") || lower.contains("file system") || lower.contains("databases")
            || lower.contains("blob_storage") || lower.contains("webappsstore") || lower.contains("storage") {
            return .storage
        }
        if lower.contains("download") { return .downloads }
        if lower.contains("web data") || lower.contains("formhistory") { return .formData }
        if lower.contains("permission") || lower.contains("persitepreferences") || lower.contains("persitepreferences.db") {
            return .permissions
        }
        return .cache
    }
}
