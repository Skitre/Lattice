#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output-icns-path>\n", stderr)
    exit(1)
}

let outputICNS = URL(fileURLWithPath: CommandLine.arguments[1])
let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("LatticeIcon-\(UUID().uuidString)")
let iconsetDir = tempDir.appendingPathComponent("AppIcon.iconset")

try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
defer {
    try? FileManager.default.removeItem(at: tempDir)
}

func renderIcon(pixelSize: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        return nil
    }
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(pixelSize)
    let bounds = NSRect(x: 0, y: 0, width: s, height: s)
    let inset = s * 0.08
    let cardRect = bounds.insetBy(dx: inset, dy: inset)
    let corner = s * 0.22

    // Background rounded card
    let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: corner, yRadius: corner)
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.09, green: 0.12, blue: 0.18, alpha: 1.0),
        NSColor(calibratedRed: 0.15, green: 0.20, blue: 0.30, alpha: 1.0),
    ])
    gradient?.draw(in: cardPath, angle: -65)

    // Subtle inner rim
    NSColor(calibratedWhite: 1.0, alpha: 0.14).setStroke()
    cardPath.lineWidth = max(1.0, s * 0.015)
    cardPath.stroke()

    // Lattice tiling blocks (left main tile + two stacked right tiles)
    let pad = s * 0.22
    let gap = s * 0.06
    let inner = NSRect(
        x: pad,
        y: pad,
        width: s - pad * 2,
        height: s - pad * 2
    )
    let leftWidth = (inner.width - gap) * 0.54
    let rightWidth = inner.width - gap - leftWidth
    let rightTileHeight = (inner.height - gap) * 0.5
    let tileRadius = max(2.0, s * 0.06)

    let leftRect = NSRect(x: inner.minX, y: inner.minY, width: leftWidth, height: inner.height)
    let topRightRect = NSRect(
        x: inner.minX + leftWidth + gap,
        y: inner.minY + rightTileHeight + gap,
        width: rightWidth,
        height: rightTileHeight
    )
    let bottomRightRect = NSRect(
        x: inner.minX + leftWidth + gap,
        y: inner.minY,
        width: rightWidth,
        height: rightTileHeight
    )

    let accentGradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.28, green: 0.64, blue: 1.0, alpha: 1.0),
        NSColor(calibratedRed: 0.18, green: 0.45, blue: 0.92, alpha: 1.0),
    ])
    let leftPath = NSBezierPath(roundedRect: leftRect, xRadius: tileRadius, yRadius: tileRadius)
    accentGradient?.draw(in: leftPath, angle: -45)

    NSColor(calibratedWhite: 0.94, alpha: 0.90).setFill()
    NSBezierPath(roundedRect: topRightRect, xRadius: tileRadius, yRadius: tileRadius).fill()

    NSColor(calibratedWhite: 0.82, alpha: 0.72).setFill()
    NSBezierPath(roundedRect: bottomRightRect, xRadius: tileRadius, yRadius: tileRadius).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (filename, size) in specs {
    guard let data = renderIcon(pixelSize: size) else {
        fputs("Failed to render \(filename)\n", stderr)
        exit(1)
    }
    try data.write(to: iconsetDir.appendingPathComponent(filename))
}

let parentDir = outputICNS.deletingLastPathComponent()
try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
try process.run()
process.waitUntilExit()

if process.terminationStatus != 0 {
    fputs("iconutil failed with status \(process.terminationStatus)\n", stderr)
    exit(process.terminationStatus)
}
