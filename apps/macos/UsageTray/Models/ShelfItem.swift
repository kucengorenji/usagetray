import AppKit
import Foundation
import UniformTypeIdentifiers

nonisolated enum ShelfItemType: String, Codable {
    case file
    case text
    case url
    case image
}

/// A single entry staged on the shelf.
///
/// `Codable` so the shelf can be persisted and restored across launches
/// (see `ShelfPersistenceService`). `NSImage` itself isn't `Codable`, so
/// image items no longer hold one inline — the pixels live in a PNG under
/// `stagedURL` (see `ShelfStagingService`) and `imageContent` loads them
/// back on demand.
nonisolated struct ShelfItem: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let type: ShelfItemType
    /// The display name — mutable so the shelf's Rename action can update it
    /// (see `ShelfStore.rename`), which for `.file`/`.image` items also
    /// renames the underlying staged file to match.
    var name: String

    /// For `.url`: the web link itself.
    /// For `.file`: the original path this item was dropped from — kept
    ///   purely as a stable identity for dedup; it may stop existing once
    ///   its owner (Mail, a browser download, ...) cleans it up, which is
    ///   exactly why `stagedURL` exists.
    /// Unused for `.text` / `.image`.
    let url: URL?

    /// This item's own resilient copy inside UsageTray's staging
    /// directory. Set synchronously at init for `.image` items (there's no
    /// other source to fall back to); set asynchronously by `ShelfStore`
    /// once the background copy finishes for `.file` items, so dropping a
    /// large file/folder doesn't block the UI.
    var stagedURL: URL?

    let textContent: String?
    let dateAdded: Date

    /// What everything that actually touches disk should use — prefers the
    /// staged copy, falls back to the original source until staging finishes.
    var resolvedURL: URL? {
        stagedURL ?? url
    }

    init(id: UUID = UUID(), url: URL) {
        self.id = id
        textContent = nil
        stagedURL = nil
        dateAdded = Date()

        if url.scheme == "http" || url.scheme == "https" {
            type = .url
            name = url.absoluteString
            self.url = url
        } else {
            type = .file
            name = url.lastPathComponent
            self.url = url
        }
    }

    init(id: UUID = UUID(), text: String) {
        self.id = id
        url = nil
        stagedURL = nil
        textContent = text
        type = .text
        name = String(text.prefix(30)) + (text.count > 30 ? "..." : "")
        dateAdded = Date()
    }

    init(id: UUID = UUID(), image: NSImage, name: String = "Image Snippet") {
        self.id = id
        url = nil
        textContent = nil
        type = .image
        self.name = name
        dateAdded = Date()
        stagedURL = ShelfStagingService.shared.stageImageSync(image, itemID: id)
    }

    /// An image that arrived as bytes — a picture dragged out of a web page,
    /// which carries its own JPEG or PNG alongside the link to it.
    ///
    /// Kept as the bytes that came in rather than re-encoded to PNG: the
    /// file is smaller, it is what the source actually had, and it keeps a
    /// name that means something once it is dragged back out.
    init(id: UUID = UUID(), imageData: Data, fileName: String) {
        self.id = id
        url = nil
        textContent = nil
        type = .image
        name = ShelfStagingService.sanitizedFilename(fileName)
        dateAdded = Date()
        stagedURL = ShelfStagingService.shared.stageDataSync(imageData, fileName: name, itemID: id)
    }

    /// A file that only exists because we asked for it — a drag from Photos,
    /// a Mail attachment, anything the source writes on demand. The file is
    /// handed over in a temporary place that is gone the moment the callback
    /// returns, so it is staged here and now rather than referenced.
    init?(promisedFileAt temporaryURL: URL, suggestedName: String? = nil) {
        let id = UUID()
        guard let staged = ShelfStagingService.shared.stageFileSync(
            sourceURL: temporaryURL,
            itemID: id,
            named: suggestedName ?? temporaryURL.lastPathComponent
        ) else {
            return nil
        }
        self.id = id
        // No source URL: the one it came from has already ceased to exist,
        // and `url` is meant to be a stable identity.
        url = nil
        textContent = nil
        type = .file
        name = staged.lastPathComponent
        stagedURL = staged
        dateAdded = Date()
    }

    var imageContent: NSImage? {
        guard type == .image, let url = resolvedURL else { return nil }
        return NSImage(contentsOf: url)
    }

    var icon: NSImage {
        switch type {
        case .file:
            if let url = resolvedURL {
                return NSWorkspace.shared.icon(forFile: url.path)
            }
            return NSWorkspace.shared.icon(for: .data)
        case .text:
            return NSImage(systemSymbolName: "doc.text.fill", accessibilityDescription: nil) ?? NSImage()
        case .url:
            return NSImage(systemSymbolName: "link.circle.fill", accessibilityDescription: nil) ?? NSImage()
        case .image:
            return imageContent ?? (NSImage(systemSymbolName: "photo.fill", accessibilityDescription: nil) ?? NSImage())
        }
    }

    /// Size on disk of whatever this item resolves to, or nil for an item
    /// with no file behind it (a text snippet, a link). Split out from
    /// `fileSizeDescription` so totals can be summed — see
    /// `ShelfItemSummary`.
    var sizeInBytes: Int64? {
        resolvedURL.flatMap(FileSize.bytes(at:))
    }

    /// What this item contributes when a shelf with no files in it is
    /// dragged out as text — the link for a URL, the snippet for text, and
    /// nothing for anything with a file behind it.
    var textForDragOut: String? {
        switch type {
        case .url: url?.absoluteString
        case .text: textContent
        case .file, .image: nil
        }
    }

    var fileSizeDescription: String {
        guard let size = sizeInBytes else {
            if let text = textContent {
                return String(localized: "\(text.count) chars")
            }
            return ""
        }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    /// `fileSizeDescription`, plus the pixel size for a picture.
    var detailDescription: String {
        let dimensions = type == .file || type == .image ? resolvedURL.flatMap(ImageDimensions.pixelSize(at:)) : nil
        return ShelfItemSummary.detail(size: fileSizeDescription, dimensions: dimensions)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: ShelfItem, rhs: ShelfItem) -> Bool {
        lhs.id == rhs.id
    }
}

/// How much a file or folder holds, remembered per path.
///
/// A folder's own attributes give the size of its directory entry — a few
/// kilobytes whatever is inside — so a folder is summed over its contents,
/// the way Finder reports it. That walk is too slow to repeat on every render
/// of a row, which is where sizes are read, so each path is measured once:
/// staged copies don't change in place, and a rename gives a new path.
nonisolated enum FileSize {
    /// NSCache is thread-safe; it just isn't annotated Sendable.
    private nonisolated(unsafe) static let cache = NSCache<NSString, NSNumber>()

    static func bytes(at url: URL) -> Int64? {
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) {
            return cached.int64Value
        }
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) else { return nil }

        let size: Int64
        if values.isDirectory == true {
            let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
            let contents = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys)
            size = (contents?.allObjects as? [URL] ?? []).reduce(0) { total, file in
                guard let fileValues = try? file.resourceValues(forKeys: Set(keys)), fileValues.isRegularFile == true else { return total }
                return total + Int64(fileValues.fileSize ?? 0)
            }
        } else {
            size = Int64(values.fileSize ?? 0)
        }
        cache.setObject(NSNumber(value: size), forKey: key)
        return size
    }
}
