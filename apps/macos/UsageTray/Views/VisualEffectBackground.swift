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
///
/// **On macOS 26 and later it is Liquid Glass** (`NSGlassEffectView`) — the
/// material the system itself now uses for things that float over content.
/// It draws its own lit edge and refraction, so `ShelfGlass` stops drawing
/// the imitation of one; a shelf's colour goes *into* the glass as its tint
/// rather than around it. Earlier systems keep the HUD material below.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    /// Corner radius, so the blur is clipped to the card rather than a
    /// rectangle showing at the corners.
    var cornerRadius: CGFloat
    /// The shelf's own colour, laid into Liquid Glass. Ignored before it.
    var tint: NSColor?
    /// Liquid Glass when the system has it and Settings hasn't turned it off.
    var prefersLiquidGlass = true
    /// Interactive pointer refraction on macOS 27+; off for non-interactive chrome backdrops.
    var isInteractive = true

    /// Whether this system can draw Liquid Glass at all.
    static var liquidGlassAvailable: Bool {
        if #available(macOS 26.0, *) {
            return true
        }
        return false
    }

    /// The Settings switch: on unless the user went back to the classic look.
    static let preferenceKey = "useLiquidGlass"

    /// How strongly a shelf's colour tints the glass: enough to tell two
    /// pinned shelves apart across the screen, not so much that the glass
    /// turns into a coloured panel.
    static let tintStrength: CGFloat = 0.32

    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *), prefersLiquidGlass {
            let glass = NSGlassEffectView()
            glass.style = .regular
            configure(glass)
            return PassThroughView(wrapping: glass)
        }
        return makeVisualEffectView()
    }

    func updateNSView(_ view: NSView, context: Context) {
        if #available(macOS 26.0, *), let glass = (view as? PassThroughView)?.wrapped as? NSGlassEffectView {
            configure(glass)
            return
        }
        guard let view = view as? NSVisualEffectView else { return }
        view.material = material
        view.blendingMode = blendingMode
        view.layer?.cornerRadius = cornerRadius
    }

    @available(macOS 26.0, *)
    private func configure(_ glass: NSGlassEffectView) {
        glass.cornerRadius = cornerRadius
        glass.tintColor = tint?.withAlphaComponent(Self.tintStrength)
        if #available(macOS 27.0, *) {
            // The glass answers the pointer on interactive shelves; static backdrops keep it off.
            glass.effectIsInteractive = isInteractive
        }
    }

    private func makeVisualEffectView() -> NSVisualEffectView {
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
}

/// Holds the glass without ever taking a click.
///
/// A background view is still a real subview of the hosting view, and
/// interactive glass handles the mouse itself — so a press on the card's
/// empty space could land on the glass instead of reaching SwiftUI, and the
/// rubber band and click-to-deselect there would stop working. Declining
/// every hit test leaves the glass purely something to look at.
final class PassThroughView: NSView {
    let wrapped: NSView

    init(wrapping view: NSView) {
        wrapped = view
        super.init(frame: .zero)
        view.autoresizingMask = [.width, .height]
        view.frame = bounds
        addSubview(view)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("created in code only")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
