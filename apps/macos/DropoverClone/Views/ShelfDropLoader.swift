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
    /// The class order matters and mirrors `loadItem(from:)`'s branches: a
    /// file drag also carries a string representation of its path, and a
    /// link dragged out of a browser also carries its title, so asking for
    /// URLs first is what keeps those from being staged as text snippets.
    /// `completion` runs on the main queue.
    static func loadItems(from pasteboard: NSPasteboard, completion: @escaping ([ShelfItem]) -> Void) {
        // Read now, on the caller's thread. A drag pasteboard is only
        // guaranteed to hold the drag while `performDragOperation` is running;
        // reading it later from a background queue could find it already
        // gone, and the drop vanished without a word.
        let objects = pasteboard.readObjects(forClasses: [NSURL.self, NSString.self, NSImage.self]) ?? []
        // Built on a background queue: ShelfItem(image:) writes the PNG into
        // the staging directory synchronously.
        DispatchQueue.global(qos: .userInitiated).async {
            let items: [ShelfItem] = objects.compactMap { object in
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

    /// Turns one dropped provider into a `ShelfItem`, calling `completion`
    /// exactly once — including with `nil` for a provider carrying nothing
    /// we can stage, which the caller's `DispatchGroup` depends on to
    /// balance its `enter()`.
    private static func loadItem(from provider: NSItemProvider, completion: @escaping (ShelfItem?) -> Void) {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                completion(url.map { ShelfItem(url: $0) })
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            // A web link (dragged from a browser's address bar, a link in a
            // page, etc.) conforms to .url but not .fileURL. Without this
            // branch it fell through to the plainText case below and was
            // staged as a plain text snippet instead of a URL item —
            // ShelfItemType.url was reachable in code but never actually
            // produced.
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                completion(url.map { ShelfItem(url: $0) })
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            _ = provider.loadObject(ofClass: String.self) { text, _ in
                completion(text.map { ShelfItem(text: $0) })
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                // Stays off the main thread on purpose: ShelfItem(image:)
                // writes the PNG into the staging directory synchronously.
                guard let data, let image = NSImage(data: data) else {
                    completion(nil)
                    return
                }
                completion(ShelfItem(image: image))
            }
        } else {
            completion(nil)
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
