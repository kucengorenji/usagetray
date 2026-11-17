import AppKit
import Charts
import SwiftUI
@preconcurrency import UsageTrayCore

/// Token usage and estimated cost over a range, in its own window
/// (`docs/merge-plan.md`, Behaviour): totals, a bar per day, and a row per
/// provider, model or agent.
enum UsageReportWindow {
    private static var window: NSWindow?

    static func show(usage: UsageModel) {
        if window == nil {
            let hosting = NSHostingController(rootView: UsageReportView(usage: usage))
            // Only a minimum: the window keeps the size it is given and can
            // grow, rather than shrinking to fit its content.
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "Usage Report")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 940, height: 580))
            window.minSize = NSSize(width: 900, height: 460)
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// What the report shows; remembered between launches.
nonisolated enum UsageReportRange: String, CaseIterable, Sendable {
    case day = "24h"
    case week = "7d"
    case month = "30d"
    case quarter = "90d"
    case all
}

nonisolated enum UsageReportGroup: String, CaseIterable, Sendable {
    case provider
    case model
    case agent
    case device
}

private enum UsageReportPreferences {
    static var range: UsageReportRange {
        get { UserDefaults.standard.string(forKey: "usage.reportRange").flatMap(UsageReportRange.init(rawValue:)) ?? .week }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "usage.reportRange") }
    }

    static var group: UsageReportGroup {
        get { UserDefaults.standard.string(forKey: "usage.reportGroup").flatMap(UsageReportGroup.init(rawValue:)) ?? .provider }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "usage.reportGroup") }
    }
}

struct UsageReportView: View {
    let usage: UsageModel
    @State private var range = UsageReportPreferences.range
    @State private var group = UsageReportPreferences.group
    @State private var report: UsageReport?

    private var mode: CostMode {
        usage.state?.settings.costMode ?? .usd
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            controls
            if let report {
                UsageReportTotals(report: report)
                UsageReportChart(report: report)
                    .frame(height: 140)
                UsageReportTable(report: report)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 36)
        .padding(.bottom, 18)
        // The three pickers need this much side by side.
        .frame(minWidth: 900, minHeight: 460)
        .background(VisualEffectBackground(cornerRadius: 0, isInteractive: false).ignoresSafeArea())
        .background(Color.black.opacity(0.3).ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        // Again whenever the choice changes, and after each token scan.
        .task(id: ReloadKey(range: range, group: group, mode: mode, scan: usage.state?.lastScan)) {
            report = await usage.usageReport(range: range.rawValue, group: group.rawValue, mode: mode)
        }
    }

    private struct ReloadKey: Equatable {
        let range: UsageReportRange
        let group: UsageReportGroup
        let mode: CostMode
        let scan: Date?
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("Range", selection: $range) {
                Text("24 Hours").tag(UsageReportRange.day)
                Text("7 Days").tag(UsageReportRange.week)
                Text("30 Days").tag(UsageReportRange.month)
                Text("90 Days").tag(UsageReportRange.quarter)
                Text("All").tag(UsageReportRange.all)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .onChange(of: range) { _, value in UsageReportPreferences.range = value }

            Picker("Group By", selection: $group) {
                Text("Provider").tag(UsageReportGroup.provider)
                Text("Model").tag(UsageReportGroup.model)
                Text("Agent").tag(UsageReportGroup.agent)
                Text("Device").tag(UsageReportGroup.device)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .onChange(of: group) { _, value in UsageReportPreferences.group = value }

            Spacer()

            Picker("Costs", selection: Binding(
                get: { mode },
                set: { value in usage.updateSettings { $0.costMode = value } }
            )) {
                ForEach(CostMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
    }
}

private struct UsageReportTotals: View {
    let report: UsageReport

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 24) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Tokens")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                Text(verbatim: formatTokens(tokens: report.total.total))
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            if report.mode != .tokens {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Estimated Cost")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                    Text(verbatim: report.total.cost.map { formatCost(value: $0, mode: report.mode) } ?? "—")
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if report.demo {
                    Text("Demo data")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                }
                if report.mode != .tokens {
                    Text("An estimate at API prices, not what your plan bills.")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
        }
        .foregroundStyle(.white)
    }
}

private struct UsageReportChart: View {
    let report: UsageReport

    private static let parser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// Core's `2026-11-15`, as "Sun 15" in the user's language.
    static func label(for day: String) -> String {
        guard let date = parser.date(from: day) else { return day }
        return date.formatted(.dateTime.weekday(.abbreviated).day())
    }

    var body: some View {
        if report.days.isEmpty {
            Text("No token usage in this range.")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Chart(report.days, id: \.day) { day in
                BarMark(x: .value("Day", Self.label(for: day.day)), y: .value("Tokens", day.tokens))
                    .foregroundStyle(Color.accentColor.gradient)
                    .cornerRadius(3)
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine().foregroundStyle(.white.opacity(0.08))
                    AxisValueLabel {
                        if let tokens = value.as(Int64.self) {
                            Text(verbatim: formatTokens(tokens: tokens))
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks { _ in AxisValueLabel().foregroundStyle(.white.opacity(0.5)) }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.06)))
        }
    }
}

/// One row per provider, model or agent, biggest first, then the total.
private struct UsageReportTable: View {
    let report: UsageReport

    var body: some View {
        ScrollView {
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 7) {
                GridRow {
                    Text(groupTitle)
                        .gridColumnAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("Input")
                    Text("Cache Read")
                    Text("Cache Write")
                    Text("Output")
                    Text("Total")
                    if report.mode != .tokens {
                        Text("Cost")
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))

                ForEach(Array(report.rows.enumerated()), id: \.offset) { _, row in
                    Divider().gridCellUnsizedAxes(.horizontal).opacity(0.3)
                    UsageReportRowView(row: row, mode: report.mode, showsProvider: report.group == UsageReportGroup.provider.rawValue)
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                UsageReportRowView(row: report.total, mode: report.mode, showsProvider: false, isTotal: true)
            }
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(.white.opacity(0.85))
            .padding(12)

            if !report.noPrice.isEmpty, report.mode != .tokens {
                Text("No price for \(report.noPrice.joined(separator: ", ")); their cost is left out.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.06)))
    }

    private var groupTitle: LocalizedStringKey {
        switch UsageReportGroup(rawValue: report.group) {
        case .model: "Model"
        case .agent: "Agent"
        case .device: "Device"
        default: "Provider"
        }
    }
}

private struct UsageReportRowView: View {
    let row: UsageRow
    let mode: CostMode
    let showsProvider: Bool
    var isTotal = false

    var body: some View {
        GridRow {
            HStack(spacing: 6) {
                if showsProvider, let provider = Provider(id: row.provider) {
                    ProviderLogo(provider: provider, size: 14)
                }
                if isTotal {
                    Text("Total")
                } else {
                    Text(verbatim: row.group)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: formatTokens(tokens: row.input))
            Text(verbatim: formatTokens(tokens: row.cacheRead))
            Text(verbatim: formatTokens(tokens: row.cacheWrite))
            Text(verbatim: formatTokens(tokens: row.output))
            Text(verbatim: formatTokens(tokens: row.total))
            if mode != .tokens {
                Text(verbatim: (row.cost.map { formatCost(value: $0, mode: mode) } ?? "—") + (row.partialPrice ? "*" : ""))
            }
        }
        .fontWeight(isTotal ? .semibold : .regular)
    }
}

extension Provider {
    /// Core's provider id (`claude`, `codex`, …), as usage rows carry it.
    init?(id: String) {
        switch id {
        case "claude": self = .claude
        case "codex": self = .codex
        case "antigravity": self = .antigravity
        case "grok": self = .grok
        case "cursor": self = .cursor
        default: return nil
        }
    }
}
