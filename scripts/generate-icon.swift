// Fits the Recho app artwork into a rounded tile with transparent macOS icon margins.
// Usage: swift scripts/generate-icon.swift OUTPUT.png [SIZE]
import AppKit

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    FileHandle.standardError.write(Data("Usage: generate-icon.swift OUTPUT.png [SIZE]\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: arguments[1])
let size = arguments.count >= 3 ? CGFloat(Double(arguments[2]) ?? 1024) : 1024

guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
    FileHandle.standardError.write(Data("Could not create the bitmap.\n".utf8))
    exit(1)
}

let artworkURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("wiki/assets/recho-logo/recho-app-icon.png")
guard let artwork = NSImage(contentsOf: artworkURL), artwork.isValid else {
    FileHandle.standardError.write(Data("Could not read the Recho app artwork at \(artworkURL.path).\n".utf8))
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context

// macOS icon grid: the tile is inset about 10% from the canvas edge. The rest stays transparent.
let inset = size * 0.1
let tile = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let tileRadius = tile.width * 0.225

let tilePath = NSBezierPath(roundedRect: tile, xRadius: tileRadius, yRadius: tileRadius)
tilePath.addClip()
context.imageInterpolation = .high
artwork.draw(in: tile, from: .zero, operation: .sourceOver, fraction: 1)

NSGraphicsContext.restoreGraphicsState()

guard let png = bitmap.representation(using: .png, properties: [:]) else {
    FileHandle.standardError.write(Data("Could not encode the PNG.\n".utf8))
    exit(1)
}
do {
    try png.write(to: output)
} catch {
    FileHandle.standardError.write(Data("Could not write \(output.path): \(error.localizedDescription)\n".utf8))
    exit(1)
}
