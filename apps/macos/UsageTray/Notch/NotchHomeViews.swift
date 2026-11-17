import SwiftUI

// MARK: - Home

/// Account quotas and reset grants, with compact YouTube Music controls.
struct NotchHomeTab: View {
    let model: NotchModel

    var body: some View {
        VStack(spacing: NotchHomeLayout.mediaSpacing) {
            NotchRingRow(usage: model.usage) {
                withAnimation(Motion.notchTab) { model.send(.tabSelected(.usage)) }
            }
            .frame(height: NotchHomeLayout.height)
            if model.media.hasHomeControls, let track = model.media.nowPlaying {
                NotchHomeMediaBar(media: model.media, track: track)
                    .frame(height: NotchHomeLayout.mediaHeight)
                    .transition(.opacity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(Motion.notchTab, value: model.media.hasHomeControls)
    }
}

/// The Home tab's measurements, so the notch can be as wide as its rings.
enum NotchHomeLayout {
    static let ringCell: CGFloat = 70
    static let ringSpacing: CGFloat = 4
    static let ringPadding: CGFloat = 12
    static let height: CGFloat = 112
    static let mediaHeight: CGFloat = 44
    static let mediaSpacing: CGFloat = 8
    /// The message shown instead of rings.
    static let emptyWidth: CGFloat = 300

    static func size(rings: Int, showsMedia: Bool) -> CGSize {
        CGSize(width: max(width(rings: rings), showsMedia ? 320 : 0),
               height: height + (showsMedia ? mediaHeight + mediaSpacing : 0))
    }

    /// The content's width for this many rings, inside the tab's padding.
    static func width(rings: Int) -> CGFloat {
        rings == 0
            ? emptyWidth
            : CGFloat(rings) * ringCell + CGFloat(rings - 1) * ringSpacing + 2 * ringPadding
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

/// A ring for each account, in `AccountOrder`, in one card. A message
/// instead when there is nothing to show yet.
private struct NotchRingRow: View {
    let usage: UsageModel
    let open: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            rings(now: context.date)
        }
    }

    private func rings(now: Date) -> some View {
        let gauges = usage.gauges
        return Group {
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
                        UsageRingCell(gauge: gauge, resets: usage.accounts.first { $0.key == gauge.id }?.resets ?? [], now: now)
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

struct NotchHomeMediaBar: View {
    let media: MediaModel
    let track: NowPlaying

    var body: some View {
        HStack(spacing: 10) {
            NotchArtwork(media: media, size: 30, cornerRadius: 7, showsAppIcon: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: track.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                Text(verbatim: track.artist ?? "YouTube Music")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                NotchMediaButton(systemName: "backward.fill", size: 12, help: "Previous") { media.previous() }
                NotchMediaButton(systemName: track.isPlaying ? "pause.fill" : "play.fill", size: 14,
                                 help: track.isPlaying ? "Pause" : "Play") { media.togglePlayPause() }
                NotchMediaButton(systemName: "forward.fill", size: 12, help: "Next") { media.next() }
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.06)))
    }
}

// MARK: - Music

/// What's playing, on its own: the compact player of the reference's Music
/// view. Only the controls every source supports.
struct NotchMusicTab: View {
    let media: MediaModel
    var isActive = true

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
                    NotchVisualizer(isPlaying: nowPlaying.isPlaying && isActive, colour: media.accent)
                        .frame(width: 24)
                }
                NotchScrubber(media: media, nowPlaying: nowPlaying, isActive: isActive)
                HStack(spacing: 30) {
                    NotchMediaButton(systemName: "backward.fill", size: 14, help: "Previous") { media.previous() }
                    NotchMediaButton(
                        systemName: nowPlaying.isPlaying ? "pause.fill" : "play.fill",
                        size: 18,
                        help: nowPlaying.isPlaying ? "Pause" : "Play"
                    ) { media.togglePlayPause() }
                    NotchMediaButton(systemName: "forward.fill", size: 14, help: "Next") { media.next() }
                }
                .frame(maxWidth: .infinity)
                .overlay(alignment: .trailing) {
                    if media.hasQueue {
                        NotchQueueToggle(media: media)
                            .transition(.opacity)
                    }
                }
                if media.isQueueShown, media.hasQueue, isActive {
                    NotchQueueList(media: media)
                        .frame(height: NotchModel.queueHeight - 8)
                        // In from just under the player as the notch grows
                        // down to it.
                        .transition(.offset(y: -12).combined(with: .opacity))
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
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
