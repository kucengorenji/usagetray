// Renders UsageTray's app icon at 1024x1024.
//
//   swift scripts/icon/render-icon.swift /tmp/icon_1024.png
//
// then resample into UsageTray/Assets.xcassets/AppIcon.appiconset with sips
// (every size is a straight downscale of this one). Drawn in code rather
// than kept as a design file so it can be changed and re-rendered in review:
// a warm squircle (amber to rose to violet), the open notch hanging black
// from its top edge, and in it a usage gauge lit most of the way round, its
// needle at the end — few, bold shapes, so it still reads at 16 pt. Follows
// the macOS icon grid (824pt body in 1024).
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

/// Superellipse |x|^n + |y|^n = 1, n = 5 — the continuous curve macOS icons
/// use, rather than a rounded rect's abrupt arc joins.
func squircle(_ r: CGRect) -> CGPath {
    let p = CGMutablePath()
    let n: CGFloat = 5
    let (cx, cy, a, b) = (r.midX, r.midY, r.width / 2, r.height / 2)
    for i in 0 ... 720 {
        let t = CGFloat(i) / 720 * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = cx + a * (ct < 0 ? -1 : 1) * pow(abs(ct), 2 / n)
        let y = cy + b * (st < 0 ? -1 : 1) * pow(abs(st), 2 / n)
        if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
    }
    p.closeSubpath()
    return p
}

let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = squircle(body)

func glow(_ hex: UInt32, _ alpha: CGFloat, at point: CGPoint, radius: CGFloat) {
    let g = CGGradient(colorsSpace: cs, colors: [c(hex, alpha), c(hex, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(g, startCenter: point, startRadius: 0, endCenter: point, endRadius: radius, options: [])
}

// Drop shadow under the body.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: c(0x000000, 0.45))
ctx.addPath(bodyPath); ctx.setFillColor(c(0xE5484D)); ctx.fillPath()
ctx.restoreGState()

// Warm body: amber at the top left through rose to violet at the bottom
// right, a soft light in the top corner and a sheen along the top edge.
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [c(0xFFB347), c(0xFF6A4D), c(0xE8366F), c(0x7B3FE4)] as CFArray,
                    locations: [0, 0.35, 0.68, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 140, y: 120), end: CGPoint(x: 900, y: 930), options: [])
glow(0xFFF1C9, 0.35, at: CGPoint(x: 200, y: 200), radius: 420)
glow(0x4C1D95, 0.35, at: CGPoint(x: 900, y: 940), radius: 420)
let sheen = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0.28), c(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 260), options: [])
ctx.restoreGState()
// A hairline rim, brighter at the top.
ctx.saveGState()
ctx.addPath(bodyPath); ctx.setLineWidth(3)
ctx.replacePathWithStrokedPath(); ctx.clip()
let rimLine = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0.45), c(0xFFFFFF, 0.08)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(rimLine, start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 924), options: [])
ctx.restoreGState()

/// The open notch: black, hanging from the top edge, with concave flares
/// where it meets the edge and round lower corners.
func notchPath(width w: CGFloat, height h: CGFloat, top: CGFloat, flare f: CGFloat, radius r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let l = 512 - w / 2, rt = 512 + w / 2
    p.move(to: CGPoint(x: l - f, y: top))
    p.addQuadCurve(to: CGPoint(x: l, y: top + f), control: CGPoint(x: l, y: top))
    p.addLine(to: CGPoint(x: l, y: top + h - r))
    p.addQuadCurve(to: CGPoint(x: l + r, y: top + h), control: CGPoint(x: l, y: top + h))
    p.addLine(to: CGPoint(x: rt - r, y: top + h))
    p.addQuadCurve(to: CGPoint(x: rt, y: top + h - r), control: CGPoint(x: rt, y: top + h))
    p.addLine(to: CGPoint(x: rt, y: top + f))
    p.addQuadCurve(to: CGPoint(x: rt + f, y: top), control: CGPoint(x: rt, y: top))
    p.closeSubpath()
    return p
}

let notch = notchPath(width: 540, height: 470, top: 96, flare: 46, radius: 130)
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
ctx.setShadow(offset: CGSize(width: 0, height: 22), blur: 50, color: c(0x2A0A1E, 0.6))
ctx.addPath(notch); ctx.setFillColor(c(0x0B0B0F)); ctx.fillPath()
ctx.restoreGState()
// Inside the notch, a faint lift toward the bottom, like the open panel's
// glass, and light catching its lower edge.
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
ctx.addPath(notch); ctx.clip()
let lift = CGGradient(colorsSpace: cs, colors: [c(0x1C1C24, 0), c(0x23232E, 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(lift, start: CGPoint(x: 0, y: 160), end: CGPoint(x: 0, y: 566), options: [])
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
ctx.addPath(notch); ctx.setLineWidth(5); ctx.replacePathWithStrokedPath(); ctx.clip()
let edge = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0), c(0xFFD7C2, 0.5)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(edge, start: CGPoint(x: 0, y: 360), end: CGPoint(x: 0, y: 566), options: [])
ctx.restoreGState()

/// The gauge: a half ring opening downward, lit from the left most of the
/// way round, and a needle to where the light ends.
let center = CGPoint(x: 512, y: 440)
let radius: CGFloat = 176
let width: CGFloat = 52
let start = CGFloat.pi
let lit: CGFloat = 0.72
let end = start + .pi * lit

ctx.setLineCap(.round)
ctx.setLineWidth(width)
ctx.setStrokeColor(c(0xFFFFFF, 0.1))
ctx.addArc(center: center, radius: radius, startAngle: start, endAngle: 2 * .pi, clockwise: false)
ctx.strokePath()

let arc = CGMutablePath()
arc.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
let stroked = arc.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 50, color: c(0xFF6A4D, 0.85))
ctx.addPath(stroked); ctx.setFillColor(c(0xFF6A4D)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(stroked); ctx.clip()
let fill = CGGradient(colorsSpace: cs, colors: [c(0xFFD166), c(0xFF7A45), c(0xF0457A)] as CFArray, locations: [0, 0.5, 1])!
ctx.drawLinearGradient(fill, start: CGPoint(x: center.x - radius - width, y: 0),
                       end: CGPoint(x: center.x + radius, y: 0),
                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
let rim = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0.45), c(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(rim, startCenter: center, startRadius: radius + width / 2 - 4,
                       endCenter: center, endRadius: radius - width / 2, options: [])
ctx.restoreGState()

/// The needle, from the hub to the end of the light.
let tip = CGPoint(x: center.x + (radius - width / 2 - 26) * cos(end), y: center.y + (radius - width / 2 - 26) * sin(end))
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 6), blur: 14, color: c(0x000000, 0.6))
ctx.setStrokeColor(c(0xFFFFFF))
ctx.setLineWidth(22)
ctx.setLineCap(.round)
ctx.move(to: center); ctx.addLine(to: tip); ctx.strokePath()
let hub = CGRect(x: center.x - 36, y: center.y - 36, width: 72, height: 72)
ctx.addEllipse(in: hub); ctx.setFillColor(c(0xFFFFFF)); ctx.fillPath()
ctx.restoreGState()
ctx.setFillColor(c(0xF0457A)); ctx.fillEllipse(in: hub.insetBy(dx: 20, dy: 20))

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
do {
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
} catch {
    fatalError("Couldn't write the icon: \(error)")
}

print("ok")
