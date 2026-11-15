import AppKit
import Observation
import SwiftUI

/// What reports the pointer or a drag being over the notch. The closed
/// notch is a small sensor window over the hardware; the open notch is a
/// panel above it. Each reports on its own, and the pointer is "inside" while
/// either says so — otherwise the sensor's exit, arriving just after the
/// panel's entry, would close the notch the moment it opened.
nonisolated enum NotchInputSource: Hashable, Sendable {
    case sensor
    case panel
}

/// One notch: its state, its size in every phase, and the timers the state
/// machine asks for.
@Observable
final class NotchModel {
    let placement: NotchPlacement
    let tray: TrayModel
    let media: MediaModel
    private(set) var state = NotchState()
    var behaviour: NotchBehaviour

    /// Called after every change of phase, so the window controller can let
    /// the pointer through (or not) and take or give up the keyboard.
    @ObservationIgnored var onPhaseChange: ((_ from: NotchPhase, _ to: NotchPhase) -> Void)?

    @ObservationIgnored private var pointerSources: Set<NotchInputSource> = []
    @ObservationIgnored private var dragSources: Set<NotchInputSource> = []
    @ObservationIgnored private var hoverDwell: DispatchWorkItem?
    @ObservationIgnored private var collapseGrace: DispatchWorkItem?

    /// Short: the notch should answer the pointer, not make it wait.
    static let hoverDwellDelay: TimeInterval = 0.12
    /// Long enough to forgive overshooting the edge on the way to something
    /// inside it.
    static let collapseGraceDelay: TimeInterval = 0.35

    init(placement: NotchPlacement, tray: TrayModel, media: MediaModel, behaviour: NotchBehaviour = NotchPreferences.behaviour) {
        self.placement = placement
        self.tray = tray
        self.media = media
        self.behaviour = behaviour
        state.tab = NotchPreferences.lastTab
        state.hasActivity = Self.hasActivity(tray: tray, media: media)
    }

    /// Something worth widening the closed notch for: media playing, or
    /// anything in the Tray.
    static func hasActivity(tray: TrayModel, media: MediaModel) -> Bool {
        media.isLive || !tray.store.items.isEmpty
    }

    var phase: NotchPhase {
        state.phase
    }

    // MARK: - Input

    func send(_ event: NotchEvent) {
        let before = state.phase
        let effects = state.handle(event, behaviour: behaviour)
        for effect in effects {
            perform(effect)
        }
        if case let .tabSelected(tab) = event {
            NotchPreferences.lastTab = tab
        }
        if state.phase != before {
            onPhaseChange?(before, state.phase)
        }
    }

    func pointer(_ source: NotchInputSource, isInside inside: Bool) {
        let was = !pointerSources.isEmpty
        if inside { pointerSources.insert(source) } else { pointerSources.remove(source) }
        let now = !pointerSources.isEmpty
        guard was != now else { return }
        send(now ? .pointerEntered : .pointerExited)
    }

    func drag(_ source: NotchInputSource, isInside inside: Bool) {
        let was = !dragSources.isEmpty
        if inside { dragSources.insert(source) } else { dragSources.remove(source) }
        let now = !dragSources.isEmpty
        guard was != now else { return }
        send(now ? .dragEntered : .dragExited)
    }

    /// A drag over the notch is over, one way or the other.
    func dragEnded() {
        dragSources.removeAll()
        send(.dragEnded)
    }

    var isDragInside: Bool {
        state.isDragInside
    }

    private func perform(_ effect: NotchEffect) {
        switch effect {
        case .scheduleHoverDwell:
            hoverDwell?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.send(.hoverDwellElapsed) }
            hoverDwell = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDwellDelay, execute: work)
        case .cancelHoverDwell:
            hoverDwell?.cancel()
            hoverDwell = nil
        case .scheduleCollapse:
            collapseGrace?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.send(.collapseGraceElapsed) }
            collapseGrace = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.collapseGraceDelay, execute: work)
        case .cancelCollapse:
            collapseGrace?.cancel()
            collapseGrace = nil
        case .haptic:
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    // MARK: - Geometry

    /// The open notch's body, not counting the concave flare (D19).
    static let openSize = CGSize(width: 640, height: 190)
    /// What a peek adds to the closed notch.
    static let peekGrowth = CGSize(width: 36, height: 8)
    /// How far each side of the closed notch widens to show live content.
    static let activityWing: CGFloat = 34

    /// Room around the shape for its shadow, inside the panel.
    static let shadowMargin: CGFloat = 28

    var notchSize: CGSize {
        placement.notchRect.size
    }

    /// The body's size in the current phase.
    var bodySize: CGSize {
        switch state.phase {
        case .closed:
            guard state.showsActivity else { return notchSize }
            return CGSize(width: notchSize.width + 2 * Self.activityWing, height: notchSize.height)
        case .peek:
            let wings = state.hasActivity ? 2 * Self.activityWing : 0
            return CGSize(
                width: notchSize.width + wings + Self.peekGrowth.width,
                height: notchSize.height + Self.peekGrowth.height
            )
        case .open:
            return Self.openSize
        }
    }

    /// Concave flare where the shape meets the menu bar. None on a closed
    /// hardware notch: drawn over the real one, any flare would show as a
    /// black bump on the menu bar.
    var topRadius: CGFloat {
        switch state.phase {
        case .closed: placement.isHardware && !state.showsActivity ? 0 : 6
        case .peek: 8
        case .open: 14
        }
    }

    var bottomRadius: CGFloat {
        switch state.phase {
        case .closed: placement.isHardware ? 9 : notchSize.height / 2
        case .peek: 14
        case .open: 24
        }
    }

    /// The whole shape, flare included.
    var shapeSize: CGSize {
        CGSize(width: bodySize.width + 2 * topRadius, height: bodySize.height)
    }

    /// The panel is sized once, to the open shape plus room for its shadow,
    /// and never resized — the shape animates inside it.
    static func panelSize() -> CGSize {
        CGSize(width: openSize.width + 2 * 14 + 2 * shadowMargin, height: openSize.height + shadowMargin)
    }

    /// The panel's frame in screen coordinates: centred on the notch, flush
    /// with the top of the screen.
    var panelFrame: NSRect {
        let size = Self.panelSize()
        return NSRect(
            x: placement.notchRect.midX - size.width / 2,
            y: placement.screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    /// The shape's frame in screen coordinates — what counts as "inside".
    var shapeFrame: NSRect {
        let size = shapeSize
        return NSRect(
            x: placement.notchRect.midX - size.width / 2,
            y: placement.screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    /// The open notch's top band, level with the hardware notch: the tab bar
    /// sits either side of the camera, never under it.
    var headerHeight: CGFloat {
        max(notchSize.height, 30)
    }
}
