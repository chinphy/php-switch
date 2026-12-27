import AppKit
import Foundation

func makeIcon(_ size: Int, _ filename: String) throws {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0)!
    let gc = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gc
    let ratio = CGFloat(size) / 1024
    gc.cgContext.scaleBy(x: ratio, y: ratio)
    let tile = NSBezierPath(roundedRect: NSRect(x: 96, y: 96, width: 832, height: 832), xRadius: 190, yRadius: 190)
    let top = NSColor(srgbRed: 0.56, green: 0.49, blue: 0.99, alpha: 1)
    let bottom = NSColor(srgbRed: 0.25, green: 0.19, blue: 0.70, alpha: 1)
    NSGradient(starting: top, ending: bottom)!.draw(in: tile, angle: -65)
    NSColor(white: 1, alpha: 0.18).setStroke()
    tile.lineWidth = 6
    tile.stroke()
    let label = "php" as NSString
    let font = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 284, weight: .heavy), toHaveTrait: .italicFontMask)
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white, .kern: -10]
    let dimensions = label.size(withAttributes: attributes)
    label.draw(at: NSPoint(x: 504 - dimensions.width / 2, y: 516 - dimensions.height / 2), withAttributes: attributes)
    NSColor.white.withAlphaComponent(0.94).setStroke()
    for points: [(CGFloat, CGFloat)] in [[(335, 705), (666, 705), (597, 774)], [(689, 297), (358, 297), (427, 228)]] {
        let arrow = NSBezierPath()
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.lineWidth = 44
        arrow.move(to: NSPoint(x: points[0].0, y: points[0].1))
        for point in points.dropFirst() { arrow.line(to: NSPoint(x: point.0, y: point.1)) }
        arrow.stroke()
    }
    gc.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: filename))
}
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 1 ? "" : "@2x"
        try makeIcon(size * scale, CommandLine.arguments[1] + "/icon_\(size)x\(size)\(suffix).png")
    }
}
