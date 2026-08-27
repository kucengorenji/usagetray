import Foundation
import Combine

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

    func add(_ item: ShelfItem) {
        guard !contains(item) else { return }
        items.append(item)
        persist()

        if item.type == .file {
            stageFileAsync(item)
        }
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
        ShelfStagingService.shared.removeStaged(itemID: item.id)
        persist()
    }

    func clear() {
        for item in items {
            ShelfStagingService.shared.removeStaged(itemID: item.id)
        }
        items.removeAll()
        persist()
    }

    /// Copies a dropped file's source into our own staging directory in the
    /// background, then swaps the item over to that copy. Keeps the item
    /// resilient to its source disappearing (a Mail attachment's temp file,
    /// a browser download that gets cleaned up, ...) and is what makes it
    /// something `ShelfPersistenceService.load()` can restore across
    /// launches — all without blocking the UI on copying a large file/folder.
    private func stageFileAsync(_ item: ShelfItem) {
        guard let sourceURL = item.url else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let stagedURL = ShelfStagingService.shared.stageFileSync(sourceURL: sourceURL, itemID: item.id) else { return }
            DispatchQueue.main.async {
                guard let self, let index = self.items.firstIndex(where: { $0.id == item.id }) else { return }
                self.items[index].stagedURL = stagedURL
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
            switch (existing.type, item.type) {
            case (.file, .file), (.url, .url):
                return existing.url == item.url
            case (.text, .text):
                return existing.textContent == item.textContent
            case (.image, .image):
                guard let existingImage = existing.imageContent, let newImage = item.imageContent else { return false }
                return existingImage.tiffRepresentation == newImage.tiffRepresentation
            default:
                return false
            }
        }
    }
}
