import AppKit
import SwiftUI

extension Motion {
    /// The notch growing out of the hardware and back into it. A little
    /// slower than layout, because it is the biggest thing that moves.
    static var notch: Animation? {
        isReduced ? nil : .spring(response: 0.38, dampingFraction: 0.82)
    }
}

/// Everything drawn in the notch panel: the black shape, and whatever the
/// current phase shows inside it.
struct NotchRootView: View {
    let model: NotchModel

    var body: some View {
        let shape = model.shapeSize
        let body = model.bodySize
        ZStack(alignment: .top) {
            NotchShape(topRadius: model.topRadius, bottomRadius: model.bottomRadius)
                .fill(Color.black)
                .frame(width: shape.width, height: shape.height)
                .shadow(color: .black.opacity(model.phase == .open ? 0.5 : 0), radius: 16, y: 6)

            content
                .frame(width: body.width, height: body.height)
                .clipShape(NotchShape(topRadius: 0, bottomRadius: model.bottomRadius))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Motion.notch, value: model.phase)
        .animation(Motion.notch, value: model.state.showsActivity)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .open:
            NotchOpenView(model: model)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)).animation(Motion.snappy))
        case .peek, .closed:
            if model.state.hasActivity {
                if model.media.isLive, let nowPlaying = model.media.nowPlaying {
                    NotchMediaActivityView(model: model, isPlaying: nowPlaying.isPlaying)
                        .transition(.opacity)
                } else {
                    NotchActivityView(model: model)
                        .transition(.opacity)
                }
            }
        }
    }
}

/// The closed notch's wings while media plays: the cover on the left, bars
/// in its colour on the right.
private struct NotchMediaActivityView: View {
    let model: NotchModel
    let isPlaying: Bool

    var body: some View {
        HStack(spacing: 0) {
            NotchArtwork(media: model.media, size: model.notchSize.height - 10, cornerRadius: 5, showsAppIcon: false)
                .frame(width: NotchModel.activityWing)
            Spacer(minLength: 0)
            NotchVisualizer(isPlaying: isPlaying, colour: model.media.accent)
                .frame(width: NotchModel.activityWing)
        }
        .frame(height: model.notchSize.height)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Now playing: \(model.media.nowPlaying?.title ?? "")"))
    }
}

/// The closed notch's wings when the Tray has something in it and nothing
/// is playing: how much is there.
private struct NotchActivityView: View {
    let model: NotchModel
    @ObservedObject private var store: ShelfStore

    init(model: NotchModel) {
        self.model = model
        store = model.tray.store
    }

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "tray.full.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: NotchModel.activityWing)
            Spacer(minLength: 0)
            Text(store.items.count, format: .number)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(.white.opacity(0.16)))
                .frame(width: NotchModel.activityWing)
                .contentTransition(.numericText())
                .animation(Motion.snappy, value: store.items.count)
        }
        .frame(height: model.notchSize.height)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(store.items.count) items in the Tray"))
    }
}

// MARK: - Open

private struct NotchOpenView: View {
    let model: NotchModel

    var body: some View {
        VStack(spacing: 0) {
            NotchHeader(model: model)
                .frame(height: model.headerHeight)

            Group {
                switch model.state.tab {
                case .home: NotchHomeTab(model: model)
                case .tray: NotchTrayTab(tray: model.tray)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 18)
            .padding(.bottom, 14)
            .padding(.top, 6)
        }
        .overlay(alignment: .bottom) {
            if let status = model.tray.status {
                NotchToast(status: status)
                    .padding(.bottom, 10)
            }
        }
    }
}

/// The tabs on the left of the camera, Settings on the right; nothing in
/// the middle, which is hardware on a notched Mac.
private struct NotchHeader: View {
    let model: NotchModel

    var body: some View {
        HStack(spacing: 4) {
            ForEach(NotchTab.allCases, id: \.self) { tab in
                NotchTabButton(tab: tab, isSelected: model.state.tab == tab) {
                    withAnimation(Motion.snappy) { model.send(.tabSelected(tab)) }
                }
            }
            Spacer(minLength: model.notchSize.width + 16)
            if model.state.tab == .tray {
                NotchClearButton(store: model.tray.store) { model.tray.clear() }
            }
            NotchIconButton(systemName: "gearshape.fill", help: "Settings") {
                AppDelegate.shared?.openSettings()
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 4)
    }
}

private struct NotchTabButton: View {
    let tab: NotchTab
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .semibold))
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(isSelected ? .white : .white.opacity(isHovered ? 0.85 : 0.55))
                .background(Capsule().fill(.white.opacity(isSelected ? 0.16 : isHovered ? 0.08 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(Motion.snappy, value: isHovered)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var title: LocalizedStringKey {
        switch tab {
        case .home: "Home"
        case .tray: "Tray"
        }
    }

    private var icon: String {
        switch tab {
        case .home: "house.fill"
        case .tray: "tray.full.fill"
        }
    }
}

private struct NotchIconButton: View {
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

// MARK: - Home

/// Media on the left (chunk 7), the Tray at a glance on the right.
private struct NotchHomeTab: View {
    let model: NotchModel
    @ObservedObject private var store: ShelfStore

    init(model: NotchModel) {
        self.model = model
        store = model.tray.store
    }

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let nowPlaying = model.media.nowPlaying {
                    NotchPlayerView(media: model.media, nowPlaying: nowPlaying)
                } else {
                    NotchNothingPlaying()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Tray")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    if !store.items.isEmpty {
                        Button {
                            withAnimation(Motion.snappy) { model.send(.tabSelected(.tray)) }
                        } label: {
                            Text("Open Tray")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                    }
                }
                if store.items.isEmpty {
                    NotchDropHint(text: "Drop files on the notch to keep them here")
                } else {
                    HStack(spacing: 8) {
                        ForEach(store.items.suffix(4)) { item in
                            ShelfItemThumbnail(item: item, size: 52, cornerRadius: 6)
                                .onDrag { ShelfItemDrag.provider(for: item) }
                                .help(item.name)
                        }
                        if store.items.count > 4 {
                            Text("+\(store.items.count - 4)")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(width: 270)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

/// The left half when no app is reporting anything.
private struct NotchNothingPlaying: View {
    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.white.opacity(0.08))
                .frame(width: 78, height: 78)
                .overlay(Image(systemName: "music.note").font(.system(size: 24)).foregroundStyle(.white.opacity(0.35)))
            VStack(alignment: .leading, spacing: 3) {
                Text("Nothing playing")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Text("Music and video will show up here.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
            }
            Spacer(minLength: 0)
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
