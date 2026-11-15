import AppKit
import Foundation
import Vision

class InstantActionsService {
    static let shared = InstantActionsService()

    /// 1. Compress items to ZIP file
    ///
    /// Runs `zip` on a background queue and always calls back on the main
    /// thread — the caller invokes this from a SwiftUI button action, so
    /// `waitUntilExit()` would otherwise freeze the whole UI for as long as
    /// compression takes.
    func compressToZip(items: [ShelfItem], completion: @escaping @MainActor (Result<URL, Error>) -> Void) {
        // .url items are web links, not filesystem paths — zip can't
        // archive those, so they're excluded rather than passed through to
        // fail the whole batch.
        let fileURLs = items.compactMap { $0.type == .url ? nil : $0.resolvedURL }
        guard !fileURLs.isEmpty else {
            let error = NSError(domain: "Dropsini", code: 400, userInfo: [NSLocalizedDescriptionKey: "No file items to compress"])
            DispatchQueue.main.async { completion(.failure(error)) }
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let zipDestination = try Self.compressSync(fileURLs: fileURLs)
                DispatchQueue.main.async { completion(.success(zipDestination)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    /// The synchronous core of `compressToZip`, for callers already off the
    /// main thread — namely `ShelfArchivePromiseDelegate`, whose file-promise
    /// write callback runs on its own queue and needs the result immediately
    /// rather than through a completion handler.
    nonisolated static func compressSync(fileURLs: [URL]) throws -> URL {
        let archivesDir = try archivesDirectory()
        let zipDestination = uniqueZipDestination(in: archivesDir)

        // Every item is linked into one scratch directory under a name no
        // other item has, then archived from there in a single pass. Adding
        // each item from its own parent kept the paths flat but let two items
        // with the same name collide — `zip` replaced the first entry with the
        // second, and every image snippet is staged as `image.png`. `zip`
        // follows the links, so the archive holds the files, not the links.
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("Dropsini-zip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let names = uniqueArchiveNames(for: fileURLs.map(\.lastPathComponent))
        for (url, name) in zip(fileURLs, names) {
            try FileManager.default.createSymbolicLink(at: scratch.appendingPathComponent(name), withDestinationURL: url)
        }
        try runZip(destination: zipDestination, names: names, in: scratch)

        return zipDestination
    }

    /// The names items go into an archive under: each item's own, with
    /// " 2", " 3", ... before the extension for any name already taken —
    /// the way Finder names a copy.
    nonisolated static func uniqueArchiveNames(for names: [String]) -> [String] {
        var taken: Set<String> = []
        return names.map { name in
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            var candidate = name
            var number = 2
            while taken.contains(candidate) {
                candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
                number += 1
            }
            taken.insert(candidate)
            return candidate
        }
    }

    /// `~/Library/Application Support/Dropsini/Archives`, created if needed.
    /// Not the system temp directory — that can be swept by the OS at any time,
    /// which would silently delete an archive the user hasn't moved yet.
    private nonisolated static func archivesDirectory() throws -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Dropsini/Archives", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// Deletes archives older than `maxAge`.
    ///
    /// Every "Compress to ZIP" and every whole-shelf drag-out writes one, and
    /// nothing ever removed them — this directory only grew. It deliberately
    /// isn't the system temp directory (which the OS can sweep, taking an
    /// archive the user hasn't moved yet with it), so the expiry has to live
    /// here instead. A week is long enough that an archive is still there
    /// when someone comes back to it, short enough to stay bounded.
    nonisolated static let archiveMaxAge: TimeInterval = 7 * 24 * 60 * 60

    @discardableResult
    nonisolated static func removeExpiredArchives(maxAge: TimeInterval = archiveMaxAge, now: Date = Date()) -> Int {
        guard let directory = try? archivesDirectory() else { return 0 }
        return removeExpiredArchives(in: directory, maxAge: maxAge, now: now)
    }

    /// Takes its directory as an argument so a test can point it at a scratch
    /// path rather than sweeping the user's real archives.
    @discardableResult
    nonisolated static func removeExpiredArchives(in directory: URL, maxAge: TimeInterval = archiveMaxAge, now: Date = Date()) -> Int {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var removed = 0
        for url in contents where url.pathExtension == "zip" {
            guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(modified) > maxAge
            else {
                continue
            }
            try? FileManager.default.removeItem(at: url)
            removed += 1
        }
        if removed > 0 {
            Log.shelf.info("Removed \(removed, privacy: .public) expired archive(s).")
        }
        return removed
    }

    private nonisolated static func uniqueZipDestination(in directory: URL) -> URL {
        let baseName = "Shelf_Archive_\(Int(Date().timeIntervalSince1970))"
        var candidate = directory.appendingPathComponent("\(baseName).zip")
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName)-\(suffix).zip")
            suffix += 1
        }
        return candidate
    }

    /// Runs `zip` once over `names`, from `directory`, so every entry is
    /// stored under just its own name (and, for a folder, its own subtree) —
    /// never the absolute path it lives at on disk.
    private nonisolated static func runZip(destination: URL, names: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = directory
        process.arguments = ["-r", "-q", destination.path, "--"] + names

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "Dropsini",
                code: 500,
                userInfo: [NSLocalizedDescriptionKey: "Zip compression failed (code \(process.terminationStatus))"]
            )
        }
    }

    /// 2. Copy items (paths / text) to Pasteboard
    func copyToPasteboard(items: [ShelfItem]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        var objectsToCopy: [NSPasteboardWriting] = []

        for item in items {
            if let url = item.resolvedURL {
                objectsToCopy.append(url as NSURL)
            } else if let text = item.textContent {
                objectsToCopy.append(text as NSString)
            } else if let image = item.imageContent {
                objectsToCopy.append(image)
            }
        }

        pasteboard.writeObjects(objectsToCopy)
    }

    /// Rewrites a text item as plain text, stripping whatever styling came
    /// with it. Dropover's "Convert text to plain text" — the fix for pasting
    /// something copied out of a web page and getting its fonts too.
    static func plainText(from item: ShelfItem) -> String? {
        guard let text = item.textContent else { return nil }
        // Already plain as far as our storage is concerned; this normalises
        // the invisible passengers that survive a copy.
        return text
            .replacingOccurrences(of: "\u{00A0}", with: " ") // non-breaking space
            .replacingOccurrences(of: "\u{200B}", with: "") // zero-width space
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The image formats an item can be converted to. Dropover's "format"
    /// action; the two that actually get asked for.
    enum ImageFormat: String, CaseIterable, Identifiable {
        case png
        case jpeg

        var id: String {
            rawValue
        }

        var displayName: String {
            switch self {
            case .png: "PNG"
            case .jpeg: "JPEG"
            }
        }

        var fileType: NSBitmapImageRep.FileType {
            switch self {
            case .png: .png
            case .jpeg: .jpeg
            }
        }

        var fileExtension: String {
            rawValue
        }
    }

    /// Writes a copy of an image item in another format, next to the
    /// original in staging, and returns it so the caller can put it on the
    /// shelf. Leaves the original alone — a conversion that destroys the
    /// thing it converted is a trap.
    static func convert(_ item: ShelfItem, to format: ImageFormat) -> URL? {
        guard let url = item.resolvedURL,
              let image = NSImage(contentsOf: url),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff)
        else {
            return nil
        }

        let properties: [NSBitmapImageRep.PropertyKey: Any] = format == .jpeg
            ? [.compressionFactor: 0.9]
            : [:]
        guard let data = rep.representation(using: format.fileType, properties: properties) else { return nil }

        let destination = url
            .deletingLastPathComponent()
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(format.fileExtension)

        // A conversion to the format it already is would overwrite the
        // original, which is exactly what "leaves the original alone" rules
        // out.
        guard destination != url else { return url }

        do {
            try data.write(to: destination, options: .atomic)
            return destination
        } catch {
            Log.actions.error("Couldn't convert to \(format.displayName, privacy: .public): \(error.localizedDescription)")
            return nil
        }
    }

    /// 3. Extract Text from Image using Vision OCR
    ///
    /// Vision calls its request handler back on whatever queue `perform()`
    /// ran on (our background queue here), not necessarily the main thread.
    /// Callers use this to write to NSPasteboard and SwiftUI @State directly,
    /// so this always hops back to main before invoking `completion`.
    ///
    /// Nonisolated so Vision's handler, which runs on that queue, isn't
    /// inferred to belong to the main actor.
    nonisolated func extractTextFromImage(image: NSImage, completion: @escaping @MainActor (String?) -> Void) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }

        let requestHandler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let request = VNRecognizeTextRequest { request, error in
            guard let observations = request.results as? [VNRecognizedTextObservation], error == nil else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            let recognizedStrings = observations.compactMap { observation in
                observation.topCandidates(1).first?.string
            }

            let resultText = recognizedStrings.joined(separator: "\n")
            DispatchQueue.main.async {
                completion(resultText.isEmpty ? nil : resultText)
            }
        }

        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try requestHandler.perform([request])
            } catch {
                DispatchQueue.main.async { completion(nil) }
            }
        }
    }
}
