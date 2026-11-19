import SwiftUI
@preconcurrency import UsageTrayCore

/// The Settings tab's size: the behaviour column on the left, every source
/// core found on the right, as on Windows. A long source list scrolls
/// rather than growing the notch past `maxList`.
enum NotchSettingsLayout {
    static let width: CGFloat = 700
    static let sourceRow: CGFloat = 36
    static let groupHeader: CGFloat = 22
    static let sourcesHeader: CGFloat = 34
    static let maxList: CGFloat = 330
    /// Two toggles, the refresh and cost pickers, and More Settings.
    static let behaviourHeight: CGFloat = 214

    /// The source list's own height, before the cap.
    static func listHeight(_ groups: [UsageSourceGroup]) -> CGFloat {
        groups.reduce(0) { $0 + groupHeader + CGFloat($1.sources.count) * sourceRow }
    }

    static func size(groups: [UsageSourceGroup]) -> CGSize {
        let list = groups.isEmpty ? sourceRow : min(listHeight(groups), maxList)
        return CGSize(width: width, height: max(behaviourHeight, sourcesHeader + list + 8))
    }
}

/// The sources of one profile of one account, under the account's name as
/// its Usage card shows it, plus the profile's when the account is signed in
/// from more than one (`~/.claude` and Claude Desktop are its default,
/// `~/.claude-work` is "work"). Sources no shown account reads from (nothing
/// read yet, or only hidden profiles) come last, together.
struct UsageSourceGroup: Equatable, Identifiable {
    let id: String
    let provider: Provider?
    let title: String
    let subtitle: String?
    let sources: [FoundSource]

    static func groups(found: [FoundSource], accounts: [Account], names: AccountNames) -> [UsageSourceGroup] {
        var taken = Set<Int>()
        var groups: [UsageSourceGroup] = []
        for account in accounts {
            let ids = Set(account.instances.map(\.id))
            let members = found.indices.filter { !taken.contains($0) && ids.contains(found[$0].id) }
            guard !members.isEmpty else { continue }
            taken.formUnion(members)
            // Default profile first, then named ones in the order found.
            var profiles: [String?] = []
            var byProfile: [String: [FoundSource]] = [:]
            for index in members {
                let profile = AccountNames.profileSuffix(of: found[index].id, provider: account.provider)
                let key = profile?.lowercased() ?? ""
                if byProfile[key] == nil {
                    profiles.append(profile)
                }
                byProfile[key, default: []].append(found[index])
            }
            profiles = profiles.filter { $0 == nil } + profiles.filter { $0 != nil }
            let title = names.title(account)
            for profile in profiles {
                let key = profile?.lowercased() ?? ""
                let named = profiles.count > 1 ? profile.map { "\(title) · \($0)" } : nil
                groups.append(UsageSourceGroup(
                    id: "\(account.key)|\(key)",
                    provider: account.provider,
                    title: named ?? title,
                    subtitle: names.subtitle(account),
                    sources: byProfile[key] ?? []
                ))
            }
        }
        let rest = found.indices.filter { !taken.contains($0) }.map { found[$0] }
        if !rest.isEmpty {
            groups.append(UsageSourceGroup(
                id: "",
                provider: nil,
                title: String(localized: "No Account Read Yet"),
                subtitle: nil,
                sources: rest
            ))
        }
        return groups
    }
}

extension UsageModel {
    var sourceGroups: [UsageSourceGroup] {
        UsageSourceGroup.groups(found: state?.found ?? [], accounts: accounts, names: names)
    }
}

/// Settings in the notch: what the Windows Settings page has, and every
/// source on this Mac with a dot for whether it is active. Shelf, shake and
/// File Tray settings stay in the Settings window, behind More Settings.
struct NotchSettingsTab: View {
    let usage: UsageModel

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            NotchBehaviourColumn(usage: usage)
                .frame(maxWidth: .infinity, alignment: .top)
            NotchSourcesCard(usage: usage)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct NotchBehaviourColumn: View {
    let usage: UsageModel
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var launchError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                NotchToggleRow(
                    title: "Notifications",
                    detail: "At 80% and 95% used, and when a limit resets",
                    isOn: settingBinding(\.notifications, fallback: false)
                )
                Divider().overlay(.white.opacity(0.06)).padding(.horizontal, 12)
                NotchToggleRow(
                    title: "Launch at Login",
                    detail: launchError ?? String(localized: "Open UsageTray when you log in"),
                    isOn: launchBinding
                )
            }
            .background(NotchSettingsCard())

            if let settings = usage.state?.settings {
                LabeledRow("Refresh Every") {
                    Picker("Refresh Every", selection: settingBinding(\.refreshIntervalSecs, fallback: settings.refreshIntervalSecs)) {
                        ForEach(UsageModel.refreshChoices, id: \.self) { seconds in
                            Text(verbatim: UsageSettingsText.interval(seconds)).tag(seconds)
                        }
                    }
                }
                LabeledRow("Show Costs In") {
                    Picker("Show Costs In", selection: settingBinding(\.costMode, fallback: settings.costMode)) {
                        ForEach(CostMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                }
            }

            HStack {
                Text("Opening shows saved usage. Refresh manually anytime.")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("More Settings…") { AppDelegate.shared?.openSettings() }
                    .controlSize(.small)
            }
        }
    }

    private func settingBinding<Value>(_ field: WritableKeyPath<CoreSettings, Value>, fallback: Value) -> Binding<Value> {
        Binding(
            get: { usage.state?.settings[keyPath: field] ?? fallback },
            set: { value in usage.updateSettings { $0[keyPath: field] = value } }
        )
    }

    private var launchBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { newValue in
                do {
                    try LaunchAtLogin.setEnabled(newValue)
                    launchAtLogin = newValue
                    launchError = nil
                } catch {
                    launchError = String(localized: "Couldn't update: \(error.localizedDescription)")
                }
            }
        )
    }
}

private struct LabeledRow<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.85))
            Spacer(minLength: 8)
            content
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(NotchSettingsCard())
    }
}

private struct NotchToggleRow: View {
    let title: LocalizedStringKey
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white)
                Text(verbatim: detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
    }
}

/// "Sources on this Mac": a row per source, a green dot when it is active,
/// a grey one when not, its problem in orange, hidden profiles dimmed. Start
/// shows only on a stopped source whose account has nothing else running.
private struct NotchSourcesCard: View {
    let usage: UsageModel

    var body: some View {
        let groups = usage.sourceGroups
        let listHeight = NotchSettingsLayout.listHeight(groups)
        VStack(alignment: .leading, spacing: 0) {
            Text("Sources on This Mac")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(height: NotchSettingsLayout.sourcesHeader - 6, alignment: .center)
                .padding(.horizontal, 12)
            if groups.isEmpty {
                Text("No signed-in apps or CLIs found yet.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.horizontal, 12)
                    .frame(height: NotchSettingsLayout.sourceRow)
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(groups) { group in
                            NotchSourceGroupHeader(group: group)
                            ForEach(Array(group.sources.enumerated()), id: \.offset) { _, source in
                                NotchSourceRow(usage: usage, source: source)
                            }
                        }
                    }
                }
                .scrollDisabled(listHeight <= NotchSettingsLayout.maxList)
                .scrollIndicators(.never)
                .frame(height: min(listHeight, NotchSettingsLayout.maxList))
            }
        }
        .padding(.bottom, 8)
        .background(NotchSettingsCard())
    }
}

private struct NotchSourceGroupHeader: View {
    let group: UsageSourceGroup

    var body: some View {
        HStack(spacing: 5) {
            Text(verbatim: group.title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
            if let subtitle = group.subtitle {
                Text(verbatim: subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, 12)
        .frame(height: NotchSettingsLayout.groupHeader, alignment: .bottomLeading)
    }
}

private struct NotchSourceRow: View {
    let usage: UsageModel
    let source: FoundSource

    var body: some View {
        HStack(spacing: 8) {
            ProviderLogo(provider: source.provider, size: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: source.title)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(source.hidden ? 0.4 : 1))
                Text(verbatim: source.problem ?? source.path)
                    .font(.system(size: 10))
                    .foregroundStyle(source.problem == nil ? Color.white.opacity(0.4) : Color(nsColor: .systemOrange))
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer(minLength: 6)
            if source.canStart {
                UsageSourceStartButton(usage: usage, source: source)
            }
            UsageSourceDot(running: source.running)
        }
        .padding(.horizontal, 12)
        .frame(height: NotchSettingsLayout.sourceRow)
        .help(Text(verbatim: source.problem ?? source.path))
    }
}

private struct NotchSettingsCard: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(.white.opacity(0.07))
    }
}

// MARK: - Shared with the Settings window

extension FoundSource {
    /// "Claude CLI", with "· hidden" when every account read from it is.
    var title: String {
        let name = "\(provider.displayName) \(label)"
        return hidden ? String(localized: "\(name) · hidden") : name
    }
}

/// Green while the source is active, grey while not.
struct UsageSourceDot: View {
    let running: Bool

    var body: some View {
        Circle()
            .fill(running ? Color(nsColor: .systemGreen) : Color.gray.opacity(0.5))
            .frame(width: 7, height: 7)
            .accessibilityLabel(Text(running ? "Active" : "Not active"))
    }
}

/// The green pill that opens a stopped source's app or distro.
struct UsageSourceStartButton: View {
    let usage: UsageModel
    let source: FoundSource

    var body: some View {
        let busy = usage.starting.contains(source.id)
        Button {
            usage.startSource(source)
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
        .help(Text("Start \(source.label)"))
    }
}
