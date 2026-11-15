import AppKit

/// The colour the player is tinted with, taken from the album art.
///
/// Not the average — that is mud, a brown for almost every cover. The
/// colour that covers the most of the picture among the ones with some
/// saturation, then lifted until it reads on the notch's black.
nonisolated enum ArtworkAccent {
    struct RGB: Equatable, Sendable {
        var red: Double
        var green: Double
        var blue: Double
    }

    /// Below this a colour is grey, and grey says nothing about a cover.
    static let minimumSaturation = 0.25
    /// The floor on black: dimmer than this and the scrubber disappears.
    static let minimumBrightness = 0.65

    /// The accent for a set of pixels, or nil when the picture is all greys.
    static func accent(of pixels: [RGB]) -> RGB? {
        var buckets: [Int: (count: Int, sum: RGB)] = [:]
        for pixel in pixels {
            let (hue, saturation, brightness) = hsb(pixel)
            guard saturation >= minimumSaturation, brightness >= 0.15 else { continue }
            let key = Int(hue * 12) % 12
            var entry = buckets[key] ?? (0, RGB(red: 0, green: 0, blue: 0))
            entry.count += 1
            entry.sum.red += pixel.red
            entry.sum.green += pixel.green
            entry.sum.blue += pixel.blue
            buckets[key] = entry
        }
        guard let top = buckets.values.max(by: { $0.count < $1.count }) else { return nil }
        let count = Double(top.count)
        return lifted(RGB(red: top.sum.red / count, green: top.sum.green / count, blue: top.sum.blue / count))
    }

    /// Raises brightness to the floor, keeping hue and saturation.
    static func lifted(_ colour: RGB) -> RGB {
        let (hue, saturation, brightness) = hsb(colour)
        guard brightness < minimumBrightness else { return colour }
        let ns = NSColor(hue: hue, saturation: saturation, brightness: minimumBrightness, alpha: 1)
        return RGB(red: ns.redComponent, green: ns.greenComponent, blue: ns.blueComponent)
    }

    // swiftlint:disable:next large_tuple
    static func hsb(_ colour: RGB) -> (hue: Double, saturation: Double, brightness: Double) {
        let ns = NSColor(srgbRed: colour.red, green: colour.green, blue: colour.blue, alpha: 1)
        return (ns.hueComponent, ns.saturationComponent, ns.brightnessComponent)
    }

    /// A small sample of the picture's pixels: 24×24 is plenty to find a
    /// dominant colour, and cheap.
    static func pixels(of image: NSImage, side: Int = 24) -> [RGB] {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(
                  data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return []
        }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return [] }
        let bytes = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        return (0 ..< side * side).map { index in
            RGB(
                red: Double(bytes[index * 4]) / 255,
                green: Double(bytes[index * 4 + 1]) / 255,
                blue: Double(bytes[index * 4 + 2]) / 255
            )
        }
    }
}
