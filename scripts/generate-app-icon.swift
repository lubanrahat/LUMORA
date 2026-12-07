//
//  generate-app-icon.swift
//  LUMORA
//
//  Generates the macOS app icon at every size required by the asset catalog.
//  This is a documented placeholder identity: a deep indigo-to-violet field,
//  a luminous "L" monogram, and champagne sparkles. Replace it with final brand
//  artwork when available and keep the same filenames in AppIcon.appiconset.
//
//  Usage:
//    xcrun swift scripts/generate-app-icon.swift LUMORA/Assets.xcassets/AppIcon.appiconset
//

import AppKit
import CoreGraphics

func sparklePath(center: CGPoint, outer: CGFloat, inner: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let points = 4
    for index in 0..<(points * 2) {
        let angle = -CGFloat.pi / 2 + CGFloat(index) * .pi / CGFloat(points)
        let radius = index.isMultiple(of: 2) ? outer : inner
        let point = CGPoint(
            x: center.x + cos(angle) * radius,
            y: center.y + sin(angle) * radius
        )
        if index == 0 {
            path.move(to: point)
        } else {
            path.addLine(to: point)
        }
    }
    path.closeSubpath()
    return path
}

func drawSparkle(in context: CGContext, center: CGPoint, outer: CGFloat, inner: CGFloat, color: NSColor) {
    context.saveGState()
    context.setFillColor(color.cgColor)
    context.addPath(sparklePath(center: center, outer: outer, inner: inner))
    context.fillPath()
    context.restoreGState()
}

func renderIcon(size: CGFloat) -> Data {
    let pixels = Int(size)
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Could not create bitmap context")
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let context = graphics.cgContext
    context.setShouldAntialias(true)
    context.interpolationQuality = .high

    let inset = size * (100.0 / 1024.0)
    let body = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let corner = body.width * 0.225
    let bodyPath = CGPath(roundedRect: body, cornerWidth: corner, cornerHeight: corner, transform: nil)

    context.saveGState()
    context.addPath(bodyPath)
    context.clip()

    let colors = [
        NSColor(red: 0.075, green: 0.090, blue: 0.200, alpha: 1).cgColor,
        NSColor(red: 0.320, green: 0.235, blue: 0.760, alpha: 1).cgColor
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: body.minX, y: body.maxY),
            end: CGPoint(x: body.maxX, y: body.minY),
            options: []
        )
    }

    // Warm aurora glow in the upper-right.
    let aurora = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            NSColor(red: 1.0, green: 0.80, blue: 0.48, alpha: 0.34).cgColor,
            NSColor(red: 1.0, green: 0.80, blue: 0.48, alpha: 0.0).cgColor
        ] as CFArray,
        locations: [0, 1]
    )
    if let aurora {
        context.drawRadialGradient(
            aurora,
            startCenter: CGPoint(x: body.maxX - body.width * 0.18, y: body.maxY - body.height * 0.18),
            startRadius: 0,
            endCenter: CGPoint(x: body.maxX - body.width * 0.18, y: body.maxY - body.height * 0.18),
            endRadius: body.width * 0.60,
            options: []
        )
    }

    let shade = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            NSColor.black.withAlphaComponent(0.0).cgColor,
            NSColor.black.withAlphaComponent(0.22).cgColor
        ] as CFArray,
        locations: [0, 1]
    )
    if let shade {
        context.drawRadialGradient(
            shade,
            startCenter: CGPoint(x: body.minX + body.width * 0.18, y: body.minY + body.height * 0.18),
            startRadius: 0,
            endCenter: CGPoint(x: body.minX + body.width * 0.18, y: body.minY + body.height * 0.18),
            endRadius: body.width * 0.95,
            options: []
        )
    }
    context.restoreGState()

    context.saveGState()
    context.addPath(bodyPath)
    context.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
    context.setLineWidth(max(1, size * 0.0022))
    context.strokePath()
    context.restoreGState()

    // Luminous "L" monogram.
    let barWidth = size * 0.090
    let barRadius = barWidth / 2
    let bottom = size * 0.305
    let top = size * 0.690
    let left = size * 0.370
    let vertical = CGRect(x: left, y: bottom, width: barWidth, height: top - bottom)
    let horizontal = CGRect(x: left, y: bottom, width: size * 0.235, height: barWidth)
    let monogram = CGMutablePath()
    monogram.addPath(CGPath(roundedRect: vertical, cornerWidth: barRadius, cornerHeight: barRadius, transform: nil))
    monogram.addPath(CGPath(roundedRect: horizontal, cornerWidth: barRadius, cornerHeight: barRadius, transform: nil))

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -size * 0.006), blur: size * 0.018,
                      color: NSColor.black.withAlphaComponent(0.28).cgColor)
    context.setFillColor(NSColor(red: 0.985, green: 0.980, blue: 1.0, alpha: 1).cgColor)
    context.addPath(monogram)
    context.fillPath()
    context.restoreGState()

    // Champagne sparkles: the "luma" in LUMORA.
    drawSparkle(
        in: context,
        center: CGPoint(x: size * 0.665, y: size * 0.675),
        outer: size * 0.082,
        inner: size * 0.021,
        color: NSColor(red: 1.0, green: 0.895, blue: 0.660, alpha: 0.96)
    )
    drawSparkle(
        in: context,
        center: CGPoint(x: size * 0.305, y: size * 0.735),
        outer: size * 0.036,
        inner: size * 0.0095,
        color: NSColor.white.withAlphaComponent(0.82)
    )

    NSGraphicsContext.restoreGraphicsState()

    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Could not encode PNG")
    }
    return data
}

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: swift generate-app-icon.swift <output-directory>\n".utf8))
    exit(1)
}
let output = URL(fileURLWithPath: arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

let outputs: [(String, CGFloat)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, size) in outputs {
    let data = renderIcon(size: size)
    try data.write(to: output.appendingPathComponent(name))
    print("wrote \(name) (\(Int(size))×\(Int(size)))")
}
