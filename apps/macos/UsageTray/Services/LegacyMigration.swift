import Foundation

/// Carries shelves and settings over from before the app was called
/// Dropsini.
///
/// It used to be "DropoverClone", with the bundle ID
/// `com.mikelrisyad.dropover-clone`, and everything it kept lives under
/// that name: the support folder (shelves, staged files, archives, traces)
/// and that defaults domain. A new bundle ID starts from nothing, so without
/// this every shelf and setting would silently vanish on the first launch
/// under the new name.
///
/// Staged files are referenced by absolute path from `shelves.json`, so
/// moving the folder isn't enough on its own: the paths are rewritten too,
/// or every restored item would point at a folder that no longer exists and
/// be dropped at load.
enum LegacyMigration {
    static let legacyBundleID = "com.mikelrisyad.dropover-clone"
    static let legacyFolderName = "DropoverClone"
    static let legacyStagingFolderName = "DropoverClone Staging"
    static let folderName = "Dropsini"
    static let stagingFolderName = "Dropsini Staging"

    /// Once per process, before anything reads the support folder or the
    /// defaults — see `AppDelegate`, whose first stored property this is.
    static let runOnce: Void = run()

    private static func run() {
        guard let domain = Bundle.main.bundleIdentifier, domain != legacyBundleID else { return }
        // First: the custom staging location, if any, is itself a setting.
        migrateDefaults(from: legacyBundleID, to: domain)

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let oldFolder = support.appendingPathComponent(legacyFolderName, isDirectory: true)
        let newFolder = support.appendingPathComponent(folderName, isDirectory: true)
        guard migrateFolder(from: oldFolder, to: newFolder) else { return }
        Log.app.info("Moved data from \(legacyFolderName, privacy: .public) to \(folderName, privacy: .public)")

        var moves = [(oldFolder, newFolder)]
        // A custom staging location keeps its parent; only the folder made
        // inside it was named after the app.
        if let custom = AppPreferences.stagingDirectoryOverride {
            let oldStaging = custom.appendingPathComponent(legacyStagingFolderName, isDirectory: true)
            let newStaging = custom.appendingPathComponent(stagingFolderName, isDirectory: true)
            if migrateFolder(from: oldStaging, to: newStaging) {
                moves.append((oldStaging, newStaging))
            }
        }
        for file in ["shelves.json", "shelf.json"] {
            rewritePaths(in: newFolder.appendingPathComponent(file), moves: moves)
        }
    }

    /// Moves `old` to `new`. If something already made `new`, merges into
    /// it instead, never overwriting what is there. Returns whether there
    /// was anything to move.
    @discardableResult
    static func migrateFolder(from old: URL, to new: URL, fileManager: FileManager = .default) -> Bool {
        guard fileManager.fileExists(atPath: old.path) else { return false }
        if !fileManager.fileExists(atPath: new.path) {
            try? fileManager.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fileManager.moveItem(at: old, to: new)) != nil { return true }
        }

        let entries = (try? fileManager.contentsOfDirectory(at: old, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for entry in entries {
            let destination = new.appendingPathComponent(entry.lastPathComponent)
            if fileManager.fileExists(atPath: destination.path) {
                let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDirectory {
                    migrateFolder(from: entry, to: destination, fileManager: fileManager)
                }
                continue
            }
            try? fileManager.moveItem(at: entry, to: destination)
        }
        // Left behind only if something couldn't be moved.
        if (try? fileManager.contentsOfDirectory(atPath: old.path))?.isEmpty == true {
            try? fileManager.removeItem(at: old)
        }
        return true
    }

    /// Points every path under an old folder at the new one, in whichever
    /// form the file has it: a file URL as `JSONEncoder` writes it (slashes
    /// escaped, spaces percent-encoded), or a plain path.
    static func rewritePaths(in file: URL, moves: [(from: URL, to: URL)]) {
        guard let original = try? String(contentsOf: file, encoding: .utf8) else { return }
        var text = original
        for move in moves {
            let forms = [
                (move.from.absoluteString, move.to.absoluteString),
                (move.from.path + "/", move.to.path + "/")
            ]
            for (old, new) in forms {
                text = text.replacingOccurrences(of: old, with: new)
                text = text.replacingOccurrences(of: escaped(old), with: escaped(new))
            }
        }
        guard text != original else { return }
        try? text.write(to: file, atomically: true, encoding: .utf8)
    }

    private static func escaped(_ string: String) -> String {
        string.replacingOccurrences(of: "/", with: "\\/")
    }

    /// Copies every setting from the old domain that the new one doesn't
    /// have yet. Once: a setting changed under the new name is never
    /// overwritten by the old one on a later launch.
    static func migrateDefaults(from legacy: String, to domain: String, defaults: UserDefaults = .standard) {
        let flag = "migratedFromLegacyDefaults"
        var current = defaults.persistentDomain(forName: domain) ?? [:]
        guard current[flag] == nil, let old = defaults.persistentDomain(forName: legacy) else { return }
        for (key, value) in old where current[key] == nil {
            current[key] = value
        }
        current[flag] = true
        defaults.setPersistentDomain(current, forName: domain)
    }
}
