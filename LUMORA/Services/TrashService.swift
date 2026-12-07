//
//  TrashService.swift
//  LUMORA
//
//  Reads the user's Trash and permanently removes selected contents after an
//  explicit confirmation. Put Back stays with Finder because macOS does not
//  expose a supported restore API.
//

import Foundation
import AppKit

struct TrashItem: Identifiable, Hashable, Sendable {
    let path: String
    let size: Int64
    let modified: Date?
    let isDirectory: Bool

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
}

struct TrashSnapshot: Sendable {
    var items: [TrashItem]
    var totalBytes: Int64
    var inaccessible: Int

    static let empty = TrashSnapshot(items: [], totalBytes: 0, inaccessible: 0)
}

enum TrashService {
    static var trashURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    }

    static func snapshot(progress: @Sendable (ScanProgress) -> Void) throws -> TrashSnapshot {
        let fileManager = FileManager.default
        let trash = trashURL
        guard fileManager.fileExists(atPath: trash.path) else { return .empty }
        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: trash,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey],
                options: []
            )
        } catch {
            return TrashSnapshot(items: [], totalBytes: 0, inaccessible: 1)
        }

        var items: [TrashItem] = []
        var inaccessible = 0
        for (index, url) in entries.enumerated() {
            try Task.checkCancellation()
            let name = url.lastPathComponent
            if name == ".DS_Store" || name == ".localized" || name.hasPrefix(".") { continue }
            progress(ScanProgress(
                phase: "Reading Trash",
                itemsScanned: index,
                currentPath: url.path,
                fraction: entries.isEmpty ? nil : Double(index) / Double(entries.count)
            ))
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]) else {
                inaccessible += 1
                continue
            }
            if values.isSymbolicLink == true { continue }
            let isDirectory = values.isDirectory == true
            let size = isDirectory ? FileScanner.directorySize(at: url) : Int64(values.fileSize ?? 0)
            items.append(TrashItem(
                path: url.standardizedFileURL.path,
                size: size,
                modified: values.contentModificationDate,
                isDirectory: isDirectory
            ))
        }
        items.sort { $0.size > $1.size }
        progress(ScanProgress(
            phase: "Finished",
            itemsScanned: items.count,
            bytesFound: items.reduce(0) { $0 + $1.size },
            fraction: 1
        ))
        return TrashSnapshot(items: items, totalBytes: items.reduce(0) { $0 + $1.size }, inaccessible: inaccessible)
    }

    static func removePermanently(_ items: [TrashItem]) -> CleanupReport {
        CleanupEngine.deletePermanently(
            items.map(\.url),
            allowedRoots: [trashURL],
            allowPersonalData: true
        )
    }
}

enum TrashConfirmation: Identifiable {
    case everything(Int, Int64)
    case selection(Int, Int64)

    var id: String {
        switch self {
        case .everything: return "everything"
        case .selection: return "selection"
        }
    }

    var title: String {
        switch self {
        case .everything(let count, _): return "Permanently erase all \(count) Trash item\(count == 1 ? "" : "s")?"
        case .selection(let count, _): return "Permanently erase \(count) selected item\(count == 1 ? "" : "s")?"
        }
    }

    var bytes: Int64 {
        switch self {
        case .everything(_, let bytes), .selection(_, let bytes): return bytes
        }
    }
}
