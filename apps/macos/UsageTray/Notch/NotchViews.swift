import AppKit
import SwiftUI

/// Everything drawn in the notch panel: the shape, and whatever the current
/// phase shows inside it — while open, the tab bar in its top band.
struct NotchRootView: View {
    let model: NotchModel

    var body: some View {
        let shape = model.shapeSize
        let body = model.bodySize
        let isOpen = model.phase == .open
        ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                NotchBackground(model: model)
                    .frame(width: shape.width, height: shape.height, alignment: .top)

                closedContent
                    .frame(width: body.width, height: body.height)
                    .clipShape(NotchShape(topRadius: 0, bottomRadius: model.bottomRadius))
            }
            .frame(width: shape.width, height: shape.height)
            .scaleEffect(model.scale, anchor: .top)
            .offset(x: model.bodyOffsetX)
            .animation(Motion.notchMove(from: model.previousPhase, to: model.phase, hasActivity: model.state.hasActivity), value: model.phase)
            .animation(Motion.notchTab, value: model.tabSwitchCount)
            .animation(Motion.notchTab, value: model.media.hasHomeControls)
            .animation(model.state.hasActivity ? Motion.notchActivityGrow : Motion.notchActivityShrink, value: model.state.hasActivity)
            .animation(Motion.notchPress, value: model.state.isPressed)
            .animation(Motion.smooth, value: model.appearance)

            openContent(body: body, isOpen: isOpen)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlayPreferenceValue(UsageResetHoverKey.self) { hovered in
            if isOpen {
                UsageResetHoverCard(hovered: hovered)
            }
        }
        .overlayPreferenceValue(UsageRulesHoverKey.self) { hovered in
            if isOpen {
                UsageRulesHoverCard(hovered: hovered)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    /// Fixed-size container centred at the top of the panel, masked by a
    /// persistent `NotchShape` that always morphs symmetrically from the
    /// closed notch's centre — both on expand and while shrinking closed.
    private func openContent(body: CGSize, isOpen: Bool) -> some View {
        ZStack(alignment: .top) {
            if isOpen {
                NotchOpenView(model: model, tab: model.displayedTab)
                    .frame(width: model.panelSize.width, alignment: .top)
                    .compositingGroup()
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.98, anchor: .top)
                                .combined(with: .opacity)
                                .animation(Motion.notchContentIn),
                            removal: .opacity.animation(Motion.notchContentOut)
                        )
                    )
            }
        }
        .frame(width: model.panelSize.width, height: model.panelSize.height, alignment: .top)
        .animation(isOpen ? Motion.notchContentIn : Motion.notchContentOut, value: isOpen)
        .allowsHitTesting(isOpen)
        .mask(alignment: .top) {
            NotchShape(topRadius: 0, bottomRadius: model.bottomRadius)
                .frame(width: body.width, height: body.height)
                .animation(Motion.notchMove(from: model.previousPhase, to: model.phase, hasActivity: model.state.hasActivity), value: model.phase)
                .animation(Motion.notchTab, value: model.tabSwitchCount)
                .animation(Motion.notchTab, value: model.media.hasHomeControls)
        }
    }

    @ViewBuilder
    private var closedContent: some View {
        if model.phase != .open, model.state.hasActivity, let activity = model.activity {
            ZStack(alignment: .top) {
                wings(for: activity)
                if model.state.showsQuickPeek {
                    NotchQuickPeekLine(model: model, activity: activity)
                        .frame(height: NotchModel.quickPeekHeight)
                        .padding(.top, model.notchSize.height)
                        .transition(.notchQuickPeekLine)
                }
            }
        }
    }

    @ViewBuilder
    private func wings(for activity: NotchActivity) -> some View {
        switch activity {
        case let .usage(warning):
            NotchUsageActivityView(model: model, warning: warning)
                .transition(.notchWing)
        case .media:
            if let nowPlaying = model.media.nowPlaying {
                NotchMediaActivityView(model: model, isPlaying: nowPlaying.isPlaying)
                    .transition(.notchWing)
            }
        case .tray:
            NotchActivityView(model: model)
                .transition(.notchWing)
        }
    }
}

/// Persistent vector outer shadow masked outside `NotchShape`, avoiding a
/// 3-megapixel blur readback of `NSGlassEffectView` while keeping view identity
/// across closed, peek and open phases so it never jumps from the side.
private struct NotchOuterShadow: View {
    let topRadius: CGFloat
    let bottomRadius: CGFloat
    let size: CGSize
    let opacity: Double
    let radius: CGFloat
    let offsetY: CGFloat
    private static let spread: CGFloat = 28

    var body: some View {
        NotchShape(topRadius: topRadius, bottomRadius: bottomRadius)
            .fill(.black)
            .frame(width: size.width, height: size.height)
            .shadow(color: .black.opacity(opacity), radius: radius, y: offsetY)
            .padding(.horizontal, Self.spread)
            .padding(.bottom, Self.spread)
            .compositingGroup()
            .mask {
                ZStack(alignment: .top) {
                    Rectangle()
                    NotchShape(topRadius: topRadius, bottomRadius: bottomRadius)
                        .frame(width: size.width, height: size.height)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .padding(.horizontal, -Self.spread)
            .padding(.bottom, -Self.spread)
            .opacity(opacity > 0 ? 1 : 0)
            .allowsHitTesting(false)
    }
}

/// Persistent notch backdrop. `VisualEffectBackground` stays mounted at the
/// panel's fixed size from launch so its `NSView` never animates from `.zero`
/// at top-left on expand; only the centred `NotchShape` mask morphs, and the
/// glass crossfades swiftly (`0.12s`) to solid black on close.
private struct NotchBackground: View {
    let model: NotchModel

    var body: some View {
        let shape = model.shapeSize
        let radius = model.bottomRadius
        let glass = model.showsGlass
        ZStack(alignment: .top) {
            NotchOuterShadow(
                topRadius: model.topRadius, bottomRadius: radius, size: shape,
                opacity: shadowOpacity, radius: model.phase == .open ? 14 : 8, offsetY: model.phase == .open ? 6 : 2
            )
            ZStack(alignment: .top) {
                Color.black.opacity(glass ? 0 : 1)
                ZStack {
                    VisualEffectBackground(cornerRadius: 0, isInteractive: false)
                    Color.black.opacity(0.32)
                    Rectangle().fill(topBand(height: model.panelSize.height))
                }
                .opacity(glass ? 1 : 0)
            }
            .animation(glass ? Motion.notchContentIn : Motion.notchContentOut, value: glass)
            .frame(width: model.panelSize.width, height: model.panelSize.height)
            .mask(alignment: .top) {
                NotchShape(topRadius: model.topRadius, bottomRadius: radius)
                    .frame(width: shape.width, height: shape.height)
            }
            .frame(width: shape.width, height: shape.height, alignment: .top)
        }
        .frame(width: shape.width, height: shape.height, alignment: .top)
        .allowsHitTesting(false)
    }

    private var shadowOpacity: Double {
        switch model.phase {
        case .closed: 0
        case .peek: 0.25
        case .open: 0.35
        }
    }

    private func topBand(height: CGFloat) -> LinearGradient {
        let band = model.headerHeight / max(height, 1)
        return LinearGradient(
            stops: [
                .init(color: .black, location: 0),
                .init(color: .black.opacity(0.92), location: band * 0.75),
                .init(color: .clear, location: min(1, band + 18 / max(height, 1)))
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

// MARK: - Open

private struct NotchOpenView: View {
    let model: NotchModel
    let tab: NotchTab
    @State private var warmTabs: Set<NotchTab> = []

    var body: some View {
        let activeContent = model.contentSize(for: tab)
        VStack(spacing: 0) {
            NotchTabBar(model: model, selection: tab)
                .frame(width: activeContent.width, height: model.headerHeight)
            ZStack(alignment: .top) {
                ForEach(NotchTab.allCases, id: \.self) { candidate in
                    if candidate == tab || warmTabs.contains(candidate) {
                        let isActive = candidate == tab && model.phase == .open
                        let size = model.contentSize(for: candidate)
                        tabContent(for: candidate, isActive: isActive)
                            .padding(.horizontal, NotchModel.tabPadding)
                            .padding(.top, 4)
                            .frame(width: size.width, height: size.height, alignment: .top)
                            .offset(x: slideOffset(for: candidate, selected: tab))
                            .opacity(candidate == tab ? 1 : 0)
                            .allowsHitTesting(isActive)
                            .accessibilityHidden(!isActive)
                    }
                }
            }
            .frame(width: model.panelSize.width, height: activeContent.height, alignment: .top)
            .animation(Motion.notchTab, value: model.tabSwitchCount)
            .animation(Motion.notchTab, value: model.media.hasHomeControls)
            .animation(Motion.notchTab, value: model.media.isQueueShown)
        }
        .overlay(alignment: .bottom) {
            if let status = model.tray.status {
                NotchToast(status: status).padding(.bottom, 10)
            }
        }
        .onChange(of: tab, initial: true) { _, selected in warmTabs.insert(selected) }
        .task {
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { warmTabs = Set(NotchTab.allCases) }
        }
    }

    @ViewBuilder
    private func tabContent(for candidate: NotchTab, isActive: Bool) -> some View {
        switch candidate {
        case .home: NotchHomeTab(model: model)
        case .music: NotchMusicTab(media: model.media, isActive: isActive)
        case .usage:
            NotchUsageTab(usage: model.usage, plan: model.usagePlan) {
                withAnimation(Motion.notchTab) { model.send(.tabSelected(.settings)) }
            }
        case .tray: NotchTrayTab(tray: model.tray, isActive: isActive)
        case .settings: NotchSettingsTab(usage: model.usage)
        }
    }

    private func slideOffset(for candidate: NotchTab, selected: NotchTab) -> CGFloat {
        guard candidate != selected, !Motion.isReduced else { return 0 }
        let all = NotchTab.allCases
        let a = all.firstIndex(of: candidate) ?? 0
        let b = all.firstIndex(of: selected) ?? 0
        return a < b ? -16 : 16
    }
}

struct NotchIconButton: View {
    let systemName: String
    let help: LocalizedStringKey
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(isHovered ? 0.9 : 0.55))
                .frame(width: 26, height: 26)
                .background(Circle().fill(.white.opacity(isHovered ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(Motion.snappy, value: isHovered)
        .help(Text(help))
        .accessibilityLabel(Text(help))
    }
}

/// Empties the Tray; only there while it has something in it.
private struct NotchClearButton: View {
    @ObservedObject var store: ShelfStore
    let action: () -> Void

    var body: some View {
        if !store.items.isEmpty {
            NotchIconButton(systemName: "trash.fill", help: "Remove everything from the Tray", action: action)
                .transition(.opacity)
        }
    }
}

private struct NotchToast: View {
    let status: ShelfStatus

    var body: some View {
        Label(status.message, systemImage: icon)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color(white: 0.18)))
            .allowsHitTesting(false)
            .transition(.offset(y: 6).combined(with: .opacity))
    }

    private var icon: String {
        switch status.kind {
        case .success: "checkmark.circle.fill"
        case .failure: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        }
    }
}

private struct NotchDropHint: View {
    let text: LocalizedStringKey

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(.white.opacity(0.18), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            .overlay(
                VStack(spacing: 6) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 18, weight: .medium))
                    Text(text)
                        .font(.system(size: 11, weight: .medium))
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.white.opacity(0.45))
                .padding(10)
            )
    }
}

// MARK: - Tray

private struct NotchTrayTab: View {
    let tray: TrayModel
    var isActive = true
    @ObservedObject private var store: ShelfStore

    init(tray: TrayModel, isActive: Bool = true) {
        self.tray = tray
        self.isActive = isActive
        store = tray.store
    }

    var body: some View {
        HStack(spacing: 12) {
            if store.items.isEmpty {
                NotchDropHint(text: "Drop files here. They stay until you remove them.")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 4) {
                        ForEach(store.items) { item in
                            ShelfItemTile(
                                item: item,
                                isSelected: tray.selectedIDs.contains(item.id),
                                callbacks: tray.callbacks(for: item)
                            )
                            .frame(width: 96)
                            .transition(.scale(scale: 0.8).combined(with: .opacity))
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            AirDropZone(tray: tray, isActive: isActive)
                .frame(width: 92)
        }
        .overlay(alignment: .topTrailing) {
            NotchClearButton(store: store) { tray.clear() }
                .offset(x: -96, y: -6)
        }
    }
}

/// Files dropped here go straight to AirDrop instead of into the Tray. Its
/// frame is reported to the tray so the panel's drop handler can tell which
/// of the two a drop landed on.
private struct AirDropZone: View {
    let tray: TrayModel
    var isActive = true

    var body: some View {
        let targeted = tray.airDropTargeted
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(.white.opacity(targeted ? 0.16 : 0.06))
            .overlay(
                VStack(spacing: 6) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(targeted ? Color.accentColor : .white.opacity(0.6))
                    Text("AirDrop")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
            )
            .scaleEffect(targeted ? 1.04 : 1)
            .animation(Motion.snappy, value: targeted)
            .background {
                if isActive {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { tray.airDropZoneFrame = proxy.frame(in: .global) }
                            .onChange(of: proxy.frame(in: .global)) { _, frame in tray.airDropZoneFrame = frame }
                    }
                }
            }
            .onChange(of: isActive) { _, active in
                if !active { tray.airDropZoneFrame = nil }
            }
            .onDisappear { tray.airDropZoneFrame = nil }
            .help("Drop files here to send them with AirDrop")
            .accessibilityLabel(Text("AirDrop"))
    }
}
