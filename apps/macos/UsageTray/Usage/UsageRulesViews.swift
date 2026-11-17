import SwiftUI
@preconcurrency import UsageTrayCore

// MARK: - Global Rules & Symlink Status

extension RuleState {
    var isLinked: Bool {
        self == .linked
    }

    var badgeColor: Color {
        switch self {
        case .linked: Color(nsColor: .systemGreen)
        case .missing, .unlinked: Color(nsColor: .systemOrange)
        case .brokenLink: Color(nsColor: .systemRed)
        }
    }

    var shortLabel: LocalizedStringKey {
        switch self {
        case .linked: "Linked"
        case .missing: "Missing"
        case .brokenLink: "Broken symlink"
        case .unlinked: "Local file"
        }
    }
}

/// Header icon in the Usage tab: opens the canonical global memory/rules file
/// (`AGENTS.md`) on click, and shows global symlink coverage across every
/// installed agent and profile on hover.
struct UsageGlobalRulesButton: View {
    let usage: UsageModel
    @State private var isHovered = false

    private var rules: GlobalRules? {
        usage.globalRules
    }

    private var allLinked: Bool {
        rules?.allLinked ?? false
    }

    private var hasChecks: Bool {
        !(rules?.checks.isEmpty ?? true) || rules?.canonicalPath != nil
    }

    var body: some View {
        if hasChecks, let rules {
            let dotColor = allLinked ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange)
            Button {
                usage.openRulesFile(rules.canonicalPath)
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: "doc.text.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(allLinked ? .white.opacity(isHovered ? 0.92 : 0.62) : dotColor)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(.white.opacity(isHovered ? 0.1 : 0)))
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().strokeBorder(.black.opacity(0.75), lineWidth: 1))
                        .offset(x: -3, y: -3)
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(Motion.snappy) { isHovered = hovering }
            }
            .anchorPreference(key: UsageRulesHoverKey.self, value: .bounds) { anchor in
                isHovered ? UsageRulesHover(kind: .global(rules), anchor: anchor) : nil
            }
            .accessibilityLabel(Text("Open global rules (AGENTS.md)"))
        }
    }
}

/// Compact symlink status button in the bottom-right corner of each agent's
/// account card. Clicking opens the global rules file (or the local unlinked
/// rule file for inspection); hovering explains each profile's symlink status.
struct UsageAccountRulesBadge: View {
    let usage: UsageModel
    let checks: [RuleCheck]
    let canonicalDisplayPath: String?
    @State private var isHovered = false

    private var allLinked: Bool {
        checks.allSatisfy(\.state.isLinked)
    }

    private var openPath: String? {
        checks.first(where: { $0.state == .unlinked })?.path
            ?? usage.globalRules?.canonicalPath
            ?? checks.first(where: { $0.state != .missing })?.path
    }

    var body: some View {
        let color = allLinked ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange)
        Button {
            usage.openRulesFile(openPath)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "link")
                    .font(.system(size: 8.5, weight: .bold))
                Image(systemName: allLinked ? "checkmark" : "exclamationmark.triangle.fill")
                    .font(.system(size: 7.5, weight: .bold))
            }
            .foregroundStyle(color.opacity(isHovered ? 1 : 0.88))
            .padding(.horizontal, 6)
            .frame(height: 16)
            .background(
                Capsule()
                    .fill(color.opacity(isHovered ? 0.24 : 0.13))
            )
            .overlay(
                Capsule()
                    .strokeBorder(color.opacity(isHovered ? 0.55 : 0.32), lineWidth: 0.6)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.snappy) { isHovered = hovering }
        }
        .anchorPreference(key: UsageRulesHoverKey.self, value: .bounds) { anchor in
            isHovered ? UsageRulesHover(kind: .account(checks: checks, canonicalDisplay: canonicalDisplayPath), anchor: anchor) : nil
        }
        .accessibilityLabel(Text("Rules symlink status"))
        .accessibilityValue(allLinked ? Text("All linked") : Text("Not linked to global rules"))
    }
}

// MARK: - In-Panel Hover Card

struct UsageRulesHover: Equatable {
    enum Kind: Equatable {
        case global(GlobalRules)
        case account(checks: [RuleCheck], canonicalDisplay: String?)
    }

    let kind: Kind
    let anchor: Anchor<CGRect>

    static func == (lhs: UsageRulesHover, rhs: UsageRulesHover) -> Bool {
        lhs.kind == rhs.kind
    }
}

struct UsageRulesHoverKey: PreferenceKey {
    static let defaultValue: UsageRulesHover? = nil

    static func reduce(value: inout UsageRulesHover?, nextValue: () -> UsageRulesHover?) {
        value = value ?? nextValue()
    }
}

/// Drawn inside `NotchPanel` (never as a separate NSPopover window, which the
/// notch's status-bar panel would cover).
struct UsageRulesHoverCard: View {
    let hovered: UsageRulesHover?

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Color.clear
                if let hovered {
                    card(hovered, in: proxy)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(Motion.snappy, value: hovered)
        .allowsHitTesting(false)
    }

    private func card(_ hovered: UsageRulesHover, in proxy: GeometryProxy) -> some View {
        let trigger = proxy[hovered.anchor]
        let below = trigger.midY < proxy.size.height / 2
        let width: CGFloat = 316
        let x = max(8, min(trigger.maxX - width, proxy.size.width - width - 8))
        return content(for: hovered.kind)
            .padding(12)
            .frame(width: width, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(white: 0.11).opacity(0.97))
                    .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 0.75)
            )
            .fixedSize()
            .frame(height: below ? nil : max(0, trigger.minY - 6), alignment: .bottom)
            .offset(x: x, y: below ? trigger.maxY + 6 : 0)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: below ? .top : .bottom)))
    }

    @ViewBuilder
    func content(for kind: UsageRulesHover.Kind) -> some View {
        switch kind {
        case let .global(rules):
            globalContent(rules)
        case let .account(checks, canonicalDisplay):
            accountContent(checks: checks, canonicalDisplay: canonicalDisplay)
        }
    }

    private func globalContent(_ rules: GlobalRules) -> some View {
        let unlinked = rules.checks.filter { !$0.state.isLinked }
        return VStack(alignment: .leading, spacing: 8) {
            rulesHeader(icon: "doc.text.fill", allLinked: rules.allLinked, unlinkedCount: unlinked.count, tintIcon: false)
            if let display = rules.displayPath {
                Text(verbatim: display)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("Global rules file not found")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
            }
            Divider().overlay(.white.opacity(0.08))
            if rules.allLinked {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .systemGreen))
                    Text("All \(Int64(rules.checks.count)) agent profiles are linked to global rules.")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.85))
                }
            } else if !unlinked.isEmpty {
                Text("Not linked to global rules")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(unlinked.prefix(6).enumerated()), id: \.offset) { _, check in
                        ruleRow(check)
                    }
                }
            }
            if rules.canonicalPath != nil {
                Text("Click icon to open global rules")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.top, 2)
            }
        }
    }

    private func accountContent(checks: [RuleCheck], canonicalDisplay: String?) -> some View {
        let unlinkedCount = checks.filter { !$0.state.isLinked }.count
        return VStack(alignment: .leading, spacing: 8) {
            rulesHeader(icon: "link.circle.fill", allLinked: unlinkedCount == 0, unlinkedCount: unlinkedCount, tintIcon: true)
            if let canonicalDisplay {
                Text(verbatim: "→ \(canonicalDisplay)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Divider().overlay(.white.opacity(0.08))
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(checks.enumerated()), id: \.offset) { _, check in
                    ruleRow(check)
                }
            }
            Text("Click icon to open global rules")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.top, 2)
        }
    }

    private func rulesHeader(icon: String, allLinked: Bool, unlinkedCount: Int, tintIcon: Bool) -> some View {
        let statusColor = allLinked ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange)
        return HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(tintIcon ? AnyShapeStyle(statusColor) : AnyShapeStyle(.secondary))
            Text("Global Rules")
                .font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 8)
            Group {
                if allLinked {
                    Text("All linked")
                } else {
                    Text("\(Int64(unlinkedCount)) unlinked")
                }
            }
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(statusColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(statusColor.opacity(0.16)))
        }
    }

    private func ruleRow(_ check: RuleCheck) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle()
                .fill(check.state.badgeColor)
                .frame(width: 6, height: 6)
                .offset(y: -1)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: check.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer(minLength: 4)
                    Text(check.state.shortLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(check.state.badgeColor)
                }
                Text(verbatim: check.displayPath)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}
