import Carbon.HIToolbox
@testable import UsageTray
import XCTest

@MainActor
final class HotkeyDescriptionTests: XCTestCase {
    // MARK: - Key names

    // The pane used to know five key codes and print "Key 2" for everything
    // else, so a rebind couldn't tell the user what they had just pressed.

    func testNamesTheKeysThatHaveNoPrintableCharacter() {
        XCTAssertEqual(HotkeyDescription.keyName(for: UInt32(kVK_Space)), "Space")
        XCTAssertEqual(HotkeyDescription.keyName(for: UInt32(kVK_Return)), "Return")
        XCTAssertEqual(HotkeyDescription.keyName(for: UInt32(kVK_Escape)), "Esc")
        XCTAssertEqual(HotkeyDescription.keyName(for: UInt32(kVK_LeftArrow)), "←")
        XCTAssertEqual(HotkeyDescription.keyName(for: UInt32(kVK_F5)), "F5")
    }

    func testResolvesALetterFromTheKeyboardLayout() {
        // Deliberately not asserting a specific letter: the layout decides,
        // and a Dvorak or AZERTY machine gets a different (correct) one. What
        // matters is that it's a real character rather than the old fallback.
        let name = HotkeyDescription.keyName(for: UInt32(kVK_ANSI_A))

        XCTAssertFalse(name.hasPrefix("Key "), "a letter key should resolve through the keyboard layout, not fall back")
        XCTAssertEqual(name.count, 1)
        XCTAssertEqual(name, name.uppercased())
    }

    func testFallsBackForAKeyCodeThatTypesNothing() {
        XCTAssertEqual(HotkeyDescription.keyName(for: 9999), "Key 9999")
    }

    // MARK: - Modifiers

    func testModifiersUseApplesCanonicalOrder() {
        let all = UInt32(cmdKey) | UInt32(optionKey) | UInt32(controlKey) | UInt32(shiftKey)

        XCTAssertEqual(HotkeyDescription.modifierSymbols(all), "⌃⌥⇧⌘")
    }

    func testDescribesTheDefaultCombo() {
        XCTAssertEqual(
            HotkeyDescription.string(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
            "⌥Space"
        )
    }

    // MARK: - What may be registered

    // RegisterEventHotKey claims a combo system-wide, so a bare key would be
    // swallowed in every app for as long as this one runs.

    func testABareKeyIsRejected() {
        XCTAssertFalse(HotkeyDescription.isRegisterable(modifiers: 0))
    }

    func testShiftAloneIsRejected() {
        XCTAssertFalse(HotkeyDescription.isRegisterable(modifiers: UInt32(shiftKey)))
    }

    func testCommandOptionOrControlIsEnough() {
        XCTAssertTrue(HotkeyDescription.isRegisterable(modifiers: UInt32(cmdKey)))
        XCTAssertTrue(HotkeyDescription.isRegisterable(modifiers: UInt32(optionKey)))
        XCTAssertTrue(HotkeyDescription.isRegisterable(modifiers: UInt32(controlKey)))
        XCTAssertTrue(HotkeyDescription.isRegisterable(modifiers: UInt32(shiftKey) | UInt32(cmdKey)))
    }
}
