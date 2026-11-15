// Renders UsageTray's app icon at 1024x1024.
//
//   swift scripts/icon/render-icon.swift /tmp/icon_1024.png
//
// then resample into UsageTray/Assets.xcassets/AppIcon.appiconset with sips
// (every size is a straight downscale of this one). Drawn in code rather
// than kept as a design file so it can be changed and re-rendered in review:
// the notch at the top of a graphite squircle, with a usage ring under it,
// following the macOS icon grid (824pt body in 1024).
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

// Drop shadow under the body.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: c(0x000000, 0.4))
ctx.addPath(bodyPath); ctx.setFillColor(c(0x1A1C22)); ctx.fillPath()
ctx.restoreGState()

// Graphite body, lighter at the top, with a cool glow behind the ring.
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [c(0x3A3F4B), c(0x1C1F26), c(0x0E1014)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
let glow = CGGradient(colorsSpace: cs, colors: [c(0x34D399, 0.30), c(0x34D399, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 580), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 580), endRadius: 380, options: [])
// Hairline sheen along the top edge.
let sheen = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0.16), c(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 260), options: [])
ctx.restoreGState()

// The notch: black, hanging from the top edge, with concave flares.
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

ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 24, color: c(0x000000, 0.55))
ctx.addPath(notchPath(width: 360, height: 110, top: 80, flare: 26, radius: 46))
ctx.setFillColor(c(0x000000)); ctx.fillPath()
ctx.restoreGState()
// Camera dot in the notch.
ctx.setFillColor(c(0x1E2A3A)); ctx.fillEllipse(in: CGRect(x: 600, y: 138, width: 24, height: 24))
ctx.setFillColor(c(0x3B5A80, 0.8)); ctx.fillEllipse(in: CGRect(x: 606, y: 144, width: 9, height: 9))

// The usage ring: a dim track, and three quarters of it lit green to amber.
let center = CGPoint(x: 512, y: 590)
let radius: CGFloat = 214
let lineWidth: CGFloat = 74
ctx.setLineCap(.round)
ctx.setLineWidth(lineWidth)
ctx.setStrokeColor(c(0xFFFFFF, 0.09))
ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
ctx.strokePath()

let start = -CGFloat.pi / 2
let end = start + 2 * .pi * 0.72
let arc = CGMutablePath()
arc.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
let stroked = arc.copy(strokingWithWidth: lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 40, color: c(0x34D399, 0.55))
ctx.addPath(stroked); ctx.setFillColor(c(0x34D399)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(stroked); ctx.clip()
let ringG = CGGradient(colorsSpace: cs, colors: [c(0x6EE7B7), c(0x22C55E), c(0xFACC15), c(0xFB923C)] as CFArray,
                       locations: [0, 0.4, 0.8, 1])!
ctx.drawLinearGradient(ringG, start: CGPoint(x: 600, y: 360), end: CGPoint(x: 330, y: 760), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
// A light rim on the outside of the lit arc.
let rim = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0.35), c(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(rim, startCenter: center, startRadius: radius + lineWidth / 2 - 6,
                       endCenter: center, endRadius: radius - lineWidth / 2, options: [])
ctx.restoreGState()

// A small tray in the middle of the ring.
ctx.saveGState()
let tray = CGMutablePath()
let tw: CGFloat = 170, th: CGFloat = 104
let tx = center.x - tw / 2, ty = center.y - th / 2 + 10
tray.move(to: CGPoint(x: tx, y: ty + 30))
tray.addLine(to: CGPoint(x: tx + 46, y: ty + 30))
tray.addQuadCurve(to: CGPoint(x: tx + 85, y: ty + 58), control: CGPoint(x: tx + 52, y: ty + 58))
tray.addQuadCurve(to: CGPoint(x: tx + tw - 46, y: ty + 30), control: CGPoint(x: tx + tw - 52, y: ty + 58))
tray.addLine(to: CGPoint(x: tx + tw, y: ty + 30))
tray.addLine(to: CGPoint(x: tx + tw, y: ty + th - 20))
tray.addQuadCurve(to: CGPoint(x: tx + tw - 20, y: ty + th), control: CGPoint(x: tx + tw, y: ty + th))
tray.addLine(to: CGPoint(x: tx + 20, y: ty + th))
tray.addQuadCurve(to: CGPoint(x: tx, y: ty + th - 20), control: CGPoint(x: tx, y: ty + th))
tray.closeSubpath()
ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: c(0x000000, 0.5))
ctx.addPath(tray); ctx.setFillColor(c(0xF4F6FA)); ctx.fillPath()
ctx.restoreGState()
// A drop above the tray.
ctx.setFillColor(c(0xF4F6FA))
ctx.fillEllipse(in: CGRect(x: center.x - 22, y: ty - 44, width: 44, height: 44))

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
do {
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
} catch {
    fatalError("Couldn't write the icon: \(error)")
}

print("ok")
