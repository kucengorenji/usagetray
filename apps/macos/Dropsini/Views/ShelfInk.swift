import AppKit
import SwiftUI

/// The washes the shelf's chrome is drawn in, for both appearances.
///
/// The chrome was tuned on a dark card — white at a few percent for a
/// lifted surface, black for a recessed one — and hardcoded that way. The
/// card is a system material, so in Light Mode it turns light, and white at
/// 7% on it is nothing at all: the summary pill and the paste pill lost
/// their shape, and the corner buttons became dark smudges. These resolve
/// when drawn: dark appearance gets exactly the values it always had, light
/// gets their counterparts.
enum ShelfInk {
    /// A surface raised off the card: white on dark, a light grey on light.
    static func raised(_ opacity: Double) -> Color {
        adaptive(dark: NSColor.white.withAlphaComponent(opacity), light: NSColor.black.withAlphaComponent(opacity * 0.6))
    }

    /// A surface sunk into the card: black on dark, much fainter on light,
    /// where a dark disc reads as a hole rather than a button.
    static func recessed(_ opacity: Double) -> Color {
        adaptive(dark: NSColor.black.withAlphaComponent(opacity), light: NSColor.black.withAlphaComponent(opacity * 0.3))
    }

    private static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}
