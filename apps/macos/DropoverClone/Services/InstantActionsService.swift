import Foundation
import AppKit
import Vision

class InstantActionsService {
    static let shared = InstantActionsService()
    
    // 1. Compress items to ZIP file
    //
    // Runs the `zip` process on a background queue and always calls back on
    // the main thread — the caller was invoking this synchronously from a
    // SwiftUI button action, so `waitUntilExit()` froze the whole UI for as
    // long as compression took.
    func compressToZip(items: [ShelfItem], completion: @escaping (Result<URL, Error>) -> Void) {
        let fileURLs = items.compactMap { $0.url }
        guard !fileURLs.isEmpty else {
            let error = NSError(domain: "DropoverClone", code: 400, userInfo: [NSLocalizedDescriptionKey: "No file items to compress"])
            DispatchQueue.main.async { completion(.failure(error)) }
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let tempDir = FileManager.default.temporaryDirectory
            let zipFileName = "Shelf_Archive_\(Int(Date().timeIntervalSince1970)).zip"
            let zipDestination = tempDir.appendingPathComponent(zipFileName)

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")

            var args = ["-r", zipDestination.path]
            for url in fileURLs {
                args.append(url.path)
            }
            process.arguments = args

            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    DispatchQueue.main.async { completion(.success(zipDestination)) }
                } else {
                    let error = NSError(domain: "DropoverClone", code: 500, userInfo: [NSLocalizedDescriptionKey: "Zip compression failed with code \(process.terminationStatus)"])
                    DispatchQueue.main.async { completion(.failure(error)) }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
    
    // 2. Copy items (paths / text) to Pasteboard
    func copyToPasteboard(items: [ShelfItem]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        
        var objectsToCopy: [NSPasteboardWriting] = []
        
        for item in items {
            if let url = item.url {
                objectsToCopy.append(url as NSURL)
            } else if let text = item.textContent {
                objectsToCopy.append(text as NSString)
            } else if let image = item.imageContent {
                objectsToCopy.append(image)
            }
        }
        
        pasteboard.writeObjects(objectsToCopy)
    }
    
    // 3. Extract Text from Image using Vision OCR
    //
    // Vision calls its request handler back on whatever queue `perform()`
    // ran on (our background queue here), not necessarily the main thread.
    // Callers use this to write to NSPasteboard and SwiftUI @State directly,
    // so this always hops back to main before invoking `completion`.
    func extractTextFromImage(image: NSImage, completion: @escaping (String?) -> Void) {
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
