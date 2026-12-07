//
//  SmartScanService.swift
//  LUMORA
//
//  One scan that runs the real engines behind the individual modules. Quick
//  covers junk, browser caches, Trash, and startup items. Deep adds duplicate,
//  large-file, and on-device photo analysis. Nothing is deleted here.
//

import Foundation

enum SmartScanPlan: String, CaseIterable, Identifiable, Sendable {
    case quick
    case deep
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quick: return "Quick"
        case .deep: return "Deep"
        case .custom: return "Custom"
        }
    }

    var detail: String {
        switch self {
        case .quick:
            return "Junk files, browser caches, Trash size, and startup items."
        case .deep:
            return "Everything in Quick plus duplicate files, large files, and photo quality analysis."
        case .custom:
            return "Choose exactly which engines run."
        }
    }

    var scanKind: ScanKind {
        switch self {
        case .quick: return .smartQuick
        case .deep: return .smartDeep
        case .custom: return .smartCustom
        }
    }
}

struct SmartScanOptions: Sendable, Equatable {
    var junk = true
    var browser = true
    var trash = true
    var startup = true
    var duplicates = false
    var largeFiles = false
    var photos = false

    static let quick = SmartScanOptions()

    static let deep = SmartScanOptions(
        junk: true,
        browser: true,
        trash: true,
        startup: true,
        duplicates: true,
        largeFiles: true,
        photos: true
    )

    var enabledCount: Int {
        [junk, browser, trash, startup, duplicates, largeFiles, photos].filter { $0 }.count
    }

    static func preset(for plan: SmartScanPlan) -> SmartScanOptions {
        switch plan {
        case .quick: return .quick
        case .deep: return .deep
        case .custom: return .quick
        }
    }
}

struct SmartScanResult: Sendable {
    var plan: SmartScanPlan
    var options: SmartScanOptions
    var junk: JunkScanResult?
    var browser: BrowserScanResult?
    var trash: TrashSnapshot?
    var startup: StartupSnapshot?
    var duplicates: DuplicateScanResult?
    var largeFiles: [FileEntry]?
    var photos: PhotoScanResult?
    var runningBrowsers: Set<BrowserKind>
    var duration: TimeInterval
    var truncated: Bool

    var junkDefaults: [JunkItem] {
        junk?.items.filter(\.defaultSelected) ?? []
    }

    var browserCaches: [BrowserArtifact] {
        (browser?.artifacts ?? []).filter {
            $0.category == .cache && $0.size > 0 && !runningBrowsers.contains($0.browser)
        }
    }

    var cleanableBytes: Int64 {
        junkDefaults.reduce(0) { $0 + $1.size } + browserCaches.reduce(0) { $0 + $1.size }
    }

    var cleanableCount: Int {
        junkDefaults.count + browserCaches.count
    }

    var junkBytes: Int64 { junk?.totalBytes ?? 0 }
    var browserBytes: Int64 { browser?.totalBytes ?? 0 }
    var trashBytes: Int64 { trash?.totalBytes ?? 0 }
    var duplicateBytes: Int64 { duplicates?.wastedBytes ?? 0 }
    var largeFileBytes: Int64 { (largeFiles ?? []).reduce(0) { $0 + $1.size } }
    var photoIssues: Int {
        guard let photos else { return 0 }
        return photos.blurry + photos.dark + photos.lowContrast
    }

    var itemsFound: Int {
        (junk?.items.count ?? 0)
            + (browser?.artifacts.count ?? 0)
            + (trash?.items.count ?? 0)
            + (startup?.items.count ?? 0)
            + (duplicates?.duplicateFiles ?? 0)
            + (largeFiles?.count ?? 0)
            + (photos?.assets.count ?? 0)
    }

    var bytesFound: Int64 {
        junkBytes + browserBytes + trashBytes + duplicateBytes + largeFileBytes
    }
}

enum SmartScanService {
    static func scan(
        plan: SmartScanPlan,
        options: SmartScanOptions,
        sensitivity: Sensitivity,
        exclusions: [String],
        runningBrowsers: Set<BrowserKind>,
        duplicateMinSize: Int64,
        largeFileMinSize: Int64,
        blurThreshold: Double,
        darkThreshold: Double,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) throws -> SmartScanResult {
        let started = Date()
        let totalSteps = max(1, options.enabledCount)
        var stepIndex = 0

        func forward(_ label: String) -> (@Sendable (ScanProgress) -> Void) {
            let base = Double(stepIndex) / Double(totalSteps)
            let span = 1.0 / Double(totalSteps)
            return { inner in
                progress(ScanProgress(
                    phase: "\(label) · \(inner.phase)",
                    itemsScanned: inner.itemsScanned,
                    bytesFound: inner.bytesFound,
                    currentPath: inner.currentPath,
                    fraction: inner.fraction.map { base + span * max(0, min(1, $0)) } ?? base
                ))
            }
        }

        func beginStep(_ label: String) {
            progress(ScanProgress(
                phase: label,
                itemsScanned: 0,
                fraction: Double(stepIndex) / Double(totalSteps)
            ))
        }

        func endStep() {
            stepIndex += 1
        }

        var result = SmartScanResult(
            plan: plan,
            options: options,
            junk: nil,
            browser: nil,
            trash: nil,
            startup: nil,
            duplicates: nil,
            largeFiles: nil,
            photos: nil,
            runningBrowsers: runningBrowsers,
            duration: 0,
            truncated: false
        )

        if options.junk {
            beginStep("Scanning junk files")
            let junk = try JunkScanner.scan(
                sensitivity: sensitivity,
                exclusions: exclusions,
                progress: forward("Junk")
            )
            result.junk = junk
            result.truncated = result.truncated || junk.truncated
            endStep()
        }

        if options.browser {
            beginStep("Scanning browser data")
            let browser = try BrowserService.scan(
                running: runningBrowsers,
                progress: forward("Browser")
            )
            result.browser = browser
            endStep()
        }

        if options.trash {
            beginStep("Measuring the Trash")
            let trash = try TrashService.snapshot(progress: forward("Trash"))
            result.trash = trash
            endStep()
        }

        if options.startup {
            beginStep("Reading startup items")
            let startup = try StartupService.scan(progress: forward("Startup"))
            result.startup = startup
            endStep()
        }

        let userRoots = userFolders(["Desktop", "Documents", "Downloads", "Movies", "Pictures", "Music"])

        if options.duplicates, !userRoots.isEmpty {
            beginStep("Finding duplicate files")
            let duplicates = try DuplicateService.scan(
                roots: userRoots,
                minSize: duplicateMinSize,
                exclusions: exclusions,
                progress: forward("Duplicates")
            )
            result.duplicates = duplicates
            result.truncated = result.truncated || duplicates.truncated
            endStep()
        }

        if options.largeFiles, !userRoots.isEmpty {
            beginStep("Finding large files")
            let listing = try FileScanner.scan(
                options: FileScanOptions(
                    roots: userRoots,
                    minSize: max(1, largeFileMinSize),
                    skipHidden: true,
                    skipPackages: true,
                    maxItems: 150_000,
                    exclusions: exclusions,
                    includeDirectories: false
                ),
                progress: forward("Large files")
            )
            result.largeFiles = Array(listing.files.sorted { $0.size > $1.size }.prefix(100))
            result.truncated = result.truncated || listing.limitReached
            endStep()
        }

        if options.photos {
            let photoRoots = userFolders(["Pictures", "Desktop", "Downloads", "Documents"])
            if !photoRoots.isEmpty {
                beginStep("Analyzing photos on-device")
                let photos = try PhotoScanner.scan(
                    roots: photoRoots,
                    exclusions: exclusions,
                    blurThreshold: blurThreshold,
                    darkThreshold: darkThreshold,
                    progress: forward("Photos")
                )
                result.photos = photos
                result.truncated = result.truncated || photos.truncated
                endStep()
            }
        }

        result.duration = Date().timeIntervalSince(started)
        progress(ScanProgress(phase: "Smart Scan complete", itemsScanned: result.itemsFound, bytesFound: result.bytesFound, fraction: 1))
        return result
    }

    static func userFolders(_ names: [String]) -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return names
            .map { home.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}
