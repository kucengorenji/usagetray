import SwiftUI

/// The tabs, in the open notch's top band: a row of icons that never
/// changes width, so switching tabs moves nothing but the highlight. Either
/// side of the notch, on every display, hugging it the way a MacBook's
/// camera has them: the tabs on the left, Settings last among them, and the
/// current tab's name on the right. The simulated notch on an external display gets the
/// same layout, so the controls don't wander to the corners there.
struct NotchTabBar: View {
    let model: NotchModel
    let selection: NotchTab

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                tabs
            }
            .frame(maxWidth: .infinity)
            Color.clear.frame(width: model.notchSize.width + 2 * Self.cameraMargin)
            HStack(spacing: 6) {
                title
                Spacer(minLength: 0)
                if selection == .home {
                    refreshButton
                }
            }
            .padding(.leading, 6)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
        .help(Text("Swipe sideways or Shift-scroll to switch tabs"))
    }

    private var refreshButton: some View {
        let usage = model.usage
        return Group {
            if usage.isRefreshing {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(Text("Refreshing Usage…"))
            } else {
                NotchIconButton(systemName: "arrow.clockwise", help: "Refresh Usage") { usage.refresh() }
                    .disabled(usage.failure != nil)
            }
        }
        .frame(width: 26, height: 26)
    }

    /// Clear of the camera housing's rounded corners.
    private static let cameraMargin: CGFloat = 6

    /// Each tab's width, and the gap between two.
    private static let tabWidth: CGFloat = 32
    private static let tabSpacing: CGFloat = 2

    /// The highlight is one capsule under the row, moved by the current
    /// tab's place in it, so it always glides straight from the tab before.
    /// A `matchedGeometryEffect` highlight measured in window coordinates,
    /// and the panel's window moves and grows for a wider tab such as
    /// Usage: it flew in from the far right instead.
    private var tabs: some View {
        let index = CGFloat(NotchTab.allCases.firstIndex(of: selection) ?? 0)
        return HStack(spacing: Self.tabSpacing) {
            ForEach(NotchTab.allCases, id: \.self) { tab in
                NotchTabButton(tab: tab, isSelected: selection == tab, width: Self.tabWidth) {
                    withAnimation(Motion.notchTab) { model.send(.tabSelected(tab)) }
                }
            }
        }
        .background(alignment: .leading) {
            Capsule()
                .fill(LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0.14)], startPoint: .top, endPoint: .bottom))
                .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                .frame(width: Self.tabWidth)
                .offset(x: index * (Self.tabWidth + Self.tabSpacing))
                .animation(Motion.notchTab, value: selection)
        }
        .padding(2)
        .background(Capsule().fill(.white.opacity(0.06)))
        .fixedSize()
    }

    /// The current tab's name, swapping in place as the tabs change.
    private var title: some View {
        Text(selection.title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white.opacity(0.9))
            .fixedSize()
            .id(selection)
            .transition(.opacity)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One tab: its icon, the same width whether it is the current one or not.
private struct NotchTabButton: View {
    let tab: NotchTab
    let isSelected: Bool
    let width: CGFloat
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: tab.icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: width, height: 26)
                .foregroundStyle(isSelected ? .white : .white.opacity(isHovered ? 0.9 : 0.55))
                .background {
                    // The current tab's highlight is the row's.
                    if isHovered, !isSelected {
                        Capsule().fill(.white.opacity(0.08))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(Motion.snappy, value: isHovered)
        .help(Text(tab.title))
        .accessibilityLabel(Text(tab.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension NotchTab {
    var title: LocalizedStringKey {
        switch self {
        case .home: "Home"
        case .music: "Music"
        case .usage: "Usage"
        case .tray: "Tray"
        case .settings: "Settings"
        }
    }

    var icon: String {
        switch self {
        case .home: "square.grid.2x2.fill"
        case .music: "play.fill"
        case .usage: "gauge.with.dots.needle.67percent"
        case .tray: "tray.full.fill"
        case .settings: "gearshape.fill"
        }
    }
}
