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
    var isEnabled: Bool = true

    private let recognizer = ShakeGestureRecognizer()
    private var globalMonitor: Any?
    private var localMonitor: Any?

    private static let monitoredEvents: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]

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
