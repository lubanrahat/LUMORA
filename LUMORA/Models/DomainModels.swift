//
//  DomainModels.swift
//  LUMORA
//
//  Shared, value-type models passed between scanners, persistence, and views.
//  All are Sendable so work can move off the main actor safely.
//

import Foundation
import SwiftUI

// MARK: - Risk

enum RiskLevel: String, CaseIterable, Sendable, Codable {
    case low
    case medium
    case high
    case protected

    var title: String {
        switch self {
        case .low: return "Low risk"
        case .medium: return "Review"
        case .high: return "High risk"
        case .protected: return "Protected"
        }
    }

    var shortTitle: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .protected: return "Protected"
        }
    }

    var color: Color {
        switch self {
        case .low: return Palette.mint
        case .medium: return Palette.amber
        case .high: return Palette.coral
        case .protected: return Palette.secondaryText
        }
    }

    var explanation: String {
        switch self {
        case .low:
            return "Safe to remove. macOS or the app recreates this data automatically."
        case .medium:
            return "Usually safe, but may remove a convenience such as a saved preference or a logged-in session. Review before cleaning."
        case .high:
            return "Can remove personal data or require you to sign in again. LUMORA never selects this by default."
        case .protected:
            return "LUMORA will not modify this item. It belongs to macOS or is protected by the system."
        }
    }
}

// MARK: - Scan progress

struct ScanProgress: Sendable, Equatable {
    var phase: String
    var itemsScanned: Int = 0
    var bytesFound: Int64 = 0
    var currentPath: String? = nil
    /// Nil means indeterminate. Scanners only report a fraction when the total
    /// unit count is genuinely known (for example, a list of photos).
    var fraction: Double? = nil

    static func phase(_ phase: String) -> ScanProgress {
        ScanProgress(phase: phase)
    }
}

// MARK: - File entry

struct FileEntry: Identifiable, Hashable, Sendable {
    let path: String
    let size: Int64
    let modified: Date?
    let isDirectory: Bool
    let kind: String
    let contentType: String?

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }

    init(
        path: String,
        size: Int64,
        modified: Date? = nil,
        isDirectory: Bool = false,
        kind: String = "File",
        contentType: String? = nil
    ) {
        self.path = path
        self.size = size
        self.modified = modified
        self.isDirectory = isDirectory
        self.kind = kind
        self.contentType = contentType
    }

    init?(url: URL, size: Int64, modified: Date?, isDirectory: Bool, contentType: String?) {
        self.init(
            path: url.path,
            size: size,
            modified: modified,
            isDirectory: isDirectory,
            kind: contentType ?? (isDirectory ? "Folder" : "File"),
            contentType: contentType
        )
    }
}

// MARK: - Generic findings (Smart Scan / history)

enum ScanCategory: String, CaseIterable, Sendable, Codable, Identifiable {
    case junk
    case privacy
    case storage
    case performance
    case photos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .junk: return "Junk files"
        case .privacy: return "Privacy"
        case .storage: return "Storage"
        case .performance: return "Performance"
        case .photos: return "Photos"
        }
    }

    var icon: String {
        switch self {
        case .junk: return "trash.slash"
        case .privacy: return "hand.raised"
        case .storage: return "internaldrive"
        case .performance: return "speedometer"
        case .photos: return "photo.on.rectangle"
        }
    }

    var tint: Color {
        switch self {
        case .junk: return Palette.cyan
        case .privacy: return Palette.violet
        case .storage: return Palette.sky
        case .performance: return Palette.amber
        case .photos: return Palette.mint
        }
    }
}

struct ScanFinding: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let detail: String
    let path: String?
    let byteCount: Int64
    let risk: RiskLevel
    let defaultSelected: Bool
    let isActionable: Bool

    init(
        id: String = UUID().uuidString,
        title: String,
        detail: String,
        path: String? = nil,
        byteCount: Int64 = 0,
        risk: RiskLevel = .low,
        defaultSelected: Bool = true,
        isActionable: Bool = true
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.path = path
        self.byteCount = byteCount
        self.risk = risk
        self.defaultSelected = defaultSelected
        self.isActionable = isActionable
    }
}

struct ScanSection: Identifiable, Sendable {
    let id: String
    let category: ScanCategory
    let title: String
    let subtitle: String
    let findings: [ScanFinding]

    var byteTotal: Int64 { findings.reduce(0) { $0 + $1.byteCount } }
    var actionableCount: Int { findings.filter(\.isActionable).count }
}

// MARK: - Cleanup

enum CleanupMode: String, Sendable {
    case trash
    case permanent

    var title: String {
        switch self {
        case .trash: return "Move to Trash"
        case .permanent: return "Delete permanently"
        }
    }
}

struct CleanupFailure: Identifiable, Sendable {
    let path: String
    let message: String
    var id: String { path + message }
}

struct CleanupReport: Sendable {
    var mode: CleanupMode
    var removedItems: Int
    var freedBytes: Int64
    var failures: [CleanupFailure]
    var startedAt: Date
    var finishedAt: Date

    var duration: TimeInterval { finishedAt.timeIntervalSince(startedAt) }
    var succeeded: Bool { failures.isEmpty }
}

// MARK: - Scan sessions

enum ScanKind: String, Sendable, Codable, CaseIterable {
    case smartQuick
    case smartDeep
    case smartCustom
    case cleanClutter
    case browserCleaner
    case duplicateFinder
    case largeFiles
    case diskAnalyzer
    case photos
    case appUninstaller
    case startupManager
    case trashManager
    case bookmarks
    case softwareUpdates
    case cloudCleaner
    case automation

    var title: String {
        switch self {
        case .smartQuick: return "Quick Smart Scan"
        case .smartDeep: return "Deep Smart Scan"
        case .smartCustom: return "Custom Smart Scan"
        case .cleanClutter: return "Clean Clutter"
        case .browserCleaner: return "Browser Cleaner"
        case .duplicateFinder: return "Duplicate Finder"
        case .largeFiles: return "Large File Finder"
        case .diskAnalyzer: return "Disk Analyzer"
        case .photos: return "Photo Analysis"
        case .appUninstaller: return "App Uninstaller"
        case .startupManager: return "Startup Manager"
        case .trashManager: return "Trash Manager"
        case .bookmarks: return "Bookmarks"
        case .softwareUpdates: return "Software Updates"
        case .cloudCleaner: return "Cloud Cleaner"
        case .automation: return "Automation"
        }
    }
}

enum ScanStatus: String, Sendable, Codable {
    case running
    case completed
    case cancelled
    case failed
    case cleaned
}

// MARK: - Toast

struct Toast: Identifiable {
    let id = UUID()
    let title: String
    var message: String? = nil
    var symbol: String = "checkmark.circle.fill"
    var tint: Color = Palette.mint

    static func success(_ title: String, message: String? = nil) -> Toast {
        Toast(title: title, message: message, symbol: "checkmark.circle.fill", tint: Palette.mint)
    }

    static func info(_ title: String, message: String? = nil) -> Toast {
        Toast(title: title, message: message, symbol: "info.circle.fill", tint: Palette.sky)
    }

    static func warning(_ title: String, message: String? = nil) -> Toast {
        Toast(title: title, message: message, symbol: "exclamationmark.triangle.fill", tint: Palette.amber)
    }

    static func error(_ title: String, message: String? = nil) -> Toast {
        Toast(title: title, message: message, symbol: "xmark.octagon.fill", tint: Palette.coral)
    }
}

// MARK: - Generic state

enum LoadState<Value> {
    case idle
    case loading
    case loaded(Value)
    case failed(String)
}

struct PlaybookError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - Sensitivity

enum Sensitivity: String, CaseIterable, Sendable {
    case balanced
    case conservative
    case aggressive

    var title: String {
        switch self {
        case .conservative: return "Conservative"
        case .balanced: return "Balanced"
        case .aggressive: return "Aggressive"
        }
    }

    var explanation: String {
        switch self {
        case .conservative:
            return "Only items that are recreated automatically. Nothing user-visible is selected."
        case .balanced:
            return "Recommended. Junk and caches are selected; personal data is left for you to choose."
        case .aggressive:
            return "Includes older logs and orphaned caches. You still review every item."
        }
    }
}
