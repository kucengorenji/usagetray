import AppKit
import Combine

class CursorShakeDetector {
    static let shared = CursorShakeDetector()
    
    var onShakeDetected: (() -> Void)?
    var isEnabled: Bool = true
    
    private var globalMonitor: Any?
    private var localMonitor: Any?
    
    private var lastLocation: NSPoint = .zero
    private var lastTimestamp: TimeInterval = 0
    private var reversals: Int = 0
    private var lastDirection: Int = 0 // 1 = right, -1 = left, 0 = none
    private var lastReversalTimestamp: TimeInterval = 0
    
    func startMonitoring() {
        stopMonitoring()
        
        lastLocation = NSEvent.mouseLocation
        lastTimestamp = ProcessInfo.processInfo.systemUptime
        
        let eventHandler: (NSEvent) -> Void = { [weak self] event in
            self?.handleMouseMoved(event)
        }
        
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: eventHandler)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
            eventHandler(event)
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
    
    private func handleMouseMoved(_ event: NSEvent) {
        guard isEnabled else { return }
        
        let currentLocation = NSEvent.mouseLocation
        let currentTimestamp = ProcessInfo.processInfo.systemUptime
        
        let dx = currentLocation.x - lastLocation.x
        let dt = currentTimestamp - lastTimestamp
        
        // Reset if mouse has been stationary for more than 400ms
        if dt > 0.4 {
            reversals = 0
            lastDirection = 0
        }
        
        let minDistance: CGFloat = 12.0
        
        if abs(dx) > minDistance {
            let currentDirection = dx > 0 ? 1 : -1
            
            if lastDirection != 0 && currentDirection != lastDirection {
                reversals += 1
                lastReversalTimestamp = currentTimestamp
                
                // If 3 direction reversals happen within short time frame -> SHAKE DETECTED!
                if reversals >= 3 {
                    reversals = 0
                    lastDirection = 0
                    DispatchQueue.main.async { [weak self] in
                        self?.onShakeDetected?()
                    }
                }
            }
            
            lastDirection = currentDirection
        }
        
        lastLocation = currentLocation
        lastTimestamp = currentTimestamp
    }
    
    deinit {
        stopMonitoring()
    }
}
