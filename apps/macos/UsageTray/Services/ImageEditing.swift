import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Making a picture smaller before sending it on — Dropover's resize action.
enum ImageResize: Hashable, Identifiable {
    /// A fraction of the picture's own size.
    case scale(Double)
    /// The longest side, in pixels.
    case longestSide(Int)

    static let presets: [ImageResize] = [.scale(0.5), .scale(0.25), .longestSide(2048), .longestSide(1024), .longestSide(512)]

    var id: String {
        suffix
    }

    var displayName: String {
        switch self {
        case let .scale(factor): String(localized: "\(Int((factor * 100).rounded()))%")
        case let .longestSide(pixels): String(localized: "\(pixels) px (longest side)")
        }
    }

    /// What the copy is called after: "photo (50%).jpg", "photo (1024px).jpg".
    var suffix: String {
        switch self {
        case let .scale(factor): "\(Int((factor * 100).rounded()))%"
        case let .longestSide(pixels): "\(pixels)px"
        }
    }

    /// The longest side the copy should have, or nil when that would not
    /// make it any smaller — a resize never enlarges.
    func targetLongestSide(for size: CGSize) -> Int? {
        let current = Int(max(size.width, size.height))
        let target = switch self {
        case let .scale(factor): Int((Double(current) * factor).rounded())
        case let .longestSide(pixels): pixels
        }
        guard target > 0, target < current else { return nil }
        return target
    }
}

enum ImageEditing {
    enum ResizeError: Error {
        case notAnImage
        case alreadySmaller
        case couldNotWrite
    }

    /// Writes a smaller copy of an image item beside the original, in the
    /// same format where that format can be written, and returns it for the
    /// caller to put on the shelf. The original is left alone.
    static func resize(_ item: ShelfItem, to preset: ImageResize) -> Result<URL, ResizeError> {
        guard let url = item.resolvedURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let size = ImageDimensions.pixelSize(at: url)
        else {
            return .failure(.notAnImage)
        }
        guard let longest = preset.targetLongestSide(for: size) else { return .failure(.alreadySmaller) }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longest
        ]
        guard let resized = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return .failure(.notAnImage)
        }

        // Its own format if ImageIO can write it (JPEG, PNG, HEIC, TIFF…);
        // PNG otherwise, rather than failing.
        let writable = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        let sourceType = CGImageSourceGetType(source) as String?
        let type = sourceType.flatMap { writable.contains($0) ? UTType($0) : nil } ?? .png
        let ext = type == UTType(filenameExtension: url.pathExtension) ? url.pathExtension : (type.preferredFilenameExtension ?? "png")
        let destination = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) (\(preset.suffix))")
            .appendingPathExtension(ext)

        guard let writer = CGImageDestinationCreateWithURL(destination as CFURL, type.identifier as CFString, 1, nil) else {
            return .failure(.couldNotWrite)
        }
        CGImageDestinationAddImage(writer, resized, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { return .failure(.couldNotWrite) }
        return .success(destination)
    }
}

/// Annotating a picture with the system's own Markup editor — the one
/// Finder's Quick Actions and Quick Look use — rather than a drawing tool
/// of our own.
///
/// The editor is a share extension. It is shown as a sheet on the shelf's
/// panel, and hands back the edited picture when Done is pressed; the
/// result lands on the shelf as a new item beside the original.
final class ImageMarkup: NSObject, NSSharingServiceDelegate {
    static let serviceName = NSSharingService.Name("com.apple.MarkupUI.Markup")

    static var isAvailable: Bool {
        NSSharingService(named: serviceName) != nil
    }

    /// The session in flight. The service holds its delegate weakly, so
    /// something has to keep it alive until the editor closes.
    private static var current: ImageMarkup?

    private weak var window: NSWindow?
    private let completion: @MainActor (URL) -> Void

    private init(window: NSWindow?, completion: @escaping @MainActor (URL) -> Void) {
        self.window = window
        self.completion = completion
    }

    /// Returns false if the editor couldn't be opened for this file.
    @discardableResult
    static func edit(_ url: URL, in window: NSWindow?, completion: @escaping @MainActor (URL) -> Void) -> Bool {
        guard let service = NSSharingService(named: serviceName), service.canPerform(withItems: [url]) else { return false }
        let session = ImageMarkup(window: window, completion: completion)
        current = session
        service.delegate = session
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: [url])
        return true
    }

    func sharingService(
        _ sharingService: NSSharingService,
        sourceWindowForShareItems items: [Any],
        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>
    ) -> NSWindow? {
        window
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        defer { Self.current = nil }
        // The edited picture comes back as a file URL — directly, or inside
        // an item provider — in a temporary place that won't last.
        for item in items {
            if let url = item as? URL, url.isFileURL {
                deliver(url)
                return
            }
            if let provider = item as? NSItemProvider, provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { [completion] url, _ in
                    guard let url, let kept = Self.keep(url) else { return }
                    DispatchQueue.main.async { completion(kept) }
                }
                return
            }
        }
        Log.actions.warning("Markup finished but handed back nothing usable")
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        Self.current = nil
    }

    private func deliver(_ url: URL) {
        guard let kept = Self.keep(url) else { return }
        completion(kept)
    }

    /// Copies the edited file somewhere that outlives the editor, named as
    /// an edit of the original.
    private nonisolated static func keep(_ url: URL) -> URL? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UsageTray-markup-\(UUID().uuidString)", isDirectory: true)
        let name = "\(url.deletingPathExtension().lastPathComponent) (Markup).\(url.pathExtension.isEmpty ? "png" : url.pathExtension)"
        let destination = directory.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            Log.actions.error("Couldn't keep the marked-up picture: \(error.localizedDescription)")
            return nil
        }
    }
}
