import Foundation

/// Everything about a shelf that outlives the app: its contents, and the
/// name, colour and pin state that make it recognisable when it comes back.
struct PersistedShelf: Codable {
    var id: UUID
    var name: String
    var hasCustomName: Bool
    var isPinned: Bool
    var colourName: String?
    /// nil when the shelf floats free. Decoded leniently so a file written
    /// before docking existed still loads.
    var dockedEdge: ShelfDock.Edge?
    var items: [ShelfItem]
}

/// Persists shelves to
/// `~/Library/Application Support/DropoverClone/shelves.json` so they survive
/// quitting and relaunching.
///
/// Every shelf is saved now, not only the first. Extra shelves used to be
/// session-only by design — they existed to give you another surface to drag
/// into *right now*. Once the status menu started listing them and closed
/// ones could be reopened, being the only thing that evaporated at quit made
/// them the odd part rather than the light one.
final class ShelfPersistenceService {
    static let shared = ShelfPersistenceService()

    private let fileURL: URL
    /// The pre-2.2 single-shelf file, read once so nothing is lost on upgrade.
    private let legacyURL: URL
    private let queue = DispatchQueue(label: "com.mikelrisyad.dropover-clone.shelf-persistence")

    init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DropoverClone", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("shelves.json")
        legacyURL = dir.appendingPathComponent("shelf.json")
    }

    // MARK: - Every shelf

    /// Loads every persisted shelf, dropping items whose backing file has
    /// vanished, and shelves left with nothing in them.
    func loadShelves() -> [PersistedShelf] {
        let stored = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([PersistedShelf].self, from: $0) }
        if let stored {
            return stored
                .map { shelf in
                    var shelf = shelf
                    shelf.items = shelf.items.filter(Self.stillExists)
                    return shelf
                }
                .filter { !$0.items.isEmpty }
        }

        // First launch after the upgrade: carry the old single shelf over.
        let legacy = load()
        guard !legacy.isEmpty else { return [] }
        Log.shelf.info("Migrating \(legacy.count, privacy: .public) item(s) from the pre-2.2 shelf file.")
        return [PersistedShelf(
            id: UUID(),
            name: "Shelf",
            hasCustomName: false,
            isPinned: false,
            colourName: nil,
            dockedEdge: nil,
            items: legacy
        )]
    }

    func saveShelves(_ shelves: [PersistedShelf]) {
        queue.async {
            guard let data = try? JSONEncoder().encode(shelves) else { return }
            try? data.write(to: self.fileURL, options: .atomic)
        }
    }

    private static func stillExists(_ item: ShelfItem) -> Bool {
        switch item.type {
        case .text, .url:
            return true
        case .file, .image:
            guard let url = item.resolvedURL else { return false }
            return FileManager.default.fileExists(atPath: url.path)
        }
    }

    // MARK: - The pre-2.2 single-shelf file

    /// Loads the persisted shelf, dropping any entry whose backing file has
    /// since vanished (staging was cleared by hand, an external disk was
    /// unmounted, ...) rather than surfacing a broken row.
    func load() -> [ShelfItem] {
        guard let data = try? Data(contentsOf: legacyURL),
              let items = try? JSONDecoder().decode([ShelfItem].self, from: data)
        else {
            return []
        }
        return items.filter { item in
            switch item.type {
            case .text, .url:
                return true
            case .file, .image:
                guard let url = item.resolvedURL else { return false }
                return FileManager.default.fileExists(atPath: url.path)
            }
        }
    }

    /// Fire-and-forget save on a background queue — called after every
    /// mutation, so there's no explicit "save on quit" step to forget.
    func save(_ items: [ShelfItem]) {
        queue.async {
            guard let data = try? JSONEncoder().encode(items) else { return }
            try? data.write(to: self.legacyURL, options: .atomic)
        }
    }

    /// Waits for any queued save to reach disk.
    ///
    /// `save` returning doesn't mean the write happened, so quitting right
    /// after a drop, rename or delete could lose it — the process went away
    /// with the write still sitting on this queue. Called from
    /// `applicationWillTerminate`, where blocking briefly is the point.
    func flush() {
        queue.sync {}
    }
}
