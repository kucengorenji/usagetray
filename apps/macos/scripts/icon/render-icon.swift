// Renders UsageTray's app icon at 1024x1024.
//
//   swift scripts/icon/render-icon.swift /tmp/icon_1024.png
//
// then resample into UsageTray/Assets.xcassets/AppIcon.appiconset with sips
// (every size is a straight downscale of this one). Drawn in code rather
// than kept as a design file so it can be changed and re-rendered in review:
// a white drop falling onto a frosted shelf card with photos tucked in it,
// on a warm squircle, following the macOS icon grid (824pt body in 1024).
import AppKit
import CoreGraphics

let side: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, a])!
}

// Flip to top-left origin for easier reasoning.
ctx.translateBy(x: 0, y: side); ctx.scaleBy(x: 1, y: -1)

/// Squircle-ish body: Apple grid 824 in 1024, continuous-looking corners.
func squircle(_ r: CGRect, _ unused: CGFloat) -> CGPath {
    // Superellipse |x|^n + |y|^n = 1, n = 5 — the continuous curve macOS
    // icons use, rather than a rounded rect's abrupt arc joins.
    let p = CGMutablePath()
    let n: CGFloat = 5
    let (cx, cy, a, b) = (r.midX, r.midY, r.width / 2, r.height / 2)
    for i in 0 ... 720 {
        let t = CGFloat(i) / 720 * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = cx + a * (ct < 0 ? -1 : 1) * pow(abs(ct), 2 / n)
        let y = cy + b * (st < 0 ? -1 : 1) * pow(abs(st), 2 / n)
        if i == 0 {
            p.move(to: CGPoint(x: x, y: y))
        } else {
            p.addLine(to: CGPoint(x: x, y: y))
        }
    }
    p.closeSubpath()
    return p
}

let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = squircle(body, 185)

// Drop shadow under the body (y is down here, so +y offset).
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: c(0x000000, 0.35))
ctx.addPath(bodyPath); ctx.setFillColor(c(0xFF7A3D)); ctx.fillPath()
ctx.restoreGState()

// Background gradient: warm sunset.
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [c(0xFFC24A), c(0xFF7A2F), c(0xF2443F)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 250, y: 100), end: CGPoint(x: 774, y: 924), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
/// Soft top highlight.
let hl = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0.28), c(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(hl, startCenter: CGPoint(x: 380, y: 160), startRadius: 0, endCenter: CGPoint(x: 380, y: 160), endRadius: 560, options: [])
ctx.restoreGState()

// --- The shelf card: frosted white glass in the lower half.
let card = CGRect(x: 222, y: 548, width: 580, height: 280)
let cardPath = CGPath(roundedRect: card, cornerWidth: 78, cornerHeight: 78, transform: nil)

/// Photos fanned inside/behind the card top edge, like the collapsed shelf pile.
func photo(center: CGPoint, angle: CGFloat, colors: [UInt32], sun: Bool) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angle * .pi / 180)
    let r = CGRect(x: -95, y: -120, width: 190, height: 240)
    let path = CGPath(roundedRect: r, cornerWidth: 22, cornerHeight: 22, transform: nil)
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: c(0x7A1E00, 0.35))
    ctx.addPath(path); ctx.setFillColor(c(0xFFFFFF)); ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    let inner = r.insetBy(dx: 14, dy: 14)
    let innerPath = CGPath(roundedRect: inner, cornerWidth: 12, cornerHeight: 12, transform: nil)
    ctx.addPath(innerPath); ctx.clip()
    let g = CGGradient(colorsSpace: cs, colors: colors.map { c($0) } as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: inner.minY), end: CGPoint(x: 0, y: inner.maxY), options: [])
    if sun {
        ctx.setFillColor(c(0xFFF3B0)); ctx.fillEllipse(in: CGRect(x: 18, y: inner.minY + 26, width: 44, height: 44))
    }
    // Hills.
    let hill = CGMutablePath()
    hill.move(to: CGPoint(x: inner.minX, y: inner.maxY - 60))
    hill.addCurve(to: CGPoint(x: inner.maxX, y: inner.maxY - 90), control1: CGPoint(x: -20, y: inner.maxY - 140), control2: CGPoint(x: 30, y: inner.maxY - 40))
    hill.addLine(to: CGPoint(x: inner.maxX, y: inner.maxY)); hill.addLine(to: CGPoint(x: inner.minX, y: inner.maxY)); hill.closeSubpath()
    ctx.addPath(hill); ctx.setFillColor(c(0xFFFFFF, 0.35)); ctx.fillPath()
    ctx.restoreGState()
}

photo(center: CGPoint(x: 392, y: 530), angle: -14, colors: [0x7FD1FF, 0x3A7BFF], sun: true)
photo(center: CGPoint(x: 632, y: 530), angle: 14, colors: [0xB8F28A, 0x2FB36B], sun: false)
photo(center: CGPoint(x: 512, y: 505), angle: 0, colors: [0xD6A8FF, 0x7B4DFF], sun: true)

// Card on top, frosted.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: c(0x8A2500, 0.40))
ctx.addPath(cardPath); ctx.setFillColor(c(0xFFFFFF, 1)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(cardPath); ctx.clip()
let cardG = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0.0), c(0xFFE3D2, 0.55)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(cardG, start: CGPoint(x: 0, y: card.minY), end: CGPoint(x: 0, y: card.maxY), options: [])
ctx.restoreGState()
// Summary pill on the card, like the real shelf.
// A glassy lip along the card's top edge.
ctx.saveGState()
ctx.addPath(cardPath); ctx.clip()
let lip = CGGradient(colorsSpace: cs, colors: [c(0xFFB08A, 0.35), c(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(lip, start: CGPoint(x: 0, y: card.minY), end: CGPoint(x: 0, y: card.minY + 60), options: [])
ctx.restoreGState()
let pill = CGRect(x: 412, y: 750, width: 200, height: 38)
ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 20, cornerHeight: 20, transform: nil))
ctx.setFillColor(c(0xF2622E, 0.22)); ctx.fillPath()

/// --- The drop, falling into the card.
func drop(center: CGPoint, radius r: CGFloat, tip: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let top = CGPoint(x: center.x, y: center.y - tip)
    p.move(to: top)
    p.addCurve(to: CGPoint(x: center.x + r, y: center.y), control1: CGPoint(x: center.x + r * 0.35, y: center.y - tip * 0.55), control2: CGPoint(x: center.x + r, y: center.y - r * 0.75))
    p.addArc(center: center, radius: r, startAngle: 0, endAngle: .pi, clockwise: false)
    p.addCurve(to: top, control1: CGPoint(x: center.x - r, y: center.y - r * 0.75), control2: CGPoint(x: center.x - r * 0.35, y: center.y - tip * 0.55))
    p.closeSubpath()
    return p
}

let dropPath = drop(center: CGPoint(x: 512, y: 312), radius: 88, tip: 186)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -16), blur: 30, color: c(0x8A2500, 0.45))
ctx.addPath(dropPath); ctx.setFillColor(c(0xFFFFFF)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(dropPath); ctx.clip()
let dropG = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF), c(0xFFE0CC)] as CFArray, locations: [0.35, 1])!
ctx.drawLinearGradient(dropG, start: CGPoint(x: 0, y: 126), end: CGPoint(x: 0, y: 400), options: [])
// Glint.
ctx.setFillColor(c(0xFFFFFF, 0.95))
ctx.addPath(CGPath(ellipseIn: CGRect(x: 458, y: 282, width: 32, height: 52), transform: nil))
ctx.fillPath()
ctx.restoreGState()
let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
do {
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
} catch {
    fatalError("Couldn't write the icon: \(error)")
}

print("ok")
