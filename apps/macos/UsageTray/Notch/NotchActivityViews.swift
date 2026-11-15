import SwiftUI

// MARK: - Closed

/// The closed notch's wings while a weekly limit is nearly or fully used
/// up: whose on the left, a warning sign on the right — orange while some
/// is left, red once it is gone. No number: the open notch has those.
struct NotchUsageActivityView: View {
    let model: NotchModel
    let warning: UsageWarning

    var body: some View {
        HStack(spacing: 0) {
            ProviderLogo(provider: warning.provider, size: model.notchSize.height - 14)
                .frame(width: NotchModel.activityWing)
            Spacer(minLength: 0)
            ZStack(alignment: .topTrailing) {
                UsageAlertSign(level: warning.tightest.level, size: 13)
                    .symbolEffect(.pulse, options: .repeating, isActive: warning.isExhausted)
                if warning.count > 1 {
                    Text(warning.count, format: .number)
                        .font(.system(size: 8, weight: .heavy, design: .rounded))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 11, minHeight: 11)
                        .background(Capsule().fill(.white))
                        .offset(x: 7, y: -5)
                }
            }
            .frame(width: NotchModel.activityWing)
        }
        .frame(height: model.notchSize.height)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(warning.isExhausted
                ? "\(warning.account): \(warning.window) limit used up"
                : "\(warning.account): \(warning.window) limit almost used up"))
    }
}

/// The closed notch's wings while media plays: the cover on the left,
/// shrunk and dimmed while paused, and bars in its colours on the right.
/// In a QuickPeek the bars are a play/pause button (`design.md` §13.1).
struct NotchMediaActivityView: View {
    let model: NotchModel
    let isPlaying: Bool
    @State private var isOverControl = false

    var body: some View {
        let height = model.notchSize.height
        let cover = (height * 0.6).rounded()
        let showsControl = isOverControl && model.state.showsQuickPeek
        HStack(spacing: 0) {
            NotchArtwork(media: model.media, size: cover, cornerRadius: (cover * 0.27).rounded(), showsAppIcon: false)
                .scaleEffect(isPlaying ? 1 : 0.85)
                .opacity(isPlaying ? 1 : 0.6)
                .frame(width: NotchModel.activityWing)
            Spacer(minLength: 0)
            ZStack {
                NotchVisualizer(isPlaying: isPlaying, colour: model.media.accent)
                    .scaleEffect(showsControl ? 1.25 : 1)
                    .blur(radius: showsControl ? 3.5 : 0)
                    .opacity(showsControl ? 0.5 : 1)
                if showsControl {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.9))
                        .transition(.blurReplace)
                }
            }
            .frame(width: NotchModel.activityWing, height: height)
            .contentShape(Rectangle())
            .onHover { isOverControl = $0 }
            .onTapGesture { model.media.togglePlayPause() }
            .allowsHitTesting(model.state.showsQuickPeek)
            .help(Text(isPlaying ? "Pause" : "Play"))
        }
        .animation(Motion.smooth, value: isPlaying)
        .animation(Motion.snappy, value: showsControl)
        .frame(height: height)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Now playing: \(model.media.nowPlaying?.title ?? "")"))
    }
}

/// The closed notch's wings when the Tray has something in it and nothing
/// else needs saying: how much is there.
struct NotchActivityView: View {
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

// MARK: - QuickPeek

/// The line a QuickPeek drops under the wings, saying what the live
/// content is: the track, every account whose weekly limit warns, or what
/// is in the Tray.
struct NotchQuickPeekLine: View {
    let model: NotchModel
    let activity: NotchActivity

    /// Room either side, inside the notch's corners.
    private static let inset: CGFloat = 14

    var body: some View {
        let width = model.bodySize.width - 2 * Self.inset - 16
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
            }
            switch activity {
            case .media:
                MarqueeText(text: trackText, font: Self.font, maxWidth: width)
            case let .usage(warning):
                NotchAlertList(warning: warning, font: Self.font, maxWidth: width)
            case .tray:
                NotchTrayCountText(store: model.tray.store, font: Self.font, maxWidth: width)
            }
        }
        .foregroundStyle(.white.opacity(0.85))
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Self.inset)
        .padding(.bottom, 4)
        .accessibilityHidden(true)
    }

    private static let font = Font.system(size: 12, weight: .semibold)

    private var trackText: String {
        let playing = model.media.nowPlaying
        return [playing?.title, playing?.artist].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " ∙ ")
    }

    private var symbol: String? {
        switch activity {
        case .media: "music.note"
        case .usage: nil
        case .tray: "tray.full.fill"
        }
    }
}

/// Every account whose weekly limit warns, tightest first: its logo with
/// the sign for how bad it is — a triangle while some is left, an octagon
/// once it is gone — and its name while there is room for the names.
private struct NotchAlertList: View {
    let warning: UsageWarning
    let font: Font
    let maxWidth: CGFloat

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(named: true)
            row(named: false)
        }
        .frame(maxWidth: maxWidth)
        .help(Text(verbatim: warning.alerts.map { "\($0.account) · \($0.window): \(percentText($0.percentLeft))" }.joined(separator: "\n")))
    }

    private func row(named: Bool) -> some View {
        HStack(spacing: named ? 10 : 6) {
            ForEach(warning.alerts) { alert in
                HStack(spacing: 4) {
                    ProviderLogo(provider: alert.provider, size: 15)
                        .overlay(alignment: .bottomTrailing) {
                            UsageAlertSign(level: alert.level, size: 8)
                                .offset(x: 3, y: 2)
                        }
                    if named {
                        Text(verbatim: alert.account)
                            .font(font)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
        .fixedSize()
    }
}

/// "3 items in the Tray", kept current while the line shows.
private struct NotchTrayCountText: View {
    @ObservedObject var store: ShelfStore
    let font: Font
    let maxWidth: CGFloat

    var body: some View {
        MarqueeText(text: String(localized: "\(store.items.count) items in the Tray"), font: font, maxWidth: maxWidth)
    }
}

// MARK: - Transitions

/// Live content arriving the way Alcove's does: un-blurring and widening out
/// of the middle of the notch, from behind the camera.
private struct BlurSqueeze: ViewModifier {
    let blur: CGFloat
    let scaleX: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: blur)
            .scaleEffect(x: scaleX, y: 1)
            .opacity(opacity)
    }
}

/// The same for a whole tab, shrinking toward the top edge.
private struct BlurScale: ViewModifier {
    let blur: CGFloat
    let scale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: blur)
            .scaleEffect(scale, anchor: .top)
            .opacity(opacity)
    }
}

extension AnyTransition {
    /// The closed notch's wings: in from nothing, out to a quarter.
    static var notchWing: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: BlurSqueeze(blur: 8, scaleX: 0.01, opacity: 0), identity: BlurSqueeze(blur: 0, scaleX: 1, opacity: 1)),
            removal: .modifier(active: BlurSqueeze(blur: 4, scaleX: 0.25, opacity: 0), identity: BlurSqueeze(blur: 0, scaleX: 1, opacity: 1))
        )
    }

    /// The open notch's content, and each tab's: it settles out of a blur
    /// and a slight shrink toward the camera as the shape grows round it.
    static var notchContent: AnyTransition {
        .modifier(active: BlurScale(blur: 6, scale: 0.92, opacity: 0), identity: BlurScale(blur: 0, scale: 1, opacity: 1))
            .animation(Motion.notch)
    }

    /// A tab's content giving way to the next one's: a short slide the way
    /// the tabs went (`direction` +1 for a later tab) and a fade. No blur:
    /// blurring a whole tab every frame of the switch is what made it lag.
    static func notchTab(direction: Int) -> AnyTransition {
        let shift = CGFloat(direction == 0 ? 1 : direction.signum()) * 14
        return .asymmetric(
            insertion: .offset(y: shift).combined(with: .opacity),
            removal: .offset(y: -shift).combined(with: .opacity)
        )
    }

    /// The QuickPeek line, a beat behind the shape it sits in.
    static var notchQuickPeekLine: AnyTransition {
        .modifier(active: BlurSqueeze(blur: 8, scaleX: 0.75, opacity: 0), identity: BlurSqueeze(blur: 0, scaleX: 1, opacity: 1))
            .animation(Motion.notchQuickPeek?.delay(0.05))
    }
}
