#!/usr/bin/env swift
import AppKit

// Some Icon Composer / actool fallback .icns files include only 16/32/128/256 pixels, without all Retina sizes.
// Legacy consumers such as notifications use a separate complete .icns; modern Finder/Dock still use the layered AppIcon Assets.car.
// Input is the same 1024px transparent layer as Composer; the white rounded background uses macOS icon safe margins.
// Usage: swift Scripts/legacy-app-icon.swift <Subject.png> <output.iconset>
guard CommandLine.arguments.count == 3,
      let subject = NSImage(contentsOfFile: CommandLine.arguments[1]) else {
    fatalError("Usage: legacy-app-icon.swift <Subject.png> <output.iconset>")
}
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for side in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = side * scale
        let size = CGFloat(pixels)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: rep) else { fatalError("Cannot create icon bitmap") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        let tile = CGRect(x: 0, y: 0, width: size, height: size).insetBy(dx: size * 100 / 1024,
                                                                      dy: size * 100 / 1024)
        NSColor.white.setFill()
        NSBezierPath(roundedRect: tile, xRadius: size * 180 / 1024, yRadius: size * 180 / 1024).fill()
        subject.draw(in: tile)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("Cannot encode icon") }
        let suffix = scale == 2 ? "@2x" : ""
        try png.write(to: output.appendingPathComponent("icon_\(side)x\(side)\(suffix).png"))
    }
}
