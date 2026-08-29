import AppKit
import CoreGraphics
import Darwin

/// AppKit/CG glue around `ShakeGestureRecognizer`: feeds it live cursor
/// samples and fires `onShakeDetected` on the main thread when it reports a
/// shake.
///
/// Uses a `CGEventTap`, not `NSEvent.addGlobalMonitorForEvents`/
/// `addLocalMonitorForEvents` (the previous approach): NSEvent monitors are
/// only delivered while the run loop is in `.default` mode, and macOS
/// switches to `NSEventTrackingRunLoopMode` for the duration of any active
/// drag-and-drop session — which is exactly the app's headline gesture
/// (shake while holding a dragged file), so the NSEvent-based version never
/// actually fired for it. A CGEventTap's run loop source, added explicitly
/// to `.commonModes`, keeps receiving events through that mode switch.
///
/// A session-level tap sees every event system-wide, in our own app's
/// windows and every other app's alike, so there's no more local/global
/// split to maintain — one tap covers everything the two NSEvent monitors
/// used to split between them.
class CursorShakeDetector {
    static let shared = CursorShakeDetector()

    var onShakeDetected: (() -> Void)?
    /// Fired when the modifier-drag trigger opens a shelf. A separate
    /// callback rather than reusing `onShakeDetected` so the two routes stay
    /// distinguishable in logs and in the pipeline view.
    var onModifierTriggered: (() -> Void)?
    /// Whether the drag in progress started from one of our own shelves —
    /// set by `ShelfView` when a drag out begins. The modifier trigger
    /// ignores those, since a modifier held while dragging *out* already
    /// means something else (Tip #10).
    var isDraggingFromOwnShelf = false
    var isEnabled: Bool = AppPreferences.shakeEnabled

    private let recognizer = ShakeGestureRecognizer()
    private let modifierTrigger = ModifierDragTrigger()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    /// Whether the tap exists and macOS still has it switched on. Both are
    /// separately observable stages of the pipeline: `tapCreate` can succeed
    /// and the tap can still be disabled later by a timeout.
    var isTapCreated: Bool {
        eventTap != nil
    }

    var isTapEnabled: Bool {
        guard let eventTap else { return false }
        return CGEvent.tapIsEnabled(tap: eventTap)
    }

    /// The thresholds currently in force, so Settings can show what a sample
    /// is actually being measured against rather than restating defaults.
    var activeConfiguration: ShakeGestureRecognizer.Configuration {
        recognizer.configuration
    }

    /// .mouseMoved is deliberately excluded: a plain wave of the cursor with
    /// nothing held down shouldn't summon the shelf, only .leftMouseDragged/
    /// .rightMouseDragged (some mouse button held) should. This can't
    /// distinguish "actually dragging a file/text/image" from "a button
    /// happens to be held for some other reason" (a text selection, a
    /// window resize) — there's no general API for a background process to
    /// see into another app's NSDraggingSession (an earlier attempt tried
    /// checking NSPasteboard(name: .drag), but that pasteboard is only
    /// visible to the drag's actual source/target, not arbitrary observers,
    /// so the check always read empty and shake stopped firing entirely).
    /// Requiring *some* button held is the closest reliable approximation.
    private static let monitoredEventMask: CGEventMask =
        (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.rightMouseDragged.rawValue)
            // Mouse-up carries no gesture information, but it is what marks
            // the end of a drag — without it the modifier trigger's held-for
            // timer would run on across separate drags.
            | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.rightMouseUp.rawValue)

    /// How many direction reversals inside the recognizer's window make a
    /// shake, at each end of the slider.
    ///
    /// These are the numbers the recorded corpus separates on
    /// (`design.md` §10.6): a brisk shake produces 7 reversals in 0.6s and a
    /// gentle one 3, while every recorded drag tops out at 2. So 3 admits
    /// both shakes and 5 admits only the deliberate one, with every piece of
    /// ordinary work rejected at either setting.
    private static let reversalRange = 3 ... 5 // most...least sensitive

    init() {
        applySensitivity(AppPreferences.shakeSensitivity)
    }

    /// `sensitivity` is 0 (needs a bigger, more deliberate shake) ... 1
    /// (triggers on a gentler one). Safe to call live from Settings; it
    /// mutates the recognizer's configuration in place rather than recreating
    /// it, so a gesture in progress isn't discarded.
    func applySensitivity(_ sensitivity: Double) {
        recognizer.configuration.requiredReversals = Self.requiredReversals(forSensitivity: sensitivity)
    }

    /// Live from Settings, like the sensitivity slider.
    func applyModifierKey(_ key: ModifierDragTrigger.Key) {
        modifierTrigger.configuration.key = key
        modifierTrigger.reset()
    }

    var modifierTriggerOutcome: ModifierDragTrigger.Outcome {
        modifierTrigger.lastOutcome
    }

    /// Pure so the mapping is testable without reaching into the recognizer.
    ///
    /// This replaced a mapping onto a *speed* threshold, which the corpus
    /// showed did nothing at all: `minDistance` demanded 12 x the polling
    /// rate in pt/s — 948 pt/s on this Mac — while the slider only spanned
    /// 200...800 pt/s, so the hardcoded gate dominated at every position and
    /// the control was decorative (`design.md` §10.2). Reversal count is
    /// something the user can feel, and nothing else overrides it.
    static func requiredReversals(forSensitivity sensitivity: Double) -> Int {
        let clamped = min(max(sensitivity, 0), 1)
        let span = Double(reversalRange.upperBound - reversalRange.lowerBound)
        return reversalRange.upperBound - Int((clamped * span).rounded())
    }

    /// Converts a `CGEvent.timestamp` into seconds.
    ///
    /// The raw value is **already in nanoseconds**, so this is a plain
    /// divide. That is not what this used to do, and the story is worth
    /// keeping because the same mistake happened twice.
    ///
    /// T4.1 changed this from `/ 1e9` to a mach-timebase conversion
    /// (`* numer / denom / 1e9`), on the reasoning that `CGEvent.timestamp`
    /// is in mach absolute time units — which is what Apple's own
    /// documentation implies in places. On Apple Silicon the timebase is
    /// 125/3, so that multiplied every `dt` by 41.67. Every speed came out
    /// 41.67x too small, the 0.4s idle reset became 9.6ms of real time — so
    /// *every* sample reset the reversal streak — and the gesture became
    /// unreachable no matter how hard anyone shook.
    ///
    /// It was measured, finally, rather than argued about:
    /// `ShakeDiagnostics.clockRatio` compares elapsed time as this function
    /// reports it against the wall clock. It read **41.671** — exactly 125/3.
    /// A correct conversion reads 1.000, which this one does.
    ///
    /// The old tests could not have caught it: they built their input with
    /// `machTime(fromSeconds:)`, the exact inverse of the function under
    /// test, so they round-tripped through the very assumption that was
    /// wrong. `clockRatio` stays in the diagnostics as the guard that
    /// actually works — it compares against a clock we did not derive.
    static func seconds(fromEventTimestamp raw: UInt64) -> TimeInterval {
        TimeInterval(raw) / 1_000_000_000.0
    }

    func startMonitoring() {
        stopMonitoring()

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: Self.monitoredEventMask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                if let userInfo {
                    let detector = Unmanaged<CursorShakeDetector>.fromOpaque(userInfo).takeUnretainedValue()
                    detector.handle(eventType: type, event: event)
                }
                // Listen-only: never withhold the event from its real
                // destination — the drag session this gesture is meant to
                // work *during* has to keep running normally.
                return Unmanaged.passUnretained(event)
            },
            userInfo: selfPtr
        ) else {
            Log.shake.error("Failed to create shake-detection event tap — check Accessibility permission.")
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source

        Log.shake.info("Event tap created and enabled.")
    }

    func stopMonitoring() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    private func handle(eventType: CGEventType, event: CGEvent) {
        // macOS disables a tap it judges too slow to keep up with
        // (.tapDisabledByTimeout), and can also disable it on the user's
        // behalf (.tapDisabledByUserInput); the documented recovery for both
        // is to re-enable it immediately, otherwise the gesture goes
        // silently dead for the rest of the session.
        if eventType == .leftMouseUp || eventType == .rightMouseUp {
            modifierTrigger.reset()
            isDraggingFromOwnShelf = false
            return
        }

        if eventType == .tapDisabledByTimeout || eventType == .tapDisabledByUserInput {
            Log.shake.warning("Event tap disabled by the system (\(String(describing: eventType), privacy: .public)) — re-enabling.")
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return
        }

        guard isEnabled else { return }

        // CGEvent's coordinate space (origin top-left) differs from
        // NSEvent.mouseLocation's (origin bottom-left) — irrelevant here,
        // since the recognizer only ever looks at deltas between
        // consecutive samples. The panel's actual on-screen position is
        // computed separately, from a fresh NSEvent.mouseLocation, at the
        // moment the shelf is actually shown (FloatingPanel.showNearMouse).
        let position = event.location
        let timestamp = Self.seconds(fromEventTimestamp: event.timestamp)

        ShakeTraceRecorder.shared.record(position: position, timestamp: timestamp)

        // Pulled into a local so the condition fits on one line: SwiftFormat
        // wraps a long multi-clause `if` onto its own brace line and
        // SwiftLint then objects to that brace.
        let modifierFired = AppPreferences.modifierTriggerEnabled && modifierTrigger.feed(
            flags: event.flags,
            timestamp: timestamp,
            isOwnDrag: isDraggingFromOwnShelf
        )
        if modifierFired {
            DispatchQueue.main.async { [weak self] in
                self?.onModifierTriggered?()
            }
        }

        let didFire = recognizer.feed(position: position, timestamp: timestamp)
        ShakeDiagnostics.shared.record(
            outcome: recognizer.lastOutcome,
            strokeLength: recognizer.lastStrokeLength,
            eventTimestamp: timestamp
        )

        if didFire {
            DispatchQueue.main.async { [weak self] in
                self?.onShakeDetected?()
            }
        }
    }

    deinit {
        stopMonitoring()
    }
}
