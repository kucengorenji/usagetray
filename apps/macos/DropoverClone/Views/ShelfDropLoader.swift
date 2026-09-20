import AppKit
import UniformTypeIdentifiers

/// Turns the `NSItemProvider`s of a drop into `ShelfItem`s.
///
/// Split out of `ShelfView` because it has one job and no view state, and
/// because the ordering guarantee below is worth testing on its own.
enum ShelfDropLoader {
    /// Loads every provider in a drop *before* handing any of them back, so
    /// the rows land in the order the files were dragged. Adding each one
    /// from its own load callback (the previous approach) meant the order
    /// was whatever the loads happened to finish in — dropping the same five
    /// files twice could produce two different orderings.
    ///
    /// `completion` runs on the main queue, since it feeds `ShelfStore`.
    static func loadItems(from providers: [NSItemProvider], completion: @escaping ([ShelfItem]) -> Void) {
        let collector = DropCollector(count: providers.count)
        let group = DispatchGroup()

        for (index, provider) in providers.enumerated() {
            group.enter()
            loadItem(from: provider) { item in
                collector.set(item, at: index)
                group.leave()
            }
        }

        group.notify(queue: .main) {
            completion(collector.orderedItems)
        }
    }

    /// The same job for an AppKit drag, which arrives as a pasteboard rather
    /// than as `NSItemProvider`s — the menu bar icon and notch targets are
    /// plain `NSView`s, not SwiftUI `.onDrop`.
    ///
    /// The order below mirrors `loadItem(from:)`: a real file wins, then the
    /// picture itself, then a link, then text. A file drag also carries its
    /// path as a string, an image drag also carries the link to it, and a
    /// link drag also carries its title — so reading in this order is what
    /// keeps each of those from being staged as the wrong thing.
    /// `completion` runs on the main queue.
    static func loadItems(from pasteboard: NSPasteboard, completion: @escaping ([ShelfItem]) -> Void) {
        // Read now, on the caller's thread. A drag pasteboard is only
        // guaranteed to hold the drag while `performDragOperation` is running;
        // reading it later from a background queue could find it already
        // gone, and the drop vanished without a word.
        let fileURLs = (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
        let image = fileURLs.isEmpty ? imageOnPasteboard(pasteboard) : nil
        let others = fileURLs.isEmpty && image == nil
            ? pasteboard.readObjects(forClasses: [NSURL.self, NSString.self, NSImage.self]) ?? []
            : []

        // Built on a background queue: staging an image writes it to disk
        // synchronously.
        DispatchQueue.global(qos: .userInitiated).async {
            var items = fileURLs.map { ShelfItem(url: $0) }
            if let image {
                items.append(ShelfItem(imageData: image.data, fileName: image.fileName))
            }
            items += others.compactMap { object -> ShelfItem? in
                switch object {
                case let url as URL: ShelfItem(url: url)
                case let text as String: ShelfItem(text: text)
                case let image as NSImage: ShelfItem(image: image)
                default: nil
                }
            }
            DispatchQueue.main.async {
                completion(items)
            }
        }
    }

    /// The picture on a pasteboard, as the bytes the source actually had.
    ///
    /// A copied or dragged web image carries its own JPEG or PNG. Reading it
    /// as an `NSImage` and re-encoding would lose the original file and its
    /// name for no gain.
    private static func imageOnPasteboard(_ pasteboard: NSPasteboard) -> (data: Data, fileName: String)? {
        guard let item = pasteboard.pasteboardItems?.first else { return nil }

        for pasteboardType in item.types {
            guard let type = UTType(pasteboardType.rawValue), type.conforms(to: .image),
                  let data = item.data(forType: pasteboardType), !data.isEmpty
            else {
                continue
            }
            return (data, imageFileName(suggested: sourceName(on: pasteboard), type: type))
        }
        return nil
    }

    /// What a web image was called where it came from, if the pasteboard says.
    private static func sourceName(on pasteboard: NSPasteboard) -> String? {
        guard let string = pasteboard.string(forType: .URL),
              let name = URL(string: string)?.lastPathComponent,
              !name.isEmpty
        else {
            return nil
        }
        return name
    }

    /// A name with the right extension on it, so the staged copy is a
    /// `.jpg`/`.png` that means something when it is dragged back out — not
    /// another `image.png`.
    static func imageFileName(suggested: String?, type: UTType) -> String {
        let ext = type.preferredFilenameExtension ?? "png"
        guard let suggested, !suggested.isEmpty else { return "Image.\(ext)" }
        guard (suggested as NSString).pathExtension.isEmpty else { return suggested }
        return "\(suggested).\(ext)"
    }

    /// Turns one dropped provider into a `ShelfItem`, calling `completion`
    /// exactly once — including with `nil` for a provider carrying nothing
    /// we can stage, which the caller's `DispatchGroup` depends on to
    /// balance its `enter()`.
    ///
    /// Each stage falls through to the next when it comes up empty, which is
    /// not a formality: an image dragged out of a browser advertises a
    /// *promised* file URL (`com.apple.pasteboard.promised-file-url`, zero
    /// bytes until something claims it) alongside the picture's own data.
    /// Taking the file branch and giving up when it resolved to nothing
    /// dropped the whole item on the floor — which is why images dragged
    /// from a web page never reached the shelf at all.
    private static func loadItem(from provider: NSItemProvider, completion: @escaping (ShelfItem?) -> Void) {
        loadFile(from: provider) { item in
            if let item {
                completion(item)
                return
            }
            // Before the link: a picture dragged out of a page carries both,
            // and the picture is what was dragged.
            loadImage(from: provider) { item in
                if let item {
                    completion(item)
                    return
                }
                loadLink(from: provider) { item in
                    if let item {
                        completion(item)
                        return
                    }
                    loadText(from: provider, completion: completion)
                }
            }
        }
    }

    private static func loadFile(from provider: NSItemProvider, completion: @escaping (ShelfItem?) -> Void) {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else {
            completion(nil)
            return
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url, url.isFileURL else {
                completion(nil)
                return
            }
            completion(ShelfItem(url: url))
        }
    }

    /// Stays off the main thread on purpose: staging an image writes it to
    /// disk synchronously.
    private static func loadImage(from provider: NSItemProvider, completion: @escaping (ShelfItem?) -> Void) {
        // The concrete type, not `public.image`: it is what says whether the
        // bytes are a JPEG or a PNG, and so what the staged file is called.
        guard let identifier = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }),
              let type = UTType(identifier)
        else {
            completion(nil)
            return
        }

        provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, _ in
            guard let data, !data.isEmpty else {
                completion(nil)
                return
            }
            completion(ShelfItem(
                imageData: data,
                fileName: imageFileName(suggested: provider.suggestedName, type: type)
            ))
        }
    }

    /// A web link — dragged from a browser's address bar, or a link in a
    /// page. It conforms to `.url` but not to `.fileURL`.
    private static func loadLink(from provider: NSItemProvider, completion: @escaping (ShelfItem?) -> Void) {
        guard provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) else {
            completion(nil)
            return
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            completion(url.map { ShelfItem(url: $0) })
        }
    }

    private static func loadText(from provider: NSItemProvider, completion: @escaping (ShelfItem?) -> Void) {
        guard provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) else {
            completion(nil)
            return
        }
        _ = provider.loadObject(ofClass: String.self) { text, _ in
            completion(text.map { ShelfItem(text: $0) })
        }
    }
}

/// Collects the results of a multi-item drop by their original index, so
/// they can be staged in the order they were dragged rather than the order
/// their (concurrent, independently-scheduled) loads happen to finish in.
private final class DropCollector {
    private let lock = NSLock()
    private var slots: [ShelfItem?]

    init(count: Int) {
        slots = Array(repeating: nil, count: count)
    }

    func set(_ item: ShelfItem?, at index: Int) {
        lock.lock()
        defer { lock.unlock() }
        slots[index] = item
    }

    /// Drops the providers that yielded nothing, keeping the rest in order.
    var orderedItems: [ShelfItem] {
        lock.lock()
        defer { lock.unlock() }
        return slots.compactMap { $0 }
    }
}
