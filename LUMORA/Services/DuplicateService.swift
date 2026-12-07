//
//  DuplicateService.swift
//  LUMORA
//
//  Byte-identical duplicate detection. Files are grouped by size, split with a
//  cheap head/tail fingerprint, then confirmed with a full SHA-256. Names are
//  never used as evidence of equality.
//

import Foundation

struct DuplicateGroup: Identifiable, Sendable {
    let hash: String
    let size: Int64
    var files: [FileEntry]

    var id: String { "\(hash)-\(size)" }
    var wastedBytes: Int64 { max(0, size * Int64(files.count - 1)) }
    var name: String { files.first?.name ?? "Duplicates" }
}

struct DuplicateScanResult: Sendable {
    var groups: [DuplicateGroup]
    var scannedFiles: Int
    var inaccessible: Int
    var truncated: Bool

    var wastedBytes: Int64 { groups.reduce(0) { $0 + $1.wastedBytes } }
    var duplicateFiles: Int { groups.reduce(0) { $0 + max(0, $1.files.count - 1) } }
}

enum DuplicateService {
    static func scan(
        roots: [URL],
        minSize: Int64,
        exclusions: [String],
        maxFiles: Int = 120_000,
        progress: @Sendable (ScanProgress) -> Void
    ) throws -> DuplicateScanResult {
        progress(.phase("Scanning folders"))
        let options = FileScanOptions(
            roots: roots,
            minSize: max(1, minSize),
            skipHidden: true,
            skipPackages: true,
            maxItems: maxFiles,
            exclusions: exclusions,
            includeDirectories: false
        )
        let listing = try FileScanner.scan(options: options, progress: progress)
        progress(ScanProgress(
            phase: "Grouping \(Format.number(listing.files.count)) files by size",
            itemsScanned: listing.files.count,
            fraction: 0.1
        ))

        var bySize: [Int64: [FileEntry]] = [:]
        for file in listing.files {
            bySize[file.size, default: []].append(file)
        }
        let candidates = bySize.filter { $0.value.count > 1 }
        var quickGroups: [String: [FileEntry]] = [:]
        let candidateFiles = candidates.values.reduce(0) { $0 + $1.count }
        var processed = 0

        for (size, files) in candidates {
            try Task.checkCancellation()
            for file in files {
                try Task.checkCancellation()
                processed += 1
                if processed % 25 == 0 {
                    progress(ScanProgress(
                        phase: "Quick fingerprint",
                        itemsScanned: processed,
                        fraction: candidateFiles > 0 ? 0.1 + 0.35 * Double(processed) / Double(candidateFiles) : nil
                    ))
                }
                guard let fingerprint = try? Hashing.quickFingerprint(file: file.url, size: size) else { continue }
                quickGroups[fingerprint, default: []].append(file)
            }
        }

        var groups: [DuplicateGroup] = []
        let fullHashCount = quickGroups.values.filter { $0.count > 1 }.reduce(0) { $0 + $1.count }
        var hashed = 0

        for (fingerprint, files) in quickGroups where files.count > 1 {
            try Task.checkCancellation()
            if files.count <= 8 {
                var confirmed: [String: [FileEntry]] = [:]
                for file in files {
                    try Task.checkCancellation()
                    hashed += 1
                    progress(ScanProgress(
                        phase: "Verifying with SHA-256",
                        itemsScanned: hashed,
                        fraction: fullHashCount > 0 ? 0.45 + 0.55 * Double(hashed) / Double(fullHashCount) : nil
                    ))
                    guard let hash = try? Hashing.sha256(file: file.url) else { continue }
                    confirmed[hash, default: []].append(file)
                }
                for (hash, matching) in confirmed where matching.count > 1 {
                    groups.append(DuplicateGroup(hash: hash, size: size(of: matching), files: matching.sorted(by: pathOrder)))
                }
            } else {
                // A larger identical-prefix cluster still needs a full hash per
                // file; keep the quick fingerprint as a key to avoid re-grouping.
                var confirmed: [String: [FileEntry]] = [:]
                for file in files {
                    try Task.checkCancellation()
                    hashed += 1
                    progress(ScanProgress(
                        phase: "Verifying with SHA-256",
                        itemsScanned: hashed,
                        fraction: fullHashCount > 0 ? 0.45 + 0.55 * Double(hashed) / Double(fullHashCount) : nil
                    ))
                    guard let hash = try? Hashing.sha256(file: file.url) else { continue }
                    confirmed[hash, default: []].append(file)
                }
                for (hash, matching) in confirmed where matching.count > 1 {
                    groups.append(DuplicateGroup(hash: hash, size: size(of: matching), files: matching.sorted(by: pathOrder)))
                }
            }
            _ = fingerprint
        }

        groups.sort { lhs, rhs in
            if lhs.wastedBytes != rhs.wastedBytes { return lhs.wastedBytes > rhs.wastedBytes }
            return lhs.size > rhs.size
        }
        progress(ScanProgress(
            phase: "Finished",
            itemsScanned: listing.files.count,
            bytesFound: groups.reduce(0) { $0 + $1.wastedBytes },
            fraction: 1
        ))
        return DuplicateScanResult(
            groups: groups,
            scannedFiles: listing.files.count,
            inaccessible: listing.inaccessible,
            truncated: listing.limitReached
        )
    }

    private static func size(of files: [FileEntry]) -> Int64 { files.first?.size ?? 0 }

    private static func pathOrder(_ lhs: FileEntry, _ rhs: FileEntry) -> Bool {
        lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
    }
}
