import AppKit

// Render all native icon sizes from a single rounded server glyph.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
func drawIcon(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: pixels * 4, bitsPerPixel: 32)!
    let gc = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gc
    let ctx = gc.cgContext
    ctx.scaleBy(x: CGFloat(pixels) / 256, y: CGFloat(pixels) / 256)
    let face = NSBezierPath(roundedRect: NSRect(x: 16, y: 16, width: 224, height: 224), xRadius: 53, yRadius: 53)
    NSGradient(starting: NSColor(srgbRed: 0.04, green: 0.25, blue: 0.31, alpha: 1),
               ending: NSColor(srgbRed: 0.08, green: 0.62, blue: 0.56, alpha: 1))!.draw(in: face, angle: 52)
    NSColor.white.withAlphaComponent(0.22).setStroke()
    face.lineWidth = 1.4
    face.stroke()
    for (y, alpha) in [(75.0, 0.84), (132.0, 0.98)] {
        let unit = NSBezierPath(roundedRect: NSRect(x: 53, y: y, width: 150, height: 46), xRadius: 12, yRadius: 12)
        NSColor.white.withAlphaComponent(alpha).setFill()
        unit.fill()
        NSColor(srgbRed: 0.02, green: 0.38, blue: 0.39, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 69, y: y + 17, width: 12, height: 12)).fill()
        NSBezierPath(roundedRect: NSRect(x: 137, y: y + 19.5, width: 49, height: 7), xRadius: 3.5, yRadius: 3.5).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
// Modern ICNS entries contain PNG payloads, with big-endian chunk lengths.
func chunk(_ type: String, _ payload: Data) -> Data {
    var result = Data(type.utf8)
    var length = UInt32(payload.count + 8).bigEndian
    withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
    result.append(payload)
    return result
}
var entries = Data()
for (type, size) in [("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128),
                     ("ic08", 256), ("ic09", 512), ("ic10", 1024), ("ic11", 32),
                     ("ic12", 64), ("ic13", 256), ("ic14", 512)] {
    entries.append(chunk(type, drawIcon(pixels: size)))
}
try chunk("icns", entries).write(to: output)
