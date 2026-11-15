import Combine
import CryptoKit
import Foundation

/// Single source of truth for the items staged on a shelf.
///
/// `@Published` is what SwiftUI actually listens to — a plain `var` behind a
/// custom `Binding(get:set:)` (the previous approach) never notifies the view
/// hierarchy that anything changed, so the shelf UI silently stopped updating
/// no matter how many items were added.
final class ShelfStore: ObservableObject {
    @Published private(set) var items: [ShelfItem]

    /// `nil` means "don't persist" — used for the extra, session-only
    /// shelves ShelfManager spins up (see T2.2). They'd otherwise all fight
    /// over the same shelf.json as the default shelf.
    private let persistence: ShelfPersistenceService?

    init(persistence: ShelfPersistenceService? = .shared) {
        self.persistence = persistence
        items = persistence?.load() ?? []
    }

    /// Returns whether it was added — false for something already here.
    @discardableResult
    func add(_ item: ShelfItem) -> Bool {
        guard !contains(item) else {
            // A picture staged on arrival and then turned away left its copy
            // on disk until the next launch sweep. Its directory is keyed by
            // its own ID, so nothing else can be using it.
            if item.type == .image, item.stagedURL != nil {
                ShelfStagingService.shared.removeStaged(itemID: item.id)
            }
            return false
        }
        items.append(item)
        persist()

        // Only an item that has never been staged. One restored at launch, or
        // handed over from another shelf, already has its copy — staging it
        // again re-copied the original over it, undoing a rename and copying
        // every large file once more at each launch.
        if item.type == .file, item.stagedURL == nil {
            stageFileAsync(item)
        }
        return true
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
        ShelfStagingService.shared.removeStaged(itemID: item.id)
        Task { @MainActor in ThumbnailCache.shared.forget(item.id) }
        persist()
    }

    /// Takes an item off this shelf without deleting its staged copy — for
    /// handing it to another shelf, which keeps the same item and so the
    /// same staging directory.
    /// Puts `ids` at `index` (counted in the order as it is now), keeping
    /// their own order among themselves — a reorder by drag.
    func move(_ ids: [ShelfItem.ID], to index: Int) {
        let moving = items.filter { ids.contains($0.id) }
        guard !moving.isEmpty else { return }
        let movingFromBefore = items.prefix(index).filter { ids.contains($0.id) }.count
        var reordered = items.filter { !ids.contains($0.id) }
        reordered.insert(contentsOf: moving, at: min(max(index - movingFromBefore, 0), reordered.count))
        guard reordered.map(\.id) != items.map(\.id) else { return }
        items = reordered
        persist()
    }

    func detach(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
        handedOff.insert(item.id)
        persist()
    }

    /// Items given to another shelf by `detach`. A staging copy still running
    /// when one leaves must not be cleaned up as abandoned: its new shelf owns
    /// that directory now.
    private var handedOff: Set<UUID> = []

    func clear() {
        for item in items {
            ShelfStagingService.shared.removeStaged(itemID: item.id)
            Task { @MainActor [id = item.id] in ThumbnailCache.shared.forget(id) }
        }
        items.removeAll()
        persist()
    }

    /// Renames an item. For `.text`/`.url` items this only changes the
    /// display name; for `.file`/`.image` items it also renames the staged
    /// file on disk (never the user's original source) so the new name
    /// carries through to drag-out, ZIP, Quick Look, etc. No-ops if a
    /// `.file` item hasn't finished staging yet (`stagedURL` still nil) —
    /// renaming the original, not-yet-copied source would mean touching a
    /// file outside our control.
    func rename(_ item: ShelfItem, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = items.firstIndex(where: { $0.id == item.id }) else { return }

        // Read stagedURL from the *live* array entry, not the `item`
        // parameter: a caller can hold a ShelfItem snapshot taken before
        // background staging finished (stagedURL still nil then), and
        // trusting that stale copy would silently no-op a rename that
        // should have gone through by the time the user actually acts on it.
        switch items[index].type {
        case .text, .url:
            items[index].name = trimmed

        case .file, .image:
            guard let currentURL = items[index].stagedURL,
                  let renamedURL = ShelfStagingService.shared.rename(currentURL: currentURL, toBaseName: trimmed)
            else {
                return
            }
            items[index].stagedURL = renamedURL
            items[index].name = renamedURL.lastPathComponent
        }

        persist()
    }

    /// Where every shelf's staging copies run. Serial and shared: an item
    /// handed to another shelf mid-copy is staged into the same directory
    /// again, and two copies into one destination at once would race.
    private static let stagingQueue = DispatchQueue(label: "dev.kucengorenji.usagetray.staging", qos: .utility)

    /// Copies a dropped file's source into our own staging directory in the
    /// background, then swaps the item over to that copy. Keeps the item
    /// resilient to its source disappearing (a Mail attachment's temp file,
    /// a browser download that gets cleaned up, ...) and is what makes it
    /// something `ShelfPersistenceService.load()` can restore across
    /// launches — all without blocking the UI on copying a large file/folder.
    private func stageFileAsync(_ item: ShelfItem) {
        guard let sourceURL = item.url else { return }
        Self.stagingQueue.async { [weak self] in
            guard let stagedURL = ShelfStagingService.shared.stageFileSync(sourceURL: sourceURL, itemID: item.id) else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                guard let index = self.items.firstIndex(where: { $0.id == item.id }) else {
                    if self.handedOff.remove(item.id) != nil {
                        return
                    }
                    // Removed while this copy was still running. remove()/
                    // clear() already ran removeStaged() — before this copy
                    // existed — and they'll never run it again for an item
                    // that's no longer on the shelf, so the copy would sit
                    // in the staging directory forever, unreachable.
                    ShelfStagingService.shared.removeStaged(itemID: item.id)
                    return
                }
                self.items[index].stagedURL = stagedURL
                // The staged copy is stable where the original may not have
                // been, so anything that could only manage a plain icon
                // before gets another go at a real preview.
                ThumbnailCache.shared.retryIfFallback(item.id)
                self.persist()
            }
        }
    }

    private func persist() {
        persistence?.save(items)
    }

    /// Dedup by content, not just by file URL: two dropped file paths that
    /// resolve to the same file, or two drops of the exact same text/image
    /// snippet, shouldn't create duplicate rows.
    private func contains(_ item: ShelfItem) -> Bool {
        items.contains { existing in
            // An item dragged back onto its own shelf arrives as its staged
            // copy, whose path is nothing like the source it was dropped
            // from — so it landed a second time, and was staged again.
            if let newURL = item.url, newURL.isFileURL, let staged = existing.stagedURL,
               staged.standardizedFileURL == newURL.standardizedFileURL
            {
                return true
            }
            switch (existing.type, item.type) {
            case (.url, .url):
                return existing.url == item.url
            case (.file, .file):
                // Two files with no source URL are not the same file. They
                // arrive that way from a promise — a picture dragged out of a
                // browser, a Mail attachment — and comparing nil to nil made
                // the *second* web image dropped on a shelf a duplicate of
                // the first, so it silently never landed.
                if let existingURL = existing.url, let newURL = item.url {
                    return existingURL == newURL
                }
                guard existing.url == nil, item.url == nil else { return false }
                // Dropping the same thing twice should still only count once,
                // and for a staged copy the name and the size are what there
                // is to go on.
                return existing.name == item.name && existing.sizeInBytes == item.sizeInBytes
            case (.text, .text):
                return existing.textContent == item.textContent
            case (.image, .image):
                return isSamePicture(existing, item)
            default:
                return false
            }
        }
    }

    /// Content hashes of pictures already compared, by item. A staged file
    /// doesn't change under its item, so each is read at most once.
    private var pictureHashes: [ShelfItem.ID: SHA256.Digest] = [:]

    /// Two pictures are the same if their bytes are.
    ///
    /// This used to decode and TIFF-encode every picture on the shelf, on
    /// the main thread, on every add. Now sizes are compared first — free,
    /// from the file system — and the bytes are only read, once per item,
    /// when two sizes match.
    private func isSamePicture(_ existing: ShelfItem, _ new: ShelfItem) -> Bool {
        guard let existingSize = existing.sizeInBytes, let newSize = new.sizeInBytes else {
            // Nothing on disk to go by: compare the pictures themselves.
            guard let existingImage = existing.imageContent, let newImage = new.imageContent else { return false }
            return existingImage.tiffRepresentation == newImage.tiffRepresentation
        }
        guard existingSize == newSize, let existingHash = pictureHash(existing), let newHash = pictureHash(new) else {
            return false
        }
        return existingHash == newHash
    }

    private func pictureHash(_ item: ShelfItem) -> SHA256.Digest? {
        if let cached = pictureHashes[item.id] {
            return cached
        }
        guard let url = item.resolvedURL, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let hash = SHA256.hash(data: data)
        pictureHashes[item.id] = hash
        return hash
    }
}
