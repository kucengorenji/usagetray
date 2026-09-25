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
/// `.hudWindow`, and this one took two goes to get right.
///
/// It was briefly changed to `.popover` on the reading that Dropover's shelf
/// was the *lighter* of the two. It is the opposite: side by side, the real
/// shelf is darker and higher-contrast than this one was, and popover
/// material — which is designed to sit over a bright document — washed the
/// card out to grey against a desktop. HUD material is the dark, dense one,
/// and dense is what lets a small panel hold its own over arbitrary
/// content.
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
        // Emphasised, so the vibrancy keeps its saturation on a panel that is
        // never the key window. Without it the glass desaturates to grey the
        // moment focus goes elsewhere — which for this app is always.
        view.isEmphasized = true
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
