#!/usr/bin/env swift
import AppKit
import Foundation

// Keep drawing geometry in sync with App/BarTuckIcon.swift.

struct IconSlot {
    let filename: String
    let pixelSize: Int
}

let slots: [IconSlot] = [
    IconSlot(filename: "icon_16x16.png", pixelSize: 16),
    IconSlot(filename: "icon_16x16@2x.png", pixelSize: 32),
    IconSlot(filename: "icon_32x32.png", pixelSize: 32),
    IconSlot(filename: "icon_32x32@2x.png", pixelSize: 64),
    IconSlot(filename: "icon_128x128.png", pixelSize: 128),
    IconSlot(filename: "icon_128x128@2x.png", pixelSize: 256),
    IconSlot(filename: "icon_256x256.png", pixelSize: 256),
    IconSlot(filename: "icon_256x256@2x.png", pixelSize: 512),
    IconSlot(filename: "icon_512x512.png", pixelSize: 512),
    IconSlot(filename: "icon_512x512@2x.png", pixelSize: 1024)
]

struct IconLayout {
    let origin: CGFloat
    let body: CGFloat
    let corner: CGFloat
    let strokeWidth: CGFloat
    let cell: CGFloat
    let gap: CGFloat
    let pad: CGFloat
    let cellRadius: CGFloat
    let dimOffAxis: Bool

    static func make(for size: CGFloat) -> IconLayout {
        if size <= 64.5 {
            let scale = size / 16.0
            return IconLayout(
                origin: 2.0 * scale,
                body: 12.0 * scale,
                corner: 3.0 * scale,
                strokeWidth: 0,
                cell: 4.0 * scale,
                gap: 2.0 * scale,
                pad: 1.0 * scale,
                cellRadius: 1.0 * scale,
                dimOffAxis: false
            )
        }

        let body = size * (824.0 / 1024.0)
        let cell = body * 0.22
        let gap = body * 0.085
        return IconLayout(
            origin: (size - body) / 2.0,
            body: body,
            corner: body * 0.225,
            strokeWidth: max(1.0, body * 0.012),
            cell: cell,
            gap: gap,
            pad: (body - (cell * 2.0 + gap)) / 2.0,
            cellRadius: body * 0.055,
            dimOffAxis: true
        )
    }
}

func drawIcon(size: CGFloat) {
    let indigo = NSColor(srgbRed: 0.369, green: 0.416, blue: 0.824, alpha: 1.0)
    let layout = IconLayout.make(for: size)
    let bodyRect = NSRect(x: layout.origin, y: layout.origin, width: layout.body, height: layout.body)

    let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: layout.corner, yRadius: layout.corner)
    indigo.setFill()
    bodyPath.fill()

    if layout.strokeWidth > 0 {
        let inset = layout.strokeWidth / 2.0
        let strokeRect = bodyRect.insetBy(dx: inset, dy: inset)
        let strokeRadius = max(0, layout.corner - inset)
        let strokePath = NSBezierPath(roundedRect: strokeRect, xRadius: strokeRadius, yRadius: strokeRadius)
        strokePath.lineWidth = layout.strokeWidth
        NSColor.white.withAlphaComponent(0.14).setStroke()
        strokePath.stroke()
    }

    let startX = layout.origin + layout.pad
    let startY = layout.origin + layout.pad
    for row in 0..<2 {
        for column in 0..<2 {
            let cellRect = NSRect(
                x: startX + CGFloat(column) * (layout.cell + layout.gap),
                y: startY + CGFloat(row) * (layout.cell + layout.gap),
                width: layout.cell,
                height: layout.cell
            )
            let cellPath = NSBezierPath(
                roundedRect: cellRect,
                xRadius: layout.cellRadius,
                yRadius: layout.cellRadius
            )
            let isSolid = !layout.dimOffAxis || row == column
            NSColor.white.withAlphaComponent(isSolid ? 1.0 : 0.65).setFill()
            cellPath.fill()
        }
    }
}

func renderIconPNGData(pixelSize: Int) throws -> Data {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "BarTuckIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "BarTuckIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.shouldAntialias = true

    let size = CGFloat(pixelSize)
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: size, height: size).fill()
    drawIcon(size: size)

    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "BarTuckIcon", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    return pngData
}

let arguments = CommandLine.arguments
let outputPath = arguments.count > 1 ? arguments[1] : "Resources/AppIcon.icns"
let extrasPath = arguments.count > 2 ? arguments[2] : nil

let fileManager = FileManager.default
let outputURL = URL(fileURLWithPath: outputPath)
try fileManager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let tempRoot = fileManager.temporaryDirectory.appendingPathComponent("BarTuckIcon-\(UUID().uuidString)", isDirectory: true)
let iconsetURL = tempRoot.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

defer {
    try? fileManager.removeItem(at: tempRoot)
}

var cachedPNGBySize: [Int: Data] = [:]
for slot in slots {
    let data: Data
    if let existing = cachedPNGBySize[slot.pixelSize] {
        data = existing
    } else {
        let rendered = try renderIconPNGData(pixelSize: slot.pixelSize)
        cachedPNGBySize[slot.pixelSize] = rendered
        data = rendered
    }
    try data.write(to: iconsetURL.appendingPathComponent(slot.filename))
}

if let extrasPath {
    let extrasURL = URL(fileURLWithPath: extrasPath)
    var isDir: ObjCBool = false
    let exists = fileManager.fileExists(atPath: extrasURL.path, isDirectory: &isDir)
    if exists && isDir.boolValue {
        try fileManager.createDirectory(at: extrasURL, withIntermediateDirectories: true)
        for size in [16, 32, 64, 128, 256, 512, 1024] {
            if let data = cachedPNGBySize[size] {
                try data.write(to: extrasURL.appendingPathComponent("icon_\(size).png"))
            }
        }
        if let data = cachedPNGBySize[1024] {
            try data.write(to: extrasURL.appendingPathComponent("AppIcon-1024.png"))
        }
        if let data = cachedPNGBySize[256] {
            try data.write(to: extrasURL.appendingPathComponent("AppIcon-256.png"))
        }
    } else if let previewData = cachedPNGBySize[512] {
        try fileManager.createDirectory(at: extrasURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try previewData.write(to: extrasURL)
    }
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]

let stderrPipe = Pipe()
process.standardError = stderrPipe
try process.run()
process.waitUntilExit()

if process.terminationStatus != 0 {
    let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
    let message = String(data: errData, encoding: .utf8) ?? "Unknown iconutil failure"
    fputs("iconutil failed: \(message)\n", stderr)
    exit(process.terminationStatus)
}

print("Generated \(outputURL.path)")
