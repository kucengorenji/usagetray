@testable import DropoverClone
import UniformTypeIdentifiers
import XCTest

/// A multi-item drop has to land in the order the items were dragged, not in
/// whatever order their loads finish in. These providers deliberately finish
/// in *reverse*, so an implementation that stages each item straight from its
/// own load callback fails.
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
