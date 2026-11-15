import SwiftUI

// MARK: - Home

/// One row of cards (`docs/merge-plan.md`, UI direction → Home): what's
/// playing, the limits closest to running out, and the Tray. Each opens
/// its own tab.
struct NotchHomeTab: View {
    let model: NotchModel

    var body: some View {
        HStack(spacing: 10) {
            NotchNowPlayingCard(media: model.media) { select(.music) }
                .frame(width: 300)
            NotchGaugeRow(usage: model.usage) { select(.usage) }
            NotchTrayCard(tray: model.tray) { select(.tray) }
                .frame(maxWidth: .infinity)
        }
        .padding(.bottom, 2)
    }

    private func select(_ tab: NotchTab) {
        withAnimation(Motion.notch) { model.send(.tabSelected(tab)) }
    }
}

/// A card inside the open notch: one step lighter than what it sits on.
struct NotchCard: ViewModifier {
    var padding: CGFloat = 12

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

extension View {
    func notchCard(padding: CGFloat = 12) -> some View {
        modifier(NotchCard(padding: padding))
    }
}

private struct NotchNowPlayingCard: View {
    let media: MediaModel
    let open: () -> Void

    var body: some View {
        Group {
            if let nowPlaying = media.nowPlaying {
                HStack(spacing: 12) {
                    NotchArtwork(media: media, size: 76, cornerRadius: 12)
                        .onTapGesture { media.openSourceApp() }
                        .help("Show the app that's playing")
                    VStack(alignment: .leading, spacing: 2) {
                        MarqueeText(text: nowPlaying.title, font: .system(size: 13, weight: .semibold), maxWidth: 170)
                            .foregroundStyle(.white)
                        if let artist = nowPlaying.artist {
                            MarqueeText(text: artist, font: .system(size: 11), maxWidth: 170)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        Spacer(minLength: 4)
                        HStack(spacing: 10) {
                            NotchMediaButton(systemName: "backward.fill", size: 11, help: "Previous") { media.previous() }
                            NotchMediaButton(
                                systemName: nowPlaying.isPlaying ? "pause.fill" : "play.fill",
                                size: 14,
                                help: nowPlaying.isPlaying ? "Pause" : "Play"
                            ) { media.togglePlayPause() }
                            NotchMediaButton(systemName: "forward.fill", size: 11, help: "Next") { media.next() }
                        }
                    }
                    Spacer(minLength: 0)
                }
            } else {
                NotchNothingPlaying()
            }
        }
        .notchCard(padding: 10)
        .onTapGesture(perform: open)
    }
}

/// The limits closest to running out, one tall card each, filled to what
/// is left. A message instead when there is nothing to show yet.
private struct NotchGaugeRow: View {
    let usage: UsageModel
    let open: () -> Void

    var body: some View {
        let gauges = usage.gauges
        HStack(spacing: 8) {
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
                .frame(width: 170)
            } else {
                ForEach(gauges) { gauge in
                    UsageGaugeCard(gauge: gauge)
                        .frame(width: 80)
                }
            }
        }
        .onTapGesture(perform: open)
    }
}

private struct NotchTrayCard: View {
    let tray: TrayModel
    let open: () -> Void
    @ObservedObject private var store: ShelfStore

    init(tray: TrayModel, open: @escaping () -> Void) {
        self.tray = tray
        self.open = open
        store = tray.store
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Tray", systemImage: "tray.full.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                if !store.items.isEmpty {
                    Text(store.items.count, format: .number)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            if store.items.isEmpty {
                Text("Drop files on the notch to keep them here")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(maxHeight: .infinity, alignment: .center)
            } else {
                HStack(spacing: 6) {
                    ForEach(store.items.suffix(3)) { item in
                        ShelfItemThumbnail(item: item, size: 46, cornerRadius: 6)
                            .onDrag { ShelfItemDrag.provider(for: item) }
                            .help(item.name)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
        }
        .notchCard()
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
