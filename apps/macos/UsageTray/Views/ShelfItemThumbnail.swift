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
    /// A square footprint, which is what the pile and the list row want.
    init(item: ShelfItem, size: CGFloat, cornerRadius: CGFloat = 6, fills: Bool = false) {
        self.init(item: item, width: size, height: size, cornerRadius: cornerRadius, fills: fills)
    }

    init(item: ShelfItem, width: CGFloat, height: CGFloat, cornerRadius: CGFloat = 6, fills: Bool = false, keepsShape: Bool = false) {
        self.item = item
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
        self.fills = fills
        self.keepsShape = keepsShape
    }

    let item: ShelfItem
    let width: CGFloat
    let height: CGFloat
    var cornerRadius: CGFloat = 6
    /// Whether the picture fills its footprint, cropping to do so.
    ///
    /// Fitting looks correct for one item and wrong for several. A file's
    /// icon is square and fills the frame; a Quick Look preview of a page is
    /// portrait and shrinks to about three-quarters of the width to fit —
    /// so a pile of both lands at visibly different sizes, which is the
    /// "some of them turned into icons" effect. Filling gives every item the
    /// same footprint whatever shape its picture is, so a stack reads as a
    /// stack of cards.
    var fills = false
    /// The picture at its own proportions inside the footprint, with the
    /// corners rounded on the picture rather than on the footprint — a song
    /// is a square, a phone screenshot a tall card, as Dropover shows them.
    ///
    /// Filling cropped everything to one portrait card, which turned a
    /// square audio thumbnail into something that read as a document icon.
    var keepsShape = false

    @State private var image: NSImage?

    var body: some View {
        ZStack {
            // The cheap icon, there from the very first frame so an item
            // never appears as an empty square.
            fitted(ThumbnailCache.shared.placeholder(for: item))
                .opacity(image == nil ? 1 : 0)

            // The real preview, once it exists.
            if let image {
                fitted(image)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: keepsShape ? 0 : cornerRadius, style: .continuous))
        // Crossfaded rather than swapped.
        //
        // The preview used to replace the placeholder with no animation at
        // all, so an item appeared with a generic icon and then the picture
        // *popped* in some time later — which reads as the icon changing by
        // itself, seemingly at random, because what triggers it is a
        // background thumbnail finishing rather than anything the user did.
        .animation(Motion.smooth, value: image == nil)
        // Keyed on the resolved path, not just the id: when a file finishes
        // copying into staging the item keeps its identity but points
        // somewhere new, and that is exactly when a preview that failed the
        // first time will succeed.
        .task(id: item.resolvedURL?.path ?? item.id.uuidString) {
            image = await ThumbnailCache.shared.thumbnail(for: item, displaySize: max(width, height))
        }
    }

    /// Both layers are sized the same way, so the crossfade between them
    /// doesn't also change the picture's shape.
    @ViewBuilder
    private func fitted(_ nsImage: NSImage) -> some View {
        if fills {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
        } else if keepsShape {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFit()
        }
    }
}

/// Holds resolved thumbnails so nothing is regenerated while the shelf is
/// animating.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private var cache: [UUID: NSImage] = [:]
    private var placeholders: [UUID: NSImage] = [:]
    /// Items whose cached picture is the file's icon because Quick Look
    /// couldn't produce a preview. Worth retrying later: the usual reason is
    /// that we asked while the file was still being copied into staging, or
    /// while its original was a temporary the source app had already cleaned
    /// up — and once the staged copy exists, the same file previews fine.
    private var fallbacks: Set<UUID> = []
    private let generator = QLThumbnailGenerator.shared

    /// Rendered at twice the display size so the arrival transition, which
    /// magnifies an already-rasterised layer, still has pixels to magnify.
    private static let oversample: CGFloat = 2

    /// Something to draw on the very first frame, with no work behind it.
    func placeholder(for item: ShelfItem) -> NSImage {
        if let cached = cache[item.id] ?? placeholders[item.id] {
            return cached
        }
        // The file's own icon, not a generic glyph. Cached so rendering never
        // queries LaunchServices repeatedly while the Tray animates.
        if let url = item.resolvedURL, item.type == .file || item.type == .image {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            placeholders[item.id] = icon
            return icon
        }
        let sym = Self.symbol(for: item)
        placeholders[item.id] = sym
        return sym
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
        // A real preview is kept for good. A fallback is only kept until
        // there is reason to think a better answer exists.
        if let cached = cache[item.id], !fallbacks.contains(item.id) {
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
            fallbacks.remove(item.id)
            return image
        }

        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: side, height: side)
        cache[item.id] = icon
        fallbacks.insert(item.id)
        return icon
    }

    /// Called once an item's file has been copied into staging.
    ///
    /// If all we managed before was the file's icon, the copy is a second
    /// chance at a real preview — and this is the usual reason a shelf ended
    /// up with previews for some items and plain icons for others: whether
    /// Quick Look was asked before or after the file settled was a race, and
    /// it was decided differently per item.
    func retryIfFallback(_ id: UUID) {
        guard fallbacks.contains(id) else { return }
        cache[id] = nil
        fallbacks.remove(id)
    }

    func forget(_ id: UUID) {
        cache[id] = nil
        placeholders[id] = nil
        fallbacks.remove(id)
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
