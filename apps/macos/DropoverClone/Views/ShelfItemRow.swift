import SwiftUI
import QuickLook

struct ShelfItemRow: View {
    let item: ShelfItem
    let onDelete: () -> Void
    let onOCR: ((String) -> Void)?
    
    @State private var isHovered = false
    @State private var quickLookURL: URL?
    
    var body: some View {
        HStack(spacing: 10) {
            // Icon / Thumbnail
            Image(nsImage: item.icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 28, height: 28)
                .cornerRadius(4)
            
            // Name & Subtitle
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .foregroundColor(.primary)
                
                Text(item.fileSizeDescription)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            
            Spacer()
            
            // Quick Action Buttons on Hover
            if isHovered {
                HStack(spacing: 6) {
                    // OCR Button for Image items
                    if item.type == .image || (item.url?.pathExtension.lowercased() == "png" || item.url?.pathExtension.lowercased() == "jpg" || item.url?.pathExtension.lowercased() == "jpeg") {
                        Button(action: runOCR) {
                            Image(systemName: "text.viewfinder")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        .help("Extract Text (OCR)")
                    }
                    
                    // Quick Look / Open Button
                    if let url = item.url {
                        Button(action: { NSWorkspace.shared.open(url) }) {
                            Image(systemName: "arrow.up.forward.square")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        .help("Open File")
                    }
                    
                    // Delete Button
                    Button(action: onDelete) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(.gray)
                    }
                    .buttonStyle(.plain)
                    .help("Remove from shelf")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isHovered ? Color.primary.opacity(0.08) : Color.white.opacity(0.04))
        .cornerRadius(8)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        // Enable Drag-Out to Finder, Mail, Slack, Browser
        .onDrag {
            if let url = item.url {
                return NSItemProvider(object: url as NSURL)
            } else if let text = item.textContent {
                return NSItemProvider(object: text as NSString)
            } else if let image = item.imageContent {
                return NSItemProvider(object: image)
            }
            return NSItemProvider()
        }
    }
    
    private func runOCR() {
        if let image = item.imageContent {
            InstantActionsService.shared.extractTextFromImage(image: image) { text in
                if let text = text {
                    onOCR?(text)
                }
            }
        } else if let url = item.url, let image = NSImage(contentsOf: url) {
            InstantActionsService.shared.extractTextFromImage(image: image) { text in
                if let text = text {
                    onOCR?(text)
                }
            }
        }
    }
}
