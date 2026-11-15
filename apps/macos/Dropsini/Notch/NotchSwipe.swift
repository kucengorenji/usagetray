import CoreGraphics

/// Turns a trackpad scroll gesture into a two-finger swipe down or up, once
/// per gesture (`v1-notch.md` D18).
///
/// Fed the finger's own movement — positive when the fingers move down the
/// trackpad, whatever the user's scrolling direction — so the same physical
/// gesture means the same thing with and without natural scrolling.
nonisolated struct NotchSwipeTracker: Equatable, Sendable {
    enum Direction: Equatable, Sendable {
        case down
        case up
    }

    /// Far enough that an ordinary scroll that brushes the notch doesn't
    /// count, short enough that a deliberate flick does.
    static let threshold: CGFloat = 28

    private var travel: CGFloat = 0
    private var hasFired = false

    /// The start of a new gesture.
    mutating func begin() {
        travel = 0
        hasFired = false
    }

    /// Adds one event's worth of movement; returns a direction the first time
    /// the gesture's travel passes the threshold either way.
    mutating func add(fingerDownDelta delta: CGFloat) -> Direction? {
        guard !hasFired else { return nil }
        travel += delta
        guard abs(travel) >= Self.threshold else { return nil }
        hasFired = true
        return travel > 0 ? .down : .up
    }

    /// The finger's movement for a scroll event: `scrollingDeltaY` is the
    /// content's movement, which natural scrolling inverts.
    static func fingerDownDelta(scrollingDeltaY: CGFloat, isDirectionInverted: Bool) -> CGFloat {
        isDirectionInverted ? scrollingDeltaY : -scrollingDeltaY
    }
}
