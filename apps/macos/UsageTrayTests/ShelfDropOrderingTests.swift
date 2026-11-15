import UniformTypeIdentifiers
@testable import UsageTray
import XCTest

/// A multi-item drop has to land in the order the items were dragged, not in
/// whatever order their loads finish in. These providers deliberately finish
/// in *reverse*, so an implementation that stages each item straight from its
/// own load callback fails.
@MainActor
final class ShelfDropOrderingTests: XCTestCase {
    /// A text provider whose load handler answers after `delay`.
    private func provider(text: String, delay: TimeInterval) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { completion in
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                completion(Data(text.utf8), nil)
            }
            return nil
        }
        return provider
    }

    func testItemsAreStagedInDragOrderNotCompletionOrder() {
        let providers = [
            provider(text: "first", delay: 0.15),
            provider(text: "second", delay: 0.10),
            provider(text: "third", delay: 0.05)
        ]

        let loaded = expectation(description: "providers loaded")
        var names: [String] = []
        ShelfDropLoader.loadItems(from: providers) { items in
            names = items.compactMap(\.textContent)
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 5)

        XCTAssertEqual(names, ["first", "second", "third"])
    }

    func testProvidersThatYieldNothingAreSkippedWithoutStallingTheDrop() {
        // An empty provider matches none of the branches; the DispatchGroup
        // still has to balance, or the completion never runs at all.
        let providers = [
            provider(text: "kept", delay: 0.05),
            NSItemProvider()
        ]

        let loaded = expectation(description: "providers loaded")
        var names: [String] = []
        ShelfDropLoader.loadItems(from: providers) { items in
            names = items.compactMap(\.textContent)
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 5)

        XCTAssertEqual(names, ["kept"])
    }

    func testCompletionRunsOnTheMainQueue() {
        // It feeds ShelfStore, whose @Published items drive the SwiftUI view.
        let loaded = expectation(description: "providers loaded")
        var wasMain = false
        ShelfDropLoader.loadItems(from: [provider(text: "x", delay: 0.01)]) { _ in
            wasMain = Thread.isMainThread
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 5)

        XCTAssertTrue(wasMain)
    }
}

/// Loading a drop that arrives as a pasteboard — the menu bar icon and notch.
///
/// The pasteboard used to be read later, on a background queue. A drag
/// pasteboard only reliably holds the drag while the drop is being performed,
/// so by then it could already be empty, and the drop was lost silently.
@MainActor
final class PasteboardDropLoadingTests: XCTestCase {
    func testThePasteboardIsReadBeforeTheCallReturns() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("UsageTrayTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects(["dropped text" as NSString])

        let loaded = expectation(description: "items loaded")
        var items: [ShelfItem] = []
        ShelfDropLoader.loadItems(from: pasteboard) { result in
            items = result
            loaded.fulfill()
        }
        // What happens to a drag pasteboard once the drop is over.
        pasteboard.clearContents()
        wait(for: [loaded], timeout: 2)

        XCTAssertEqual(items.map(\.textContent), ["dropped text"])
    }
}
