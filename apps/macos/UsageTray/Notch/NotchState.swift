import Foundation

/// How far the notch is out.
nonisolated enum NotchPhase: Equatable, Sendable {
    /// Exactly the hardware notch (or the simulated one) — or, while there is
    /// live content, a little wider to show it (`NotchState.showsActivity`).
    case closed
    /// Hovered: a small widen that says "click me".
    case peek
    /// Fully open, showing a tab: Home, unless something asked for another.
    case open
}

/// The notch's tabs, in the order the tab pill shows them
/// (`docs/merge-plan.md`, Behaviour). New modules add cases here.
nonisolated enum NotchTab: String, CaseIterable, Sendable {
    case home
    case music
    case usage
    case tray
}

/// What the user chose in Settings → Notch.
nonisolated struct NotchBehaviour: Equatable, Sendable {
    /// True: hovering opens the notch fully. False (the default): hovering
    /// peeks and a click opens (D7).
    var opensOnHover = false
    /// Two-finger swipe down to open, up to close (D18).
    var gesturesEnabled = true
    /// A tap on the trackpad when the notch opens or a drag reaches it.
    var hapticsEnabled = true
}

/// Everything that can happen to the notch.
nonisolated enum NotchEvent: Equatable, Sendable {
    case pointerEntered
    case pointerExited
    /// The hover delay passed with the pointer still inside.
    case hoverDwellElapsed
    /// The grace period after leaving passed with nothing back inside.
    case collapseGraceElapsed
    /// The closed or peeking notch was clicked (an accessibility press, the
    /// menu's Open Notch). A pointer click is `pressed` then `released`.
    case clicked
    /// The mouse button went down on the closed or peeking notch.
    case pressed
    /// It came up again — over the notch, or after sliding off it.
    case released(inside: Bool)
    case clickedOutside
    case escapePressed
    case dragEntered
    case dragExited
    /// A drag over the notch finished — dropped or abandoned.
    case dragEnded
    case swipedDown
    case swipedUp
    /// Live content (media playing, items in the Tray) appeared or went away.
    case activityChanged(Bool)
    case tabSelected(NotchTab)
}

/// What the reducer asks the controller to do; it does no work itself.
nonisolated enum NotchEffect: Equatable, Sendable {
    case scheduleHoverDwell
    case cancelHoverDwell
    case scheduleCollapse
    case cancelCollapse
    case haptic
}

/// The notch's state, and every rule about how it moves, as a pure value.
nonisolated struct NotchState: Equatable, Sendable {
    var phase: NotchPhase = .closed
    var tab: NotchTab = .home
    var isPointerInside = false
    var isDragInside = false
    var hasActivity = false
    /// Held down: the notch squashes a little until the button comes up,
    /// and opens only then (`design.md` §13.1).
    var isPressed = false

    /// Closed but widened to show live content.
    var showsActivity: Bool {
        phase == .closed && hasActivity
    }

    /// Hovered with live content: the notch drops a little to say what the
    /// content is, under the wings (Alcove's QuickPeek). Without live
    /// content a peek only swells.
    var showsQuickPeek: Bool {
        phase == .peek && hasActivity
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    mutating func handle(_ event: NotchEvent, behaviour: NotchBehaviour) -> [NotchEffect] {
        switch event {
        case .pointerEntered:
            isPointerInside = true
            switch phase {
            case .closed: return [.cancelCollapse, .scheduleHoverDwell]
            case .peek, .open: return [.cancelCollapse]
            }

        case .pointerExited:
            isPointerInside = false
            switch phase {
            case .closed: return [.cancelHoverDwell]
            case .peek, .open: return isDragInside ? [.cancelHoverDwell] : [.cancelHoverDwell, .scheduleCollapse]
            }

        case .hoverDwellElapsed:
            guard phase == .closed, isPointerInside else { return [] }
            return behaviour.opensOnHover ? open(behaviour) : peek()

        case .collapseGraceElapsed:
            guard phase != .closed, !isPointerInside, !isDragInside else { return [] }
            close()
            return []

        case .clicked:
            guard phase != .open else { return [] }
            return [.cancelHoverDwell] + open(behaviour)

        case .pressed:
            guard phase != .open else { return [] }
            isPressed = true
            return []

        case let .released(inside):
            let wasPressed = isPressed
            isPressed = false
            guard wasPressed, inside, phase != .open else { return [] }
            return [.cancelHoverDwell] + open(behaviour)

        case .clickedOutside, .escapePressed:
            isPressed = false
            guard phase != .closed else { return [] }
            close()
            return [.cancelHoverDwell, .cancelCollapse]

        case .dragEntered:
            isDragInside = true
            tab = .tray
            return [.cancelHoverDwell, .cancelCollapse] + open(behaviour)

        case .dragExited:
            isDragInside = false
            guard phase != .closed, !isPointerInside else { return [] }
            return [.scheduleCollapse]

        case .dragEnded:
            isDragInside = false
            guard phase != .closed, !isPointerInside else { return [] }
            return [.scheduleCollapse]

        case .swipedDown:
            guard behaviour.gesturesEnabled, phase != .open else { return [] }
            return [.cancelHoverDwell] + open(behaviour)

        case .swipedUp:
            guard behaviour.gesturesEnabled, phase != .closed else { return [] }
            close()
            return [.cancelCollapse]

        case let .activityChanged(active):
            hasActivity = active
            return []

        case let .tabSelected(selected):
            tab = selected
            return []
        }
    }

    /// Closed, and back on Home for next time: the notch always opens on
    /// Home, unless a drag (the Tray) or a link asks for another tab.
    private mutating func close() {
        phase = .closed
        tab = .home
    }

    private mutating func peek() -> [NotchEffect] {
        phase = .peek
        return []
    }

    private mutating func open(_ behaviour: NotchBehaviour) -> [NotchEffect] {
        guard phase != .open else { return [] }
        phase = .open
        return behaviour.hapticsEnabled ? [.haptic] : []
    }
}
