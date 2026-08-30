import AppKit
import SwiftUI

/// The shelf's glass.
///
/// SwiftUI's `.regularMaterial` blurs what is *inside the same window*, which
/// on a transparent panel with nothing behind it means it barely blurs
/// anything — the shelf came out flat and grey rather than frosted. Dropover's
/// shelf reads as a pane of glass laid over the desktop, and that needs
/// `NSVisualEffectView` with `.behindWindow` blending, which samples what is
/// actually on screen behind the window.
///
/// `.hudWindow` is the material closest to it: darker and more saturated than
/// a sidebar, which suits a small panel floating over arbitrary content.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    /// Corner radius, so the blur is clipped to the card rather than a
    /// rectangle showing at the corners.
    var cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        // .active rather than .followsWindowActiveState: the shelf is a
        // nonactivating panel, so its window is almost never key — left to
        // follow, the glass would spend its whole life inactive and grey.
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blendingMode
        view.layer?.cornerRadius = cornerRadius
    }
}
