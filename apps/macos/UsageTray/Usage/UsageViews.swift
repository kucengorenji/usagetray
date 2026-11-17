import SwiftUI
@preconcurrency import UsageTrayCore

// MARK: - Usage tab

/// Every account and every limit at once: a card per account, packed into
/// columns by `UsageLayout`, so nothing needs a click or a scroll to be seen.
struct NotchUsageTab: View {
    let usage: UsageModel
    let plan: UsageLayout.Plan

    var body: some View {
        // Relative times ("in 2h", "5 min ago") move on while the tab is
        // visible; nothing ticks while it isn't.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(spacing: UsageLayout.tabHeaderSpacing) {
                UsageHeader(usage: usage, now: context.date)
                    .frame(height: UsageLayout.tabHeader)
                if let failure = usage.failure {
                    UsageMessage(title: "Usage unavailable", detail: failure)
                } else if usage.accounts.isEmpty {
                    UsageMessage(
                        title: usage.state == nil ? "Loading…" : "No accounts found",
                        detail: "Usage is read from the Claude, Codex, Antigravity and Grok apps and CLIs you're signed in to."
                    )
                } else {
                    let accounts = usage.accounts
                    let names = usage.names
                    HStack(alignment: .top, spacing: UsageLayout.gap) {
                        ForEach(Array(plan.columns.enumerated()), id: \.offset) { _, column in
                            VStack(spacing: UsageLayout.gap) {
                                ForEach(column.filter(accounts.indices.contains), id: \.self) { index in
                                    UsageAccountCard(usage: usage, account: accounts[index], names: names, now: context.date)
                                }
                            }
                            .frame(width: UsageLayout.cardWidth)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
        }
    }
}

extension UsageLayout.Card {
    init(_ account: Account) {
        self.init(windows: account.windows.count, extras: account.extras.count, hasNote: (account.hint ?? account.note) != nil)
    }
}

private struct UsageHeader: View {
    let usage: UsageModel
    let now: Date

    var body: some View {
        HStack(spacing: 8) {
            Text("Usage")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            if let state = usage.state {
                Group {
                    if state.refreshing, state.syncTotal > 0 {
                        Text("Updating \(state.syncDone) of \(state.syncTotal) sources")
                    } else if let last = state.lastRefresh {
                        if let next = state.nextRefresh, next > now {
                            Text("Updated \(relative(last)) · next in \(UsageTime.span(from: now, to: next))")
                        } else {
                            Text("Updated \(relative(last))")
                        }
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if usage.isRefreshing {
                ProgressView().controlSize(.small)
            }
            UsageGlobalRulesButton(usage: usage)
            NotchIconButton(systemName: "chart.bar.xaxis", help: "Usage Report") { UsageReportWindow.show(usage: usage) }
            NotchIconButton(systemName: "arrow.clockwise", help: "Refresh Usage") { usage.refresh() }
                .disabled(usage.isRefreshing)
        }
        .frame(height: 22)
    }

    private func relative(_ date: Date) -> String {
        UsageTime.relative.localizedString(for: date, relativeTo: now)
    }
}

private struct UsageMessage: View {
    let title: LocalizedStringKey
    let detail: String

    var body: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text(verbatim: detail)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The green pill that starts a stopped instance, as the reference's Join.
private struct UsageStartButton: View {
    let usage: UsageModel
    let instance: Instance

    var body: some View {
        let busy = usage.starting.contains(instance.id)
        Button {
            usage.startInstance(instance)
        } label: {
            Group {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Text("Start")
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: 20)
            .background(Capsule().fill(Color(nsColor: .systemGreen)))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(busy)
        .help(Text("Start \(instance.label)"))
    }
}

/// One account, all of it: a stripe in the provider's colour, its name,
/// a Start button for a stopped instance, every limit with its bar, what is
/// left, when it resets and how the pace looks, and core's extras.
private struct UsageAccountCard: View {
    let usage: UsageModel
    let account: Account
    let names: AccountNames
    let now: Date

    var body: some View {
        let hasRules = !account.rules.isEmpty
        let trailingClearance: CGFloat = hasRules ? 36 : 0
        VStack(alignment: .leading, spacing: UsageLayout.headerSpacing) {
            header
                .frame(height: UsageLayout.cardHeader)
            if account.windows.isEmpty {
                Text("No limits reported")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(height: UsageLayout.emptyRow)
                    .padding(.trailing, account.extras.isEmpty && (account.hint ?? account.note) == nil ? trailingClearance : 0)
            } else {
                VStack(alignment: .leading, spacing: UsageLayout.windowSpacing) {
                    ForEach(Array(account.windows.enumerated()), id: \.offset) { idx, window in
                        let isBottomRow = idx == account.windows.count - 1 && account.extras.isEmpty && (account.hint ?? account.note) == nil
                        UsageLimitRow(window: window, now: now, bottomTrailingInset: isBottomRow ? trailingClearance : 0)
                            .frame(height: UsageLayout.windowRow)
                    }
                }
            }
            if !account.extras.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(account.extras.enumerated()), id: \.offset) { idx, extra in
                        let isBottomExtra = idx == account.extras.count - 1 && (account.hint ?? account.note) == nil
                        Text(verbatim: "\(extra.label): \(extra.detail)")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .padding(.trailing, isBottomExtra ? trailingClearance : 0)
                            .frame(height: UsageLayout.extraRow, alignment: .leading)
                    }
                }
                .padding(.top, UsageLayout.windowSpacing - UsageLayout.headerSpacing)
            }
            if let note = account.hint ?? account.note {
                Text(verbatim: note)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(2)
                    .padding(.trailing, trailingClearance)
                    .frame(height: UsageLayout.note, alignment: .topLeading)
                    .padding(.top, UsageLayout.windowSpacing - UsageLayout.headerSpacing)
            }
        }
        .padding(UsageLayout.cardPadding)
        .frame(width: UsageLayout.cardWidth, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [.white.opacity(0.11), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.13), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(account.provider.colour)
                .frame(width: 3)
                .padding(.vertical, 14)
                .padding(.leading, 4)
        }
        .overlay(alignment: .bottomTrailing) {
            if hasRules {
                UsageAccountRulesBadge(
                    usage: usage,
                    checks: account.rules,
                    canonicalDisplayPath: usage.globalRules?.displayPath
                )
                .padding(.trailing, 10)
                .padding(.bottom, 9)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 6) {
            ProviderLogo(provider: account.provider, size: 14)
            Text(verbatim: names.title(account))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .layoutPriority(1)
            if let subtitle = names.subtitle(account) {
                Text(verbatim: subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Spacer(minLength: 4)
            ForEach(UsageResetGroup.groups(account.resets, now: now)) { group in
                UsageResetBadge(group: group, accent: account.provider.colour, now: now)
            }
            if account.syncing {
                ProgressView().controlSize(.mini)
            }
            if let stopped = account.instances.first(where: { $0.canStart && !$0.running }) {
                UsageStartButton(usage: usage, instance: stopped)
            } else if account.freshness != .fresh {
                Text("Read \(UsageTime.relative.localizedString(for: account.observedAt, relativeTo: now))")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .lineLimit(1)
    }
}

/// One limit, the way the Windows app shows it: its name, the countdown to
/// its reset and what is left; the bar; then how much is used, when it
/// resets and the pace.
private struct UsageLimitRow: View {
    let window: LimitWindow
    let now: Date
    var bottomTrailingInset: CGFloat = 0

    var body: some View {
        let level = UsageLevel(left: window.leftPercent)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(verbatim: window.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(Text(verbatim: window.label))
                Spacer(minLength: 4)
                if let countdown {
                    Text(verbatim: countdown)
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 5)
                        .frame(height: 14)
                        .background(Capsule().fill(.white.opacity(0.1)))
                        .fixedSize()
                }
                Text(verbatim: percentText(window.leftPercent))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(level.colour)
                    .frame(minWidth: 34, alignment: .trailing)
                    .fixedSize()
            }
            .frame(height: 14)
            UsageLimitBar(used: window.usedPercent, elapsed: window.elapsedPercent, colour: level.colour)
            Text(verbatim: details)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.trailing, bottomTrailingInset)
                .frame(height: 13)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// "↻ 4h 38m" to the reset, or "↻ reset" when it reset since core last
    /// read it.
    private var countdown: String? {
        if window.resetSinceCheck {
            return String(localized: "↻ reset")
        }
        guard let reset = window.resetsAt, reset > now else { return nil }
        return "↻ \(UsageTime.span(from: now, to: reset))"
    }

    /// "3% used · Resets 14:30 · 9%/h · Lasts until reset".
    private var details: String {
        var parts = [String(localized: "\(percentText(window.usedPercent)) used")]
        if window.resetSinceCheck {
            parts.append(String(localized: "Reset since last check"))
        } else if let reset = window.resetsAt, reset > now {
            parts.append(String(localized: "Resets \(UsageTime.clock(reset, from: now))"))
        }
        if let pace = window.pace {
            let rate = Int(pace.perHour.rounded())
            if rate > 0 {
                parts.append("\(rate)%/h")
            }
            if pace.lastsUntilReset {
                parts.append(String(localized: "Lasts until reset"))
            } else if let out = pace.runsOutAt, out > now {
                parts.append(String(localized: "Runs out \(UsageTime.clock(out, from: now))"))
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// Used so far, and a mark for how far through the window you are: a fill
/// left of the mark will last until the reset.
///
/// Uses the known card inner width directly instead of a nested `GeometryReader`
/// and avoids per-bar Gaussian shadows so 25+ limit bars lay out in one pass.
private struct UsageLimitBar: View {
    let used: Double
    let elapsed: Double?
    let colour: Color

    private static let barWidth: CGFloat = UsageLayout.cardWidth - 2 * UsageLayout.cardPadding

    var body: some View {
        let width = Self.barWidth
        let fillWidth = max(0, min(1, used / 100)) * width
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.12))
            if fillWidth > 0 {
                Capsule()
                    .fill(LinearGradient(colors: [colour.opacity(0.78), colour], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(6, fillWidth))
            }
            if let elapsed {
                Rectangle()
                    .fill(.white.opacity(0.85))
                    .frame(width: 1.5, height: 10)
                    .offset(x: max(0, min(1, elapsed / 100)) * width - 0.75)
            }
        }
        .frame(width: width, height: 6)
        .animation(Motion.smooth, value: used)
    }
}

/// How long until, and how long ago, in the user's language.
enum UsageTime {
    static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    private static let spanFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter
    }()

    private static let shortTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let weekdayTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEjm")
        return formatter
    }()

    private static let dayMonthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("dMMM")
        return formatter
    }()

    /// "2h 10m", "3d 4h", "5m".
    static func span(from start: Date, to end: Date) -> String {
        let seconds = max(60, end.timeIntervalSince(start))
        return spanFormatter.string(from: seconds) ?? ""
    }

    /// "14:30" today, "Thu 14:30" within a week, "21 Nov" after that.
    static func clock(_ date: Date, from now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return shortTimeFormatter.string(from: date)
        }
        if date.timeIntervalSince(now) < 6 * 86400 {
            return weekdayTimeFormatter.string(from: date)
        }
        return dayMonthFormatter.string(from: date)
    }
}
