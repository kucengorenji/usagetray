import AppKit

/// AppKit glue around `ShakeGestureRecognizer`: feeds it live cursor samples
/// and fires `onShakeDetected` on the main thread when it reports a shake.
///
/// Previously this only watched `.mouseMoved`, which macOS stops sending the
/// moment a mouse button is held down — exactly what happens while dragging
/// a file. That made the app's headline gesture, "shake while dragging a
/// file", never fire. `.leftMouseDragged` / `.rightMouseDragged` cover that.
class CursorShakeDetector {
    static let shared = CursorShakeDetector()

    var onShakeDetected: (() -> Void)?
    var isEnabled: Bool = AppPreferences.shakeEnabled

    private let recognizer = ShakeGestureRecognizer()
    private var globalMonitor: Any?
    private var localMonitor: Any?

    private static let monitoredEvents: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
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

        let handleEvent: (NSEvent) -> Void = { [weak self] event in
            self?.handleMouseEvent(event)
        }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: Self.monitoredEvents, handler: handleEvent)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.monitoredEvents) { event in
            handleEvent(event)
            return event
        }
    }

    func stopMonitoring() {
        if let monitor = globalMonitor {
            NSEvent.removeMonitor(monitor)
            globalMonitor = nil
        }
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
    }

    private func handleMouseEvent(_ event: NSEvent) {
        guard isEnabled else { return }

        let position = NSEvent.mouseLocation
        let timestamp = ProcessInfo.processInfo.systemUptime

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
