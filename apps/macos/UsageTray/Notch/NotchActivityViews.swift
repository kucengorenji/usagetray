import SwiftUI

// MARK: - Closed

/// The closed notch's wings while a limit is low or used up: whose limit on
/// the left, what is left of it on the right.
struct NotchUsageActivityView: View {
    let model: NotchModel
    let warning: UsageWarning

    var body: some View {
        HStack(spacing: 0) {
            ProviderLogo(provider: warning.provider, size: model.notchSize.height - 14)
                .frame(width: NotchModel.activityWing)
            Spacer(minLength: 0)
            Text(verbatim: percentText(warning.percentLeft))
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(UsageLevel(left: warning.percentLeft).colour)
                .frame(width: NotchModel.activityWing)
                .contentTransition(.numericText())
        }
        .frame(height: model.notchSize.height)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(warning.account): \(percentText(warning.percentLeft)) of \(warning.window) left"))
    }
}

/// The closed notch's wings while media plays: the cover on the left, bars
/// in its colour on the right.
struct NotchMediaActivityView: View {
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
