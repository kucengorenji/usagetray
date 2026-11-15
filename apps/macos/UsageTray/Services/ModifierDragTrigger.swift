import CoreGraphics
import Foundation

/// Opening a shelf by holding a modifier key while dragging — the trigger
/// Dropover ships switched **on by default**, alongside shake.
///
/// It matters more than a second convenience. Four sessions were lost to
/// shake being the only gesture route: when the recognizer was dead there
/// was no way to open a shelf mid-drag at all, and no way to tell whether
/// the problem was the gesture, the permissions or the drop handling. This
/// route shares the same event tap and the same permissions, but needs *no
/// gesture recognition whatsoever* — a flag is either set or it isn't.
///
/// Pure and AppKit-free, like `ShakeGestureRecognizer`, so its rules are
/// testable without an event tap.
final class ModifierDragTrigger {
    /// The modifiers offered. Deliberately not ⇧ by default — see
    /// `AppPreferences.modifierTriggerKey` for why.
    enum Key: String, CaseIterable, Identifiable {
        case control
        case option
        case command
        case shift

        var id: String {
            rawValue
        }

        var symbol: String {
            switch self {
            case .control: "⌃"
            case .option: "⌥"
            case .command: "⌘"
            case .shift: "⇧"
            }
        }

        var displayName: String {
            switch self {
            case .control: String(localized: "Control ⌃")
            case .option: String(localized: "Option ⌥")
            case .command: String(localized: "Command ⌘")
            case .shift: String(localized: "Shift ⇧")
            }
        }

        var flag: CGEventFlags {
            switch self {
            case .control: .maskControl
            case .option: .maskAlternate
            case .command: .maskCommand
            case .shift: .maskShift
            }
        }
    }

    struct Configuration {
        var key: Key = .control
        /// The modifier must be held this long before a shelf opens, so
        /// tapping it in passing during a drag doesn't summon one.
        var holdDuration: TimeInterval = 0.25
        /// Silence after firing, so one drag opens one shelf.
        var cooldown: TimeInterval = 1.5

        static let `default` = Configuration()
    }

    var configuration: Configuration

    /// Why the last sample didn't open a shelf — same reasoning as
    /// `ShakeGestureRecognizer.SampleOutcome`: a trigger that can fail must
    /// say where (`docs/dropsini-prd.md` Q1).
    enum Outcome: Equatable {
        case notHeld
        /// Held, but not yet for long enough.
        case holding(TimeInterval)
        case coolingDown
        case fired
    }

    private(set) var lastOutcome: Outcome = .notHeld
    private var heldSince: TimeInterval?
    private var cooldownUntil: TimeInterval = 0

    init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    /// Feed the modifier state of each drag event.
    ///
    /// `isOwnDrag` is true when the drag started from one of our own shelves.
    /// That case is excluded because dragging *out* of a shelf with a
    /// modifier held is already a gesture — Shift keeps the shelf open
    /// (Tip #10) — and it must not also summon a second shelf.
    @discardableResult
    func feed(flags: CGEventFlags, timestamp: TimeInterval, isOwnDrag: Bool = false) -> Bool {
        guard flags.contains(configuration.key.flag), !isOwnDrag else {
            heldSince = nil
            lastOutcome = .notHeld
            return false
        }

        guard timestamp >= cooldownUntil else {
            lastOutcome = .coolingDown
            return false
        }

        let start = heldSince ?? timestamp
        heldSince = start

        let held = timestamp - start
        guard held >= configuration.holdDuration else {
            lastOutcome = .holding(held)
            return false
        }

        heldSince = nil
        cooldownUntil = timestamp + configuration.cooldown
        lastOutcome = .fired
        return true
    }

    /// Called when a drag ends, so the next one starts clean.
    func reset() {
        heldSince = nil
        lastOutcome = .notHeld
    }
}
