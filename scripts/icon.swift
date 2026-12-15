// Draws the app icon. Run: swift scripts/icon.swift <output.iconset folder>
import AppKit
let out = CommandLine.arguments[1]
for (pt, scale) in [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)] {
    let px = pt * scale, s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let tile = NSBezierPath(roundedRect: NSRect(x: s*0.1, y: s*0.1, width: s*0.8, height: s*0.8), xRadius: s*0.18, yRadius: s*0.18)
    NSGradient(starting: NSColor(srgbRed: 0.10, green: 0.42, blue: 0.40, alpha: 1), ending: NSColor(srgbRed: 0.05, green: 0.25, blue: 0.29, alpha: 1))!.draw(in: tile, angle: -90)
    let c = NSPoint(x: s*0.5, y: s*0.5), r = s*0.24
    let ring = NSBezierPath(); ring.appendArc(withCenter: c, radius: r, startAngle: 0, endAngle: 360)
    ring.lineWidth = s*0.055; NSColor(white: 1, alpha: 0.28).setStroke(); ring.stroke()
    let arc = NSBezierPath(); arc.appendArc(withCenter: c, radius: r, startAngle: 90, endAngle: -30, clockwise: true)
    arc.lineWidth = s*0.055; arc.lineCapStyle = .round; NSColor(srgbRed: 1, green: 0.76, blue: 0.35, alpha: 1).setStroke(); arc.stroke()
    let hand = NSBezierPath(); hand.move(to: NSPoint(x: c.x, y: c.y + r*0.55)); hand.line(to: c); hand.line(to: NSPoint(x: c.x + r*0.38, y: c.y - r*0.22))
    hand.lineWidth = s*0.045; hand.lineCapStyle = .round; hand.lineJoinStyle = .round; NSColor.white.setStroke(); hand.stroke()
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"))
}
