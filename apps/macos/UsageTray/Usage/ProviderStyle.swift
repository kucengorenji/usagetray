import AppKit
import SwiftUI
@preconcurrency import UsageTrayCore

/// How each provider is drawn: its colour, and its logo taken from the
/// matching installed app, so no brand artwork ships with the app. The same
/// choices as the Rust apps (`logo_candidates`, `provider_color`).
extension Provider {
    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .grok: "Grok"
        case .cursor: "Cursor"
        }
    }

    var colour: Color {
        switch self {
        case .claude: Color(nsColor: .systemOrange)
        case .codex: Color(nsColor: .systemTeal)
        case .antigravity: Color(nsColor: .systemPurple)
        case .grok: Color(nsColor: .systemIndigo)
        case .cursor: Color(nsColor: .systemGray)
        }
    }

    /// App bundles whose icon stands for the provider, in order of preference.
    private var logoApps: [String] {
        switch self {
        case .claude: ["Claude.app"]
        case .codex: ["Codex.app", "ChatGPT.app"]
        case .antigravity: ["Antigravity.app", "Antigravity IDE.app"]
        case .grok: ["Grok Bot.app", "Grok.app"]
        case .cursor: ["Cursor.app"]
        }
    }

    /// The installed app's icon, looked up once per launch.
    var logo: NSImage? {
        if let cached = ProviderLogoCache.images[self] {
            return cached
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let image = logoApps.lazy
            .flatMap { ["/Applications/\($0)", "\(home)/Applications/\($0)"] }
            .first { FileManager.default.fileExists(atPath: $0) }
            .map { NSWorkspace.shared.icon(forFile: $0) }
        ProviderLogoCache.images[self] = .some(image)
        return image
    }
}

private enum ProviderLogoCache {
    /// `nil` inside means "looked, not installed".
    static var images: [Provider: NSImage?] = [:]
}

extension UsageLevel {
    var colour: Color {
        switch self {
        case .plenty: Color(nsColor: .systemGreen)
        case .low: Color(nsColor: .systemYellow)
        case .critical: Color(nsColor: .systemRed)
        }
    }
}

/// The provider's app icon, or its initial on its colour.
struct ProviderLogo: View {
    let provider: Provider
    var size: CGFloat = 16

    var body: some View {
        Group {
            if let logo = provider.logo {
                Image(nsImage: logo)
                    .resizable()
                    .interpolation(.high)
            } else {
                Circle()
                    .fill(provider.colour)
                    .overlay(
                        Text(verbatim: String(provider.displayName.prefix(1)))
                            .font(.system(size: size * 0.55, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    )
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(Text(verbatim: provider.displayName))
    }
}

/// "42%", rounded the way every UsageTray app rounds it.
func percentText(_ value: Double) -> String {
    "\(Int(value.rounded()))%"
}
