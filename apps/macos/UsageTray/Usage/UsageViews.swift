import SwiftUI
@preconcurrency import UsageTrayCore

/// One limit on the Home tab: a tall card filled from the bottom to what is
/// left, coloured by how much that is.
struct UsageGaugeCard: View {
    let gauge: UsageGauge

    var body: some View {
        let colour = gauge.level.colour
        GeometryReader { proxy in
            let fill = proxy.size.height * gauge.percentLeft / 100
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.white.opacity(0.08))
                VStack(spacing: 0) {
                    Rectangle().fill(colour).frame(height: fill > 0 ? 2 : 0)
                    LinearGradient(colors: [colour.opacity(0.42), colour.opacity(0.16)], startPoint: .top, endPoint: .bottom)
                }
                .frame(height: fill)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .top) {
                        ProviderLogo(provider: gauge.provider, size: 16)
                        Spacer(minLength: 2)
                        Text(verbatim: percentText(gauge.percentLeft))
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(colour)
                            .contentTransition(.numericText())
                    }
                    Spacer(minLength: 0)
                    Text(verbatim: gauge.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                    Text(verbatim: gauge.window)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
                .padding(9)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .animation(Motion.smooth, value: gauge.percentLeft)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(gauge.title), \(gauge.window): \(percentText(gauge.percentLeft)) left"))
    }
}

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
                    HStack(alignment: .top, spacing: UsageLayout.gap) {
                        ForEach(Array(plan.columns.enumerated()), id: \.offset) { _, column in
                            VStack(spacing: UsageLayout.gap) {
                                ForEach(column.filter(accounts.indices.contains), id: \.self) { index in
                                    UsageAccountCard(usage: usage, account: accounts[index], now: context.date)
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
        self.init(windows: account.windows.count, hasNote: (account.hint ?? account.note) != nil)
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
/// a Start button for a stopped instance, and every limit with its bar,
/// what is left, when it resets and how the pace looks.
private struct UsageAccountCard: View {
    let usage: UsageModel
    let account: Account
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: UsageLayout.headerSpacing) {
            header
                .frame(height: UsageLayout.cardHeader)
            if account.windows.isEmpty {
                Text("No limits reported")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(height: UsageLayout.emptyRow)
            } else {
                VStack(alignment: .leading, spacing: UsageLayout.windowSpacing) {
                    ForEach(Array(account.windows.enumerated()), id: \.offset) { _, window in
                        UsageLimitRow(window: window, now: now)
                            .frame(height: UsageLayout.windowRow)
                    }
                }
            }
            if let note = account.hint ?? account.note {
                Text(verbatim: note)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(2)
                    .frame(height: UsageLayout.note, alignment: .topLeading)
                    .padding(.top, UsageLayout.windowSpacing - UsageLayout.headerSpacing)
            }
        }
        .padding(UsageLayout.cardPadding)
        .frame(width: UsageLayout.cardWidth, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.08)))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(account.provider.colour)
                .frame(width: 3)
                .padding(.vertical, 14)
                .padding(.leading, 4)
        }
        .accessibilityElement(children: .combine)
    }

    private var header: some View {
        HStack(spacing: 6) {
            ProviderLogo(provider: account.provider, size: 14)
            Text(verbatim: account.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .layoutPriority(1)
            if let subtitle = account.subtitle {
                Text(verbatim: subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Spacer(minLength: 4)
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

/// One limit on two lines: name, bar and what is left; then how much is
/// used, when it resets and whether it lasts at this pace.
private struct UsageLimitRow: View {
    let window: LimitWindow
    let now: Date

    var body: some View {
        let level = UsageLevel(left: window.leftPercent)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(verbatim: window.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 104, alignment: .leading)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                UsageLimitBar(used: window.usedPercent, elapsed: window.elapsedPercent, colour: level.colour)
                Text(verbatim: percentText(window.leftPercent))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(level.colour)
                    .frame(width: 38, alignment: .trailing)
            }
            .frame(height: 14)
            Text(verbatim: details)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(height: 13)
        }
        .accessibilityElement(children: .combine)
    }

    /// "62% used · Resets in 2h 10m · At this pace, runs out in 1h 5m".
    private var details: String {
        var parts = [String(localized: "\(percentText(window.usedPercent)) used")]
        if let reset = window.resetsAt, reset > now {
            parts.append(String(localized: "Resets in \(UsageTime.span(from: now, to: reset))"))
        }
        if let pace = window.pace {
            if pace.lastsUntilReset {
                parts.append(String(localized: "Lasts until reset"))
            } else if let out = pace.runsOutAt, out > now {
                parts.append(String(localized: "At this pace, runs out in \(UsageTime.span(from: now, to: out))"))
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// Used so far, and a mark for how far through the window you are: a fill
/// left of the mark will last until the reset.
private struct UsageLimitBar: View {
    let used: Double
    let elapsed: Double?
    let colour: Color

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12))
                Capsule().fill(colour)
                    .frame(width: max(0, min(1, used / 100)) * width)
                if let elapsed {
                    Rectangle()
                        .fill(.white.opacity(0.85))
                        .frame(width: 1.5, height: 10)
                        .offset(x: max(0, min(1, elapsed / 100)) * width - 0.75)
                }
            }
        }
        .frame(height: 6)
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

    /// "2h 10m", "3d 4h", "5m".
    static func span(from start: Date, to end: Date) -> String {
        let seconds = max(60, end.timeIntervalSince(start))
        return spanFormatter.string(from: seconds) ?? ""
    }
}
