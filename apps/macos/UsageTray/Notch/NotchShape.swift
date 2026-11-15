import SwiftUI

/// The notch's outline: flush with the top of the screen, with concave
/// corners where it meets the menu bar — so it reads as growing out of the
/// hardware rather than as a box hung below it — and continuous rounded
/// corners at the bottom.
///
/// The rect it is drawn in is the body's width plus `topRadius` on each side,
/// which is where the concave flare lives. Both radii animate, so the shape
/// can morph between closed, peek and open on one spring.
nonisolated struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    /// How far the bottom corners ease into the straight edges: 0 is a
    /// circular arc, 1 the smoothest squircle. The hardware notch and
    /// Alcove's both read as about this (`design.md` §13.1).
    static let smoothing: CGFloat = 0.6

    func path(in rect: CGRect) -> Path {
        let top = max(0, min(topRadius, rect.width / 4))
        let left = rect.minX + top
        let right = rect.maxX - top
        let corner = ContinuousCorner(
            radius: bottomRadius,
            smoothing: Self.smoothing,
            available: min((right - left) / 2, rect.height - top)
        )

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        // The concave flare, curving in from the menu bar to the body.
        path.addQuadCurve(to: CGPoint(x: right, y: rect.minY + top), control: CGPoint(x: right, y: rect.minY))
        path.addLine(to: CGPoint(x: right, y: rect.maxY - corner.extent))
        corner.add(to: &path, at: CGPoint(x: right, y: rect.maxY), incoming: CGVector(dx: 0, dy: 1), outgoing: CGVector(dx: -1, dy: 0))
        path.addLine(to: CGPoint(x: left + corner.extent, y: rect.maxY))
        corner.add(to: &path, at: CGPoint(x: left, y: rect.maxY), incoming: CGVector(dx: -1, dy: 0), outgoing: CGVector(dx: 0, dy: -1))
        path.addLine(to: CGPoint(x: left, y: rect.minY + top))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY), control: CGPoint(x: left, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// A squircle corner, the way Figma and Apple's continuous corners draw
/// one: a circular arc in the middle, eased into both edges by a cubic on
/// each side, so the curvature rises from zero instead of jumping to 1/r
/// where the straight edge ends. The corner takes up `extent` of each edge.
nonisolated struct ContinuousCorner: Equatable {
    let radius: CGFloat
    let smoothing: CGFloat

    /// Fitted into `available` points of each edge: the smoothing gives way
    /// first, then the radius.
    init(radius: CGFloat, smoothing: CGFloat, available: CGFloat) {
        let room = max(0, available)
        let wanted = max(0, radius)
        if wanted > room {
            self.radius = room
            self.smoothing = 0
        } else {
            self.radius = wanted
            self.smoothing = wanted > 0 ? max(0, min(smoothing, room / wanted - 1, 1)) : 0
        }
    }

    /// How much of each edge the corner uses.
    var extent: CGFloat {
        (1 + smoothing) * radius
    }

    /// Draws the corner whose point is `point`, from the current point,
    /// which must be `extent` before it along `incoming`, to `extent` past
    /// it along `outgoing`. Both directions are unit vectors.
    func add(to path: inout Path, at point: CGPoint, incoming u: CGVector, outgoing v: CGVector) {
        guard radius > 0 else {
            path.addLine(to: point)
            return
        }
        let p = extent
        let arcAngle = CGFloat.pi / 2 * (1 - smoothing)
        let arcLength = sin(arcAngle / 2) * radius * 2.squareRoot()
        let alpha = (CGFloat.pi / 2 - arcAngle) / 2
        let beta = CGFloat.pi / 4 * smoothing
        let c = radius * tan(alpha / 2) * cos(beta)
        let d = c * tan(beta)
        let b = (p - arcLength - c - d) / 3
        let a = 2 * b
        let m = p - a - b - c

        /// `along` is measured back from the corner on the incoming edge,
        /// `across` forward from it on the outgoing one.
        func at(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            CGPoint(x: point.x - along * u.dx + across * v.dx, y: point.y - along * u.dy + across * v.dy)
        }
        func unit(_ x: CGFloat, _ y: CGFloat, fallback: CGVector) -> CGVector {
            let length = (x * x + y * y).squareRoot()
            guard length > 1e-9 else { return fallback }
            return CGVector(dx: x / length, dy: y / length)
        }

        let arcStart = at(m, d)
        let arcEnd = at(d, m)
        path.addCurve(to: arcStart, control1: at(p - a, 0), control2: at(p - a - b, 0))

        // The arc as one cubic, tangent to the cubics either side of it.
        let handle = 4 / 3 * tan(arcAngle / 4) * radius
        let into = unit(c * u.dx + d * v.dx, c * u.dy + d * v.dy, fallback: u)
        let out = unit(d * u.dx + c * v.dx, d * u.dy + c * v.dy, fallback: v)
        path.addCurve(
            to: arcEnd,
            control1: CGPoint(x: arcStart.x + handle * into.dx, y: arcStart.y + handle * into.dy),
            control2: CGPoint(x: arcEnd.x - handle * out.dx, y: arcEnd.y - handle * out.dy)
        )

        path.addCurve(to: at(0, p), control1: at(0, p - a - b), control2: at(0, p - a))
    }
}
