import SwiftUI

/// The tabs, in the open notch's top band: a row of icons that never
/// changes width, so switching tabs moves nothing but the highlight. Either
/// side of the notch, on every display, hugging it the way a MacBook's
/// camera has them: the tabs on the left, Settings and the current tab's
/// name on the right. The simulated notch on an external display gets the
/// same layout, so the controls don't wander to the corners there.
struct NotchTabBar: View {
    let model: NotchModel
    /// The selection's highlight slides from tab to tab.
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                tabs
            }
            .frame(maxWidth: .infinity)
            Color.clear.frame(width: model.notchSize.width + 2 * Self.cameraMargin)
            HStack(spacing: 6) {
                settings
                title
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
        .help(Text("Swipe sideways or Shift-scroll to switch tabs"))
    }

    /// Clear of the camera housing's rounded corners.
    private static let cameraMargin: CGFloat = 6

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(NotchTab.allCases, id: \.self) { tab in
                NotchTabButton(tab: tab, isSelected: model.state.tab == tab, selection: selection) {
                    withAnimation(Motion.notchTab) { model.send(.tabSelected(tab)) }
                }
            }
        }
        .padding(2)
        .background(Capsule().fill(.white.opacity(0.06)))
        .fixedSize()
    }

    /// The current tab's name, swapping in place as the tabs change.
    private var title: some View {
        Text(model.state.tab.title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white.opacity(0.9))
            .fixedSize()
            .id(model.state.tab)
            .transition(.opacity)
            .accessibilityAddTraits(.isHeader)
    }

    private var settings: some View {
        NotchIconButton(systemName: "gearshape.fill", help: "Settings") {
            AppDelegate.shared?.openSettings()
        }
    }
}

/// One tab: its icon, the same width whether it is the current one or not.
private struct NotchTabButton: View {
    let tab: NotchTab
    let isSelected: Bool
    let selection: Namespace.ID
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: tab.icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 32, height: 26)
                .foregroundStyle(isSelected ? .white : .white.opacity(isHovered ? 0.9 : 0.55))
                .background {
                    if isSelected {
                        Capsule()
                            .fill(LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0.14)], startPoint: .top, endPoint: .bottom))
                            .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                            .matchedGeometryEffect(id: "selection", in: selection)
                    } else if isHovered {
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
        }
    }

    var icon: String {
        switch self {
        case .home: "square.grid.2x2.fill"
        case .music: "play.fill"
        case .usage: "gauge.with.dots.needle.67percent"
        case .tray: "tray.full.fill"
        }
    }
}
