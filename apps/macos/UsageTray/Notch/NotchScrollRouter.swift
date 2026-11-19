import AppKit
import SwiftUI

/// What scrolling does to one notch: two fingers down over the closed notch
/// open it and up over the top band close it (D18); sideways, Shift and
/// scroll, or a mouse's sideways wheel steps through the tabs. Sideways over the player used to skip
/// tracks, which made the same gesture mean two things in one panel; the
/// player's buttons do that.
final class NotchScrollRouter {
    private let model: NotchModel
    private weak var panel: NSPanel?
    private weak var sensorWindow: NSWindow?
    private var swipe = NotchSwipeTracker()
    /// Shift-scrolling through the tabs.
    private var tabScroll = NotchTabScroll()
    /// Two fingers sideways through the tabs.
    private var tabSwipe = NotchTabSwipe()

    init(model: NotchModel, panel: NSPanel, sensorWindow: NSWindow) {
        self.model = model
        self.panel = panel
        self.sensorWindow = sensorWindow
    }

    /// A two-finger swipe down over the closed notch opens it; up over the
    /// open notch's top band closes it. Lower down, scrolling is the Tray's.
    /// Shift and scroll anywhere over the open notch steps through the tabs.
    /// Returns whether the event was used up here.
    func scrolled(_ event: NSEvent) -> Bool {
        if stepTabIfShiftScrolled(event) { return true }
        guard event.hasPreciseScrollingDeltas else { return stepTabIfWheeledSideways(event) }
        if stepTabIfSwipedSideways(event) { return true }
        let location = NSEvent.mouseLocation
        let overSensor = event.window === sensorWindow
        let overHeader = event.window === panel
            && isOverHeader(location)
            && model.shapeFrame.contains(location)
        guard overSensor || overHeader else { return false }

        if event.phase == .began {
            swipe.begin()
        }
        let delta = NotchSwipeTracker.fingerDownDelta(
            scrollingDeltaY: event.scrollingDeltaY,
            isDirectionInverted: event.isDirectionInvertedFromDevice
        )
        switch swipe.add(fingerDownDelta: delta) {
        case .down: model.send(.swipedDown)
        case .up: model.send(.swipedUp)
        case nil: break
        }
        return false
    }

    /// One tab per wheel click; on a trackpad, one per stretch of scrolling
    /// (`NotchTabScroll`). Either direction of the wheel, or of the
    /// sideways scroll Shift turns it into, counts.
    private func stepTabIfShiftScrolled(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.shift), model.phase == .open, event.window === panel,
              model.contains(NSEvent.mouseLocation)
        else {
            tabScroll.reset()
            return false
        }
        if event.phase == .began || event.phase == .mayBegin {
            tabScroll.reset()
        }
        // The glide after the fingers lift isn't more scrolling.
        guard event.momentumPhase.isEmpty else { return true }
        // Keep AppKit's Shift-scroll axis handling, then reverse the old
        // tab mapping: down goes right and up goes left.
        let sign: Double = event.isDirectionInvertedFromDevice ? -1 : 1
        let (dx, dy) = (sign * event.scrollingDeltaX, sign * event.scrollingDeltaY)
        if let step = tabScroll.add(dx: dx, dy: dy, isPrecise: event.hasPreciseScrollingDeltas) {
            stepTab(by: -step)
        }
        return true
    }

    /// A mouse's sideways wheel (the MX Master's thumb wheel) over the open
    /// notch: one tab per click, in the direction Shift and the main wheel
    /// would go. Over a full Tray it scrolls the files instead, as two
    /// fingers do; there only the top band switches tabs.
    private func stepTabIfWheeledSideways(_ event: NSEvent) -> Bool {
        let location = NSEvent.mouseLocation
        guard model.phase == .open, event.window === panel, model.contains(location),
              abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY),
              isOverHeader(location) || !contentScrollsSideways
        else {
            return false
        }
        let sign: Double = event.isDirectionInvertedFromDevice ? -1 : 1
        if let step = tabScroll.add(dx: sign * event.scrollingDeltaX, dy: 0, isPrecise: false) {
            stepTab(by: -step)
        }
        return true
    }

    /// Two fingers sideways over the open notch: left for the next tab,
    /// right for the previous, one tab per gesture (`NotchTabSwipe`). Over a
    /// full Tray, which scrolls its files sideways, only the top band
    /// switches tabs.
    private func stepTabIfSwipedSideways(_ event: NSEvent) -> Bool {
        // Every gesture starts over, wherever it started.
        if event.phase == .began || event.phase == .mayBegin {
            tabSwipe.begin()
        }
        let location = NSEvent.mouseLocation
        guard model.behaviour.gesturesEnabled, model.phase == .open, !event.modifierFlags.contains(.shift),
              event.window === panel, model.contains(location),
              // The glide after the fingers lift isn't more swiping.
              event.momentumPhase.isEmpty,
              isOverHeader(location) || !contentScrollsSideways
        else {
            return false
        }
        let rightward = NotchSwipeTracker.fingerDownDelta(
            scrollingDeltaY: event.scrollingDeltaX,
            isDirectionInverted: event.isDirectionInvertedFromDevice
        )
        let downward = NotchSwipeTracker.fingerDownDelta(
            scrollingDeltaY: event.scrollingDeltaY,
            isDirectionInverted: event.isDirectionInvertedFromDevice
        )
        if let step = tabSwipe.add(dx: rightward, dy: downward) {
            stepTab(by: step)
        }
        return tabSwipe.isSideways
    }

    /// Whether the current tab's own content takes a sideways swipe.
    private var contentScrollsSideways: Bool {
        switch model.state.tab {
        case .tray: !model.tray.store.items.isEmpty
        case .home, .music, .usage, .settings: false
        }
    }

    private func isOverHeader(_ location: NSPoint) -> Bool {
        location.y >= model.placement.screenFrame.maxY - model.headerHeight
    }

    /// The next or previous tab, stopping at either end: running on from
    /// the last tab to the first sent the highlight flying back the other
    /// way from the one the hand went.
    private func stepTab(by step: Int) {
        let tabs = NotchTab.allCases
        let index = tabs.firstIndex(of: model.state.tab) ?? 0
        let target = index + step
        guard tabs.indices.contains(target) else { return }
        withAnimation(Motion.notchTab) { model.send(.tabSelected(tabs[target])) }
        if model.behaviour.hapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }
}
