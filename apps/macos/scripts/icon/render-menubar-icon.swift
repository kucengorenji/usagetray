// Renders UsageTray's menu bar glyph: the app icon's drop, falling into an
// open tray, as a black-on-clear template (macOS tints it for light, dark
// and highlighted menu bars).
//
//   swift scripts/icon/render-menubar-icon.swift <output-dir>
//
// writes MenuBarIcon.png (18pt) and MenuBarIcon@2x.png for the asset
// catalog's MenuBarIcon.imageset.
import AppKit

func render(scale: CGFloat) -> Data {
    let side = 18 * scale
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: scale, y: scale)
    // Top-left origin, in points.
    ctx.translateBy(x: 0, y: 18)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.setStrokeColor(NSColor.black.cgColor)

    // The drop: a circle with a tip, above the tray.
    let center = CGPoint(x: 9, y: 7.2)
    let radius: CGFloat = 3.3
    let tipY: CGFloat = 1.2
    let drop = CGMutablePath()
    drop.move(to: CGPoint(x: center.x, y: tipY))
    drop.addCurve(
        to: CGPoint(x: center.x + radius, y: center.y),
        control1: CGPoint(x: center.x + radius * 0.35, y: tipY + 2.4),
        control2: CGPoint(x: center.x + radius, y: center.y - radius * 0.75)
    )
    drop.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi, clockwise: false)
    drop.addCurve(
        to: CGPoint(x: center.x, y: tipY),
        control1: CGPoint(x: center.x - radius, y: center.y - radius * 0.75),
        control2: CGPoint(x: center.x - radius * 0.35, y: tipY + 2.4)
    )
    drop.closeSubpath()
    ctx.addPath(drop)
    ctx.fillPath()

    // The tray: an open-topped rounded box the drop falls into.
    let tray = CGMutablePath()
    tray.move(to: CGPoint(x: 2, y: 10.5))
    tray.addLine(to: CGPoint(x: 2, y: 14))
    tray.addArc(tangent1End: CGPoint(x: 2, y: 16.2), tangent2End: CGPoint(x: 4.2, y: 16.2), radius: 2.2)
    tray.addLine(to: CGPoint(x: 13.8, y: 16.2))
    tray.addArc(tangent1End: CGPoint(x: 16, y: 16.2), tangent2End: CGPoint(x: 16, y: 14), radius: 2.2)
    tray.addLine(to: CGPoint(x: 16, y: 10.5))
    ctx.addPath(tray)
    ctx.setLineWidth(1.7)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
do {
    try render(scale: 1).write(to: directory.appendingPathComponent("MenuBarIcon.png"))
    try render(scale: 2).write(to: directory.appendingPathComponent("MenuBarIcon@2x.png"))
} catch {
    fatalError("Couldn't write the menu bar icon: \(error)")
}
