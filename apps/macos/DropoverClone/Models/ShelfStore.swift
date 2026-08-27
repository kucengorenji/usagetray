import Foundation
import Combine

/// Single source of truth for the items staged on a shelf.
///
/// `@Published` is what SwiftUI actually listens to — a plain `var` behind a
/// custom `Binding(get:set:)` (the previous approach) never notifies the view
/// hierarchy that anything changed, so the shelf UI silently stopped updating
/// no matter how many items were added.
final class ShelfStore: ObservableObject {
    @Published private(set) var items: [ShelfItem] = []

    func add(_ item: ShelfItem) {
        guard !contains(item) else { return }
        items.append(item)
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
    }

    func clear() {
        items.removeAll()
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
                return existing.imageContent?.tiffRepresentation == item.imageContent?.tiffRepresentation
            default:
                return false
            }
        }
    }
}
