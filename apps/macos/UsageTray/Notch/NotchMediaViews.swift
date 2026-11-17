import AppKit
import SwiftUI

/// The cover, or a note on a plain tile when there isn't one yet; the app's
/// icon in the corner says where it is playing.
struct NotchArtwork: View {
    let media: MediaModel
    let size: CGFloat
    let cornerRadius: CGFloat
    var showsAppIcon = true

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let artwork = media.artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle()
                        .fill(.white.opacity(0.1))
                        .overlay(Image(systemName: "music.note").font(.system(size: size * 0.32)).foregroundStyle(.white.opacity(0.4)))
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))

            if showsAppIcon, let icon = media.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: size * 0.32, height: size * 0.32)
                    .offset(x: size * 0.08, y: size * 0.08)
            }
        }
        .animation(Motion.smooth, value: media.artwork)
    }
}

/// Elapsed and remaining either side of a bar that seeks on a drag or a
/// click.
/// Redrawn twice a second while playing, and not at all while paused.
struct NotchScrubber: View {
    let media: MediaModel
    let nowPlaying: NowPlaying
    var isActive = true
    @State private var dragProgress: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: nowPlaying.isPlaying && isActive ? 0.5 : 3600)) { context in
            let progress = dragProgress ?? nowPlaying.progress(at: context.date) ?? 0
            let duration = nowPlaying.duration ?? 0
            HStack(spacing: 8) {
                time(duration > 0 ? Self.format(progress * duration) : "")
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.18))
                        Capsule().fill(media.accent)
                            .frame(width: max(4, proxy.size.width * progress))
                    }
                    .frame(height: dragProgress == nil ? 4 : 6)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                dragProgress = min(1, max(0, value.location.x / proxy.size.width))
                            }
                            .onEnded { _ in
                                if let dragProgress, duration > 0 {
                                    media.seek(to: dragProgress * duration)
                                }
                                // Hold the dragged position until the
                                // player reports the new one.
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { dragProgress = nil }
                            }
                    )
                    .animation(Motion.snappy, value: dragProgress == nil)
                }
                .frame(height: 12)
                .disabled(duration <= 0 || !media.canSeek)
                time(duration > 0 ? "-" + Self.format(max(0, duration - progress * duration)) : "")
            }
        }
    }

    /// Elapsed on the left of the bar, remaining on the right, the way the
    /// reference player and Alcove's lay them out: one line, not two.
    private func time(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.45))
            .frame(width: 38, alignment: text.hasPrefix("-") ? .leading : .trailing)
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct NotchMediaButton: View {
    let systemName: String
    let size: CGFloat
    let help: LocalizedStringKey
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white.opacity(isHovered ? 1 : 0.85))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size * 2, height: size * 2)
                .background(Circle().fill(.white.opacity(isHovered ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(NotchPressStyle())
        .onHover { isHovered = $0 }
        .animation(Motion.snappy, value: isHovered)
        .help(Text(help))
        .accessibilityLabel(Text(help))
    }
}

private struct NotchPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

/// Bars that move while something plays. Not the audio itself — that would
/// need a capture permission — but a sign of life in the cover's colours:
/// four 2 pt bars bouncing between a quarter and full height on unequal
/// periods, flat while paused (Alcove's, `design.md` §13.1).
///
/// Core Animation layers, not a SwiftUI animation: a repeating SwiftUI
/// animation re-evaluates the view every frame in the app's own process
/// (~8% CPU, always on while music plays). These run in the render server.
struct NotchVisualizer: NSViewRepresentable {
    let isPlaying: Bool
    let colour: Color

    func makeNSView(context: Context) -> VisualizerView {
        VisualizerView()
    }

    func updateNSView(_ view: VisualizerView, context: Context) {
        view.update(isPlaying: isPlaying && !Motion.isReduced, colour: NSColor(colour))
    }

    final class VisualizerView: NSView {
        /// One full rise and fall, per bar.
        private static let periods: [CFTimeInterval] = [0.95, 1.46, 0.82, 1.24]
        private static let barWidth: CGFloat = 2
        private static let spacing: CGFloat = 1.5
        private static let height: CGFloat = 12
        /// 3 pt of 12 at the bottom of a bounce; 2 pt flat while paused.
        private static let low: CGFloat = 0.25
        private static let paused: CGFloat = 2.0 / 12.0
        private var barLayers: [CAGradientLayer] = []
        private var isAnimating = false

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            for _ in Self.periods {
                let bar = CAGradientLayer()
                bar.cornerRadius = 1
                bar.startPoint = CGPoint(x: 0.5, y: 1)
                bar.endPoint = CGPoint(x: 0.5, y: 0)
                bar.transform = CATransform3DMakeScale(1, Self.paused, 1)
                layer?.addSublayer(bar)
                barLayers.append(bar)
            }
            setAccessibilityElement(false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("VisualizerView is created in code only")
        }

        override var intrinsicContentSize: NSSize {
            let count = CGFloat(Self.periods.count)
            return NSSize(width: count * Self.barWidth + (count - 1) * Self.spacing, height: Self.height)
        }

        override func layout() {
            super.layout()
            let width = intrinsicContentSize.width
            var x = (bounds.width - width) / 2
            for bar in barLayers {
                bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: Self.height)
                bar.position = CGPoint(x: x + Self.barWidth / 2, y: bounds.midY)
                x += Self.barWidth + Self.spacing
            }
        }

        /// The cover's colour at the foot of each bar, lightening toward its
        /// top: the two ends of a gradient, as Alcove fills its bars with
        /// two colours of the cover.
        func update(isPlaying: Bool, colour: NSColor) {
            let top = colour.blended(withFraction: 0.45, of: .white) ?? colour
            for bar in barLayers {
                bar.colors = [colour.cgColor, top.cgColor]
            }
            guard isPlaying != isAnimating else { return }
            isAnimating = isPlaying
            for (bar, period) in zip(barLayers, Self.periods) {
                bar.removeAllAnimations()
                if isPlaying {
                    bar.transform = CATransform3DIdentity
                    let pulse = CABasicAnimation(keyPath: "transform.scale.y")
                    pulse.fromValue = Self.low
                    pulse.toValue = 1
                    pulse.duration = period / 2
                    pulse.autoreverses = true
                    pulse.repeatCount = .infinity
                    pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    bar.add(pulse, forKey: "pulse")
                } else {
                    bar.transform = CATransform3DMakeScale(1, Self.paused, 1)
                }
            }
        }
    }
}
