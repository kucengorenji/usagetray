import AppKit
import SwiftUI

/// A transparent, expanding view that lets the user drag the window from
/// this specific area only — the header's otherwise-empty space between the
/// shelf name and its buttons — rather than the whole window background.
///
/// `FloatingPanel.isMovableByWindowBackground` had to be turned off because
/// it hijacked dragging a row *out* of the shelf into "drag the window"
/// instead. This gives that convenience back without reintroducing that
/// conflict: only this one bounded area triggers a window drag, everything
/// else (rows, buttons, the header icon's own onDrag) is unaffected.
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandleNSView {
        DragHandleNSView()
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {}

    final class DragHandleNSView: NSView {
        override func mouseDown(with event: NSEvent) {
            // The standard AppKit API for "drag the window starting from
            // this specific view", used exactly because
            // isMovableByWindowBackground is too broad for our case.
            window?.performDrag(with: event)
        }
    }
}
