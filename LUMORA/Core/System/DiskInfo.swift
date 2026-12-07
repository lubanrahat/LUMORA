//
//  DiskInfo.swift
//  LUMORA
//
//  Volume capacity and media properties from URL resource values. Values are
//  the same ones Finder reports; nothing is estimated.
//

import Foundation

struct VolumeSnapshot: Identifiable, Sendable, Hashable {
    let path: String
    let name: String
    let totalBytes: Int64
    let availableBytes: Int64
    let importantAvailableBytes: Int64
    let isInternal: Bool
    let isLocal: Bool
    let isRemovable: Bool
    let isEjectable: Bool
    let format: String

    var id: String { path }
    var usedBytes: Int64 { max(0, totalBytes - availableBytes) }
    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }
    var url: URL { URL(fileURLWithPath: path) }
}

enum DiskInfo {
    static func mainVolume() -> VolumeSnapshot {
        volume(for: FileManager.default.homeDirectoryForCurrentUser)
            ?? volume(for: URL(fileURLWithPath: "/"))
            ?? VolumeSnapshot(
                path: "/",
                name: "Macintosh HD",
                totalBytes: 0,
                availableBytes: 0,
                importantAvailableBytes: 0,
                isInternal: true,
                isLocal: true,
                isRemovable: false,
                isEjectable: false,
                format: "Unknown"
            )
    }

    static func volume(for url: URL) -> VolumeSnapshot? {
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeNameKey,
            .volumeIsInternalKey,
            .volumeIsLocalKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeLocalizedFormatDescriptionKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        let total = Int64(values.volumeTotalCapacity ?? 0)
        guard total > 0 else { return nil }
        let available = Int64(values.volumeAvailableCapacity ?? 0)
        let important = values.volumeAvailableCapacityForImportantUsage ?? available
        return VolumeSnapshot(
            path: url.standardizedFileURL.path,
            name: values.volumeName ?? "Macintosh HD",
            totalBytes: total,
            availableBytes: available,
            importantAvailableBytes: important,
            isInternal: values.volumeIsInternal ?? true,
            isLocal: values.volumeIsLocal ?? true,
            isRemovable: values.volumeIsRemovable ?? false,
            isEjectable: values.volumeIsEjectable ?? false,
            format: values.volumeLocalizedFormatDescription ?? "APFS"
        )
    }

    static func mountedVolumes() -> [VolumeSnapshot] {
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil,
            options: [.skipHiddenVolumes]
        ) ?? []
        var seen = Set<String>()
        var result: [VolumeSnapshot] = []
        for url in urls {
            guard let volume = volume(for: url) else { continue }
            let key = volume.path
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(volume)
        }
        return result.sorted { lhs, rhs in
            if lhs.isInternal != rhs.isInternal { return lhs.isInternal }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}
