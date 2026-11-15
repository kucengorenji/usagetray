import AppKit
import Foundation

/// Copies shelf items into a private staging directory
/// (`~/Library/Application Support/Dropsini/Staging`) so they survive
/// independently of wherever they were dragged from — a Mail attachment's
/// temp file, a browser download that gets cleaned up, etc. — and so the
/// shelf can be persisted and restored across launches (see
/// `ShelfPersistenceService`).
/// Nonisolated and Sendable: it holds nothing but its root, and items are
/// staged from drop-loading queues as well as the main thread.
final nonisolated class ShelfStagingService: Sendable {
    static let shared = ShelfStagingService()

    let root: URL

    /// Read once at launch — a custom location picked in Settings applies
    /// on the next restart rather than migrating already-staged files live,
    /// which would mean rewriting every open shelf's stagedURL mid-session.
    /// Takes its root so a test can point it at a scratch directory. The
    /// shared instance still reads the preference; this is the last of the
    /// services that had no way to be used without touching the user's real
    /// files (`PRD.md` Q3).
    init(root: URL? = nil) {
        self.root = root ?? Self.resolvedRoot(override: AppPreferences.stagingDirectoryOverride)
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    /// Where staging lives for a given override. Static so Settings can show
    /// the same path this service will actually use: the pane used to append
    /// the subdirectory only when the folder had just been picked, and read
    /// the override raw on every later launch — so after a restart it
    /// displayed a directory one level above the real one.
    static func resolvedRoot(override: URL?) -> URL {
        guard let override else {
            return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Dropsini/Staging", isDirectory: true)
        }
        return override.appendingPathComponent("Dropsini Staging", isDirectory: true)
    }

    /// Copies `sourceURL` (a file or a whole folder) into this item's own
    /// staging subdirectory, preserving its original filename. Synchronous —
    /// callers on the main thread should hop to a background queue first
    /// (see `ShelfStore.stageFileAsync`), since this may copy a large folder.
    func stageFileSync(sourceURL: URL, itemID: UUID, named name: String? = nil) -> URL? {
        let itemDir = root.appendingPathComponent(itemID.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: itemDir, withIntermediateDirectories: true)
            let destination = itemDir.appendingPathComponent(Self.sanitizedFilename(name ?? sourceURL.lastPathComponent))
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: sourceURL, to: destination)
            return destination
        } catch {
            Log.shelf.error("Failed to stage \(sourceURL.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    /// Writes an in-memory image out as a PNG in this item's staging
    /// subdirectory. Synchronous — a typical screenshot-sized image encodes
    /// in well under a frame, so this is safe to call directly from
    /// `ShelfItem`'s image initializer.
    func stageImageSync(_ image: NSImage, itemID: UUID) -> URL? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else {
            return nil
        }
        let itemDir = root.appendingPathComponent(itemID.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: itemDir, withIntermediateDirectories: true)
            let destination = itemDir.appendingPathComponent("image.png")
            try png.write(to: destination)
            return destination
        } catch {
            Log.shelf.error("Failed to stage image: \(error.localizedDescription)")
            return nil
        }
    }

    /// Writes dropped bytes out under a name of their own — a web image
    /// arrives as its original JPEG or PNG, so there is nothing to re-encode
    /// and the file keeps a name worth reading when it is dragged back out.
    func stageDataSync(_ data: Data, fileName: String, itemID: UUID) -> URL? {
        let itemDir = root.appendingPathComponent(itemID.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: itemDir, withIntermediateDirectories: true)
            let destination = itemDir.appendingPathComponent(Self.sanitizedFilename(fileName))
            try data.write(to: destination)
            return destination
        } catch {
            Log.shelf.error("Failed to stage dropped data: \(error.localizedDescription)")
            return nil
        }
    }

    /// Deletes an item's staged subdirectory — called when it's removed from
    /// the shelf so staging doesn't grow unbounded.
    func removeStaged(itemID: UUID) {
        let itemDir = root.appendingPathComponent(itemID.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: itemDir)
    }

    /// Deletes staged directories that no live item claims.
    ///
    /// Called at launch, where the only items that exist are the ones
    /// restored onto the default shelf. Everything else in the staging root
    /// belongs to a shelf that no longer exists: extra shelves are
    /// session-only by design, so their copies are orphaned the moment the
    /// app quits, and nothing else ever goes back for them.
    ///
    /// Only ever removes directories named after a UUID — the shape this
    /// service creates — so a staging root the user pointed at something
    /// else can't have unrelated files swept out from under it.
    @discardableResult
    func removeOrphanedStaging(keepingItemIDs liveIDs: Set<UUID>) -> Int {
        Self.sweepOrphans(in: root, keepingItemIDs: liveIDs)
    }

    /// The sweep itself, taking its root as an argument so it can be tested
    /// against a scratch directory rather than the real staging one.
    @discardableResult
    static func sweepOrphans(in root: URL, keepingItemIDs liveIDs: Set<UUID>) -> Int {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        var removed = 0
        for directory in contents {
            let name = directory.lastPathComponent
            guard let id = UUID(uuidString: name), !liveIDs.contains(id) else { continue }
            try? FileManager.default.removeItem(at: directory)
            removed += 1
        }
        if removed > 0 {
            Log.shelf.info("Swept \(removed, privacy: .public) orphaned staging director\(removed == 1 ? "y" : "ies").")
        }
        return removed
    }

    /// Renames a staged file in place (same staging subdirectory), preserving
    /// the original extension if `newBaseName` doesn't already include one.
    /// Returns the new URL, or `currentURL` unchanged if the name didn't
    /// actually change. Only ever touches files inside our own staging
    /// directory — never the user's original source.
    func rename(currentURL: URL, toBaseName newBaseName: String) -> URL? {
        let safeName = Self.sanitizedFilename(newBaseName)
        let ext = currentURL.pathExtension
        let finalName = safeName.contains(".") || ext.isEmpty ? safeName : "\(safeName).\(ext)"
        let destination = currentURL.deletingLastPathComponent().appendingPathComponent(finalName)

        guard destination != currentURL else { return currentURL }

        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: currentURL, to: destination)
            return destination
        } catch {
            Log.shelf.error("Failed to rename staged file: \(error.localizedDescription)")
            return nil
        }
    }

    /// Strips path separators and directory-traversal segments from a
    /// user-supplied name before it's ever used as a filename.
    ///
    /// `rename` accepts free-form text from a TextField — without this, a
    /// name like `../../../../tmp/evil` would have `appendingPathComponent`
    /// happily build a destination outside this item's own staging
    /// subdirectory (and, since the app isn't sandboxed, outside the
    /// staging root entirely), letting a rename silently relocate a file to
    /// an arbitrary writable path instead of just renaming it in place.
    static func sanitizedFilename(_ raw: String) -> String {
        let components = raw
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { $0 != "." && $0 != ".." }
        let joined = components.joined(separator: "-")
        return joined.isEmpty ? "Untitled" : joined
    }
}
