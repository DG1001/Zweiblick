// Zeichnet das App-Symbol: swift Tools/make-icon.swift <Ziel.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    // Grundfläche nach Apples Raster: 824 pt mit Schatten
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = .black.withAlphaComponent(0.35); shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.shadowBlurRadius = 28; shadow.set()
    color(20, 60, 140).setFill(); body.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(64, 140, 255), ending: color(18, 52, 140))!.draw(in: body, angle: -90)

    // zwei Panels
    for (i, x) in [168.0, 528.0].enumerated() {
        let r = NSRect(x: x, y: 250, width: 328, height: 530)
        color(255, 255, 255, 0.96).setFill()
        NSBezierPath(roundedRect: r, xRadius: 34, yRadius: 34).fill()
        // Kopfzeile: aktives Panel gelb
        let head = i == 0 ? color(255, 196, 46) : color(205, 214, 230)
        head.setFill()
        let top = NSBezierPath(roundedRect: NSRect(x: x, y: 712, width: 328, height: 68), xRadius: 34, yRadius: 34)
        top.fill()
        NSBezierPath(rect: NSRect(x: x, y: 712, width: 328, height: 34)).fill()
        // Zeilen
        let widths: [CGFloat] = [236, 190, 256, 160, 214, 180]
        for k in 0..<6 {
            let y = 640 - CGFloat(k) * 64
            let cursor = i == 0 && k == 1
            if cursor {
                color(64, 140, 255).setFill()
                NSBezierPath(roundedRect: NSRect(x: x + 14, y: y - 14, width: 300, height: 58), xRadius: 14, yRadius: 14).fill()
            }
            (cursor ? NSColor.white : (i == 1 && k == 3 ? color(230, 70, 70) : color(150, 162, 185))).setFill()
            NSBezierPath(roundedRect: NSRect(x: x + 34, y: y, width: widths[k], height: 30), xRadius: 15, yRadius: 15).fill()
        }
    }
    // F-Tastenleiste
    for k in 0..<5 {
        color(255, 255, 255, 0.28).setFill()
        NSBezierPath(roundedRect: NSRect(x: 168 + CGFloat(k) * 140, y: 160, width: 124, height: 50), xRadius: 16, yRadius: 16).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try render(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}
