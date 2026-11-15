import CoreGraphics
@testable import UsageTray
import XCTest

/// The second way to open a shelf: hold a modifier while dragging.
///
/// It exists because four sessions were lost to shake being the only route.
/// Its whole value is that it needs no gesture recognition — so these tests
/// are about the rules around it (hold time, cooldown, whose drag it is),
/// not about recognising anything.
@MainActor
final class ModifierDragTriggerTests: XCTestCase {
    private func makeTrigger(key: ModifierDragTrigger.Key = .control) -> ModifierDragTrigger {
        var configuration = ModifierDragTrigger.Configuration.default
        configuration.key = key
        return ModifierDragTrigger(configuration: configuration)
    }

    func testHoldingTheKeyLongEnoughOpensAShelf() {
        let trigger = makeTrigger()

        XCTAssertFalse(trigger.feed(flags: .maskControl, timestamp: 0))
        XCTAssertTrue(trigger.feed(flags: .maskControl, timestamp: 0.3))
        XCTAssertEqual(trigger.lastOutcome, .fired)
    }

    /// Tapping the key in passing during a drag must not summon anything.
    func testABriefTapDoesNotOpenAShelf() {
        let trigger = makeTrigger()

        XCTAssertFalse(trigger.feed(flags: .maskControl, timestamp: 0))
        XCTAssertFalse(trigger.feed(flags: .maskControl, timestamp: 0.1))
        XCTAssertFalse(trigger.feed(flags: [], timestamp: 0.15))
        XCTAssertEqual(trigger.lastOutcome, .notHeld)

        // Picking it up again starts the clock over.
        XCTAssertFalse(trigger.feed(flags: .maskControl, timestamp: 0.2))
        XCTAssertEqual(trigger.lastOutcome, .holding(0))
    }

    func testADifferentModifierDoesNothing() {
        let trigger = makeTrigger(key: .control)

        XCTAssertFalse(trigger.feed(flags: .maskCommand, timestamp: 0))
        XCTAssertFalse(trigger.feed(flags: .maskCommand, timestamp: 1.0))
        XCTAssertEqual(trigger.lastOutcome, .notHeld)
    }

    /// The conflict worth getting right: ⇧ held while dragging *out of* a
    /// shelf already keeps that shelf open (Tip #10). It must not also open
    /// a second shelf.
    func testADragOutOfOurOwnShelfIsIgnored() {
        let trigger = makeTrigger(key: .shift)

        XCTAssertFalse(trigger.feed(flags: .maskShift, timestamp: 0, isOwnDrag: true))
        XCTAssertFalse(trigger.feed(flags: .maskShift, timestamp: 1.0, isOwnDrag: true))
        XCTAssertEqual(trigger.lastOutcome, .notHeld)
    }

    func testOneDragOpensOneShelf() {
        let trigger = makeTrigger()
        XCTAssertFalse(trigger.feed(flags: .maskControl, timestamp: 0))
        XCTAssertTrue(trigger.feed(flags: .maskControl, timestamp: 0.3))

        // Still holding, still the same drag.
        XCTAssertFalse(trigger.feed(flags: .maskControl, timestamp: 0.6))
        XCTAssertFalse(trigger.feed(flags: .maskControl, timestamp: 1.0))
        XCTAssertEqual(trigger.lastOutcome, .coolingDown)
    }

    func testItWorksAgainAfterTheCooldown() {
        let trigger = makeTrigger()
        _ = trigger.feed(flags: .maskControl, timestamp: 0)
        XCTAssertTrue(trigger.feed(flags: .maskControl, timestamp: 0.3))

        let after = 0.3 + ModifierDragTrigger.Configuration.default.cooldown + 0.1
        XCTAssertFalse(trigger.feed(flags: .maskControl, timestamp: after))
        XCTAssertTrue(trigger.feed(flags: .maskControl, timestamp: after + 0.3))
    }

    func testResetEndsTheDrag() {
        let trigger = makeTrigger()
        XCTAssertFalse(trigger.feed(flags: .maskControl, timestamp: 0))

        trigger.reset()

        // The hold has to start over, so the old start time can't carry into
        // the next drag and fire it instantly.
        XCTAssertFalse(trigger.feed(flags: .maskControl, timestamp: 0.3))
        XCTAssertEqual(trigger.lastOutcome, .holding(0))
    }

    func testEveryKeyMapsToADistinctFlag() {
        let flags = ModifierDragTrigger.Key.allCases.map(\.flag.rawValue)

        XCTAssertEqual(Set(flags).count, ModifierDragTrigger.Key.allCases.count)
    }
}
