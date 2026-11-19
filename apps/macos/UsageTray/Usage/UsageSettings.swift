import AppKit
import SwiftUI
@preconcurrency import UsageTrayCore

/// Settings → Usage: how often core refreshes, alerts, how costs are shown,
/// and every source it found on this Mac. Each change goes to core at once;
/// core stores it in the shared database, so the other UsageTray apps use
/// it too.
struct UsageSettings: View {
    private var usage: UsageModel? {
        AppDelegate.shared?.usage
    }

    var body: some View {
        if let usage, let settings = usage.state?.settings {
            UsageSettingsForm(usage: usage, settings: settings)
        } else {
            Form {
                Section {
                    Text(usage?.failure ?? String(localized: "Usage is starting…"))
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }
}

private struct UsageSettingsForm: View {
    let usage: UsageModel
    let settings: CoreSettings
    @State private var manualRate: String

    init(usage: UsageModel, settings: CoreSettings) {
        self.usage = usage
        self.settings = settings
        _manualRate = State(initialValue: settings.idrPerUsd.map { String(Int($0.rounded())) } ?? "")
    }

    var body: some View {
        Form {
            Section {
                Picker("Refresh Every", selection: binding(\.refreshIntervalSecs)) {
                    ForEach(UsageModel.refreshChoices, id: \.self) { seconds in
                        Text(verbatim: UsageSettingsText.interval(seconds)).tag(seconds)
                    }
                }
                Toggle("Notify Before Limits Run Out", isOn: binding(\.notifications))
            } header: {
                Text("Refresh")
            } footer: {
                Text("Limits and token history load in the background on this schedule, or when you press Refresh. Opening the notch shows the last reading and never refreshes by itself. Notifications come at 80% and 95% used, and when a used-up limit resets.").settingsFooter()
            }

            Section {
                Picker("Show Costs In", selection: binding(\.costMode)) {
                    ForEach(CostMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                if settings.costMode == .idr {
                    LabeledContent("Rupiah per US Dollar") {
                        TextField(
                            "Rupiah per US Dollar",
                            text: $manualRate,
                            prompt: Text(verbatim: usage.idrRate.map { String(Int($0.rounded())) } ?? "")
                        )
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 120)
                        .onSubmit(saveRate)
                    }
                }
                Button("Open Usage Report…") { UsageReportWindow.show(usage: usage) }
            } header: {
                Text("Cost")
            } footer: {
                Text("Costs are estimates at API prices, not what your plan bills. Leave the rate empty to use today's rate.").settingsFooter()
            }

            let groups = usage.sourceGroups
            if groups.isEmpty {
                Section {
                    Text("No signed-in apps or CLIs found yet.")
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Sources on This Mac")
                } footer: {
                    UsageSourcesFooter()
                }
            }
            // One section per account, named the way the Usage tab names it.
            ForEach(groups) { group in
                Section {
                    ForEach(Array(group.sources.enumerated()), id: \.offset) { _, source in
                        UsageSourceRow(usage: usage, source: source)
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 6) {
                        if group.id == groups.first?.id {
                            Text("Sources on This Mac")
                        }
                        Text(verbatim: [group.title, group.subtitle].compactMap(\.self).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    if group.id == groups.last?.id {
                        UsageSourcesFooter()
                    }
                }
            }

            if let dataDir = usage.state?.dataDir {
                Section {
                    LabeledContent("Data") {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dataDir)])
                        }
                    }
                } footer: {
                    Text(verbatim: dataDir).settingsFooter()
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear(perform: saveRate)
    }

    /// A binding that writes one field straight to core.
    private func binding<Value>(_ field: WritableKeyPath<CoreSettings, Value>) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: field] },
            set: { value in usage.updateSettings { $0[keyPath: field] = value } }
        )
    }

    private func saveRate() {
        let trimmed = manualRate.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ".", with: "")
        let rate = Double(trimmed).flatMap { $0 > 0 ? $0 : nil }
        guard rate != settings.idrPerUsd else { return }
        usage.updateSettings { $0.idrPerUsd = rate }
    }
}

private struct UsageSourcesFooter: View {
    var body: some View {
        Text("Usage is read through the apps and CLIs you're already signed in to. Login tokens are never read, and no prompt is ever sent.").settingsFooter()
    }
}

/// One source: green dot while active, grey while not, and Start only on a
/// stopped source whose account has nothing else running.
private struct UsageSourceRow: View {
    let usage: UsageModel
    let source: FoundSource

    var body: some View {
        HStack(spacing: 8) {
            ProviderLogo(provider: source.provider, size: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: source.title)
                    .foregroundStyle(source.hidden ? .secondary : .primary)
                Text(verbatim: source.problem ?? source.path)
                    .font(.caption)
                    .foregroundStyle(source.problem == nil ? Color.secondary : Color.orange)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if source.canStart {
                UsageSourceStartButton(usage: usage, source: source)
            }
            UsageSourceDot(running: source.running)
        }
    }
}

extension CostMode {
    static let allCases: [CostMode] = [.usd, .credits, .idr, .tokens]

    var title: LocalizedStringKey {
        switch self {
        case .usd: "US Dollars (API prices)"
        case .credits: "Codex Credits"
        case .idr: "Rupiah"
        case .tokens: "Tokens Only"
        }
    }
}

enum UsageSettingsText {
    /// "1 hour", "2 hours", "15 minutes", in the user's language.
    static func interval(_ seconds: UInt64) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .full
        return formatter.string(from: TimeInterval(seconds)) ?? "\(seconds)s"
    }
}
