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

/// Shift-scrolling through the open notch's tabs: a wheel click is one tab;
/// trackpad scrolling adds up to one tab per `distance`. Scrolling down or
/// left goes to the next tab.
///
/// What made it jump back and forth: a free-spinning wheel bounces back a
/// click when it stops, fingers drift the other way as they lift, and a
/// diagonal gesture flipped between its two axes event by event. So a
/// gesture keeps the axis and the direction it started with, a turn back
/// just after a step is ignored, and two steps are never closer together
/// than `pause`, so a fast spin can't outrun the switch it started.
nonisolated struct NotchTabScroll: Equatable, Sendable {
    /// Trackpad points of scrolling per tab.
    static let distance: Double = 36
    /// The least time between two tabs: about as long as a switch takes to
    /// mostly land.
    static let pause: TimeInterval = 0.22
    /// After a step, scrolling the other way this soon is a wheel's bounce
    /// or fingers settling, not a change of mind.
    static let reversalGuard: TimeInterval = 0.45

    private enum Axis: Equatable, Sendable {
        case horizontal
        case vertical
    }

    /// Only sideways gestures count: the plain two-finger swipe, which
    /// leaves up and down to opening and closing the notch.
    let sidewaysOnly: Bool

    private var axis: Axis?
    /// The direction this gesture has stepped in, once it has.
    private var gestureStep: Int?
    private var travelled: Double = 0
    private var lastStep: TimeInterval = -.infinity
    private var lastDirection = 0

    init(sidewaysOnly: Bool = false) {
        self.sidewaysOnly = sidewaysOnly
    }

    /// A new gesture: what the last one scrolled doesn't carry over.
    mutating func reset() {
        travelled = 0
        axis = nil
        gestureStep = nil
    }

    /// One scroll event, `dx` and `dy` as the hand moved (whatever natural
    /// scrolling says). +1 for the next tab, -1 for the previous, nil for
    /// not yet.
    mutating func add(dx: Double = 0, dy: Double, isPrecise: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int? {
        guard let delta = delta(dx: dx, dy: dy, isPrecise: isPrecise), delta != 0 else { return nil }
        let step = delta < 0 ? 1 : -1
        if step != lastDirection, now - lastStep < Self.reversalGuard {
            travelled = 0
            return nil
        }
        if !isPrecise {
            guard now - lastStep >= Self.pause else { return nil }
            return stepped(step, at: now)
        }
        if let gestureStep, step != gestureStep {
            travelled = 0
            return nil
        }
        // A change of direction before the first step starts over.
        if travelled != 0, (travelled < 0) != (delta < 0) {
            travelled = 0
        }
        travelled += delta
        guard abs(travelled) >= Self.distance else { return nil }
        // Scrolling on while a switch is still landing is spent, not saved
        // up for a burst of tabs afterwards.
        guard now - lastStep >= Self.pause else {
            travelled = 0
            return nil
        }
        gestureStep = step
        return stepped(step, at: now)
    }

    /// The movement along the axis that counts: the one a trackpad gesture
    /// started on, or a wheel's own. Nil when this tracker ignores it.
    private mutating func delta(dx: Double, dy: Double, isPrecise: Bool) -> Double? {
        guard isPrecise else {
            return sidewaysOnly ? nil : abs(dx) > abs(dy) ? dx : dy
        }
        if axis == nil, dx != 0 || dy != 0 {
            axis = abs(dx) > abs(dy) ? .horizontal : .vertical
        }
        if sidewaysOnly, axis == .vertical { return nil }
        return axis == .horizontal ? dx : dy
    }

    private mutating func stepped(_ step: Int, at now: TimeInterval) -> Int {
        travelled = 0
        lastStep = now
        lastDirection = step
        return step
    }
}
