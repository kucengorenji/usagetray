import SwiftUI

/// What makes the shelf look like glass rather than like a blurred
/// rectangle.
///
/// Held apart from `ShelfView` because it is one idea — how a pane of glass
/// is lit — expressed as layers that only make sense together, and because
/// it is the part most worth getting right: side by side with the real
/// Dropover, the lighting is what gave this away, not the blur.
struct ShelfGlass: ViewModifier {
    let cornerRadius: CGFloat
    /// The shelf's own colour, if it has been given one.
    let tint: Color?
    /// True while a drag is over the shelf — the one state that outlines it
    /// outright, because it has to be unmistakable.
    let isTargeted: Bool
    /// Liquid Glass lights its own edge and refracts what's behind it; the
    /// sheen and lit edge below are an imitation of exactly that, and drawn
    /// on top of the real thing they double it into a visible border.
    var isLiquidGlass = false
    /// Where the card is inside the content this modifies, when that
    /// content is larger than the card — `ShelfView` draws its card as a
    /// mask moving over a still backdrop, and the lighting follows the mask.
    var card: CGRect?

    func body(content: Content) -> some View {
        content
            // A faint sheen *through* the pane, brightest at the top. Glass
            // is lit, and light falls off; a flat fill reads as plastic.
            .overlay(alignment: .topLeading) { placed(shape.fill(sheen).opacity(isLiquidGlass ? 0 : 1)) }
            // Light caught along the top edge and lost by the middle.
            //
            // This used to be a half-point stroke of near-white all the way
            // round, blended plusLighter — which is a drawn border on a dark
            // rectangle, and was the single clearest tell next to the real
            // thing. Real glass has no outline; it has a lit edge.
            .overlay(alignment: .topLeading) { placed(shape.strokeBorder(edgeLight, lineWidth: 0.75).opacity(isLiquidGlass ? 0 : 1)) }
            .overlay(alignment: .topLeading) { placed(shape.strokeBorder(outline, lineWidth: outlineWidth)) }
            .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius, y: shadowOffset)
    }

    /// A lighting layer at the card's place, or filling the content when no
    /// place is given.
    @ViewBuilder
    private func placed(_ layer: some View) -> some View {
        if let card {
            layer
                .frame(width: card.width, height: card.height)
                .offset(x: card.minX, y: card.minY)
                .allowsHitTesting(false)
        } else {
            layer.allowsHitTesting(false)
        }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private var sheen: LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(0.07), Color.white.opacity(0.01)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var edgeLight: LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(0.34), Color.white.opacity(0.08), .clear],
            startPoint: .top,
            endPoint: .center
        )
    }

    /// A hairline is right after all.
    ///
    /// This was removed once, on a backwards reading of a screenshot. The
    /// real shelf does carry a faint light edge all the way round — it is
    /// what separates a dark card from a dark desktop, and without it the
    /// shelf dissolves into whatever is behind it. The mistake the first
    /// time was its *weight*, not its existence: near-white at plusLighter
    /// is a drawn border, and this is a tenth of that.
    private var outline: Color {
        if isTargeted { return .accentColor }
        // On Liquid Glass the colour is in the glass itself; a thin line of
        // it keeps a pinned shelf identifiable against a busy desktop.
        if isLiquidGlass { return tint?.opacity(0.7) ?? .clear }
        return tint ?? ShelfInk.raised(0.12)
    }

    private var outlineWidth: CGFloat {
        if isTargeted { return 2.5 }
        if isLiquidGlass { return 1 }
        return tint == nil ? 0.5 : 2
    }

    /// Lighter on Liquid Glass, which is brighter and carries its own depth.
    private var shadowOpacity: Double {
        let base = isTargeted ? 0.42 : 0.28
        return isLiquidGlass ? base * 0.7 : base
    }

    private var shadowRadius: CGFloat {
        isTargeted ? 24 : 14
    }

    private var shadowOffset: CGFloat {
        isTargeted ? 7 : 4
    }
}
