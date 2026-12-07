//
//  CloudCleanerService.swift
//  LUMORA
//
//  Read-only analysis of synced cloud folders. LUMORA measures logical size and
//  actual local disk usage so people can decide what to keep available offline.
//  It never deletes or uploads anything in these locations.
//

import Foundation

struct CloudItem: Identifiable, Sendable {
    let path: String
    let name: String
    let logicalBytes: Int64
    let localBytes: Int64
    let isDirectory: Bool
    let fileCount: Int
    let isUbiquitous: Bool
    let downloadStatus: String?

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var isOnlineOnly: Bool {
        isUbiquitous && localBytes < max(1, logicalBytes / 20)
    }
}

struct CloudProvider: Identifiable, Sendable {
    let id: String
    let name: String
    let rootPath: String
    let items: [CloudItem]
    let accessible: Bool
    let truncated: Bool

    var url: URL { URL(fileURLWithPath: rootPath) }
    var logicalBytes: Int64 { items.reduce(0) { $0 + $1.logicalBytes } }
    var localBytes: Int64 { items.reduce(0) { $0 + $1.localBytes } }
    var onlineOnlyBytes: Int64 {
        items.filter(\.isOnlineOnly).reduce(0) { $0 + $1.logicalBytes }
    }
}

struct CloudScanResult: Sendable {
    var providers: [CloudProvider]
    var scannedFiles: Int
    var inaccessible: Int
    var truncated: Bool

    var logicalBytes: Int64 { providers.reduce(0) { $0 + $1.logicalBytes } }
    var localBytes: Int64 { providers.reduce(0) { $0 + $1.localBytes } }
}

enum CloudCleanerService {
    struct Root {
        let id: String
        let name: String
        let url: URL
    }

    static func discoverRoots() -> [Root] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fileManager = FileManager.default
        var roots: [Root] = []
        var seen = Set<String>()

        func add(_ id: String, _ name: String, _ url: URL) {
            let standardized = url.standardizedFileURL
            guard fileManager.fileExists(atPath: standardized.path) else { return }
            guard !seen.contains(standardized.path) else { return }
            seen.insert(standardized.path)
            roots.append(Root(id: id, name: name, url: standardized))
        }

        add(
            "icloud",
            "iCloud Drive",
            home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        )

        let cloudStorage = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
        if let providers = try? fileManager.contentsOfDirectory(
            at: cloudStorage,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            for provider in providers {
                guard (try? provider.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let id = provider.lastPathComponent.lowercased()
                add("cloudstorage-\(id)", provider.lastPathComponent, provider)
            }
        }

        for folder in ["Dropbox", "Google Drive", "OneDrive"] {
            add("home-\(folder.lowercased())", folder, home.appendingPathComponent(folder, isDirectory: true))
        }
        return roots
    }

    static func scan(
        roots: [Root],
        maxItemsPerProvider: Int = 120,
        maxFilesPerItem: Int = 60_000,
        progress: @Sendable (ScanProgress) -> Void
    ) throws -> CloudScanResult {
        let fileManager = FileManager.default
        var providers: [CloudProvider] = []
        var scannedFiles = 0
        var inaccessible = 0
        var anyTruncated = false

        for (rootIndex, root) in roots.enumerated() {
            try Task.checkCancellation()
            progress(ScanProgress(
                phase: "Measuring \(root.name)",
                itemsScanned: rootIndex,
                currentPath: root.url.path,
                fraction: roots.isEmpty ? nil : Double(rootIndex) / Double(roots.count)
            ))
            let children: [URL]
            do {
                children = try fileManager.contentsOfDirectory(
                    at: root.url,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                )
            } catch {
                providers.append(CloudProvider(
                    id: root.id,
                    name: root.name,
                    rootPath: root.url.path,
                    items: [],
                    accessible: false,
                    truncated: false
                ))
                inaccessible += 1
                continue
            }

            var items: [CloudItem] = []
            var truncated = false
            for (index, child) in children.enumerated() {
                try Task.checkCancellation()
                if items.count >= maxItemsPerProvider {
                    truncated = true
                    break
                }
                progress(ScanProgress(
                    phase: "Measuring \(root.name)",
                    itemsScanned: scannedFiles,
                    currentPath: child.path,
                    fraction: roots.isEmpty ? nil : (Double(rootIndex) + (children.isEmpty ? 0 : Double(index) / Double(children.count))) / Double(roots.count)
                ))
                guard let measurement = measure(
                    url: child,
                    maxFiles: maxFilesPerItem,
                    fileManager: fileManager
                ) else {
                    inaccessible += 1
                    continue
                }
                scannedFiles += measurement.fileCount
                if measurement.truncated { truncated = true }
                let values = try? child.resourceValues(forKeys: [
                    .isUbiquitousItemKey,
                    .ubiquitousItemDownloadingStatusKey
                ])
                items.append(CloudItem(
                    path: child.standardizedFileURL.path,
                    name: child.lastPathComponent,
                    logicalBytes: measurement.logicalBytes,
                    localBytes: measurement.localBytes,
                    isDirectory: measurement.isDirectory,
                    fileCount: measurement.fileCount,
                    isUbiquitous: values?.isUbiquitousItem ?? false,
                    downloadStatus: downloadStatus(values?.ubiquitousItemDownloadingStatus)
                ))
            }
            items.sort { lhs, rhs in
                if lhs.logicalBytes != rhs.logicalBytes { return lhs.logicalBytes > rhs.logicalBytes }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            if truncated { anyTruncated = true }
            providers.append(CloudProvider(
                id: root.id,
                name: root.name,
                rootPath: root.url.path,
                items: items,
                accessible: true,
                truncated: truncated
            ))
        }

        progress(ScanProgress(phase: "Finished", itemsScanned: scannedFiles, fraction: 1))
        return CloudScanResult(
            providers: providers,
            scannedFiles: scannedFiles,
            inaccessible: inaccessible,
            truncated: anyTruncated
        )
    }

    private struct Measurement {
        var logicalBytes: Int64
        var localBytes: Int64
        var fileCount: Int
        var isDirectory: Bool
        var truncated: Bool
    }

    private static func measure(url: URL, maxFiles: Int, fileManager: FileManager) -> Measurement? {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .totalFileSizeKey,
            .fileAllocatedSizeKey,
            .totalFileAllocatedSizeKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        if values.isSymbolicLink == true { return nil }
        let isDirectory = values.isDirectory ?? false
        if !isDirectory {
            let logical = Int64(values.totalFileSize ?? values.fileSize ?? 0)
            let local = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
            return Measurement(
                logicalBytes: max(0, logical),
                localBytes: max(0, local),
                fileCount: 1,
                isDirectory: false,
                truncated: false
            )
        }

        var logical: Int64 = 0
        var local: Int64 = 0
        var count = 0
        var truncated = false
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else { return nil }
        for case let child as URL in enumerator {
            if count >= maxFiles {
                truncated = true
                break
            }
            guard let childValues = try? child.resourceValues(forKeys: keys) else { continue }
            if childValues.isDirectory == true { continue }
            if childValues.isSymbolicLink == true { continue }
            logical += Int64(childValues.totalFileSize ?? childValues.fileSize ?? 0)
            local += Int64(childValues.totalFileAllocatedSize ?? childValues.fileAllocatedSize ?? childValues.fileSize ?? 0)
            count += 1
        }
        return Measurement(
            logicalBytes: logical,
            localBytes: local,
            fileCount: count,
            isDirectory: true,
            truncated: truncated
        )
    }

    private static func downloadStatus(_ status: URLUbiquitousItemDownloadingStatus?) -> String? {
        guard let status else { return nil }
        if status == .current { return "Downloaded" }
        if status == .downloaded { return "Downloaded" }
        if status == .notDownloaded { return "In the cloud" }
        return nil
    }
}
