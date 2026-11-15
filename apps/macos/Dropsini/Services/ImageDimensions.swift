import Foundation
import ImageIO

/// How many pixels a picture on disk is, read from its header alone.
///
/// Dropover shows it under every image ("159 KB • 735x1105"), and it's
/// what tells a thumbnail-sized screenshot from the full-resolution one
/// when two tiles look alike.
nonisolated enum ImageDimensions {
    /// Nil for anything that isn't an image ImageIO can read. The size is
    /// as the picture is *shown*: a portrait photo stored sideways with an
    /// EXIF rotation reports as portrait.
    static func pixelSize(at url: URL) -> CGSize? {
        let key = url as NSURL
        if let cached = cache.object(forKey: key) {
            return cached.sizeValue == .zero ? nil : cached.sizeValue
        }
        let size = read(url)
        cache.setObject(NSValue(size: size ?? .zero), forKey: key)
        return size
    }

    /// Views ask on every render, and a file's header doesn't change under
    /// a staged copy — reading it once is enough.
    /// NSCache is thread-safe; it just isn't annotated Sendable.
    private nonisolated(unsafe) static let cache = NSCache<NSURL, NSValue>()

    private static func read(_ url: URL) -> CGSize? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else {
            return nil
        }
        // EXIF orientations 5–8 are the quarter turns.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// "735×1105".
    static func description(of size: CGSize) -> String {
        "\(Int(size.width))×\(Int(size.height))"
    }
}
