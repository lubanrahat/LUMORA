//
//  PhotoScanner.swift
//  LUMORA
//
//  On-device photo analysis using ImageIO, Core Graphics, and Vision. Images
//  are decoded to small thumbnails only; nothing is uploaded or copied.
//

import Foundation
import CoreGraphics
import ImageIO
import Vision
import UniformTypeIdentifiers

enum PhotoIssue: String, CaseIterable, Identifiable, Sendable {
    case blurry
    case dark
    case lowContrast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blurry: return "Soft focus"
        case .dark: return "Dark"
        case .lowContrast: return "Low contrast"
        }
    }

    var icon: String {
        switch self {
        case .blurry: return "camera.filters"
        case .dark: return "moon"
        case .lowContrast: return "circle.lefthalf.filled"
        }
    }
}

struct PhotoAsset: Identifiable, Hashable, Sendable {
    let path: String
    let size: Int64
    let modified: Date?
    let pixelWidth: Int
    let pixelHeight: Int
    let meanLuminance: Double
    let sharpness: Double
    let contrast: Double
    let issues: Set<PhotoIssue>

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
    var resolution: String { "\(pixelWidth) × \(pixelHeight)" }
}

struct PhotoDuplicateGroup: Identifiable, Sendable {
    let id: String
    let assets: [PhotoAsset]
    let maxDistance: Double

    var wastedBytes: Int64 { max(0, assets.dropFirst().reduce(Int64(0)) { $0 + $1.size }) }
}

struct PhotoScanResult: Sendable {
    var assets: [PhotoAsset]
    var duplicateGroups: [PhotoDuplicateGroup]
    var scanned: Int
    var truncated: Bool
    var inaccessible: Int

    var blurry: Int { assets.filter { $0.issues.contains(.blurry) }.count }
    var dark: Int { assets.filter { $0.issues.contains(.dark) }.count }
    var lowContrast: Int { assets.filter { $0.issues.contains(.lowContrast) }.count }
}

enum PhotoScanner {
    static let maxAnalyzed = 2_500

    static func scan(
        roots: [URL],
        exclusions: [String],
        blurThreshold: Double,
        darkThreshold: Double,
        progress: @Sendable (ScanProgress) -> Void
    ) throws -> PhotoScanResult {
        progress(.phase("Finding images"))
        let listing = try FileScanner.scan(
            options: FileScanOptions(
                roots: roots,
                minSize: 0,
                skipHidden: true,
                skipPackages: true,
                maxItems: 40_000,
                exclusions: exclusions,
                includeDirectories: false
            ),
            progress: progress
        )

        let images = listing.files.filter { file in
            let ext = file.url.pathExtension.lowercased()
            let known = ["jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "bmp", "gif", "webp", "raw", "cr2", "nef", "arw", "dng"]
            if known.contains(ext) { return true }
            guard let raw = file.contentType, let type = UTType(raw) else { return false }
            return type.conforms(to: .image)
        }
        let selected = Array(images.prefix(maxAnalyzed))
        progress(ScanProgress(
            phase: "Analyzing \(Format.number(selected.count)) photos",
            itemsScanned: selected.count,
            fraction: 0
        ))

        struct Temp {
            let asset: PhotoAsset
            let print: VNFeaturePrintObservation?
        }

        var temps: [Temp] = []
        temps.reserveCapacity(selected.count)
        var inaccessible = 0

        for (index, file) in selected.enumerated() {
            try Task.checkCancellation()
            if index % 4 == 0 {
                progress(ScanProgress(
                    phase: "Analyzing photos",
                    itemsScanned: index,
                    currentPath: file.path,
                    fraction: selected.isEmpty ? nil : Double(index) / Double(selected.count)
                ))
            }
            guard let source = CGImageSourceCreateWithURL(file.url as CFURL, nil) else {
                inaccessible += 1
                continue
            }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
            let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 256,
                kCGImageSourceShouldCacheImmediately: false
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                inaccessible += 1
                continue
            }
            let metrics = imageMetrics(thumbnail)
            var issues: Set<PhotoIssue> = []
            if metrics.sharpness * 100 < blurThreshold { issues.insert(.blurry) }
            if metrics.mean < darkThreshold { issues.insert(.dark) }
            if metrics.contrast < 0.075 { issues.insert(.lowContrast) }

            let featurePrint = performFeaturePrint(on: thumbnail)
            let asset = PhotoAsset(
                path: file.path,
                size: file.size,
                modified: file.modified,
                pixelWidth: width,
                pixelHeight: height,
                meanLuminance: metrics.mean,
                sharpness: metrics.sharpness,
                contrast: metrics.contrast,
                issues: issues
            )
            temps.append(Temp(asset: asset, print: featurePrint))
        }

        // Near-duplicate grouping by Vision feature-print distance.
        var clusters: [[Temp]] = []
        var distances: [Double] = []
        for item in temps {
            guard let print = item.print else {
                continue
            }
            var bestIndex: Int?
            var bestDistance = Double.greatestFiniteMagnitude
            for (index, cluster) in clusters.enumerated() {
                guard let representative = cluster.first?.print else { continue }
                var distance = Float(0)
                do {
                    try representative.computeDistance(&distance, to: print)
                } catch {
                    continue
                }
                if Double(distance) < bestDistance {
                    bestDistance = Double(distance)
                    bestIndex = index
                }
            }
            if let bestIndex, bestDistance < 0.32 {
                clusters[bestIndex].append(item)
                distances[bestIndex] = max(distances[bestIndex], bestDistance)
            } else {
                clusters.append([item])
                distances.append(0)
            }
        }

        var groups: [PhotoDuplicateGroup] = []
        for (index, cluster) in clusters.enumerated() where cluster.count > 1 {
            let assets = cluster.map(\.asset).sorted { lhs, rhs in
                if lhs.pixelWidth * lhs.pixelHeight != rhs.pixelWidth * rhs.pixelHeight {
                    return lhs.pixelWidth * lhs.pixelHeight > rhs.pixelWidth * rhs.pixelHeight
                }
                return lhs.size > rhs.size
            }
            groups.append(PhotoDuplicateGroup(
                id: "photo-\(index)-\(assets.first?.path ?? UUID().uuidString)",
                assets: assets,
                maxDistance: distances[index]
            ))
        }
        groups.sort { $0.wastedBytes > $1.wastedBytes }

        progress(ScanProgress(
            phase: "Finished",
            itemsScanned: temps.count,
            bytesFound: groups.reduce(0) { $0 + $1.wastedBytes },
            fraction: 1
        ))
        return PhotoScanResult(
            assets: temps.map(\.asset),
            duplicateGroups: groups,
            scanned: temps.count,
            truncated: images.count > maxAnalyzed || listing.limitReached,
            inaccessible: inaccessible + listing.inaccessible
        )
    }

    private static func imageMetrics(_ image: CGImage) -> (mean: Double, sharpness: Double, contrast: Double) {
        let width = 64
        let height = 64
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn: Bool = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return (0.5, 0.5, 0.2) }

        var sum = 0.0
        for value in pixels { sum += Double(value) }
        let mean = sum / Double(pixels.count) / 255.0

        var variance = 0.0
        for value in pixels {
            let delta = Double(value) / 255.0 - mean
            variance += delta * delta
        }
        let contrast = (variance / Double(pixels.count)).squareRoot()

        var laplacianSum = 0.0
        var laplacianSquares = 0.0
        var count = 0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let center = Double(pixels[y * width + x])
                let up = Double(pixels[(y - 1) * width + x])
                let down = Double(pixels[(y + 1) * width + x])
                let left = Double(pixels[y * width + x - 1])
                let right = Double(pixels[y * width + x + 1])
                let value = 4 * center - up - down - left - right
                laplacianSum += value
                laplacianSquares += value * value
                count += 1
            }
        }
        let meanLap = count > 0 ? laplacianSum / Double(count) : 0
        let lapVariance = count > 0 ? laplacianSquares / Double(count) - meanLap * meanLap : 0
        let sharpness = min(1, max(0, lapVariance / 1_800.0))
        return (mean, sharpness, contrast)
    }

    private static func performFeaturePrint(on image: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
            return request.results?.first as? VNFeaturePrintObservation
        } catch {
            return nil
        }
    }
}
