import AppKit
import QuickLookThumbnailing
import SwiftUI

/// One item's picture, resolved once and kept.
///
/// It used to be `Image(nsImage: item.icon)` straight in the view body, and
/// `icon` is a *computed* property: for an image item it ran
/// `NSImage(contentsOf:)` — a disk read and a decode — and for a file it
/// asked `NSWorkspace` for a fresh multi-representation icon. Every time the
/// body evaluated. During a spring animation that is a fresh read and decode
/// on **every frame**, and what you see is AppKit drawing whichever
/// representation happens to be ready — usually a small one, magnified —
/// until the animation stops and one final render has time to resolve the
/// full-resolution version. That is the "rough for a moment, then sharp"
/// exactly.
///
/// Two things fix it. The image is resolved once and held, so nothing is
/// re-read while anything is moving. And it is rendered at twice the size it
/// is displayed at, because the arrival transition scales it up from 0.6 —
/// Core Animation magnifies the bitmap it already has rather than re-drawing
/// at each size, so without the headroom the growth itself is soft.
struct ShelfItemThumbnail: View {
    let item: ShelfItem
    let size: CGFloat
    var cornerRadius: CGFloat = 6

    @State private var image: NSImage?

    var body: some View {
        ZStack {
            // The cheap icon, there from the very first frame so an item
            // never appears as an empty square.
            Image(nsImage: ThumbnailCache.shared.placeholder(for: item))
                .resizable()
                .scaledToFit()
                .opacity(image == nil ? 1 : 0)

            // The real preview, once it exists.
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .cornerRadius(cornerRadius)
        // Crossfaded rather than swapped.
        //
        // The preview used to replace the placeholder with no animation at
        // all, so an item appeared with a generic icon and then the picture
        // *popped* in some time later — which reads as the icon changing by
        // itself, seemingly at random, because what triggers it is a
        // background thumbnail finishing rather than anything the user did.
        .animation(Motion.smooth, value: image == nil)
        .task(id: item.id) {
            image = await ThumbnailCache.shared.thumbnail(for: item, displaySize: size)
        }
    }
}

/// Holds resolved thumbnails so nothing is regenerated while the shelf is
/// animating.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private var cache: [UUID: NSImage] = [:]
    private let generator = QLThumbnailGenerator.shared

    /// Rendered at twice the display size so the arrival transition, which
    /// magnifies an already-rasterised layer, still has pixels to magnify.
    private static let oversample: CGFloat = 2

    /// Something to draw on the very first frame, with no work behind it.
    func placeholder(for item: ShelfItem) -> NSImage {
        if let cached = cache[item.id] {
            return cached
        }
        // The file's own icon, not a generic glyph. It is cheap and
        // synchronous, and it already looks like the thing — so when the
        // Quick Look preview crossfades in over it, the change is a picture
        // sharpening rather than one image becoming a different one.
        if let url = item.resolvedURL, item.type == .file || item.type == .image {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return Self.symbol(for: item)
    }

    /// Starts resolving an item's preview without waiting for it to be shown.
    ///
    /// Called as a drop is being added, so by the time the item slides into
    /// view its real picture is usually already there and no crossfade is
    /// needed at all.
    func prewarm(_ items: [ShelfItem], displaySize: CGFloat) {
        for item in items where cache[item.id] == nil {
            Task { _ = await thumbnail(for: item, displaySize: displaySize) }
        }
    }

    /// The real thing: a Quick Look preview of the file's contents where one
    /// exists, the file's icon otherwise. Cached by item, so a shelf that is
    /// moving never generates anything.
    func thumbnail(for item: ShelfItem, displaySize: CGFloat) async -> NSImage {
        if let cached = cache[item.id] {
            return cached
        }

        let side = displaySize * Self.oversample
        guard let url = item.resolvedURL else {
            let symbol = Self.symbol(for: item)
            cache[item.id] = symbol
            return symbol
        }

        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: side, height: side),
            scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: .all
        )

        // A preview of the actual contents where the file has one — which is
        // what a shelf of screenshots or PDFs is for. Falls back to the
        // file's icon, which is all a .zip or a folder can offer anyway.
        if let generated = try? await generator.generateBestRepresentation(for: request) {
            let image = generated.nsImage
            cache[item.id] = image
            return image
        }

        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: side, height: side)
        cache[item.id] = icon
        return icon
    }

    func forget(_ id: UUID) {
        cache[id] = nil
    }

    private static func symbol(for item: ShelfItem) -> NSImage {
        let name = switch item.type {
        case .text: "doc.text.fill"
        case .url: "link.circle.fill"
        case .image: "photo.fill"
        case .file: "doc.fill"
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
    }
}
