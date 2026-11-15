import AppKit
import UniformTypeIdentifiers

/// Turns the `NSItemProvider`s of a drop into `ShelfItem`s.
///
/// Split out of `ShelfView` because it has one job and no view state, and
/// because the ordering guarantee below is worth testing on its own.
/// Nonisolated as a whole: `NSItemProvider` and file-promise callbacks
/// arrive on background queues. The two public entry points hand their
/// result back on the main actor.
nonisolated enum ShelfDropLoader {
    /// Loads every provider in a drop *before* handing any of them back, so
    /// the rows land in the order the files were dragged. Adding each one
    /// from its own load callback (the previous approach) meant the order
    /// was whatever the loads happened to finish in — dropping the same five
    /// files twice could produce two different orderings.
    ///
    /// `completion` runs on the main queue, since it feeds `ShelfStore`.
    static func loadItems(from providers: [NSItemProvider], completion: @escaping @MainActor ([ShelfItem]) -> Void) {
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
            MainActor.assumeIsolated { completion(collector.orderedItems) }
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
    @MainActor
    static func loadItems(from pasteboard: NSPasteboard, completion: @escaping @MainActor ([ShelfItem]) -> Void) {
        // Promised files first, and on their own: the browser advertises the
        // picture's type with no bytes behind it, and only claiming the
        // promise makes the source write them. `NSItemProvider` — which is
        // all SwiftUI's `.onDrop` hands over — cannot claim one, which is why
        // a dragged web image reported "Cannot load representation of type
        // com.compuserve.gif" and vanished.
        let promises = (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]) ?? []
        if !promises.isEmpty {
            let promised = promises.flatMap(\.fileNames).joined(separator: ", ")
            Log.shelf.info("Claiming \(promises.count, privacy: .public) promised file(s): [\(promised, privacy: .public)]")
            claim(promises, completion: completion)
            return
        }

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

    /// Asks the source to write the files it promised, and stages what
    /// arrives. The destination is temporary and swept afterwards — the
    /// staged copies are what the shelf keeps.
    ///
    /// **Must be reached synchronously from `performDragOperation`.** AppKit
    /// enforces it: `receivePromisedFiles` raises
    /// "can only be called during -prepareForDragOperation:,
    /// -performDragOperation:, and -concludeDragOperation:" anywhere else —
    /// which is also why this can't be covered by a test, and why the drop
    /// path logs what it was handed instead.
    private static func claim(_ receivers: [NSFilePromiseReceiver], completion: @escaping @MainActor ([ShelfItem]) -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UsageTray-promises-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let queue = OperationQueue()
        let group = DispatchGroup()
        let collected = PromiseCollector()

        for receiver in receivers {
            // One callback per promised file; `fileNames` is how many to
            // expect, and an empty list still promises one.
            for _ in 0 ..< max(receiver.fileNames.count, 1) {
                group.enter()
            }
            receiver.receivePromisedFiles(atDestination: directory, options: [:], operationQueue: queue) { url, error in
                defer { group.leave() }
                guard error == nil else {
                    Log.shelf.warning("A promised file didn't arrive: \(error?.localizedDescription ?? "", privacy: .public)")
                    return
                }
                collected.add(ShelfItem(promisedFileAt: url))
            }
        }

        // A source that never answers must not leave the drop hanging — the
        // shelf is holding a pending count open while this runs.
        DispatchQueue.global(qos: .userInitiated).async {
            _ = group.wait(timeout: .now() + promiseTimeout)
            let items = collected.items
            try? FileManager.default.removeItem(at: directory)
            DispatchQueue.main.async { completion(items) }
        }
    }

    /// Long enough for a large photo to be exported, short enough that a
    /// source which never answers doesn't wedge the shelf.
    private static let promiseTimeout: TimeInterval = 30

    /// The picture on a pasteboard, as the bytes the source actually had.
    ///
    /// A copied or dragged web image carries its own JPEG or PNG. Reading it
    /// as an `NSImage` and re-encoding would lose the original file and its
    /// name for no gain.
    private static func imageOnPasteboard(_ pasteboard: NSPasteboard) -> (data: Data, fileName: String)? {
        guard let item = pasteboard.pasteboardItems?.first else { return nil }

        let suggested = sourceName(on: pasteboard)
        for pasteboardType in imageTypes(on: item, preferring: suggested) {
            guard let type = UTType(pasteboardType.rawValue),
                  let data = item.data(forType: pasteboardType), !data.isEmpty
            else {
                continue
            }
            let name = imageFileName(suggested: suggested, type: type)
            Log.shelf.info("Staging \(pasteboardType.rawValue, privacy: .public) bytes as \(name, privacy: .public)")
            return (data, name)
        }
        return nil
    }

    /// The image types on a pasteboard, best first.
    ///
    /// A copied GIF is offered as both `com.compuserve.gif` and
    /// `public.tiff`, and macOS's TIFF is one flattened frame — so taking
    /// whichever came first gave a still picture in a file called `.gif`.
    /// The source's own format wins: the one its file name says, then
    /// anything that isn't TIFF, then TIFF.
    private static func imageTypes(on item: NSPasteboardItem, preferring name: String?) -> [NSPasteboard.PasteboardType] {
        let images = item.types.filter { UTType($0.rawValue)?.conforms(to: .image) == true }
        let wanted = name.map { ($0 as NSString).pathExtension.lowercased() } ?? ""

        return images.sorted { first, second in
            rank(first, matching: wanted) < rank(second, matching: wanted)
        }
    }

    private static func rank(_ pasteboardType: NSPasteboard.PasteboardType, matching wantedExtension: String) -> Int {
        guard let type = UTType(pasteboardType.rawValue) else { return 3 }
        let extensions = (type.tags[.filenameExtension] ?? []).map { $0.lowercased() }
        if !wantedExtension.isEmpty, extensions.contains(wantedExtension) { return 0 }
        return type.conforms(to: .tiff) ? 2 : 1
    }

    /// What a web image was called where it came from, if the pasteboard
    /// says so anywhere.
    ///
    /// The link to the image is the obvious place, but a copied image often
    /// has no link on the pasteboard at all — only the fragment of HTML the
    /// browser copied alongside it, which still carries the `src` the
    /// picture came from. Without that second look every pasted image was
    /// called `Image.png`, so a shelf of them was a row of identical names.
    private static func sourceName(on pasteboard: NSPasteboard) -> String? {
        if let string = pasteboard.string(forType: .URL), let name = fileName(inURLString: string) {
            return name
        }
        let htmlTypes: [NSPasteboard.PasteboardType] = [.init("org.chromium.image-html"), .html]
        for type in htmlTypes {
            if let html = pasteboard.string(forType: type), let name = imageName(inHTML: html) {
                return name
            }
        }
        return nil
    }

    /// The file name in the first `src="…"` of a fragment of HTML.
    static func imageName(inHTML html: String) -> String? {
        guard let attribute = html.range(of: "src\\s*=\\s*[\"'][^\"']+[\"']", options: .regularExpression) else { return nil }
        let value = html[attribute]
            .drop { $0 != "\"" && $0 != "'" }
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return fileName(inURLString: value)
    }

    /// The last path component of a URL, when it is a name rather than a
    /// slash or a pile of base64.
    private static func fileName(inURLString string: String) -> String? {
        guard let url = URL(string: string), url.scheme != "data" else { return nil }
        let name = url.lastPathComponent
        guard !name.isEmpty, name != "/" else { return nil }
        return name
    }

    /// Named after the file it came from wherever that is knowable, and
    /// after the moment it arrived when it isn't — never a fixed `Image.png`,
    /// which gave every pasted picture on a shelf the same name.
    ///
    /// The name itself is left exactly as the source had it. It is only ever
    /// given the extension its bytes actually are, so the staged copy opens
    /// and drags back out as what it is.
    static func imageFileName(suggested: String?, type: UTType, date: Date = Date()) -> String {
        let ext = type.preferredFilenameExtension ?? "png"
        guard let suggested, !suggested.isEmpty else {
            return "Image \(arrivalFormatter.string(from: date)).\(ext)"
        }

        let existing = (suggested as NSString).pathExtension.lowercased()
        guard !existing.isEmpty else { return "\(suggested).\(ext)" }

        // `.jpg` and `.jpeg` are both JPEG, so a name that already says what
        // the bytes are keeps exactly the name it came with.
        let extensions = (type.tags[.filenameExtension] ?? []).map { $0.lowercased() }
        guard !extensions.contains(existing) else { return suggested }

        // The name disagrees with the bytes — which happens when a source
        // offers a GIF's link beside a flattened TIFF. The file is named
        // after what is actually in it.
        return "\((suggested as NSString).deletingPathExtension).\(ext)"
    }

    /// Reads as a time, and sorts as one — the same shape as a screenshot's.
    private static let arrivalFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter
    }()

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
    private static func loadItem(from provider: NSItemProvider, completion: @escaping @Sendable (ShelfItem?) -> Void) {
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
                    loadText(from: provider) { item in
                        if let item {
                            completion(item)
                            return
                        }
                        // Last, not earlier: `NSItemProvider` will happily
                        // synthesise a file out of a text or link
                        // representation, so asking for one before the text
                        // branch turned every dropped snippet into a .txt.
                        loadPromisedFile(from: provider) { item in
                            if item == nil {
                                let offered = provider.registeredTypeIdentifiers.joined(separator: ", ")
                                Log.shelf.warning("Nothing staged from a dropped provider offering [\(offered, privacy: .public)]")
                            }
                            completion(item)
                        }
                    }
                }
            }
        }
    }

    private static func loadFile(from provider: NSItemProvider, completion: @escaping @Sendable (ShelfItem?) -> Void) {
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
    ///
    /// Asks for the **file** first, not the data. A picture dragged out of a
    /// browser is a *promise*: the bytes don't exist yet, and asking for a
    /// data representation fails outright with "Cannot load representation of
    /// type public.jpeg" — which is exactly how a Pinterest image reached the
    /// shelf and was then dropped on the floor. Asking for a file
    /// representation is what makes the source produce it.
    private static func loadImage(from provider: NSItemProvider, completion: @escaping @Sendable (ShelfItem?) -> Void) {
        // The concrete type, not `public.image`: it is what says whether the
        // bytes are a JPEG or a PNG, and so what the staged file is called.
        guard let identifier = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }),
              let type = UTType(identifier)
        else {
            completion(nil)
            return
        }

        // The URL is only valid inside this callback — the file is gone by
        // the time it returns — so the bytes are read here and staged from
        // memory.
        _ = provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, error in
            if let url, let data = try? Data(contentsOf: url), !data.isEmpty {
                // A promised file arrives under the name the source gave it,
                // which is usually better than anything else we have.
                let suggested = provider.suggestedName ?? url.lastPathComponent
                completion(ShelfItem(imageData: data, fileName: imageFileName(suggested: suggested, type: type)))
                return
            }
            Log.shelf.info("No file representation for \(identifier, privacy: .public) (\(error?.localizedDescription ?? "no error", privacy: .public)) — trying its data.")
            loadImageData(from: provider, identifier: identifier, type: type, completion: completion)
        }
    }

    /// The other half: an image that *is* already bytes — a screenshot
    /// dragged from another app, an image pasted in.
    private static func loadImageData(
        from provider: NSItemProvider,
        identifier: String,
        type: UTType,
        completion: @escaping @Sendable (ShelfItem?) -> Void
    ) {
        provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, error in
            guard let data, !data.isEmpty else {
                Log.shelf.warning("Image data for \(identifier, privacy: .public) came back empty: \(error?.localizedDescription ?? "no error", privacy: .public)")
                completion(nil)
                return
            }
            completion(ShelfItem(
                imageData: data,
                fileName: imageFileName(suggested: provider.suggestedName, type: type)
            ))
        }
    }

    /// Anything else the source will write for us on request: a photo
    /// dragged out of Photos, a Mail attachment, a file that exists only
    /// once someone asks for it. None of those is a file URL until it is
    /// claimed, which is why they used to land as nothing at all.
    private static func loadPromisedFile(from provider: NSItemProvider, completion: @escaping @Sendable (ShelfItem?) -> Void) {
        guard let identifier = provider.registeredTypeIdentifiers.first(where: { UTType($0) != nil }) else {
            completion(nil)
            return
        }
        _ = provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
            guard let url else {
                completion(nil)
                return
            }
            completion(ShelfItem(promisedFileAt: url, suggestedName: provider.suggestedName))
        }
    }

    /// A web link — dragged from a browser's address bar, or a link in a
    /// page. It conforms to `.url` but not to `.fileURL`.
    private static func loadLink(from provider: NSItemProvider, completion: @escaping @Sendable (ShelfItem?) -> Void) {
        guard provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) else {
            completion(nil)
            return
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            completion(url.map { ShelfItem(url: $0) })
        }
    }

    private static func loadText(from provider: NSItemProvider, completion: @escaping @Sendable (ShelfItem?) -> Void) {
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
private final nonisolated class DropCollector: @unchecked Sendable {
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

/// Gathers promised files as they arrive, off however many queues the
/// sources use.
private final nonisolated class PromiseCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var staged: [ShelfItem] = []

    func add(_ item: ShelfItem?) {
        guard let item else { return }
        lock.lock()
        defer { lock.unlock() }
        staged.append(item)
    }

    var items: [ShelfItem] {
        lock.lock()
        defer { lock.unlock() }
        return staged
    }
}

/// `NSItemProvider` is built to be handed between threads and processes; the
/// SDK just doesn't annotate it, and its load callbacks run on background
/// queues that need to keep asking it for the next representation.
extension NSItemProvider: @retroactive @unchecked Sendable {}
