//
//  JunkScanner.swift
//  LUMORA
//
//  A conservative, rule-based junk scanner. It only proposes locations that
//  apps recreate automatically (caches, logs, crash reports, developer build
//  products) plus clearly labelled user-owned installers that are never
//  selected by default.
//

import Foundation

enum JunkCategory: String, CaseIterable, Identifiable, Sendable {
    case appCaches
    case temporary
    case logs
    case crashReports
    case developer
    case savedState
    case installers

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appCaches: return "Application caches"
        case .temporary: return "Temporary files"
        case .logs: return "Old logs"
        case .crashReports: return "Crash reports"
        case .developer: return "Developer build data"
        case .savedState: return "Saved window state"
        case .installers: return "Old installers"
        }
    }

    var detail: String {
        switch self {
        case .appCaches: return "Per-app caches in ~/Library/Caches. Apps recreate them as needed."
        case .temporary: return "Temporary items that apps and macOS can regenerate."
        case .logs: return "Log files older than seven days."
        case .crashReports: return "Diagnostic reports older than seven days. Not needed for normal use."
        case .developer: return "Xcode DerivedData, old device support, and archives. Archives are never selected by default."
        case .savedState: return "Saved window state older than 30 days. Apps reopen with default windows."
        case .installers: return "Old .dmg, .pkg, and .iso installers in Downloads. These are your files, so LUMORA leaves them unselected."
        }
    }

    var icon: String {
        switch self {
        case .appCaches: return "shippingbox"
        case .temporary: return "hourglass"
        case .logs: return "doc.text"
        case .crashReports: return "exclamationmark.triangle"
        case .developer: return "hammer"
        case .savedState: return "macwindow"
        case .installers: return "opticaldiscdrive"
        }
    }

    var allowedRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .appCaches:
            return [home.appendingPathComponent("Library/Caches")]
        case .temporary:
            return [home.appendingPathComponent("Library/Caches/TemporaryItems")]
        case .logs:
            return [home.appendingPathComponent("Library/Logs")]
        case .crashReports:
            return [
                home.appendingPathComponent("Library/Logs/DiagnosticReports"),
                URL(fileURLWithPath: "/Library/Logs/DiagnosticReports")
            ]
        case .developer:
            return [home.appendingPathComponent("Library/Developer")]
        case .savedState:
            return [home.appendingPathComponent("Library/Saved Application State")]
        case .installers:
            return [home.appendingPathComponent("Downloads")]
        }
    }
}

struct JunkItem: Identifiable, Hashable, Sendable {
    let path: String
    let size: Int64
    let modified: Date?
    let category: JunkCategory
    let risk: RiskLevel
    let isDirectory: Bool
    let defaultSelected: Bool

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
}

struct JunkScanResult: Sendable {
    var items: [JunkItem]
    var inaccessible: Int
    var truncated: Bool

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }
    var selectedDefaults: Set<String> { Set(items.filter(\.defaultSelected).map(\.path)) }
}

enum JunkScanner {
    private struct Rule {
        let base: URL
        let category: JunkCategory
        let style: Style
        let minAgeDays: Int
        let minSize: Int64
        let suggested: Bool

        enum Style {
            case children
            case files
        }
    }

    static func scan(
        sensitivity: Sensitivity,
        exclusions: [String],
        progress: @Sendable (ScanProgress) -> Void
    ) throws -> JunkScanResult {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let rules: [Rule] = [
            Rule(base: home.appendingPathComponent("Library/Caches"), category: .appCaches, style: .children, minAgeDays: 0, minSize: 64 * 1024, suggested: true),
            Rule(base: home.appendingPathComponent("Library/Caches/TemporaryItems"), category: .temporary, style: .children, minAgeDays: 0, minSize: 0, suggested: true),
            Rule(base: home.appendingPathComponent("Library/Logs"), category: .logs, style: .files, minAgeDays: 7, minSize: 8 * 1024, suggested: true),
            Rule(base: home.appendingPathComponent("Library/Logs/DiagnosticReports"), category: .crashReports, style: .files, minAgeDays: 7, minSize: 0, suggested: true),
            Rule(base: URL(fileURLWithPath: "/Library/Logs/DiagnosticReports"), category: .crashReports, style: .files, minAgeDays: 7, minSize: 0, suggested: false),
            Rule(base: home.appendingPathComponent("Library/Developer/Xcode/DerivedData"), category: .developer, style: .children, minAgeDays: 2, minSize: 0, suggested: true),
            Rule(base: home.appendingPathComponent("Library/Developer/Xcode/iOS DeviceSupport"), category: .developer, style: .children, minAgeDays: 60, minSize: 0, suggested: false),
            Rule(base: home.appendingPathComponent("Library/Developer/Xcode/watchOS DeviceSupport"), category: .developer, style: .children, minAgeDays: 60, minSize: 0, suggested: false),
            Rule(base: home.appendingPathComponent("Library/Developer/Xcode/Archives"), category: .developer, style: .children, minAgeDays: 30, minSize: 0, suggested: false),
            Rule(base: home.appendingPathComponent("Library/Developer/CoreSimulator/Caches"), category: .developer, style: .children, minAgeDays: 0, minSize: 0, suggested: true),
            Rule(base: home.appendingPathComponent("Library/Saved Application State"), category: .savedState, style: .children, minAgeDays: 30, minSize: 0, suggested: false),
            Rule(base: home.appendingPathComponent("Downloads"), category: .installers, style: .children, minAgeDays: 30, minSize: 10 * 1024 * 1024, suggested: false)
        ]

        var items: [JunkItem] = []
        var inaccessible = 0
        var truncated = false
        let excluded = exclusions.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        let now = Date()
        var scanned = 0
        var bytes: Int64 = 0

        for rule in rules {
            try Task.checkCancellation()
            guard FileManager.default.fileExists(atPath: rule.base.path) else { continue }
            progress(ScanProgress(phase: "Scanning \(rule.category.title)", itemsScanned: scanned, bytesFound: bytes, currentPath: rule.base.path))

            switch rule.style {
            case .children:
                let contents: [URL]
                do {
                    contents = try FileManager.default.contentsOfDirectory(
                        at: rule.base,
                        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey],
                        options: []
                    )
                } catch {
                    inaccessible += 1
                    continue
                }
                for url in contents {
                    try Task.checkCancellation()
                    scanned += 1
                    if rule.category == .installers {
                        let ext = url.pathExtension.lowercased()
                        guard ["dmg", "pkg", "iso"].contains(ext) else { continue }
                    }
                    if let item = makeItem(
                        url: url,
                        rule: rule,
                        sensitivity: sensitivity,
                        excluded: excluded,
                        now: now
                    ) {
                        items.append(item)
                        bytes += item.size
                    } else if !FileManager.default.fileExists(atPath: url.path) {
                        inaccessible += 1
                    }
                    if items.count >= 1_500 {
                        truncated = true
                        break
                    }
                }
            case .files:
                guard let enumerator = FileManager.default.enumerator(
                    at: rule.base,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey],
                    options: [.skipsPackageDescendants],
                    errorHandler: { _, _ in true }
                ) else {
                    inaccessible += 1
                    continue
                }
                for case let url as URL in enumerator {
                    try Task.checkCancellation()
                    scanned += 1
                    if scanned % 50 == 0 {
                        progress(ScanProgress(
                            phase: "Scanning \(rule.category.title)",
                            itemsScanned: scanned,
                            bytesFound: bytes,
                            currentPath: url.path
                        ))
                    }
                    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if values?.isDirectory == true || values?.isSymbolicLink == true { continue }
                    if let item = makeItem(
                        url: url,
                        rule: rule,
                        sensitivity: sensitivity,
                        excluded: excluded,
                        now: now
                    ) {
                        items.append(item)
                        bytes += item.size
                    }
                    if items.count >= 1_500 {
                        truncated = true
                        break
                    }
                }
            }
            if truncated { break }
        }

        items.sort { lhs, rhs in
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.path < rhs.path
        }
        progress(ScanProgress(phase: "Finished", itemsScanned: scanned, bytesFound: bytes, fraction: 1))
        return JunkScanResult(items: items, inaccessible: inaccessible, truncated: truncated)
    }

    private static func makeItem(
        url: URL,
        rule: Rule,
        sensitivity: Sensitivity,
        excluded: [String],
        now: Date
    ) -> JunkItem? {
        let standardized = url.standardizedFileURL
        if excluded.contains(where: { standardized.path == $0 || standardized.path.hasPrefix($0 + "/") }) {
            return nil
        }
        guard let values = try? standardized.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]) else {
            return nil
        }
        if values.isSymbolicLink == true { return nil }
        let isDirectory = values.isDirectory == true
        let modified = values.contentModificationDate
        if rule.minAgeDays > 0, let modified {
            let cutoff = now.addingTimeInterval(-Double(rule.minAgeDays) * 86_400)
            if modified > cutoff { return nil }
        }

        let size: Int64
        if isDirectory {
            size = FileScanner.directorySize(at: standardized, exclusions: excluded, cancel: { Task.isCancelled })
        } else {
            size = Int64(values.fileSize ?? 0)
        }
        guard size >= rule.minSize, size > 0 else { return nil }

        let risk: RiskLevel
        if rule.category == .developer {
            if standardized.path.contains("/Xcode/Archives") { risk = .high }
            else if standardized.path.contains("DeviceSupport") { risk = .medium }
            else { risk = .low }
        } else if rule.category == .installers || rule.category == .savedState {
            risk = .medium
        } else {
            risk = .low
        }

        let selected = rule.suggested && (risk == .low || sensitivity == .aggressive)
        return JunkItem(
            path: standardized.path,
            size: size,
            modified: modified,
            category: rule.category,
            risk: risk,
            isDirectory: isDirectory,
            defaultSelected: selected
        )
    }
}
