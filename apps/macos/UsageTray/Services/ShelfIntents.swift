import AppIntents
import AppKit

/// Shortcuts actions, so a shelf can be part of an automation rather than
/// only a gesture.
///
/// Modelled on the four Dropover exposes that need nothing but the app
/// itself: add files, read the current shelf, start one from the clipboard,
/// and bring back the last one closed. Its cloud upload intent has no
/// counterpart here and never will.
///
/// Each one hands off to `AppDelegate`, which is where the shelf rules
/// already live — an intent that decided for itself which shelf to use would
/// be a second answer to a question that has one.
enum ShelfIntentBridge {
    @MainActor
    static var delegate: AppDelegate? {
        // Not NSApp.delegate — see AppDelegate.shared.
        AppDelegate.shared
    }
}

struct AddFilesToShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Files to Shelf"
    static let description = IntentDescription(
        "Adds files to a shelf, following the same rule as a drop: whichever shelf you chose in Settings."
    )
    static let openAppWhenRun = true

    @Parameter(title: "Files")
    var files: [IntentFile]

    @MainActor
    func perform() async throws -> some IntentResult {
        let items = files.compactMap { file -> ShelfItem? in
            guard let url = file.fileURL else { return nil }
            return ShelfItem(url: url)
        }
        guard !items.isEmpty else { return .result() }
        ShelfIntentBridge.delegate?.addItemsFromIntent(items)
        return .result()
    }
}

struct GetShelfFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Files from Current Shelf"
    static let description = IntentDescription(
        "Returns the files on the shelf you last used, so another action can take them."
    )

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let urls = ShelfIntentBridge.delegate?.currentShelfFileURLs() ?? []
        return .result(value: urls.map { IntentFile(fileURL: $0) })
    }
}

struct NewShelfFromClipboardIntent: AppIntent {
    static let title: LocalizedStringResource = "New Shelf from Clipboard"
    static let description = IntentDescription("Opens a shelf holding whatever is on the clipboard.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        ShelfIntentBridge.delegate?.newShelfFromClipboard()
        return .result()
    }
}

struct ReopenLastShelfIntent: AppIntent {
    static let title: LocalizedStringResource = "Reopen Last Closed Shelf"
    static let description = IntentDescription("Brings back what was on the last shelf you closed.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        ShelfIntentBridge.delegate?.reopenLastClosedShelf()
        return .result()
    }
}

struct UsageTrayShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: NewShelfFromClipboardIntent(),
            phrases: ["New \(.applicationName) shelf from clipboard"],
            shortTitle: "New Shelf from Clipboard",
            systemImageName: "clipboard"
        )
        AppShortcut(
            intent: ReopenLastShelfIntent(),
            phrases: ["Reopen last \(.applicationName) shelf"],
            shortTitle: "Reopen Last Shelf",
            systemImageName: "arrow.uturn.backward"
        )
    }
}
