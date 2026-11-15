import Foundation

/// Folders whose new files come to a shelf by themselves — Dropover's
/// watched folders (Tip #6). Point one at Downloads or the screenshot
/// folder and whatever lands there is on a shelf, ready to drag on.
final class WatchedFolders {
    static let shared = WatchedFolders()
    static let key = "watchedFolderPaths"

    static var paths: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            shared.reconcile()
        }
    }

    /// New files that have finished arriving, and the folder they arrived in.
    var onNewFiles: (([URL], URL) -> Void)?

    private var watchers: [String: FolderWatcher] = [:]

    /// Starts watching every folder in the preference, and stops watching
    /// any that were taken out of it.
    func reconcile() {
        let wanted = Set(Self.paths)
        for path in watchers.keys where !wanted.contains(path) {
            watchers[path] = nil
        }
        for path in wanted where watchers[path] == nil {
            watchers[path] = FolderWatcher(folder: URL(fileURLWithPath: path, isDirectory: true)) { [weak self] files, folder in
                self?.onNewFiles?(files, folder)
            }
        }
    }

    /// Whether a file in a watched folder is worth bringing to a shelf.
    ///
    /// Not hidden files — macOS writes a screenshot as a hidden temporary
    /// file and then renames it — and not a download still in progress,
    /// which would land as a fragment.
    static func isCandidate(_ name: String) -> Bool {
        guard !name.hasPrefix("."), !name.hasPrefix("~$") else { return false }
        let partial = ["crdownload", "download", "part", "partial", "tmp", "opdownload"]
        return !partial.contains((name as NSString).pathExtension.lowercased())
    }
}

/// One watched folder.
///
/// A directory's file descriptor reports that *something* changed, not
/// what, so each change rescans and diffs against what was there. A new
/// file is only handed over once its size has stopped changing — a large
/// copy or download is otherwise caught half-written.
final class FolderWatcher {
    private let folder: URL
    private let deliver: ([URL], URL) -> Void
    private var source: DispatchSourceFileSystemObject?
    private var known: Set<String>
    /// Files seen but not yet settled, with the size last measured.
    private var settling: [String: Int64] = [:]
    private var settleScheduled = false

    /// How long a file's size has to hold still.
    static let settleInterval: TimeInterval = 0.8

    init?(folder: URL, deliver: @escaping ([URL], URL) -> Void) {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else {
            Log.app.warning("Can't watch \(folder.path, privacy: .public): it isn't a readable folder")
            return nil
        }
        self.folder = folder
        self.deliver = deliver
        known = Set(Self.names(in: folder))

        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .link], queue: .main)
        source.setEventHandler { [weak self] in self?.scan() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    deinit {
        source?.cancel()
    }

    private static func names(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    private func scan() {
        let now = Set(Self.names(in: folder))
        let arrived = now.subtracting(known).filter(WatchedFolders.isCandidate)
        known = now
        for name in arrived {
            settling[name] = -1
        }
        scheduleSettle()
    }

    private func scheduleSettle() {
        guard !settling.isEmpty, !settleScheduled else { return }
        settleScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleInterval) { [weak self] in
            self?.settle()
        }
    }

    /// Hands over, together, every file whose size held since last time.
    private func settle() {
        settleScheduled = false
        var ready: [URL] = []
        for (name, lastSize) in settling {
            let url = folder.appendingPathComponent(name)
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64 else {
                settling[name] = nil // gone again
                continue
            }
            if size == lastSize {
                ready.append(url)
                settling[name] = nil
            } else {
                settling[name] = size
            }
        }
        if !ready.isEmpty {
            deliver(ready.sorted { $0.lastPathComponent < $1.lastPathComponent }, folder)
        }
        scheduleSettle()
    }
}
