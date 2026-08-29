import Foundation

/// Persists the shelf's contents to
/// `~/Library/Application Support/DropoverClone/shelf.json` so it survives
/// quitting and relaunching the app — previously everything lived only in
/// memory and quitting silently dropped every staged item.
final class ShelfPersistenceService {
    static let shared = ShelfPersistenceService()

    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.mikelrisyad.dropover-clone.shelf-persistence")

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DropoverClone", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("shelf.json")
    }

    /// Loads the persisted shelf, dropping any entry whose backing file has
    /// since vanished (staging was cleared by hand, an external disk was
    /// unmounted, ...) rather than surfacing a broken row.
    func load() -> [ShelfItem] {
        guard let data = try? Data(contentsOf: fileURL),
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
            try? data.write(to: self.fileURL, options: .atomic)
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
