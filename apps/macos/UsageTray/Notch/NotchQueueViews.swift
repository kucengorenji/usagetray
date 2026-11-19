import AppKit
import SwiftUI

/// Shows or hides YouTube Music's queue under the player. The notch grows
/// down to make room and shrinks back, on the same spring as a tab switch.
struct NotchQueueToggle: View {
    let media: MediaModel
    @State private var isHovered = false

    var body: some View {
        Button {
            withAnimation(Motion.notchTab) { media.isQueueShown.toggle() }
        } label: {
            Image(systemName: "list.bullet")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(media.isQueueShown || isHovered ? 1 : 0.6))
                .frame(width: 28, height: 28)
                .background(Circle().fill(.white.opacity(media.isQueueShown ? 0.18 : isHovered ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(Motion.snappy, value: isHovered)
        .animation(Motion.snappy, value: media.isQueueShown)
        .help(media.isQueueShown ? Text("Hide Up Next") : Text("Show Up Next"))
        .accessibilityLabel(Text("Up Next"))
        .accessibilityAddTraits(media.isQueueShown ? .isSelected : [])
    }
}

/// YouTube Music's queue: the song playing now highlighted, a click on
/// another plays it. Read again every few seconds while it is shown, and
/// at once when the song changes.
struct NotchQueueList: View {
    let media: MediaModel

    /// How often the queue is read again while shown.
    private static let refreshInterval: Duration = .seconds(3)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Up Next")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 0)
                if !media.queue.isEmpty {
                    Text(media.queue.count, format: .number)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            .padding(.horizontal, 8)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.top, 8)
        .task(id: media.nowPlaying?.title) {
            while !Task.isCancelled {
                await media.refreshQueue()
                try? await Task.sleep(for: Self.refreshInterval)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !media.hasReadQueue {
            ProgressView()
                .controlSize(.small)
        } else if let failure = media.queueFailure {
            NotchQueueMessage(failure: failure)
        } else if media.queue.isEmpty {
            Text("Nothing up next")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.45))
        } else {
            rows
        }
    }

    private var rows: some View {
        let current = media.queue.first(where: \.isCurrent)?.id
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 2) {
                    ForEach(media.queue) { item in
                        NotchQueueRow(item: item, accent: media.accent) {
                            Task { await media.play(item) }
                        }
                        .id(item.id)
                    }
                }
            }
            .scrollIndicators(.never)
            // Faded at the edges, so rows slide out of sight rather than
            // being cut off.
            .mask(
                LinearGradient(
                    stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                            .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onAppear {
                if let current { proxy.scrollTo(current, anchor: .top) }
            }
            .onChange(of: current) { _, current in
                guard let current else { return }
                withAnimation(Motion.smooth) { proxy.scrollTo(current, anchor: .top) }
            }
        }
    }
}

private struct NotchQueueRow: View {
    let item: QueueItem
    let accent: Color
    let play: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            NotchQueueArtwork(url: item.thumbnail)
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    if item.isCurrent {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(.black.opacity(0.45))
                            .overlay(Image(systemName: "waveform").font(.system(size: 12, weight: .bold)).foregroundStyle(accent))
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: item.title)
                    .font(.system(size: 12, weight: item.isCurrent ? .semibold : .medium))
                    .foregroundStyle(.white.opacity(item.isCurrent ? 1 : 0.85))
                Text(verbatim: item.artist)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Text(verbatim: item.duration)
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.4))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(item.isCurrent ? accent.opacity(0.16) : .white.opacity(isHovered ? 0.07 : 0))
        )
        .contentShape(Rectangle())
        .onTapGesture { if !item.isCurrent { play() } }
        .onHover { isHovered = $0 }
        .animation(Motion.snappy, value: isHovered)
        .animation(Motion.smooth, value: item.isCurrent)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(item.isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if !item.isCurrent { play() } }
    }
}

/// A song's thumbnail, from `QueueArtworkCache`: at once when it is in
/// memory, otherwise as soon as the disk or the network has it.
private struct NotchQueueArtwork: View {
    let url: URL?
    @State private var image: NSImage?

    init(url: URL?) {
        self.url = url
        _image = State(initialValue: url.flatMap(QueueArtworkCache.shared.cached))
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Color.white.opacity(0.08)
                    .overlay(Image(systemName: "music.note").font(.system(size: 11)).foregroundStyle(.white.opacity(0.3)))
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            if let cached = QueueArtworkCache.shared.cached(url) {
                image = cached
            } else {
                image = nil
                image = await QueueArtworkCache.shared.image(for: url)
            }
        }
    }
}

/// Why the queue can't be shown, and what would fix it.
private struct NotchQueueMessage: View {
    let failure: YouTubeMusicQueue.Failure

    var body: some View {
        VStack(spacing: 8) {
            Group {
                switch failure {
                case .javaScriptOff:
                    Text("To see the queue, turn on View → Developer → Allow JavaScript from Apple Events in Chrome.")
                case .notAllowed:
                    Text("Allow UsageTray to control Chrome in System Settings → Privacy & Security → Automation.")
                case .unavailable:
                    Text("YouTube Music's queue isn't available right now.")
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.white.opacity(0.6))
            .multilineTextAlignment(.center)
            .frame(maxWidth: 320)
            if failure == .notAllowed {
                Button("Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
        }
    }
}
