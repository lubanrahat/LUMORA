//
//  FileScan.swift
//  LUMORA
//
//  Efficient recursive enumeration shared by Large Files, Duplicate Finder,
//  Disk Analyzer, and Smart Scan. Runs synchronously on a background task and
//  cooperatively checks cancellation.
//

import Foundation
import UniformTypeIdentifiers

struct FileScanOptions: Sendable {
    var roots: [URL]
    var minSize: Int64 = 0
    var skipHidden = true
    var skipPackages = true
    var maxItems = 250_000
    var exclusions: [String] = []
    var includeDirectories = false

    init(
        roots: [URL],
        minSize: Int64 = 0,
        skipHidden: Bool = true,
        skipPackages: Bool = true,
        maxItems: Int = 250_000,
        exclusions: [String] = [],
        includeDirectories: Bool = false
    ) {
        self.roots = roots
        self.minSize = minSize
        self.skipHidden = skipHidden
        self.skipPackages = skipPackages
        self.maxItems = maxItems
        self.exclusions = exclusions
        self.includeDirectories = includeDirectories
    }
}

struct FileScanResult: Sendable {
    var files: [FileEntry]
    var inaccessible: Int
    var limitReached: Bool
}

enum FileScanner {
    static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey,
        .isRegularFileKey,
        .isSymbolicLinkKey,
        .isPackageKey,
        .fileSizeKey,
        .totalFileAllocatedSizeKey,
        .contentModificationDateKey,
        .contentTypeKey
    ]

    static func scan(
        options: FileScanOptions,
        progress: @Sendable (ScanProgress) -> Void
    ) throws -> FileScanResult {
        let fileManager = FileManager.default
        var collected: [FileEntry] = []
        var scanned = 0
        var inaccessible = 0
        var limitReached = false
        var bytes: Int64 = 0
        let excluded = options.exclusions.map { URL(fileURLWithPath: $0).standardizedFileURL.path }

        var enumerationOptions: FileManager.DirectoryEnumerationOptions = []
        if options.skipHidden { enumerationOptions.insert(.skipsHiddenFiles) }
        if options.skipPackages { enumerationOptions.insert(.skipsPackageDescendants) }

        for root in options.roots {
            let standardizedRoot = root.standardizedFileURL
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: standardizedRoot.path, isDirectory: &isDirectory) else {
                inaccessible += 1
                continue
            }

            if !isDirectory.boolValue {
                if let entry = makeEntry(for: standardizedRoot, minSize: options.minSize) {
                    collected.append(entry)
                    bytes += entry.size
                }
                continue
            }

            let errorHandler: (URL, Error) -> Bool = { _, _ in
                inaccessible += 1
                return true
            }

            guard let enumerator = fileManager.enumerator(
                at: standardizedRoot,
                includingPropertiesForKeys: resourceKeys,
                options: enumerationOptions,
                errorHandler: errorHandler
            ) else {
                inaccessible += 1
                continue
            }

            for case let url as URL in enumerator {
                try Task.checkCancellation()
                scanned += 1

                if scanned % 200 == 0 {
                    progress(ScanProgress(
                        phase: "Scanning files",
                        itemsScanned: scanned,
                        bytesFound: bytes,
                        currentPath: url.path
                    ))
                }

                let standardized = url.standardizedFileURL
                if excluded.contains(where: { standardized.path == $0 || standardized.path.hasPrefix($0 + "/") }) {
                    if (try? standardized.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                        enumerator.skipDescendants()
                    }
                    continue
                }

                guard let values = try? standardized.resourceValues(forKeys: Set(resourceKeys)) else {
                    inaccessible += 1
                    continue
                }
                if values.isSymbolicLink == true { continue }
                if values.isDirectory == true {
                    if options.includeDirectories {
                        // Directory sizes are computed separately where needed; a raw
                        // directory entry here would double-count descendants.
                    }
                    continue
                }
                guard values.isRegularFile == true else { continue }
                let size = Int64(values.fileSize ?? 0)
                if size < options.minSize { continue }

                let type = values.contentType
                collected.append(FileEntry(
                    path: standardized.path,
                    size: size,
                    modified: values.contentModificationDate,
                    isDirectory: false,
                    kind: type?.localizedDescription ?? "File",
                    contentType: type?.identifier
                ))
                bytes += size

                if collected.count >= options.maxItems {
                    limitReached = true
                    break
                }
            }
            if limitReached { break }
        }

        progress(ScanProgress(
            phase: "Finished",
            itemsScanned: scanned,
            bytesFound: bytes,
            currentPath: nil,
            fraction: 1
        ))

        return FileScanResult(files: collected, inaccessible: inaccessible, limitReached: limitReached)
    }

    static func directorySize(
        at url: URL,
        exclusions: [String] = [],
        cancel: () -> Bool = { false }
    ) -> Int64 {
        let standardized = url.standardizedFileURL
        let resourceKeys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: standardized,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else { return 0 }

        var total: Int64 = 0
        var count = 0
        for case let child as URL in enumerator {
            count += 1
            if count % 500 == 0, cancel() { break }
            guard let values = try? child.resourceValues(forKeys: Set(resourceKeys)) else { continue }
            if values.isSymbolicLink == true { continue }
            if values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    static func size(of url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey, .isSymbolicLinkKey])
        if values?.isDirectory == true {
            return directorySize(at: url)
        }
        return Int64(values?.fileSize ?? 0)
    }

    private static func makeEntry(for url: URL, minSize: Int64) -> FileEntry? {
        guard let values = try? url.resourceValues(forKeys: Set(resourceKeys)) else { return nil }
        if values.isSymbolicLink == true { return nil }
        guard values.isRegularFile == true else { return nil }
        let size = Int64(values.fileSize ?? 0)
        guard size >= minSize else { return nil }
        return FileEntry(
            path: url.standardizedFileURL.path,
            size: size,
            modified: values.contentModificationDate,
            isDirectory: false,
            kind: values.contentType?.localizedDescription ?? "File",
            contentType: values.contentType?.identifier
        )
    }
}
