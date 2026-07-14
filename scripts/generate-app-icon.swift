import AppKit

let outputDirectory = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    : URL(fileURLWithPath: "Gifme/Resources/Assets.xcassets/AppIcon.appiconset", isDirectory: true)

let outputs: [(name: String, pixels: Int)] = [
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

func fillRoundedRect(_ rect: NSRect, radius: CGFloat, color: NSColor) {
    color.setFill()
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
}

func drawIcon(in context: CGContext) {
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)

    fillRoundedRect(
        NSRect(x: 64, y: 64, width: 896, height: 896),
        radius: 210,
        color: NSColor(red: 0.35, green: 0.31, blue: 0.96, alpha: 1)
    )

    fillRoundedRect(
        NSRect(x: 216, y: 394, width: 520, height: 340),
        radius: 78,
        color: NSColor(red: 0.56, green: 0.53, blue: 1, alpha: 1)
    )
    fillRoundedRect(
        NSRect(x: 250, y: 350, width: 520, height: 340),
        radius: 78,
        color: NSColor(red: 0.73, green: 0.71, blue: 1, alpha: 1)
    )
    fillRoundedRect(
        NSRect(x: 284, y: 306, width: 520, height: 340),
        radius: 78,
        color: .white
    )

    NSColor(red: 0.35, green: 0.31, blue: 0.96, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 430, y: 376, width: 228, height: 228)).fill()

    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: 493, y: 439, width: 102, height: 102)).fill()

    NSColor(red: 1, green: 0.31, blue: 0.36, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 694, y: 552, width: 58, height: 58)).fill()
}

try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

for output in outputs {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: output.pixels,
        pixelsHigh: output.pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fatalError("Could not create icon bitmap")
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    let scale = CGFloat(output.pixels) / 1024
    NSGraphicsContext.current?.cgContext.scaleBy(x: scale, y: scale)
    drawIcon(in: NSGraphicsContext.current!.cgContext)
    NSGraphicsContext.restoreGraphicsState()

    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Could not encode icon PNG")
    }
    try data.write(to: outputDirectory.appendingPathComponent(output.name), options: .atomic)
}

print("Generated \(outputs.count) app icon files in \(outputDirectory.path)")
