// Renders the background of UsageTray's disk-image window: a title, the
// instruction, and an arrow from where the app sits to where Applications
// sits — so opening the DMG says what to do without reading anything else.
//
//   swift scripts/dmg/render-background.swift <output-dir> <version>
//
// Writes background.png (640×400) and background@2x.png; dmgbuild combines
// them into one HiDPI image. The icon positions it draws around are the ones
// in scripts/dmg/settings.py — change them together.
//
// Dark on purpose: Finder draws the icon labels itself, white in Dark Mode,
// and a dark window is also what the shelf itself looks like.
import AppKit

let arguments = CommandLine.arguments
let directory = URL(fileURLWithPath: arguments.count > 1 ? arguments[1] : ".", isDirectory: true)
let version = arguments.count > 2 ? arguments[2] : ""

let width: CGFloat = 640
let height: CGFloat = 400
/// Centres of the two icons, top-left origin — match settings.py.
let appCenter = CGPoint(x: 180, y: 212)
let applicationsCenter = CGPoint(x: 460, y: 212)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func draw(_ text: String, font: NSFont, color: NSColor, centerX: CGFloat, top: CGFloat, kern: CGFloat = 0) {
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .kern: kern]
    let string = NSAttributedString(string: text, attributes: attributes)
    let size = string.size()
    string.draw(at: CGPoint(x: centerX - size.width / 2, y: top))
}

func roundedFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
    return NSFont(descriptor: rounded, size: size) ?? base
}

func render(scale: CGFloat) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    // Top-left origin, in points, so positions read like Finder's.
    let cg = context.cgContext
    cg.translateBy(x: 0, y: height)
    cg.scaleBy(x: 1, y: -1)
    let flipped = NSGraphicsContext(cgContext: cg, flipped: true)
    NSGraphicsContext.current = flipped

    // Warm near-black, lifted towards the top where the title sits.
    let background = NSGradient(colors: [color(0x2A1F1C), color(0x17131A)])!
    background.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 90)
    // The app icon's orange, as a soft glow behind the title.
    let glow = NSGradient(colors: [color(0xFF7A2F, 0.22), color(0xFF7A2F, 0)])!
    glow.draw(fromCenter: CGPoint(x: width / 2, y: 30), radius: 0, toCenter: CGPoint(x: width / 2, y: 30), radius: 300, options: [])

    draw("UsageTray", font: roundedFont(size: 28, weight: .bold), color: .white, centerX: width / 2, top: 34)
    draw(
        "Drag UsageTray onto Applications to install it",
        font: .systemFont(ofSize: 13, weight: .medium),
        color: color(0xFFFFFF, 0.62),
        centerX: width / 2, top: 76
    )

    // A soft well under each icon, so they sit somewhere rather than float.
    for center in [appCenter, applicationsCenter] {
        let well = NSBezierPath(roundedRect: NSRect(x: center.x - 78, y: center.y - 78, width: 156, height: 170), xRadius: 26, yRadius: 26)
        color(0xFFFFFF, 0.05).setFill()
        well.fill()
        color(0xFFFFFF, 0.08).setStroke()
        well.lineWidth = 1
        well.stroke()
    }

    // The arrow: from the app's well to the Applications well.
    let startX = appCenter.x + 92
    let endX = applicationsCenter.x - 92
    let y = appCenter.y - 6
    let shaft = NSBezierPath()
    shaft.move(to: CGPoint(x: startX, y: y))
    shaft.line(to: CGPoint(x: endX - 10, y: y))
    shaft.lineWidth = 5
    shaft.lineCapStyle = .round
    shaft.setLineDash([2, 11], count: 2, phase: 0)
    color(0xFF8A3D).setStroke()
    shaft.stroke()

    let head = NSBezierPath()
    head.move(to: CGPoint(x: endX - 16, y: y - 12))
    head.line(to: CGPoint(x: endX, y: y))
    head.line(to: CGPoint(x: endX - 16, y: y + 12))
    head.lineWidth = 5
    head.lineCapStyle = .round
    head.lineJoinStyle = .round
    color(0xFF8A3D).setStroke()
    head.stroke()

    if !version.isEmpty {
        draw(
            "Version \(version) · macOS 13 or later",
            font: .systemFont(ofSize: 11, weight: .regular),
            color: color(0xFFFFFF, 0.35),
            centerX: width / 2, top: height - 36
        )
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

do {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try render(scale: 1).write(to: directory.appendingPathComponent("background.png"))
    try render(scale: 2).write(to: directory.appendingPathComponent("background@2x.png"))
} catch {
    fatalError("Couldn't write the DMG background: \(error)")
}
