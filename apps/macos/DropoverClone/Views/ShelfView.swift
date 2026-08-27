import SwiftUI
import UniformTypeIdentifiers

struct ShelfView: View {
    // Two separate ObservedObjects on purpose: `shelf` drives the name/pin
    // controls, `store` drives the item list. A single @ObservedObject only
    // re-renders on *its own* objectWillChange, so subscribing to just
    // `shelf` would miss every change to `shelf.store.items`.
    @ObservedObject var shelf: ManagedShelf
    @ObservedObject var store: ShelfStore
    var onClose: () -> Void

    @State private var isDropTargeted = false
    @State private var statusMessage: String? = nil
    @State private var isEditingName = false

    init(shelf: ManagedShelf, onClose: @escaping () -> Void) {
        self.shelf = shelf
        self.store = shelf.store
        self.onClose = onClose
    }

    private var items: [ShelfItem] { store.items }
    
    var body: some View {
        VStack(spacing: 0) {
            // Header Bar
            HStack {
                Image(systemName: "tray.and.arrow.down.fill")
                    .foregroundColor(.accentColor)
                    .font(.system(size: 14, weight: .bold))

                if isEditingName {
                    TextField("Shelf name", text: $shelf.name, onCommit: { isEditingName = false })
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .semibold))
                } else {
                    Text(shelf.name)
                        .font(.system(size: 13, weight: .semibold))
                        .help("Double-click to rename")
                        .onTapGesture(count: 2) { isEditingName = true }
                }

                if !items.isEmpty {
                    Text("(\(items.count))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                // Pinning excludes this shelf from shake/hotkey reuse, so a
                // subsequent shake opens a fresh shelf instead of fighting
                // over this one — that's what lets more than one shelf exist
                // at once.
                Button(action: { shelf.isPinned.toggle() }) {
                    Image(systemName: shelf.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11))
                        .foregroundColor(shelf.isPinned ? .accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .help(shelf.isPinned ? "Unpin this shelf" : "Pin this shelf (keeps it open; shake opens a new one)")

                if !items.isEmpty {
                    Button(action: { store.clear() }) {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear All Items")
                }

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close Shelf")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.05))
            
            Divider()
                .opacity(0.3)
            
            // Notification Status Toast if any
            if let msg = statusMessage {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(msg)
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.green.opacity(0.15))
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            
            // Content Body
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 36))
                        .foregroundColor(isDropTargeted ? .accentColor : .gray.opacity(0.6))
                    
                    Text("Drag & Drop Files Here")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.primary.opacity(0.8))
                    
                    Text("Drop files, links, or text to stage them")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 30)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { item in
                            ShelfItemRow(
                                item: item,
                                isSelected: shelf.selectedItemID == item.id,
                                onSelect: { shelf.selectedItemID = item.id },
                                onDelete: {
                                    store.remove(item)
                                },
                                onOCR: { text in
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(text, forType: .string)
                                    showStatus("Text extracted & copied to Clipboard!")
                                }
                            )
                        }
                    }
                    .padding(8)
                }
            }
            
            // Footer Instant Actions Bar
            if !items.isEmpty {
                Divider()
                    .opacity(0.3)
                
                HStack(spacing: 12) {
                    // Copy All Action
                    Button(action: copyAllItems) {
                        Label("Copy All", systemImage: "doc.on.doc")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    
                    Spacer()
                    
                    // Compress to ZIP Action
                    Button(action: compressToZip) {
                        Label("ZIP", systemImage: "archivebox.fill")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.03))
            }
        }
        .frame(width: 270, height: items.isEmpty ? 220 : 340)
        .background(.ultraThinMaterial)
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(isDropTargeted ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: isDropTargeted ? 2 : 1)
        )
        // Drag & Drop Receiver Handler
        .onDrop(of: [.fileURL, .url, .plainText, .image], isTargeted: $isDropTargeted) { providers in
            handleIncomingDrop(providers: providers)
            return true
        }
        // Esc is handled by FloatingPanel.cancelOperation(_:); clicking
        // outside the panel is handled by AppDelegate's click-outside monitor.
    }
    
    private func handleIncomingDrop(providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url = url {
                        DispatchQueue.main.async {
                            store.add(ShelfItem(url: url))
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                // A web link (dragged from a browser's address bar, a link
                // in a page, etc.) conforms to .url but not .fileURL. Without
                // this branch it fell through to the plainText case below and
                // was staged as a plain text snippet instead of a URL item —
                // ShelfItemType.url was reachable in code but never actually
                // produced.
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url = url {
                        DispatchQueue.main.async {
                            store.add(ShelfItem(url: url))
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    if let text = text {
                        DispatchQueue.main.async {
                            store.add(ShelfItem(text: text))
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    if let data = data, let img = NSImage(data: data) {
                        DispatchQueue.main.async {
                            store.add(ShelfItem(image: img))
                        }
                    }
                }
            }
        }
    }

    private func copyAllItems() {
        InstantActionsService.shared.copyToPasteboard(items: items)
        showStatus("Copied \(items.count) items to Clipboard!")
    }

    private func compressToZip() {
        // InstantActionsService guarantees this callback lands on the main
        // thread, so no extra DispatchQueue.main.async wrapping is needed here.
        InstantActionsService.shared.compressToZip(items: items) { result in
            switch result {
            case .success(let zipURL):
                store.add(ShelfItem(url: zipURL))
                showStatus("Created ZIP: \(zipURL.lastPathComponent)")
            case .failure(let err):
                showStatus("Compression error: \(err.localizedDescription)")
            }
        }
    }
    
    private func showStatus(_ msg: String) {
        withAnimation {
            statusMessage = msg
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            withAnimation {
                statusMessage = nil
            }
        }
    }
}
