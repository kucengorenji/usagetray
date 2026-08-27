import Foundation
import AppKit
import Vision

class InstantActionsService {
    static let shared = InstantActionsService()
    
    // 1. Compress items to ZIP file
    func compressToZip(items: [ShelfItem], completion: @escaping (Result<URL, Error>) -> Void) {
        let fileURLs = items.compactMap { $0.url }
        guard !fileURLs.isEmpty else {
            completion(.failure(NSError(domain: "DropoverClone", code: 400, userInfo: [NSLocalizedDescriptionKey: "No file items to compress"])))
            return
        }
        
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
                completion(.success(zipDestination))
            } else {
                completion(.failure(NSError(domain: "DropoverClone", code: 500, userInfo: [NSLocalizedDescriptionKey: "Zip compression failed with code \(process.terminationStatus)"])))
            }
        } catch {
            completion(.failure(error))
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
    func extractTextFromImage(image: NSImage, completion: @escaping (String?) -> Void) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            completion(nil)
            return
        }
        
        let requestHandler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let request = VNRecognizeTextRequest { request, error in
            guard let observations = request.results as? [VNRecognizedTextObservation], error == nil else {
                completion(nil)
                return
            }
            
            let recognizedStrings = observations.compactMap { observation in
                observation.topCandidates(1).first?.string
            }
            
            let resultText = recognizedStrings.joined(separator: "\n")
            completion(resultText.isEmpty ? nil : resultText)
        }
        
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try requestHandler.perform([request])
            } catch {
                completion(nil)
            }
        }
    }
}
