import SwiftUI
@preconcurrency import UsageTrayCore

/// The resets an account holds apart from its windows' own — Codex's
/// banked resets, Claude's full and Fable resets — one badge per kind.
struct UsageResetGroup: Equatable, Identifiable {
    /// "Banked", "Full", "Fable", "5-hour", "Weekly", as core names them.
    let kind: String
    let count: UInt64
    /// Soonest deadline first; grants without one last.
    let grants: [ResetGrant]

    var id: String {
        kind
    }

    /// The grants still standing at `now`, grouped by kind in the order
    /// core lists them. Spent and expired ones are left out.
    static func groups(_ resets: [ResetGrant], now: Date) -> [UsageResetGroup] {
        var kinds: [String] = []
        var byKind: [String: [ResetGrant]] = [:]
        for grant in resets where grant.count >= 1 && !(grant.expiresAt.map { $0 <= now } ?? false) {
            if byKind[grant.kind] == nil { kinds.append(grant.kind) }
            byKind[grant.kind, default: []].append(grant)
        }
        return kinds.map { kind in
            let grants = byKind[kind] ?? []
            return UsageResetGroup(
                kind: kind,
                count: grants.reduce(0) { $0 + $1.count },
                grants: grants.sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
            )
        }
    }

    /// What the badge says next to its icon: the count alone for banked
    /// resets, the kind too for the rest.
    var badgeText: String {
        kind == "Banked" ? "\(count)" : "\(kind) \(count)"
    }

    var title: LocalizedStringKey {
        switch kind {
        case "Banked": "Banked resets"
        case "Full": "Full resets"
        case "Fable": "Fable resets"
        case "5-hour": "5-hour resets"
        case "Weekly": "Weekly resets"
        default: "\(kind) resets"
        }
    }
}

/// A reset badge in an account card's header. Hovering shows each reset
/// and when it expires (`UsageResetHoverCard`).
struct UsageResetBadge: View {
    let group: UsageResetGroup
    let accent: Color
    let now: Date
    var relatedGroups: [UsageResetGroup] = []
    var showsCountOnly = false
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(accent)
            Text(verbatim: showsCountOnly ? "\(count)" : group.badgeText)
                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
        }
        .padding(.horizontal, 6)
        .frame(height: 16)
        .background(Capsule().fill(.white.opacity(isHovered ? 0.2 : 0.1)))
        .overlay(Capsule().strokeBorder(accent.opacity(0.35), lineWidth: 0.5))
        .fixedSize()
        .contentShape(Capsule())
        .onHover { hovering in
            withAnimation(Motion.snappy) { isHovered = hovering }
        }
        // Not a popover: that is a window of its own, which the notch's
        // panel, above ordinary windows, covers.
        .anchorPreference(key: UsageResetHoverKey.self, value: .bounds) { anchor in
            isHovered ? UsageResetHover(groups: detailGroups, now: now, anchor: anchor) : nil
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showsCountOnly ? Text("Available resets") : Text(group.title))
        .accessibilityValue(Text(verbatim: "\(count)"))
    }

    private var detailGroups: [UsageResetGroup] {
        relatedGroups.isEmpty ? [group] : relatedGroups
    }

    private var count: UInt64 {
        detailGroups.reduce(0) { $0 + $1.count }
    }
}

/// The reset badge under the pointer, and where it is.
struct UsageResetHover {
    let groups: [UsageResetGroup]
    let now: Date
    let anchor: Anchor<CGRect>
}

struct UsageResetHoverKey: PreferenceKey {
    static let defaultValue: UsageResetHover? = nil

    static func reduce(value: inout UsageResetHover?, nextValue: () -> UsageResetHover?) {
        value = value ?? nextValue()
    }
}

/// The hovered badge's details, just under it — or just over it when the
/// badge is in the lower half — right-aligned with it.
struct UsageResetHoverCard: View {
    let hovered: UsageResetHover?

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
        .animation(Motion.snappy, value: hovered?.groups)
        .allowsHitTesting(false)
    }

    private func card(_ hovered: UsageResetHover, in proxy: GeometryProxy) -> some View {
        let badge = proxy[hovered.anchor]
        let below = badge.midY < proxy.size.height / 2
        let width: CGFloat = 280
        let x = max(8, min(badge.maxX - width, proxy.size.width - width - 8))
        return VStack(spacing: 0) {
            ForEach(hovered.groups) { group in
                UsageResetDetails(group: group, now: hovered.now)
            }
        }
        .frame(width: width)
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
        .frame(height: below ? nil : max(0, badge.minY - 6), alignment: .bottom)
        .offset(x: x, y: below ? badge.maxY + 6 : 0)
        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: below ? .top : .bottom)))
    }
}

/// Every reset of one kind: how many, whether it can be used now, and
/// when it expires.
private struct UsageResetDetails: View {
    let group: UsageResetGroup
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.counterclockwise.circle.fill")
                    .foregroundStyle(.secondary)
                Text(group.title)
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 12)
                Text(verbatim: "\(group.count)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Divider().overlay(.white.opacity(0.08))
            ForEach(Array(group.grants.enumerated()), id: \.offset) { _, grant in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: "×\(grant.count)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .frame(minWidth: 22, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        deadline(grant)
                            .font(.system(size: 11))
                        state(grant)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .frame(minWidth: 240, alignment: .leading)
    }

    private func deadline(_ grant: ResetGrant) -> Text {
        if let expires = grant.expiresAt {
            Text("Expires \(UsageResetFormat.date(expires)) · in \(UsageTime.span(from: now, to: expires))")
        } else if grant.noExpiry {
            Text("Never expires")
        } else {
            Text("Expiry unknown")
        }
    }

    private func state(_ grant: ResetGrant) -> Text {
        if grant.paused {
            Text("Paused")
        } else if let starts = grant.startsAt, starts > now {
            Text("Usable from \(UsageResetFormat.date(starts))")
        } else if grant.usableNow {
            Text("Ready to use")
        } else {
            Text("Not usable yet")
        }
    }
}

enum UsageResetFormat {
    /// "Fri 21 Nov 17.10", in the user's own format.
    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }
}
