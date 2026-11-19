import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// The queue's thumbnails, kept: shrunk to the row's size, held in memory,
/// and on disk so they show at once after a relaunch too. And which picture
/// each song had, by title and artist, so a row the page hasn't loaded a
/// picture for yet (it loads them as they scroll into view) still gets the
/// one it had before.
///
/// `@unchecked Sendable`: `memory` is an `NSCache`, which is thread-safe;
/// every other mutable property is only touched while holding `lock`.
final nonisolated class QueueArtworkCache: @unchecked Sendable {
    static let shared = QueueArtworkCache()

    /// A 32 pt row on a 2× display.
    static let pixelSize = 64
    /// What the disk copy may grow to before the least recently used go.
    static let diskLimit = 50 * 1024 * 1024
    /// Songs whose picture is remembered.
    static let songLimit = 2000
    /// Pictures fetched at once when a queue arrives.
    static let prefetchWidth = 4

    private let directory: URL?
    private let session: URLSession
    private let memory = NSCache<NSURL, NSImage>()
    private let lock = NSLock()
    /// The shrunk JPEG on its way, per picture: `Data` crosses tasks, an
    /// `NSImage` can't.
    private var loading: [URL: Task<Data?, Never>] = [:]
    /// Song key → picture, oldest first in `songOrder`.
    private var songs: [String: URL] = [:]
    private var songOrder: [String] = []

    static var defaultDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "UsageTray", isDirectory: true)
            .appendingPathComponent("QueueArtwork", isDirectory: true)
    }

    init(directory: URL? = QueueArtworkCache.defaultDirectory, session: URLSession = .shared) {
        self.directory = directory
        self.session = session
        memory.countLimit = 400
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            loadSongs()
            DispatchQueue.global(qos: .utility).async { [self] in prune() }
        }
    }

    // MARK: - Pictures

    /// Already in memory: for a row to show it without a frame of placeholder.
    func cached(_ url: URL) -> NSImage? {
        memory.object(forKey: url as NSURL)
    }

    /// From memory, the disk, or the network (tried twice), shrunk to
    /// `pixelSize`. One load per picture however many rows ask.
    func image(for url: URL) async -> NSImage? {
        if let image = cached(url) { return image }
        guard url.scheme == "https" || url.scheme == "http" else { return nil }
        let task = lock.withLock {
            if let task = loading[url] { return task }
            let task = Task.detached(priority: .userInitiated) { await self.load(url) }
            loading[url] = task
            return task
        }
        let data = await task.value
        lock.withLock { loading[url] = nil }
        if let image = cached(url) { return image }
        guard let data, let image = NSImage(data: data) else { return nil }
        memory.setObject(image, forKey: url as NSURL)
        return image
    }

    /// Fetches a queue's pictures in the background, a few at a time, so
    /// scrolling down it finds them ready.
    func prefetch(_ urls: [URL]) {
        let missing = urls.filter { cached($0) == nil }
        guard !missing.isEmpty else { return }
        Task.detached(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                for (offset, url) in missing.enumerated() {
                    if offset >= Self.prefetchWidth { await group.next() }
                    group.addTask { await self.warm(url) }
                }
            }
        }
    }

    private func warm(_ url: URL) async {
        _ = await image(for: url)
    }

    private func load(_ url: URL) async -> Data? {
        if let file = file(for: url), let data = try? Data(contentsOf: file) {
            // Used again: the last to go when the disk copy is trimmed.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return data
        }
        for attempt in 0 ..< 2 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(600)) }
            guard let (data, response) = try? await session.data(from: url) else { continue }
            if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) { continue }
            guard let small = Self.shrink(data) else { return nil }
            if let file = file(for: url) { try? small.write(to: file, options: .atomic) }
            return small
        }
        return nil
    }

    /// A JPEG no bigger than `pixelSize` on its longer side.
    static func shrink(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    private func file(for url: URL) -> URL? {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory?.appendingPathComponent("\(digest).jpg")
    }

    /// Drops the least recently used pictures once the disk copy passes
    /// `diskLimit`, down to three quarters of it.
    func prune() {
        guard let directory else { return }
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        struct Entry {
            let file: URL
            let size: Int
            let used: Date
        }
        var entries = files.filter { $0.pathExtension == "jpg" }.compactMap { file -> Entry? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return Entry(file: file, size: values.fileSize ?? 0, used: values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > Self.diskLimit else { return }
        entries.sort { $0.used < $1.used }
        for entry in entries where total > Self.diskLimit * 3 / 4 {
            try? FileManager.default.removeItem(at: entry.file)
            total -= entry.size
        }
    }

    // MARK: - Songs

    /// The queue with each song's last known picture where the page has none
    /// yet, remembering the pictures it does have.
    func fillIn(_ items: [QueueItem]) -> [QueueItem] {
        lock.withLock {
            var changed = false
            let filled = items.map { item -> QueueItem in
                let key = Self.songKey(item)
                if let url = item.thumbnail {
                    if songs[key] != url {
                        if songs[key] != nil { songOrder.removeAll { $0 == key } }
                        songs[key] = url
                        songOrder.append(key)
                        changed = true
                    }
                    return item
                }
                return songs[key].map(item.with(thumbnail:)) ?? item
            }
            if songOrder.count > Self.songLimit {
                for key in songOrder.prefix(songOrder.count - Self.songLimit) {
                    songs[key] = nil
                }
                songOrder.removeFirst(songOrder.count - Self.songLimit)
            }
            if changed { saveSongs() }
            return filled
        }
    }

    private static func songKey(_ item: QueueItem) -> String {
        "\(item.title)\u{1F}\(item.artist)".lowercased()
    }

    private var songsFile: URL? {
        directory?.appendingPathComponent("songs.json")
    }

    private struct SavedSong: Codable {
        let key: String
        let url: URL
    }

    private func loadSongs() {
        guard let file = songsFile, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([SavedSong].self, from: data) else { return }
        lock.withLock {
            for song in saved.suffix(Self.songLimit) where songs[song.key] == nil {
                songs[song.key] = song.url
                songOrder.append(song.key)
            }
        }
    }

    /// Called holding `lock`.
    private func saveSongs() {
        guard let file = songsFile else { return }
        let saved = songOrder.compactMap { key in songs[key].map { SavedSong(key: key, url: $0) } }
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
