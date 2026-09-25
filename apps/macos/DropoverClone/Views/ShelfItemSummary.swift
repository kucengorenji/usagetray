import Foundation

/// Describes a shelf's contents the way Dropover's header does — "11
/// Images", "2 Documents", "Selected: 3 Images · 22,3 MB".
///
/// Pure functions over the items so the wording rules are unit-testable
/// without standing up any view.
enum ShelfItemSummary {
    /// e.g. "11 Images", "1 Document", "4 Items", "Empty".
    static func title(for items: [ShelfItem]) -> String {
        guard !items.isEmpty else { return "Empty" }
        return "\(items.count) \(noun(for: items, plural: items.count != 1))"
    }

    /// The line under the title: the total size, or what's selected when
    /// there is a selection.
    static func subtitle(for items: [ShelfItem], selectedIDs: Set<ShelfItem.ID>) -> String {
        let selected = items.filter { selectedIDs.contains($0.id) }
        guard !selected.isEmpty else {
            return sizeDescription(of: items)
        }
        return "Selected: \(selected.count) \(noun(for: selected, plural: selected.count != 1)) · \(sizeDescription(of: selected))"
    }

    /// The noun for a homogeneous set of items, falling back to the generic
    /// one as soon as the types differ — "3 Items" is honest where "3
    /// Documents" would be wrong.
    static func noun(for items: [ShelfItem], plural: Bool) -> String {
        let types = Set(items.map(\.type))
        let singular = switch types.count == 1 ? types.first : nil {
        case .image: "Image"
        case .file: "Document"
        case .url: "Link"
        case .text: "Snippet"
        case nil: "Item"
        }
        return plural ? singular + "s" : singular
    }

    /// The line under a single item: its size, and for a picture its
    /// dimensions too — "159 KB • 735×1105", as Dropover puts it.
    static func detail(size: String, dimensions: CGSize?) -> String {
        guard let dimensions else { return size }
        let pixels = ImageDimensions.description(of: dimensions)
        return size.isEmpty ? pixels : "\(size) • \(pixels)"
    }

    static func totalSize(of items: [ShelfItem]) -> Int64 {
        items.reduce(0) { $0 + ($1.sizeInBytes ?? 0) }
    }

    static func sizeDescription(of items: [ShelfItem]) -> String {
        let total = totalSize(of: items)
        guard total > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}
