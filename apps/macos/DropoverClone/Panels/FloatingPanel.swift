import AppKit
import SwiftUI

class FloatingPanel<Content: View>: NSPanel {
    init(contentView: Content, contentRect: NSRect = NSRect(x: 0, y: 0, width: 280, height: 360)) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .utilityWindow, .hudWindow],
            backing: .buffered,
            defer: false
        )
        
        self.level = .statusBar
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.isMovableByWindowBackground = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.hidesOnDeactivate = false
        
        let hostingView = NSHostingView(rootView: contentView)
        self.contentView = hostingView
    }
    
    func showNearMouse() {
        let mouseLoc = NSEvent.mouseLocation
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        
        var targetX = mouseLoc.x - (frame.width / 2)
        var targetY = mouseLoc.y - frame.height - 20
        
        // Keep window within screen bounds
        targetX = max(screenFrame.minX + 10, min(targetX, screenFrame.maxX - frame.width - 10))
        targetY = max(screenFrame.minY + 10, min(targetY, screenFrame.maxY - frame.height - 10))
        
        self.setFrameOrigin(NSPoint(x: targetX, y: targetY))
        self.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    
    func toggleNearMouse() {
        if self.isVisible {
            self.orderOut(nil)
        } else {
            showNearMouse()
        }
    }
    
    override var canBecomeKey: Bool {
        return true
    }
    
    override var canBecomeMain: Bool {
        return true
    }
}
