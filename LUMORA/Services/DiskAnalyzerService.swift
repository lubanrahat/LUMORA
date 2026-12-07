//
//  DiskAnalyzerService.swift
//  LUMORA
//
//  Measures one directory level at a time and builds a treemap from actual
//  on-disk sizes. Directories are measured recursively; nothing is estimated.
//

import Foundation
import CoreGraphics

struct DiskChild: Identifiable, Hashable, Sendable {
    let path: String
    let name: String
    let size: Int64
    let isDirectory: Bool
    let fileCount: Int
    let isAggregate: Bool

    var id: String { isAggregate ? "aggregate:\(path)" : path }
    var url: URL { URL(fileURLWithPath: path) }
}

struct DiskLevel: Sendable {
    let path: String
    let totalBytes: Int64
    let children: [DiskChild]
    let inaccessible: Int
    let fileCount: Int

    var name: String { URL(fileURLWithPath: path).lastPathComponent }
    var url: URL { URL(fileURLWithPath: path) }
}

enum DiskAnalyzerService {
    static func analyze(
        directory: URL,
        exclusions: [String],
        maxChildren: Int = 350,
        progress: @Sendable (ScanProgress) -> Void
    ) throws -> DiskLevel {
        let standardized = directory.standardizedFileURL
        let excluded = exclusions.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        let fileManager = FileManager.default
        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: standardized,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                options: []
            )
        } catch {
            return DiskLevel(path: standardized.path, totalBytes: 0, children: [], inaccessible: 1, fileCount: 0)
        }

        var children: [DiskChild] = []
        var inaccessible = 0
        var total: Int64 = 0
        var fileCount = 0

        for (index, url) in entries.enumerated() {
            try Task.checkCancellation()
            let name = url.lastPathComponent
            if name == ".DS_Store" { continue }
            if excluded.contains(where: { url.standardizedFileURL.path == $0 || url.standardizedFileURL.path.hasPrefix($0 + "/") }) { continue }
            progress(ScanProgress(
                phase: "Measuring \(name)",
                itemsScanned: index,
                bytesFound: total,
                currentPath: url.path,
                fraction: entries.isEmpty ? nil : Double(index) / Double(entries.count)
            ))
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]) else {
                inaccessible += 1
                continue
            }
            if values.isSymbolicLink == true { continue }
            let isDirectory = values.isDirectory == true
            let size: Int64
            if isDirectory {
                size = FileScanner.directorySize(at: url, exclusions: excluded)
            } else {
                size = Int64(values.fileSize ?? 0)
            }
            total += size
            if !isDirectory { fileCount += 1 }
            children.append(DiskChild(
                path: url.standardizedFileURL.path,
                name: name,
                size: size,
                isDirectory: isDirectory,
                fileCount: isDirectory ? 0 : 1,
                isAggregate: false
            ))
        }

        children.sort { lhs, rhs in
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        var displayed = children
        if children.count > maxChildren {
            let retained = Array(children.prefix(maxChildren - 1))
            let remainder = children.dropFirst(maxChildren - 1)
            let remainderSize = remainder.reduce(Int64(0)) { $0 + $1.size }
            let remainderCount = remainder.reduce(0) { $0 + $1.fileCount }
            displayed = retained
            if remainderSize > 0 {
                displayed.append(DiskChild(
                    path: standardized.path,
                    name: "Smaller items (\(remainder.count))",
                    size: remainderSize,
                    isDirectory: false,
                    fileCount: remainderCount,
                    isAggregate: true
                ))
            }
        }

        progress(ScanProgress(
            phase: "Finished",
            itemsScanned: children.count,
            bytesFound: total,
            fraction: 1
        ))
        return DiskLevel(
            path: standardized.path,
            totalBytes: total,
            children: displayed,
            inaccessible: inaccessible,
            fileCount: fileCount
        )
    }

    /// Recursive binary split treemap. Items must already be sorted largest
    /// first. The result preserves order and fills the provided rectangle.
    static func layout(sizes: [Double], in rect: CGRect) -> [CGRect] {
        guard !sizes.isEmpty else { return [] }
        if sizes.count == 1 { return [rect] }
        let total = sizes.reduce(0, +)
        guard total > 0 else {
            return sizes.map { _ in CGRect(x: rect.minX, y: rect.minY, width: 0, height: 0) }
        }
        var running = 0.0
        var split = 1
        var best = Double.greatestFiniteMagnitude
        for index in 1..<sizes.count {
            running += sizes[index - 1]
            let difference = abs(total / 2 - running)
            if difference < best {
                best = difference
                split = index
            }
        }
        let first = Array(sizes[..<split])
        let second = Array(sizes[split...])
        let firstSum = first.reduce(0, +)
        let fraction = total > 0 ? firstSum / total : 0.5

        if rect.width >= rect.height {
            let width = rect.width * fraction
            let left = CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height)
            let right = CGRect(x: rect.minX + width, y: rect.minY, width: max(0, rect.width - width), height: rect.height)
            return layout(sizes: first, in: left) + layout(sizes: second, in: right)
        } else {
            let height = rect.height * fraction
            let top = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height)
            let bottom = CGRect(x: rect.minX, y: rect.minY + height, width: rect.width, height: max(0, rect.height - height))
            return layout(sizes: first, in: top) + layout(sizes: second, in: bottom)
        }
    }
}
