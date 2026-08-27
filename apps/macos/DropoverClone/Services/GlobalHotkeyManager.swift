import AppKit

class GlobalHotkeyManager {
    static let shared = GlobalHotkeyManager()
    
    var onHotkeyTriggered: (() -> Void)?
    
    private var globalMonitor: Any?
    private var localMonitor: Any?
    
    func startMonitoring() {
        stopMonitoring()
        
        // Listen for Option + Space
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.checkHotkey(event)
        }
        
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if self?.checkHotkey(event) == true {
                return nil // Consume event
            }
            return event
        }
    }
    
    @discardableResult
    private func checkHotkey(_ event: NSEvent) -> Bool {
        // Space key is keyCode 49
        let isSpaceKey = event.keyCode == 49
        let hasOptionModifier = event.modifierFlags.contains(.option)
        
        if isSpaceKey && hasOptionModifier {
            DispatchQueue.main.async { [weak self] in
                self?.onHotkeyTriggered?()
            }
            return true
        }
        return false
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
    
    deinit {
        stopMonitoring()
    }
}
