//
//  CleanupEngine.swift
//  LUMORA
//
//  The only code path allowed to remove files. Every candidate is re-validated
//  immediately before deletion. Reversible Trash removal is the default.
//

import Foundation
import os

enum CleanupEngine {
    static func trash(
        _ urls: [URL],
        allowedRoots: [URL],
        allowPersonalData: Bool = false,
        progress: @Sendable (Int, Int) -> Void = { _, _ in }
    ) -> CleanupReport {
        perform(
            urls,
            allowedRoots: allowedRoots,
            allowPersonalData: allowPersonalData,
            mode: .trash,
            progress: progress
        )
    }

    static func deletePermanently(
        _ urls: [URL],
        allowedRoots: [URL],
        allowPersonalData: Bool = false,
        progress: @Sendable (Int, Int) -> Void = { _, _ in }
    ) -> CleanupReport {
        perform(
            urls,
            allowedRoots: allowedRoots,
            allowPersonalData: allowPersonalData,
            mode: .permanent,
            progress: progress
        )
    }

    private static func perform(
        _ urls: [URL],
        allowedRoots: [URL],
        allowPersonalData: Bool,
        mode: CleanupMode,
        progress: @Sendable (Int, Int) -> Void
    ) -> CleanupReport {
        let started = Date()
        let fileManager = FileManager.default
        let candidates = coalesce(urls)
        var failures: [CleanupFailure] = []
        var removed = 0
        var freed: Int64 = 0

        for (index, url) in candidates.enumerated() {
            progress(index, candidates.count)
            do {
                try PathSafety.validateForDeletion(
                    url,
                    allowedRoots: allowedRoots,
                    allowPersonalData: allowPersonalData
                )
            } catch {
                failures.append(CleanupFailure(path: url.path, message: error.localizedDescription))
                continue
            }

            let size = FileScanner.size(of: url)
            do {
                switch mode {
                case .trash:
                    var resulting: NSURL?
                    try fileManager.trashItem(at: url, resultingItemURL: &resulting)
                case .permanent:
                    try fileManager.removeItem(at: url)
                }
                removed += 1
                freed += size
                AppLog.cleanup.info("Removed item (\(mode.rawValue, privacy: .public)) of \(size, privacy: .public) bytes")
            } catch {
                failures.append(CleanupFailure(path: url.path, message: error.localizedDescription))
                AppLog.cleanup.error("Removal failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        progress(candidates.count, candidates.count)
        return CleanupReport(
            mode: mode,
            removedItems: removed,
            freedBytes: freed,
            failures: failures,
            startedAt: started,
            finishedAt: Date()
        )
    }

    /// Removes children when a parent is also selected, avoiding double work and
    /// "no such file" noise.
    private static func coalesce(_ urls: [URL]) -> [URL] {
        let standardized = urls.map { $0.standardizedFileURL }.sorted { $0.path.count < $1.path.count }
        var result: [URL] = []
        for url in standardized {
            if result.contains(where: { PathSafety.isDescendant(url.path, of: $0.path) }) { continue }
            result.append(url)
        }
        return result
    }
}
