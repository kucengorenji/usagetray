import AppKit
import CoreGraphics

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
    var isEnabled: Bool = AppPreferences.shakeEnabled

    private let recognizer = ShakeGestureRecognizer()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    /// .mouseMoved is deliberately excluded: this detector is meant to fire
    /// only while an actual drag-and-drop session is in progress (see
    /// `handle`'s NSPasteboard(name: .drag) check below), which by
    /// definition means a mouse button is held — .leftMouseDragged/
    /// .rightMouseDragged are the only event types that can ever be part
    /// of one.
    private static let monitoredEventMask: CGEventMask =
        (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.rightMouseDragged.rawValue)

    private static let minSpeedRange: ClosedRange<CGFloat> = 200 ... 800 // least...most sensitive

    init() {
        applySensitivity(AppPreferences.shakeSensitivity)
    }

    /// `sensitivity` is 0 (needs a bigger, faster shake) ... 1 (triggers on a
    /// gentler one) — maps onto the recognizer's speed threshold. Safe to
    /// call live from Settings; it mutates the recognizer's configuration in
    /// place rather than recreating it, so an in-progress shake isn't reset.
    func applySensitivity(_ sensitivity: Double) {
        recognizer.configuration.minSpeed = Self.minSpeed(forSensitivity: sensitivity)
    }

    /// Pulled out as a pure function so the mapping itself is unit-testable
    /// without reaching into the recognizer's private state.
    static func minSpeed(forSensitivity sensitivity: Double) -> CGFloat {
        let clamped = min(max(sensitivity, 0), 1)
        let span = minSpeedRange.upperBound - minSpeedRange.lowerBound
        return minSpeedRange.upperBound - CGFloat(clamped) * span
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
        // macOS disables a tap it judges too slow to keep up with; the
        // documented recovery is to re-enable it immediately, otherwise the
        // gesture goes silently dead for the rest of the session.
        if eventType == .tapDisabledByTimeout {
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return
        }

        guard isEnabled else { return }

        // Only ever treat this as a candidate shake sample while an actual
        // OS drag-and-drop session — a real dragged file/text/image, not
        // just a mouse button held down for some other reason (a text
        // selection, a window resize, a Finder marquee-select) — is in
        // progress. macOS populates this special "drag pasteboard" for the
        // duration of any active drag session system-wide; checking it is
        // the standard way to tell the two apart from a low-level event
        // tap, which has no visibility into AppKit's NSDraggingSession itself.
        guard !(NSPasteboard(name: .drag).pasteboardItems?.isEmpty ?? true) else { return }

        // CGEvent's coordinate space (origin top-left) differs from
        // NSEvent.mouseLocation's (origin bottom-left) — irrelevant here,
        // since the recognizer only ever looks at deltas between
        // consecutive samples. The panel's actual on-screen position is
        // computed separately, from a fresh NSEvent.mouseLocation, at the
        // moment the shelf is actually shown (FloatingPanel.showNearMouse).
        let position = event.location
        let timestamp = TimeInterval(event.timestamp) / 1_000_000_000.0

        if recognizer.feed(position: position, timestamp: timestamp) {
            DispatchQueue.main.async { [weak self] in
                self?.onShakeDetected?()
            }
        }
    }

    deinit {
        stopMonitoring()
    }
}
