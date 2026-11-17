import AppKit
import SwiftUI

/// Everything drawn in the notch panel: the shape, and whatever the current
/// phase shows inside it — while open, the tab bar in its top band.
struct NotchRootView: View {
    let model: NotchModel

    var body: some View {
        let shape = model.shapeSize
        let body = model.bodySize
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

            openContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Motion.notchMove(from: model.previousPhase, to: model.phase, hasActivity: model.state.hasActivity), value: model.phase)
        .animation(Motion.notchTab, value: model.state.tab)
        .animation(Motion.notchTab, value: model.media.hasHomeControls)
        .animation(model.state.hasActivity ? Motion.notchActivityGrow : Motion.notchActivityShrink, value: model.state.hasActivity)
        .animation(Motion.notchPress, value: model.state.isPressed)
        .animation(Motion.smooth, value: model.appearance)
        .overlayPreferenceValue(UsageResetHoverKey.self) { hovered in
            if model.phase == .open {
                UsageResetHoverCard(hovered: hovered)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    /// The open notch's content sits outside the shape's frame, laid out at
    /// the panel's width, which doesn't change from tab to tab, and is only
    /// masked to the body. Inside the body's frame, whose origin moves as
    /// the body widens, whatever came or went in a tab switch — the old tab,
    /// the new one, the tab's name — rode that moving origin and swept
    /// sideways by half the change in width, the way the panel grew rather
    /// than the way the tabs went. Views that stayed put were corrected for
    /// it; views coming and going are not.
    @ViewBuilder
    private var openContent: some View {
        if model.phase == .open {
            let body = model.bodySize
            NotchOpenView(model: model, tab: model.state.tab)
                .frame(width: model.panelSize.width, height: body.height, alignment: .top)
                .mask(alignment: .top) {
                    NotchShape(topRadius: 0, bottomRadius: model.bottomRadius)
                        .frame(width: body.width, height: body.height)
                }
                .transition(.notchContent)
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

/// The notch's body. Black while closed, so it disappears into the
/// hardware; open, either Liquid Glass or the classic black
/// (`docs/merge-plan.md`, UI direction).
///
/// The glass is a rounded rectangle taller than the body by its own corner
/// radius and hung from the body's bottom edge, so only its bottom corners
/// show and its top runs off the top of the screen. Over it, the notch's
/// shape fades from black at the menu bar to clear, so the band beside the
/// camera stays as dark as the hardware and the flare still curves into the
/// menu bar.
///
/// The glass is an overlay, not a sibling of the shapes: taller than them, a
/// sibling made the stack — and the black shape with it — that much taller,
/// so the closed notch hung below the menu bar.
private struct NotchBackground: View {
    let model: NotchModel

    var body: some View {
        let shape = model.shapeSize
        let radius = model.bottomRadius
        let glass = model.showsGlass
        // The AppKit glass stays at one size; only its mask changes.
        ZStack(alignment: .top) {
            Color.black.opacity(glass ? 0 : 1)
            ZStack {
                VisualEffectBackground(cornerRadius: 0)
                Color.black.opacity(0.32)
                Rectangle().fill(topBand(height: model.panelSize.height))
            }
            .opacity(glass ? 1 : 0)
        }
        .frame(width: model.panelSize.width, height: model.panelSize.height)
        .mask(alignment: .top) {
            NotchShape(topRadius: model.topRadius, bottomRadius: radius)
                .frame(width: shape.width, height: shape.height)
        }
        .frame(width: shape.width, height: shape.height, alignment: .top)
        .shadow(color: .black.opacity(shadowOpacity), radius: model.phase == .open ? 14 : 8, y: model.phase == .open ? 6 : 2)
        .allowsHitTesting(false)
    }

    /// Lifted off the screen while it is out: lightly on a hover, more when
    /// open — Alcove's is soft, and lighter than ours was.
    private var shadowOpacity: Double {
        switch model.phase {
        case .closed: 0
        case .peek: 0.25
        case .open: 0.35
        }
    }

    /// Black through the band level with the hardware notch, then clear.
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

    var body: some View {
        let content = model.contentSize(for: tab)
        VStack(spacing: 0) {
            // Level with the hardware notch: the tabs, never under the camera.
            NotchTabBar(model: model, selection: tab)
                .frame(height: model.headerHeight)

            Group {
                switch tab {
                case .home: NotchHomeTab(model: model)
                case .music: NotchMusicTab(media: model.media)
                case .usage: NotchUsageTab(usage: model.usage, plan: model.usagePlan)
                case .tray: NotchTrayTab(tray: model.tray)
                }
            }
            .padding(.horizontal, NotchModel.tabPadding)
            .padding(.top, 4)
            .frame(width: content.width, height: content.height)
            // A new tab is a new view, sliding in the way the tabs went.
            .id(tab)
            .transition(.notchTab(model: model))

            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            if let status = model.tray.status {
                NotchToast(status: status)
                    .padding(.bottom, 10)
            }
        }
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

/// The Tray in full: every item in one scrolling row, and the AirDrop zone
/// at the end.
private struct NotchTrayTab: View {
    let tray: TrayModel
    @ObservedObject private var store: ShelfStore

    init(tray: TrayModel) {
        self.tray = tray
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

            AirDropZone(tray: tray)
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
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { tray.airDropZoneFrame = proxy.frame(in: .global) }
                        .onChange(of: proxy.frame(in: .global)) { _, frame in tray.airDropZoneFrame = frame }
                }
            )
            .onDisappear { tray.airDropZoneFrame = nil }
            .help("Drop files here to send them with AirDrop")
            .accessibilityLabel(Text("AirDrop"))
    }
}
