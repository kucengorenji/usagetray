import AppKit
import Foundation

/// Copies shelf items into a private staging directory
/// (`~/Library/Application Support/DropoverClone/Staging`) so they survive
/// independently of wherever they were dragged from — a Mail attachment's
/// temp file, a browser download that gets cleaned up, etc. — and so the
/// shelf can be persisted and restored across launches (see
/// `ShelfPersistenceService`).
final class ShelfStagingService {
    static let shared = ShelfStagingService()

    let root: URL

    /// Read once at launch — a custom location picked in Settings applies
    /// on the next restart rather than migrating already-staged files live,
    /// which would mean rewriting every open shelf's stagedURL mid-session.
    private init() {
        if let override = AppPreferences.stagingDirectoryOverride {
            root = override.appendingPathComponent("DropoverClone Staging", isDirectory: true)
        } else {
            root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("DropoverClone/Staging", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Copies `sourceURL` (a file or a whole folder) into this item's own
    /// staging subdirectory, preserving its original filename. Synchronous —
    /// callers on the main thread should hop to a background queue first
    /// (see `ShelfStore.stageFileAsync`), since this may copy a large folder.
    func stageFileSync(sourceURL: URL, itemID: UUID) -> URL? {
        let itemDir = root.appendingPathComponent(itemID.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: itemDir, withIntermediateDirectories: true)
            let destination = itemDir.appendingPathComponent(sourceURL.lastPathComponent)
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

    /// Deletes an item's staged subdirectory — called when it's removed from
    /// the shelf so staging doesn't grow unbounded.
    func removeStaged(itemID: UUID) {
        let itemDir = root.appendingPathComponent(itemID.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: itemDir)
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
