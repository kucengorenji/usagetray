import AppKit
import Observation
import SwiftUI
@preconcurrency import UsageTrayCore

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
    let usage: UsageModel
    private(set) var state = NotchState()
    var behaviour: NotchBehaviour
    var appearance: NotchAppearance

    /// Called after every change of phase, so the window controller can let
    /// the pointer through (or not) and take or give up the keyboard.
    @ObservationIgnored var onPhaseChange: ((_ from: NotchPhase, _ to: NotchPhase) -> Void)?

    @ObservationIgnored private var pointerSources: Set<NotchInputSource> = []
    @ObservationIgnored private var dragSources: Set<NotchInputSource> = []
    @ObservationIgnored private var hoverDwell: DispatchWorkItem?
    @ObservationIgnored private var collapseGrace: DispatchWorkItem?
    /// Where the notch was before the last tab switch (`NotchHold`).
    @ObservationIgnored private var hold = NotchHold()
    @ObservationIgnored private var cachedPlan: CachedUsagePlan?

    private struct CachedUsagePlan {
        let accounts: [Account]
        let room: CGFloat
        let plan: UsageLayout.Plan
    }

    /// Short: the notch should answer the pointer, not make it wait.
    static let hoverDwellDelay: TimeInterval = 0.12
    /// Long enough to forgive overshooting the edge on the way to something
    /// inside it.
    static let collapseGraceDelay: TimeInterval = 0.35

    init(
        placement: NotchPlacement,
        tray: TrayModel,
        media: MediaModel,
        usage: UsageModel,
        behaviour: NotchBehaviour = NotchPreferences.behaviour,
        appearance: NotchAppearance = NotchPreferences.appearance
    ) {
        self.placement = placement
        self.tray = tray
        self.media = media
        self.usage = usage
        self.behaviour = behaviour
        self.appearance = appearance
        state.hasActivity = Self.activity(tray: tray, media: media, usage: usage) != nil
    }

    /// What the closed notch widens to show, if anything (`NotchActivity`).
    static func activity(tray: TrayModel, media: MediaModel, usage: UsageModel) -> NotchActivity? {
        NotchActivity.choose(warning: usage.unseenWarning, isMediaLive: media.isLive, trayCount: tray.store.items.count)
    }

    var activity: NotchActivity? {
        Self.activity(tray: tray, media: media, usage: usage)
    }

    /// Liquid Glass while open; black whenever closed or peeking.
    var showsGlass: Bool {
        appearance == .liquidGlass && state.phase == .open
    }

    var phase: NotchPhase {
        state.phase
    }

    // MARK: - Input

    /// The phase the notch is moving away from, so the view can pick the
    /// spring for this particular move (`Motion.notchMove(from:to:quickPeek:)`).
    @ObservationIgnored private(set) var previousPhase: NotchPhase = .closed

    /// Which way the last tab switch went, +1 for a later tab.
    private(set) var tabDirection = 1
    /// Held steady while closing so resetting `state.tab` never jumps to Home mid-fade.
    private(set) var displayedTab: NotchTab = .home
    /// Increments only when switching tabs while already open, so opening or closing
    /// never triggers a sideways tab-switch spring.
    private(set) var tabSwitchCount = 0

    func send(_ event: NotchEvent) {
        let before = state.phase
        if case let .tabSelected(tab) = event, tab != state.tab {
            let order = { NotchTab.allCases.firstIndex(of: $0) ?? 0 }
            tabDirection = order(tab) < order(state.tab) ? -1 : 1
            if state.phase == .open {
                hold.begin(around: liveRegion)
                tabSwitchCount &+= 1
            }
            displayedTab = tab
        }
        let effects = state.handle(event, behaviour: behaviour)
        if state.phase == .open {
            displayedTab = state.tab
        }
        if state.phase != before {
            previousPhase = before
        }
        for effect in effects {
            perform(effect)
        }
        if state.phase != before {
            if state.phase == .closed { hold.end() }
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

    /// Each tab's content, below the band level with the hardware notch.
    /// Sized per tab rather than one size for all (`docs/merge-plan.md`, UI
    /// direction): the player is small, Home is a row of rings. Never
    /// narrower than the tab bar in the band above it needs.
    ///
    /// Usage is as big as every account in it (`UsageLayout`), so nothing
    /// there needs a scroll; a message instead of accounts gets the old size.
    func contentSize(for tab: NotchTab) -> CGSize {
        let home = NotchHomeLayout.size(rings: usage.gauges.count, showsMedia: media.hasHomeControls)
        let size = switch tab {
        case .home: CGSize(width: home.width + 2 * Self.tabPadding, height: home.height)
        case .music: CGSize(width: 440, height: musicHeight(showingQueue: media.isQueueShown && media.hasQueue))
        case .usage:
            usage.failure == nil && !usage.accounts.isEmpty ? usagePlan.size : CGSize(width: 700, height: 196)
        case .tray: CGSize(width: 660, height: 128)
        case .settings: NotchSettingsLayout.size(groups: usage.sourceGroups)
        }
        return CGSize(width: max(size.width, minimumOpenWidth), height: size.height)
    }

    /// The player, and under it the queue when it is shown.
    func musicHeight(showingQueue: Bool) -> CGFloat {
        126 + (showingQueue ? Self.queueHeight : 0)
    }

    /// What the queue adds under the player.
    static let queueHeight: CGFloat = 232

    /// Every account's card, a provider's together, in columns that fit
    /// this display. Card numbers are positions in `usage.accounts`.
    var usagePlan: UsageLayout.Plan {
        let room = placement.screenFrame.width - 2 * (Self.openTopRadius + Self.shadowMargin) - 40
        let currentAccounts = usage.accounts
        if let cached = cachedPlan, cached.room == room, cached.accounts == currentAccounts {
            return cached.plan
        }
        var groups: [[UsageLayout.Card]] = []
        var last: Int?
        for account in currentAccounts {
            if account.provider.sortOrder != last {
                groups.append([])
                last = account.provider.sortOrder
            }
            groups[groups.count - 1].append(UsageLayout.Card(account))
        }
        let computed = UsageLayout.plan(for: groups, maxWidth: room)
        cachedPlan = CachedUsagePlan(accounts: currentAccounts, room: room, plan: computed)
        return computed
    }

    /// The narrowest the open notch can be: the tab bar sits in the band
    /// level with the notch, either side of it, the simulated one too.
    var minimumOpenWidth: CGFloat {
        notchSize.width + 2 * Self.tabBarSide
    }

    /// Space either side of a tab's content, inside the body.
    static let tabPadding: CGFloat = 16
    /// Space under a tab's content, inside the body.
    static let contentBottomInset: CGFloat = 14
    /// How much a hover swells an empty notch, from its top edge.
    static let hoverScale: CGFloat = 1.075
    /// How far a press squashes it.
    static let pressScale: CGFloat = 0.94
    /// The line a QuickPeek adds under the wings: 32 pt on Alcove's 40 pt
    /// notch, a little less here, where the line is all it holds.
    static let quickPeekHeight: CGFloat = 24
    /// How far each side of the closed notch widens to show live content.
    static let maxActivityWing: CGFloat = 34
    static let minActivityWing: CGFloat = 22
    static let activityFlare: CGFloat = 10
    var activityWing: CGFloat = maxActivityWing
    var wingsOnLeft = false

    /// How far the closed notch widens left and right of the camera.
    var leftWing: CGFloat {
        wingsOnLeft ? 2 * activityWing : activityWing
    }

    var rightWing: CGFloat {
        wingsOnLeft ? 0 : activityWing
    }

    /// How far the body's centre sits right of the notch's: left of it
    /// while both wings are on the left.
    var bodyOffsetX: CGFloat {
        let widened = switch state.phase {
        case .closed: state.showsActivity
        case .peek: state.showsQuickPeek
        case .open: false
        }
        return widened ? (rightWing - leftWing) / 2 : 0
    }

    /// Room for the tabs on one side of the notch, Settings and the tab's
    /// name on the other.
    static let tabBarSide: CGFloat = 200

    /// Room around the shape for its shadow, inside the panel.
    static let shadowMargin: CGFloat = 28
    /// The largest open flare (`topRadius` while open).
    private static let openTopRadius: CGFloat = 14

    var notchSize: CGSize {
        placement.notchRect.size
    }

    /// The open body for a tab, not counting the concave flare.
    func openSize(for tab: NotchTab) -> CGSize {
        let content = contentSize(for: tab)
        return CGSize(width: content.width, height: headerHeight + content.height + Self.contentBottomInset)
    }

    /// The body's size in the current phase.
    var bodySize: CGSize {
        switch state.phase {
        case .closed:
            guard state.showsActivity else { return notchSize }
            return CGSize(width: notchSize.width + leftWing + rightWing, height: notchSize.height)
        case .peek:
            // An empty notch keeps its size and swells (`scale`); with live
            // content it drops to show a line about it.
            guard state.showsQuickPeek else { return notchSize }
            return CGSize(width: notchSize.width + leftWing + rightWing, height: notchSize.height + Self.quickPeekHeight)
        case .open:
            return openSize(for: displayedTab)
        }
    }

    /// Concave flare where the shape meets the menu bar. None on a closed
    /// hardware notch: drawn over the real one, any flare would show as a
    /// black bump on the menu bar.
    var topRadius: CGFloat {
        switch state.phase {
        case .closed where state.showsActivity: Self.activityFlare
        case .closed: placement.isHardware ? 0 : 6
        case .peek: state.showsQuickPeek ? 10 : 6
        case .open: Self.openTopRadius
        }
    }

    /// The whole shape's scale, from its top edge: squashed while pressed,
    /// swollen while an empty notch is hovered.
    var scale: CGFloat {
        if state.isPressed { return Self.pressScale }
        return state.phase == .peek && !state.showsQuickPeek ? Self.hoverScale : 1
    }

    var bottomRadius: CGFloat {
        switch state.phase {
        // The hardware's own radius, so a simulated notch is drawn the way
        // a real one looks.
        // Wider than the hardware, the shape can round off more than the
        // camera housing does: Alcove's is about four tenths of the height.
        case .closed where state.showsActivity: (notchSize.height * 0.42).rounded()
        case .peek where state.showsQuickPeek: (bodySize.height * 0.36).rounded()
        case .closed, .peek: NotchGeometry.bottomRadius(forHeight: notchSize.height)
        case .open: 32
        }
    }

    /// The whole shape, flare included.
    var shapeSize: CGSize {
        CGSize(width: bodySize.width + 2 * topRadius, height: bodySize.height)
    }

    /// The panel is sized to the largest open shape and room for its
    /// shadow, and resized only when that changes — the shape animates
    /// inside.
    var panelSize: CGSize {
        let largest = NotchTab.allCases.map(openSize(for:))
        let width = largest.map(\.width).max() ?? 0
        // Room for the queue whether it's shown or not, so showing it is
        // only the shape growing, never the window being resized under it.
        let withQueue = headerHeight + musicHeight(showingQueue: true) + Self.contentBottomInset
        let height = max(largest.map(\.height).max() ?? 0, withQueue)
        return CGSize(
            width: width + 2 * Self.openTopRadius + 2 * Self.shadowMargin,
            height: height + Self.shadowMargin
        )
    }

    /// The panel's frame in screen coordinates: centred on the notch, flush
    /// with the top of the screen.
    var panelFrame: NSRect {
        let size = panelSize
        return NSRect(
            x: placement.notchRect.midX - size.width / 2,
            y: placement.screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    /// The shape's frame in screen coordinates.
    var shapeFrame: NSRect {
        let size = shapeSize
        return NSRect(
            x: placement.notchRect.midX + bodyOffsetX - size.width / 2,
            y: placement.screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    /// The right wing of a QuickPeek of what's playing is a play/pause
    /// button; a click there is the button's, and doesn't open the notch.
    func isOverOwnControl(_ point: NSPoint) -> Bool {
        guard state.showsQuickPeek, activity == .media else { return false }
        let wing = NSRect(
            x: wingsOnLeft ? placement.notchRect.minX - activityWing : placement.notchRect.maxX,
            y: placement.screenFrame.maxY - notchSize.height,
            width: activityWing,
            height: notchSize.height
        )
        return wing.contains(point)
    }

    /// What counts as "inside" the notch: its shape, and while a tab switch
    /// is settling, where it was before it.
    func contains(_ point: NSPoint) -> Bool {
        hold.contains(point, live: liveRegion)
    }

    /// The same, for the pointer: reaching the new shape, or leaving the
    /// old one, ends the hold.
    func pointerIsInside(_ point: NSPoint) -> Bool {
        hold.update(point, live: liveRegion)
    }

    /// The shape as it is drawn now, a little forgiving at the edges while
    /// open so brushing past a corner isn't leaving.
    private var liveRegion: [NSRect] {
        let slack: CGFloat = state.phase == .open ? 6 : 0
        var frame = shapeFrame.insetBy(dx: -slack, dy: -slack)
        // CGRect.contains excludes maxY; the pointer can land exactly on it.
        frame.size.height += 1
        return [frame]
    }

    /// The open notch's top band, level with the hardware notch: nothing is
    /// drawn under the camera.
    var headerHeight: CGFloat {
        max(notchSize.height, 30)
    }
}

/// A tab switch resizes the open notch: the pointer that just clicked a tab
/// can end up over nothing, which used to read as leaving and closed the
/// notch. So the shape from before the switch still counts as inside, until
/// the pointer either reaches what is drawn now or leaves it too.
nonisolated struct NotchHold: Equatable, Sendable {
    private(set) var held: [NSRect] = []

    mutating func begin(around live: [NSRect]) {
        held += live
    }

    mutating func end() {
        held = []
    }

    func contains(_ point: NSPoint, live: [NSRect]) -> Bool {
        live.contains { $0.contains(point) } || held.contains { $0.contains(point) }
    }

    mutating func update(_ point: NSPoint, live: [NSRect]) -> Bool {
        if live.contains(where: { $0.contains(point) }) {
            held = []
            return true
        }
        guard held.contains(where: { $0.contains(point) }) else {
            held = []
            return false
        }
        return true
    }
}
