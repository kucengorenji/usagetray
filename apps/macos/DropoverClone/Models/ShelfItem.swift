import Foundation
import AppKit
import UniformTypeIdentifiers

enum ShelfItemType: String, Codable {
    case file
    case text
    case url
    case image
}

struct ShelfItem: Identifiable, Hashable {
    let id: UUID
    let type: ShelfItemType
    let name: String
    let url: URL?
    let textContent: String?
    let imageContent: NSImage?
    let dateAdded: Date
    
    init(id: UUID = UUID(), url: URL) {
        self.id = id
        self.url = url
        self.textContent = nil
        self.imageContent = nil
        self.dateAdded = Date()
        
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        
        if isDir.boolValue {
            self.type = .file
            self.name = url.lastPathComponent
        } else if url.scheme == "http" || url.scheme == "https" {
            self.type = .url
            self.name = url.absoluteString
        } else {
            self.type = .file
            self.name = url.lastPathComponent
        }
    }
    
    init(id: UUID = UUID(), text: String) {
        self.id = id
        self.url = nil
        self.textContent = text
        self.imageContent = nil
        self.type = .text
        self.name = text.prefix(30) + (text.count > 30 ? "..." : "")
        self.dateAdded = Date()
    }
    
    init(id: UUID = UUID(), image: NSImage, name: String = "Image Snippet") {
        self.id = id
        self.url = nil
        self.textContent = nil
        self.imageContent = image
        self.type = .image
        self.name = name
        self.dateAdded = Date()
    }
    
    var icon: NSImage {
        if let url = url {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        switch type {
        case .file:
            return NSWorkspace.shared.icon(for: .data)
        case .text:
            return NSImage(systemSymbolName: "doc.text.fill", accessibilityDescription: nil) ?? NSImage()
        case .url:
            return NSImage(systemSymbolName: "link.circle.fill", accessibilityDescription: nil) ?? NSImage()
        case .image:
            return imageContent ?? (NSImage(systemSymbolName: "photo.fill", accessibilityDescription: nil) ?? NSImage())
        }
    }
    
    var fileSizeDescription: String {
        guard let url = url, let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64 else {
            if let text = textContent {
                return "\(text.count) chars"
            }
            return ""
        }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
    
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
    
    static func == (lhs: ShelfItem, rhs: ShelfItem) -> Bool {
        lhs.id == rhs.id
    }
}
