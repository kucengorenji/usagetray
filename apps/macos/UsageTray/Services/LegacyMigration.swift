import AppKit

/// Carries shelves and settings over from the app's earlier names.
///
/// It was "DropoverClone" (`com.mikelrisyad.dropover-clone`), then "Dropsini"
/// (`com.mikelrisyad.dropsini`), and is UsageTray now. Each name had its own
/// support folder (shelves, the Tray, staged files, archives, traces) and its
/// own defaults domain. A new bundle ID starts from nothing, so without this
/// every shelf and setting would silently vanish on the first launch under
/// the new name.
///
/// Staged files are referenced by absolute path from `shelves.json` and
/// `tray.json`, so moving the folder isn't enough on its own: the paths are
/// rewritten too, or every restored item would point at a folder that no
/// longer exists and be dropped at load.
nonisolated enum LegacyMigration {
    /// One of the app's earlier names, and what it kept under it.
    struct Generation: Equatable, Sendable {
        let bundleID: String
        let folderName: String
        let stagingFolderName: String
    }

    /// Newest first: a setting the newest name has wins over an older one's.
    static let generations = [
        Generation(bundleID: "com.mikelrisyad.dropsini", folderName: "Dropsini", stagingFolderName: "Dropsini Staging"),
        Generation(bundleID: "com.mikelrisyad.dropover-clone", folderName: "DropoverClone", stagingFolderName: "DropoverClone Staging")
    ]

    /// The files that hold staged paths.
    static let pathFiles = ["shelves.json", "shelf.json", "tray.json"]

    /// Once per process, before anything reads the support folder or the
    /// defaults — see `AppDelegate`, whose first stored property this is.
    static let runOnce: Void = run()

    private static func run() {
        // Not in the test host, which is this app: a test run would move the
        // user's data out from under a copy of the old app still running.
        guard !AppIdentity.isTestHost,
              let domain = Bundle.main.bundleIdentifier,
              !generations.contains(where: { $0.bundleID == domain })
        else { return }
        // An older copy still running saves its shelves as it quits, and
        // would write them back into the folder just moved away. Its data
        // moves on the next launch instead.
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if let busy = generations.first(where: { running.contains($0.bundleID) }) {
            Log.app.info("\(busy.folderName, privacy: .public) is still running; its data moves on the next launch.")
            return
        }

        // First: the custom staging location, if any, is itself a setting.
        for generation in generations {
            migrateDefaults(from: generation.bundleID, to: domain)
        }

        let support = AppIdentity.supportFolder.deletingLastPathComponent()
        let newFolder = AppIdentity.supportFolder
        var moves: [(from: URL, to: URL)] = []
        for generation in generations {
            let oldFolder = support.appendingPathComponent(generation.folderName, isDirectory: true)
            discardEmptyFiles(in: newFolder, replacedBy: oldFolder)
            if migrateFolder(from: oldFolder, to: newFolder) {
                moves.append((oldFolder, newFolder))
                Log.app.info("Moved data from \(generation.folderName, privacy: .public) to \(AppIdentity.name, privacy: .public)")
            }
            // A custom staging location keeps its parent; only the folder
            // made inside it was named after the app.
            if let custom = AppPreferences.stagingDirectoryOverride {
                let oldStaging = custom.appendingPathComponent(generation.stagingFolderName, isDirectory: true)
                let newStaging = custom.appendingPathComponent(AppIdentity.stagingFolderName, isDirectory: true)
                if migrateFolder(from: oldStaging, to: newStaging) {
                    moves.append((oldStaging, newStaging))
                }
            }
        }
        guard !moves.isEmpty else { return }
        for file in pathFiles {
            rewritePaths(in: newFolder.appendingPathComponent(file), moves: moves)
        }
    }

    /// Removes a shelf file from `new` that holds no items while `old` has
    /// the same file, so the old one moves in instead of being kept back by
    /// "never overwrite". An empty file is what a launch, or a test run,
    /// leaves before there is anything to keep.
    static func discardEmptyFiles(in new: URL, replacedBy old: URL, fileManager: FileManager = .default) {
        for file in pathFiles {
            let newFile = new.appendingPathComponent(file)
            let oldFile = old.appendingPathComponent(file)
            guard fileManager.fileExists(atPath: newFile.path), fileManager.fileExists(atPath: oldFile.path),
                  itemCount(in: newFile) == 0, itemCount(in: oldFile) != 0
            else { continue }
            try? fileManager.removeItem(at: newFile)
        }
    }

    /// How many items a shelf file holds: `shelves.json` is a list of
    /// shelves with `items`, `tray.json` and `shelf.json` a list of items.
    /// Nil when it can't be read, which never counts as empty.
    static func itemCount(in file: URL) -> Int? {
        guard let data = try? Data(contentsOf: file),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any]
        else { return nil }
        return list.reduce(0) { count, entry in
            if let shelf = entry as? [String: Any], let items = shelf["items"] as? [Any] {
                return count + items.count
            }
            return count + 1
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

    /// Copies every setting from an old domain that the new one doesn't have
    /// yet. Once per old domain: a setting changed under the new name is
    /// never overwritten by an old one on a later launch.
    static func migrateDefaults(from legacy: String, to domain: String, defaults: UserDefaults = .standard) {
        let flag = "migratedDefaults.\(legacy)"
        var current = defaults.persistentDomain(forName: domain) ?? [:]
        guard current[flag] == nil, let old = defaults.persistentDomain(forName: legacy) else { return }
        // Bookkeeping of the old domain's own migrations is not a setting.
        for (key, value) in old where current[key] == nil && !key.hasPrefix("migrated") {
            current[key] = value
        }
        current[flag] = true
        defaults.setPersistentDomain(current, forName: domain)
    }
}
