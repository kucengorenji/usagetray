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
    @State private var statusMessage: String?
    @State private var isEditingName = false

    init(shelf: ManagedShelf, onClose: @escaping () -> Void) {
        self.shelf = shelf
        store = shelf.store
        self.onClose = onClose
    }

    private var items: [ShelfItem] {
        store.items
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header Bar
            HStack {
                Group {
                    if items.isEmpty {
                        Image(systemName: "tray.and.arrow.down.fill")
                    } else {
                        // Dragging the header icon bundles every item into a
                        // zip on demand — the practical equivalent of "drag
                        // the whole shelf at once" without needing a SwiftUI
                        // List/multi-item-drag rewrite of this hand-styled
                        // row layout. registerFileRepresentation's load
                        // handler runs lazily (and off the main thread),
                        // only once the destination actually accepts the
                        // drop, so starting the drag itself never blocks on
                        // building the archive.
                        let capturedItems = items
                        let capturedShelfName = shelf.name
                        Image(systemName: "tray.and.arrow.down.fill")
                            .help("Drag to take the whole shelf as one zip")
                            .onDrag { () -> NSItemProvider in
                                let provider = NSItemProvider()
                                provider.suggestedName = "\(capturedShelfName).zip"
                                provider.registerFileRepresentation(
                                    forTypeIdentifier: UTType.zip.identifier,
                                    fileOptions: [],
                                    visibility: .all
                                ) { completion in
                                    DispatchQueue.global(qos: .userInitiated).async {
                                        do {
                                            let fileURLs = capturedItems.compactMap { $0.type == .url ? nil : $0.resolvedURL }
                                            guard !fileURLs.isEmpty else {
                                                throw NSError(domain: "DropoverClone", code: 400, userInfo: [NSLocalizedDescriptionKey: "No file items to compress"])
                                            }
                                            let zipURL = try InstantActionsService.compressSync(fileURLs: fileURLs)
                                            completion(zipURL, false, nil)
                                        } catch {
                                            completion(nil, false, error)
                                        }
                                    }
                                    return nil
                                }
                                return provider
                            }
                    }
                }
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

                // A small, boundedly-sized grip — WindowDragHandle is
                // attached via .background(), which sizes it to match this
                // icon's own rendered bounds rather than asking it for an
                // intrinsic size of its own. An earlier version applied
                // .frame(maxWidth: .infinity, maxHeight: .infinity) directly
                // to the NSViewRepresentable instead, which had no
                // intrinsic size to report and threw off the whole header's
                // fitting-size calculation (visibly: an oversized header,
                // and hit-testing that no longer lined up with what was
                // drawn). Bounding it to a real view's size avoids that.
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary.opacity(0.5))
                    .padding(6)
                    .background(WindowDragHandle())
                    .help("Drag to move the shelf")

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
                                isSelected: shelf.selectedItemIDs.contains(item.id),
                                onSelect: { action in handleSelection(of: item, action: action) },
                                onDelete: {
                                    store.remove(item)
                                },
                                onDeleteSelection: {
                                    deleteSelectionOrJust(item)
                                },
                                onRename: { newName in
                                    store.rename(item, to: newName)
                                },
                                onMoveToFolder: {
                                    moveToFolder(item)
                                },
                                onShare: {
                                    share(item)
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
                    if let url {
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
                    if let url {
                        DispatchQueue.main.async {
                            store.add(ShelfItem(url: url))
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    if let text {
                        DispatchQueue.main.async {
                            store.add(ShelfItem(text: text))
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    if let data, let img = NSImage(data: data) {
                        DispatchQueue.main.async {
                            store.add(ShelfItem(image: img))
                        }
                    }
                }
            }
        }
    }

    /// Cmd/Shift-click semantics, matching Finder: plain click replaces the
    /// selection with just this row; Cmd-click toggles this row without
    /// touching the rest; Shift-click selects the contiguous range from the
    /// last explicitly-clicked row (the "anchor") to this one.
    private func handleSelection(of item: ShelfItem, action: SelectionAction) {
        switch action {
        case .replace:
            shelf.selectedItemIDs = [item.id]
            shelf.lastSelectedItemID = item.id

        case .toggle:
            if shelf.selectedItemIDs.contains(item.id) {
                shelf.selectedItemIDs.remove(item.id)
            } else {
                shelf.selectedItemIDs.insert(item.id)
                shelf.lastSelectedItemID = item.id
            }

        case .extendRange:
            guard let anchorID = shelf.lastSelectedItemID,
                  let anchorIndex = items.firstIndex(where: { $0.id == anchorID }),
                  let targetIndex = items.firstIndex(where: { $0.id == item.id })
            else {
                shelf.selectedItemIDs = [item.id]
                shelf.lastSelectedItemID = item.id
                return
            }
            let range = anchorIndex <= targetIndex ? anchorIndex ... targetIndex : targetIndex ... anchorIndex
            shelf.selectedItemIDs = Set(items[range].map(\.id))
        }
    }

    /// If `item` is part of a multi-row selection, removes the whole
    /// selection; otherwise just removes `item`.
    private func deleteSelectionOrJust(_ item: ShelfItem) {
        if shelf.selectedItemIDs.count > 1 && shelf.selectedItemIDs.contains(item.id) {
            for selectedItem in items where shelf.selectedItemIDs.contains(selectedItem.id) {
                store.remove(selectedItem)
            }
            shelf.selectedItemIDs.removeAll()
        } else {
            store.remove(item)
        }
    }

    /// Prompts for a destination folder and relocates the item's staged
    /// file there, then removes it from the shelf — it's been moved out,
    /// not just referenced. Only meaningful for `.file`/`.image` items.
    private func moveToFolder(_ item: ShelfItem) {
        guard item.type == .file || item.type == .image, let sourceURL = item.resolvedURL else { return }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Move Here"
        panel.message = "Choose a folder to move \"\(item.name)\" to"

        panel.begin { response in
            guard response == .OK, let destinationDir = panel.url else { return }

            let destination = Self.uniqueDestination(forFilename: sourceURL.lastPathComponent, in: destinationDir)
            do {
                try FileManager.default.moveItem(at: sourceURL, to: destination)
                store.remove(item)
                showStatus("Moved to \(destinationDir.lastPathComponent)")
            } catch {
                showStatus("Move failed: \(error.localizedDescription)")
            }
        }
    }

    private static func uniqueDestination(forFilename filename: String, in directory: URL) -> URL {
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

    /// Shows the standard macOS share sheet (Mail, Messages, AirDrop, and
    /// whatever else is installed) for this item. Anchored to the shelf's
    /// own content view — SwiftUI doesn't expose a per-row NSView to anchor
    /// more precisely without a materially larger AppKit bridge.
    private func share(_ item: ShelfItem) {
        guard let url = item.resolvedURL, let contentView = NSApp.keyWindow?.contentView else { return }
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: contentView.bounds, of: contentView, preferredEdge: .minY)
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
            case let .success(zipURL):
                store.add(ShelfItem(url: zipURL))
                showStatus("Created ZIP: \(zipURL.lastPathComponent)")
            case let .failure(err):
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
