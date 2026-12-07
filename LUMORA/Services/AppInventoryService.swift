//
//  AppInventoryService.swift
//  LUMORA
//
//  Installed application discovery and bundle-aware leftover detection. System
//  apps and running apps are never offered for removal. Every candidate is
//  re-validated by CleanupEngine before touching the disk.
//

import Foundation
import AppKit

struct InstalledApp: Identifiable, Hashable, Sendable {
    let path: String
    let bundleIdentifier: String?
    let name: String
    let version: String
    let build: String
    let size: Int64
    let modified: Date?
    let lastUsed: Date?
    let isSystem: Bool
    let isAppStore: Bool

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var canUninstall: Bool { !isSystem && !path.hasPrefix("/System/") }
}

struct AppLeftover: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case support
        case cache
        case preferences
        case savedState
        case container
        case logs
        case webData
        case launchAgent
        case systemLevel

        var title: String {
            switch self {
            case .support: return "Application Support"
            case .cache: return "Caches"
            case .preferences: return "Preferences"
            case .savedState: return "Saved state"
            case .container: return "Container"
            case .logs: return "Logs"
            case .webData: return "Web data"
            case .launchAgent: return "Login item"
            case .systemLevel: return "System-level data"
            }
        }
    }

    let path: String
    let kind: Kind
    let size: Int64
    let isDirectory: Bool
    let requiresAdmin: Bool

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
    var risk: RiskLevel { requiresAdmin ? .high : .medium }
    var defaultSelected: Bool { !requiresAdmin }
}

enum AppInventoryService {
    static func installedApps(progress: @Sendable (ScanProgress) -> Void) throws -> [InstalledApp] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        ]
        let fileManager = FileManager.default
        var bundles: [URL] = []
        var seen = Set<String>()

        for root in roots {
            guard fileManager.fileExists(atPath: root.path) else { continue }
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in true }
            ) else { continue }
            for case let url as URL in enumerator {
                try Task.checkCancellation()
                guard url.pathExtension.lowercased() == "app" else { continue }
                let standardized = url.standardizedFileURL
                guard !seen.contains(standardized.path) else { continue }
                seen.insert(standardized.path)
                bundles.append(standardized)
            }
        }

        var apps: [InstalledApp] = []
        apps.reserveCapacity(bundles.count)
        for (index, url) in bundles.enumerated() {
            try Task.checkCancellation()
            progress(ScanProgress(
                phase: "Reading applications",
                itemsScanned: index,
                currentPath: url.path,
                fraction: bundles.isEmpty ? nil : Double(index) / Double(bundles.count)
            ))
            guard let bundle = Bundle(url: url) else { continue }
            let info = bundle.infoDictionary ?? [:]
            let name = (info["CFBundleDisplayName"] as? String)
                ?? (info["CFBundleName"] as? String)
                ?? url.deletingPathExtension().lastPathComponent
            let bundleID = info["CFBundleIdentifier"] as? String
            let version = (info["CFBundleShortVersionString"] as? String) ?? "—"
            let build = (info["CFBundleVersion"] as? String) ?? ""
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .contentAccessDateKey])
            let isSystem = url.path.hasPrefix("/System/")
            let isAppStore = FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path)
            let size = FileScanner.directorySize(at: url)
            apps.append(InstalledApp(
                path: url.path,
                bundleIdentifier: bundleID,
                name: name,
                version: version,
                build: build,
                size: size,
                modified: values?.contentModificationDate,
                lastUsed: values?.contentAccessDate ?? values?.contentModificationDate,
                isSystem: isSystem,
                isAppStore: isAppStore
            ))
        }
        apps.sort { lhs, rhs in
            if lhs.isSystem != rhs.isSystem { return !lhs.isSystem }
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        progress(ScanProgress(phase: "Finished", itemsScanned: apps.count, bytesFound: apps.reduce(0) { $0 + $1.size }, fraction: 1))
        return apps
    }

    @MainActor
    static func runningBundleIdentifiers() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    static func leftovers(for app: InstalledApp) -> [AppLeftover] {
        guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty, !app.isSystem else { return [] }
        if bundleID.hasPrefix("com.apple.") { return [] }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let library = home.appendingPathComponent("Library", isDirectory: true)
        let safeName = app.name.replacingOccurrences(of: "/", with: "-")

        var candidates: [(URL, AppLeftover.Kind, Bool)] = []
        func add(_ url: URL, _ kind: AppLeftover.Kind, admin: Bool = false) {
            candidates.append((url, kind, admin))
        }

        add(library.appendingPathComponent("Application Support/\(bundleID)"), .support)
        add(library.appendingPathComponent("Application Support/\(safeName)"), .support)
        add(library.appendingPathComponent("Caches/\(bundleID)"), .cache)
        add(library.appendingPathComponent("Caches/\(safeName)"), .cache)
        add(library.appendingPathComponent("Preferences/\(bundleID).plist"), .preferences)
        add(library.appendingPathComponent("Saved Application State/\(bundleID).savedState"), .savedState)
        add(library.appendingPathComponent("Containers/\(bundleID)"), .container)
        add(library.appendingPathComponent("Logs/\(safeName)"), .logs)
        add(library.appendingPathComponent("HTTPStorages/\(bundleID)"), .webData)
        add(library.appendingPathComponent("WebKit/\(bundleID)"), .webData)
        add(library.appendingPathComponent("Cookies/\(bundleID).binarycookies"), .webData)
        add(library.appendingPathComponent("LaunchAgents/\(bundleID).plist"), .launchAgent)
        add(library.appendingPathComponent("Application Scripts/\(bundleID)"), .container)

        add(URL(fileURLWithPath: "/Library/Application Support/\(bundleID)"), .systemLevel, admin: true)
        add(URL(fileURLWithPath: "/Library/Caches/\(bundleID)"), .systemLevel, admin: true)
        add(URL(fileURLWithPath: "/Library/Preferences/\(bundleID).plist"), .systemLevel, admin: true)
        add(URL(fileURLWithPath: "/Library/LaunchAgents/\(bundleID).plist"), .systemLevel, admin: true)
        add(URL(fileURLWithPath: "/Library/LaunchDaemons/\(bundleID).plist"), .systemLevel, admin: true)

        var result: [AppLeftover] = []
        var seen = Set<String>()
        for (url, kind, admin) in candidates {
            let standardized = url.standardizedFileURL
            guard !seen.contains(standardized.path) else { continue }
            guard FileManager.default.fileExists(atPath: standardized.path) else { continue }
            seen.insert(standardized.path)
            let values = try? standardized.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
            if values?.isSymbolicLink == true { continue }
            let isDirectory = values?.isDirectory ?? false
            let size = isDirectory ? FileScanner.directorySize(at: standardized) : Int64(values?.fileSize ?? 0)
            guard size > 0 else { continue }
            result.append(AppLeftover(
                path: standardized.path,
                kind: kind,
                size: size,
                isDirectory: isDirectory,
                requiresAdmin: admin
            ))
        }
        result.sort { $0.size > $1.size }
        return result
    }

    static func allowedRoots(for app: InstalledApp, leftovers: [AppLeftover]) -> [URL] {
        var roots = [app.url.deletingLastPathComponent().standardizedFileURL]
        let home = FileManager.default.homeDirectoryForCurrentUser
        if leftovers.contains(where: { !$0.requiresAdmin }) {
            roots.append(home.appendingPathComponent("Library", isDirectory: true))
        }
        if leftovers.contains(where: { $0.requiresAdmin }) {
            roots.append(URL(fileURLWithPath: "/Library", isDirectory: true))
        }
        return roots
    }
}
