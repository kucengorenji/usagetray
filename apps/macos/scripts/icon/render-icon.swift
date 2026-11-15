// Renders UsageTray's app icon at 1024x1024.
//
//   swift scripts/icon/render-icon.swift /tmp/icon_1024.png
//
// then resample into UsageTray/Assets.xcassets/AppIcon.appiconset with sips
// (every size is a straight downscale of this one). Drawn in code rather
// than kept as a design file so it can be changed and re-rendered in review:
// the notch at the top of a midnight squircle lit by an aurora, and under
// it the Home tab's two rings — weekly outside, 5-hour inside, each with
// its pace tick — round a glowing core, following the macOS icon grid
// (824pt body in 1024).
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
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: c(0x000000, 0.45))
ctx.addPath(bodyPath); ctx.setFillColor(c(0x0B0A18)); ctx.fillPath()
ctx.restoreGState()

// Midnight body: deep indigo to near black, an aurora of violet and teal
// glowing through it, and a sheen along the top edge.
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [c(0x231B4D), c(0x110E26), c(0x06060D)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
func glow(_ hex: UInt32, _ alpha: CGFloat, at point: CGPoint, radius: CGFloat) {
    let g = CGGradient(colorsSpace: cs, colors: [c(hex, alpha), c(hex, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(g, startCenter: point, startRadius: 0, endCenter: point, endRadius: radius, options: [])
}

glow(0x8B5CF6, 0.55, at: CGPoint(x: 250, y: 330), radius: 520)
glow(0x14B8A6, 0.42, at: CGPoint(x: 820, y: 860), radius: 560)
glow(0xEC4899, 0.18, at: CGPoint(x: 860, y: 330), radius: 380)
/// Fine diagonal light across the body, like glass.
let sweep = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0), c(0xFFFFFF, 0.06), c(0xFFFFFF, 0)] as CFArray, locations: [0, 0.5, 1])!
ctx.drawLinearGradient(sweep, start: CGPoint(x: 100, y: 300), end: CGPoint(x: 700, y: 900), options: [])
let sheen = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0.20), c(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 240), options: [])
ctx.restoreGState()
// A hairline rim, brighter at the top.
ctx.saveGState()
ctx.addPath(bodyPath); ctx.setLineWidth(3)
ctx.replacePathWithStrokedPath(); ctx.clip()
let rimLine = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0.32), c(0xFFFFFF, 0.04)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(rimLine, start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 924), options: [])
ctx.restoreGState()

/// The notch: black, hanging from the top edge, with concave flares.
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

let notch = notchPath(width: 340, height: 104, top: 80, flare: 26, radius: 46)
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 30, color: c(0x000000, 0.65))
ctx.addPath(notch); ctx.setFillColor(c(0x000000)); ctx.fillPath()
ctx.restoreGState()
// Light catching the notch's lower edge.
ctx.saveGState()
ctx.addPath(notch); ctx.setLineWidth(4); ctx.replacePathWithStrokedPath(); ctx.clip()
let edge = CGGradient(colorsSpace: cs, colors: [c(0xA78BFA, 0), c(0xA78BFA, 0.55)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(edge, start: CGPoint(x: 0, y: 120), end: CGPoint(x: 0, y: 184), options: [])
ctx.restoreGState()
// Camera in the notch.
ctx.setFillColor(c(0x141A2A)); ctx.fillEllipse(in: CGRect(x: 590, y: 120, width: 26, height: 26))
ctx.setFillColor(c(0x4C6FFF, 0.75)); ctx.fillEllipse(in: CGRect(x: 597, y: 127, width: 9, height: 9))

/// The rings, as on Home: weekly outside, 5-hour inside.
let center = CGPoint(x: 512, y: 586)

/// A ring: a dim track, `fraction` of it lit clockwise from the top in
/// `colours`, glowing, and a white tick where steady use would be.
func ring(radius: CGFloat, width: CGFloat, fraction: CGFloat, tick: CGFloat, colours: [UInt32], glowColour: UInt32) {
    ctx.setLineCap(.round)
    ctx.setLineWidth(width)
    ctx.setStrokeColor(c(0xFFFFFF, 0.08))
    ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
    ctx.strokePath()

    let start = -CGFloat.pi / 2
    let arc = CGMutablePath()
    arc.addArc(center: center, radius: radius, startAngle: start, endAngle: start + 2 * .pi * fraction, clockwise: false)
    let stroked = arc.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 46, color: c(glowColour, 0.7))
    ctx.addPath(stroked); ctx.setFillColor(c(glowColour)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(stroked); ctx.clip()
    let g = CGGradient(colorsSpace: cs, colors: colours.map { c($0) } as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: CGPoint(x: center.x + radius, y: center.y - radius),
                           end: CGPoint(x: center.x - radius, y: center.y + radius),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    // A light rim on the outside of the lit arc.
    let rim = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0.4), c(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(rim, startCenter: center, startRadius: radius + width / 2 - 4,
                           endCenter: center, endRadius: radius - width / 2, options: [])
    ctx.restoreGState()

    // The pace tick, across the stroke.
    let angle = start + 2 * .pi * tick
    let inner = radius - width / 2 - 10, outer = radius + width / 2 + 10
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 8, color: c(0x000000, 0.6))
    ctx.setStrokeColor(c(0xFFFFFF, 0.95))
    ctx.setLineWidth(11)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: center.x + inner * cos(angle), y: center.y + inner * sin(angle)))
    ctx.addLine(to: CGPoint(x: center.x + outer * cos(angle), y: center.y + outer * sin(angle)))
    ctx.strokePath()
    ctx.restoreGState()
}

ring(radius: 252, width: 50, fraction: 0.66, tick: 0.56, colours: [0xC4B5FD, 0x8B5CF6, 0xEC4899], glowColour: 0x8B5CF6)
ring(radius: 172, width: 58, fraction: 0.8, tick: 0.68, colours: [0xA7F3D0, 0x34D399, 0x22D3EE], glowColour: 0x2DD4BF)

// A glowing core in the middle: a glass bead lit from above.
glow(0x5EEAD4, 0.35, at: center, radius: 130)
let core = CGRect(x: center.x - 58, y: center.y - 58, width: 116, height: 116)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 24, color: c(0x000000, 0.55))
ctx.addEllipse(in: core); ctx.setFillColor(c(0x0F172A)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addEllipse(in: core); ctx.clip()
let bead = CGGradient(colorsSpace: cs, colors: [c(0xF0FDFA), c(0x5EEAD4), c(0x0E7490)] as CFArray, locations: [0, 0.45, 1])!
ctx.drawRadialGradient(bead, startCenter: CGPoint(x: center.x - 18, y: center.y - 22), startRadius: 0,
                       endCenter: center, endRadius: 64, options: [.drawsAfterEndLocation])
ctx.restoreGState()
ctx.setFillColor(c(0xFFFFFF, 0.7))
ctx.fillEllipse(in: CGRect(x: center.x - 32, y: center.y - 40, width: 30, height: 18))

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
do {
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
} catch {
    fatalError("Couldn't write the icon: \(error)")
}

print("ok")
