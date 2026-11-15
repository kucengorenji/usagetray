import AppKit
import SwiftUI

/// A transparent view that lets the user drag the window by clicking
/// through it, meant to be attached via `.background(...)` to a small,
/// explicitly-sized SwiftUI view (a grip icon in the header) rather than
/// given a frame of its own — this type has no intrinsic content size, so
/// asking it to fill available space directly (e.g.
/// `.frame(maxWidth: .infinity, maxHeight: .infinity)`) throws off the
/// hosting SwiftUI content's fitting-size calculation.
///
/// `FloatingPanel.isMovableByWindowBackground` had to be turned off because
/// it hijacked dragging a row *out* of the shelf into "drag the window"
/// instead. This gives that convenience back without reintroducing that
/// conflict: only this one small, bounded area triggers a window drag,
/// everything else (rows, buttons, the header icon's own onDrag) is
/// unaffected.
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandleNSView {
        DragHandleNSView()
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {}

    final class DragHandleNSView: NSView {
        /// The shelf is a nonactivating panel, so it is almost never the key
        /// window. Without this the first click on it is spent making the
        /// window key and the drag never starts — which is why grabbing the
        /// shelf felt like it needed two attempts.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func mouseDown(with event: NSEvent) {
            // The standard AppKit API for "drag the window starting from
            // this specific view", used exactly because
            // isMovableByWindowBackground is too broad for our case.
            window?.performDrag(with: event)
        }
    }
}
