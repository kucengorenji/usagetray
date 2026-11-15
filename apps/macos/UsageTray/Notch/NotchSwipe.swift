import CoreGraphics
import Foundation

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

/// Shift-scrolling through the open notch's tabs: a wheel click is one tab
/// (with a short pause, so a fast spin isn't four); trackpad scrolling adds
/// up to one tab per `distance`. Scrolling down or left goes to the next tab.
nonisolated struct NotchTabScroll: Equatable, Sendable {
    /// Trackpad points of scrolling per tab.
    static let distance: Double = 40
    /// The least time between two tabs from a wheel.
    static let wheelPause: TimeInterval = 0.18

    private var travelled: Double = 0
    private var lastWheelStep: TimeInterval = -.infinity

    mutating func reset() {
        travelled = 0
    }

    /// +1 for the next tab, -1 for the previous, nil for not yet.
    mutating func add(delta: Double, isPrecise: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int? {
        guard delta != 0 else { return nil }
        if !isPrecise {
            guard now - lastWheelStep >= Self.wheelPause else { return nil }
            lastWheelStep = now
            return delta < 0 ? 1 : -1
        }
        // A change of direction starts over.
        if travelled != 0, (travelled < 0) != (delta < 0) {
            travelled = 0
        }
        travelled += delta
        guard abs(travelled) >= Self.distance else { return nil }
        let step = travelled < 0 ? 1 : -1
        travelled = 0
        return step
    }
}
