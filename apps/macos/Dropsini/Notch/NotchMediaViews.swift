import AppKit
import SwiftUI

/// The Home tab's player: artwork, title and artist, a scrubber that seeks,
/// and the three controls, tinted with the cover's own colour.
struct NotchPlayerView: View {
    let media: MediaModel
    let nowPlaying: NowPlaying

    var body: some View {
        HStack(spacing: 14) {
            NotchArtwork(media: media, size: 84, cornerRadius: 12)
                .onTapGesture { media.openSourceApp() }
                .help("Show the app that's playing")

            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    MarqueeText(text: nowPlaying.title, font: .system(size: 14, weight: .semibold), maxWidth: 200)
                        .foregroundStyle(.white)
                    if let artist = nowPlaying.artist {
                        MarqueeText(text: artist, font: .system(size: 12), maxWidth: 200)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    if let sourceName = media.sourceName {
                        Text(verbatim: sourceName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(media.accent.opacity(0.9))
                            .lineLimit(1)
                            .accessibilityLabel(Text("Playing in \(sourceName)"))
                    }
                }

                NotchScrubber(media: media, nowPlaying: nowPlaying)

                HStack(spacing: 22) {
                    NotchMediaButton(systemName: "backward.fill", size: 14, help: "Previous") { media.previous() }
                    NotchMediaButton(
                        systemName: nowPlaying.isPlaying ? "pause.fill" : "play.fill",
                        size: 20,
                        help: nowPlaying.isPlaying ? "Pause" : "Play"
                    ) { media.togglePlayPause() }
                    NotchMediaButton(systemName: "forward.fill", size: 14, help: "Next") { media.next() }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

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

/// Elapsed and remaining, with a bar that seeks on a drag or a click.
/// Redrawn twice a second while playing, and not at all while paused.
private struct NotchScrubber: View {
    let media: MediaModel
    let nowPlaying: NowPlaying
    @State private var dragProgress: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: nowPlaying.isPlaying ? 0.5 : 3600)) { context in
            let progress = dragProgress ?? nowPlaying.progress(at: context.date) ?? 0
            let duration = nowPlaying.duration ?? 0
            VStack(spacing: 3) {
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
                .frame(height: 10)
                .disabled(duration <= 0 || !media.canSeek)

                if duration > 0 {
                    HStack {
                        Text(Self.format(progress * duration))
                        Spacer()
                        Text("-" + Self.format(max(0, duration - progress * duration)))
                    }
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45))
                }
            }
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct NotchMediaButton: View {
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
/// need a capture permission — but a sign of life in the cover's colour.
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
        private struct Bar {
            let low: CGFloat
            let high: CGFloat
            let period: CFTimeInterval
        }

        private static let bars = [
            Bar(low: 0.3, high: 0.9, period: 0.42), Bar(low: 0.5, high: 1.0, period: 0.31),
            Bar(low: 0.25, high: 0.75, period: 0.5), Bar(low: 0.4, high: 0.95, period: 0.37)
        ]
        private static let barWidth: CGFloat = 2.5
        private static let spacing: CGFloat = 2
        private static let height: CGFloat = 12
        private var barLayers: [CALayer] = []
        private var isAnimating = false

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            for _ in Self.bars {
                let bar = CALayer()
                bar.cornerRadius = Self.barWidth / 2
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
            let count = CGFloat(Self.bars.count)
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

        func update(isPlaying: Bool, colour: NSColor) {
            for bar in barLayers {
                bar.backgroundColor = colour.cgColor
            }
            guard isPlaying != isAnimating else { return }
            isAnimating = isPlaying
            for (bar, spec) in zip(barLayers, Self.bars) {
                bar.removeAllAnimations()
                if isPlaying {
                    let pulse = CABasicAnimation(keyPath: "transform.scale.y")
                    pulse.fromValue = spec.low
                    pulse.toValue = spec.high
                    pulse.duration = spec.period
                    pulse.autoreverses = true
                    pulse.repeatCount = .infinity
                    pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    bar.add(pulse, forKey: "pulse")
                } else {
                    bar.transform = CATransform3DMakeScale(1, 0.2, 1)
                }
            }
            if isPlaying {
                for bar in barLayers {
                    bar.transform = CATransform3DIdentity
                }
            }
        }
    }
}
