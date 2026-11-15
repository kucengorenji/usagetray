import SwiftUI

// MARK: - Home

/// What's playing, and a ring for each account's tightest limit. The Tray
/// isn't here: a drag onto the notch opens it on its own.
struct NotchHomeTab: View {
    let model: NotchModel

    var body: some View {
        HStack(spacing: NotchHomeLayout.gap) {
            NotchNowPlayingCard(media: model.media) { select(.music) }
                .frame(width: NotchHomeLayout.playerWidth)
            NotchRingRow(usage: model.usage) { select(.usage) }
        }
        .padding(.bottom, 2)
    }

    private func select(_ tab: NotchTab) {
        withAnimation(Motion.notch) { model.send(.tabSelected(tab)) }
    }
}

/// The Home tab's measurements, so the notch can be as wide as its rings.
enum NotchHomeLayout {
    static let playerWidth: CGFloat = 316
    static let gap: CGFloat = 10
    static let ringCell: CGFloat = 70
    static let ringSpacing: CGFloat = 4
    static let ringPadding: CGFloat = 12
    /// The message shown instead of rings.
    static let emptyWidth: CGFloat = 220

    /// The content's width for this many rings, inside the tab's padding.
    static func width(rings: Int) -> CGFloat {
        let row = rings == 0
            ? emptyWidth
            : CGFloat(rings) * ringCell + CGFloat(rings - 1) * ringSpacing + 2 * ringPadding
        return playerWidth + gap + row
    }
}

/// A card inside the open notch: one step lighter than what it sits on,
/// lit a little from above, with a hairline edge.
struct NotchCard: ViewModifier {
    var padding: CGFloat = 12
    var tint: Color = .white

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                shape.fill(
                    LinearGradient(
                        colors: [tint.opacity(0.13), tint.opacity(0.05)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.14), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.75
                )
            )
            .contentShape(shape)
    }
}

extension View {
    func notchCard(padding: CGFloat = 12, tint: Color = .white) -> some View {
        modifier(NotchCard(padding: padding, tint: tint))
    }
}

private struct NotchNowPlayingCard: View {
    let media: MediaModel
    let open: () -> Void

    var body: some View {
        Group {
            if let nowPlaying = media.nowPlaying {
                HStack(spacing: 12) {
                    NotchArtwork(media: media, size: 76, cornerRadius: 14)
                        .shadow(color: media.accent.opacity(media.artwork == nil ? 0 : 0.5), radius: 12, y: 4)
                        .onTapGesture { media.openSourceApp() }
                        .help("Show the app that's playing")
                    VStack(alignment: .leading, spacing: 2) {
                        MarqueeText(text: nowPlaying.title, font: .system(size: 13, weight: .semibold), maxWidth: 190)
                            .foregroundStyle(.white)
                        if let artist = nowPlaying.artist {
                            MarqueeText(text: artist, font: .system(size: 11), maxWidth: 190)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        Spacer(minLength: 4)
                        HStack(spacing: 14) {
                            NotchMediaButton(systemName: "backward.fill", size: 12, help: "Previous") { media.previous() }
                            NotchMediaButton(
                                systemName: nowPlaying.isPlaying ? "pause.fill" : "play.fill",
                                size: 16,
                                help: nowPlaying.isPlaying ? "Pause" : "Play"
                            ) { media.togglePlayPause() }
                            NotchMediaButton(systemName: "forward.fill", size: 12, help: "Next") { media.next() }
                            Spacer(minLength: 0)
                            NotchVisualizer(isPlaying: nowPlaying.isPlaying, colour: media.accent)
                                .frame(width: 18, height: 14)
                        }
                    }
                    Spacer(minLength: 0)
                }
            } else {
                NotchNothingPlaying()
            }
        }
        .notchCard(padding: 10, tint: media.nowPlaying != nil && media.artwork != nil ? media.accent : .white)
        .animation(Motion.smooth, value: media.accent)
        .onTapGesture(perform: open)
    }
}

/// A ring for each account's tightest limit, lowest first, in one card.
/// A message instead when there is nothing to show yet.
private struct NotchRingRow: View {
    let usage: UsageModel
    let open: () -> Void

    var body: some View {
        let gauges = usage.gauges
        Group {
            if gauges.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: "gauge.with.dots.needle.33percent")
                        .font(.system(size: 18))
                        .foregroundStyle(.white.opacity(0.4))
                    Spacer(minLength: 0)
                    Text(usage.failure == nil ? "No accounts yet" : "Usage unavailable")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("Sign in to Claude, Codex, Antigravity or Grok.")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .notchCard()
            } else {
                HStack(spacing: NotchHomeLayout.ringSpacing) {
                    ForEach(gauges) { gauge in
                        UsageRingCell(gauge: gauge)
                            .frame(width: NotchHomeLayout.ringCell)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .notchCard(padding: NotchHomeLayout.ringPadding)
            }
        }
        .onTapGesture(perform: open)
    }
}

// MARK: - Music

/// What's playing, on its own: the compact player of the reference's Music
/// view. Only the controls every source supports.
struct NotchMusicTab: View {
    let media: MediaModel

    var body: some View {
        if let nowPlaying = media.nowPlaying {
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    NotchArtwork(media: media, size: 58, cornerRadius: 12)
                        // The cover's colour glowing under it.
                        .shadow(color: media.accent.opacity(media.artwork == nil ? 0 : 0.45), radius: 10, y: 3)
                        .onTapGesture { media.openSourceApp() }
                        .help("Show the app that's playing")
                    VStack(alignment: .leading, spacing: 2) {
                        MarqueeText(text: nowPlaying.title, font: .system(size: 15, weight: .semibold), maxWidth: 240)
                            .foregroundStyle(.white)
                        Text(verbatim: [nowPlaying.artist, media.sourceName].compactMap(\.self).joined(separator: " · "))
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    NotchVisualizer(isPlaying: nowPlaying.isPlaying, colour: media.accent)
                        .frame(width: 24)
                }
                NotchScrubber(media: media, nowPlaying: nowPlaying)
                HStack(spacing: 30) {
                    NotchMediaButton(systemName: "backward.fill", size: 14, help: "Previous") { media.previous() }
                    NotchMediaButton(
                        systemName: nowPlaying.isPlaying ? "pause.fill" : "play.fill",
                        size: 18,
                        help: nowPlaying.isPlaying ? "Pause" : "Play"
                    ) { media.togglePlayPause() }
                    NotchMediaButton(systemName: "forward.fill", size: 14, help: "Next") { media.next() }
                }
            }
        } else {
            NotchNothingPlaying()
        }
    }
}

/// The left half when no app is reporting anything.
struct NotchNothingPlaying: View {
    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.white.opacity(0.08))
                .frame(width: 64, height: 64)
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
