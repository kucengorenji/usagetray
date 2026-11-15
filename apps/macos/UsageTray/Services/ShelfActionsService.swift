import AppKit

/// The file operations behind the shelf's actions menu.
///
/// Modelled on the menu the real Dropover shows: open with, reveal, share,
/// copy/move to a folder, copy path, trash, batch rename. They are gathered
/// here rather than in the view because each one touches the filesystem or
/// another app, several can fail, and the failures are worth reading
/// together — the same reasoning that split `ShelfFileActions` out.
enum ShelfActionsService {
    // MARK: - Opening

    /// Every application that can open these items, most-preferred first.
    ///
    /// Asked per URL and intersected: a shelf holding a PDF and a keynote
    /// has no app that opens both, and offering one that opens half the
    /// selection is how you get a menu item that half-works.
    static func applications(opening urls: [URL]) -> [URL] {
        guard let first = urls.first else { return [] }

        var shared = NSWorkspace.shared.urlsForApplications(toOpen: first)
        for url in urls.dropFirst() {
            let next = Set(NSWorkspace.shared.urlsForApplications(toOpen: url))
            shared = shared.filter { next.contains($0) }
        }
        return shared
    }

    static func open(_ urls: [URL], withApplicationAt application: URL) {
        NSWorkspace.shared.open(urls, withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
    }

    static func open(_ urls: [URL]) {
        for url in urls {
            NSWorkspace.shared.open(url)
        }
    }

    static func reveal(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: - Sharing

    /// AirDrop, Messages and friends, by name — the two Dropover puts
    /// directly in the menu rather than behind the share sheet.
    @discardableResult
    static func share(_ urls: [URL], via name: NSSharingService.Name) -> Bool {
        guard !urls.isEmpty, let service = NSSharingService(named: name), service.canPerform(withItems: urls) else {
            return false
        }
        // An agent app's windows open behind whatever is in front unless it
        // steps forward first — the AirDrop window came up hidden.
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: urls)
        return true
    }

    // MARK: - The clipboard

    /// One path per line, which is what a path on the clipboard is for.
    static func paths(of urls: [URL]) -> String {
        urls.map(\.path).joined(separator: "\n")
    }

    // MARK: - Moving things around

    /// Copies each item into `folder`, never overwriting what is already
    /// there. Returns how many arrived.
    @discardableResult
    static func copy(_ urls: [URL], into folder: URL) -> Int {
        transfer(urls, into: folder) { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }

    /// Moves each item into `folder`. The staged copy is what moves, so the
    /// shelf's own item has to be dropped afterwards by the caller.
    @discardableResult
    static func move(_ urls: [URL], into folder: URL) -> Int {
        transfer(urls, into: folder) { source, destination in
            try FileManager.default.moveItem(at: source, to: destination)
        }
    }

    private static func transfer(_ urls: [URL], into folder: URL, using body: (URL, URL) throws -> Void) -> Int {
        var moved = 0
        for url in urls {
            let destination = uniqueDestination(forFilename: url.lastPathComponent, in: folder)
            do {
                try body(url, destination)
                moved += 1
            } catch {
                Log.actions.error("Couldn't place \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return moved
    }

    /// A name nothing in `directory` is using yet — "report 2.pdf", the way
    /// Finder does it, rather than overwriting what is already there.
    static func uniqueDestination(forFilename filename: String, in directory: URL) -> URL {
        var candidate = directory.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }

        let ext = candidate.pathExtension
        let base = candidate.deletingPathExtension().lastPathComponent
        var suffix = 2
        repeat {
            let name = ext.isEmpty ? "\(base) \(suffix)" : "\(base) \(suffix).\(ext)"
            candidate = directory.appendingPathComponent(name)
            suffix += 1
        } while FileManager.default.fileExists(atPath: candidate.path)
        return candidate
    }

    /// Moves the staged copies to the Trash — recoverable, unlike deleting
    /// them outright, which is what the shelf's own ✕ does to them.
    @discardableResult
    static func moveToTrash(_ urls: [URL]) -> Int {
        var trashed = 0
        for url in urls {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                trashed += 1
            } catch {
                Log.actions.error("Couldn't trash \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return trashed
    }

    // MARK: - Asking for a folder

    /// The folder picker both "Copy to…" and "Move to…" put up.
    /// Level for a dialog a shelf opens: above the shelves themselves, which
    /// float at `.statusBar` — at its default level a folder picker or an
    /// alert could open underneath the very shelf that asked for it.
    static let dialogLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    /// Brings the app forward for a dialog and lifts the dialog above the
    /// shelves. An agent app's dialog otherwise opens behind whatever app
    /// is in front, where it looks like the action did nothing.
    static func present(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.level = dialogLevel
    }

    static func chooseFolder(prompt: String, message: String, completion: @escaping (URL?) -> Void) {
        let panel = NSOpenPanel()
        present(panel)
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = message
        panel.begin { response in
            completion(response == .OK ? panel.url : nil)
        }
    }

    // MARK: - Finder's own window

    /// Finder's Get Info window, which only Finder can open — so this asks
    /// it to, and says so when it can't (the first attempt puts up macOS's
    /// "control Finder" prompt; declining it lands here).
    @discardableResult
    static func showInfo(for urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }

        let paths = urls.map { "POSIX file \"\($0.path)\"" }.joined(separator: ", ")
        let source = """
        tell application "Finder"
            activate
            repeat with f in {\(paths)}
                open information window of (f as alias)
            end repeat
        end tell
        """
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            Log.actions.error("Get Info failed: \(String(describing: error), privacy: .public)")
            return false
        }
        return true
    }
}

/// Renaming a whole shelf's worth of files in one go.
///
/// Dropover's "Batch Rename…". Numbering is zero-padded to the width of the
/// largest index, so twelve files sort as 01…12 rather than 1, 10, 11, 12, 2.
/// Pure, so the edges are settled by tests rather than by trying it on real
/// files.
enum BatchRename {
    static func names(base: String, forFilesNamed originals: [String]) -> [String] {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return originals }

        let width = String(originals.count).count
        return originals.enumerated().map { index, original in
            let number = String(format: "%0\(width)d", index + 1)
            let ext = (original as NSString).pathExtension
            let stem = originals.count == 1 ? trimmed : "\(trimmed) \(number)"
            return ext.isEmpty ? stem : "\(stem).\(ext)"
        }
    }
}
