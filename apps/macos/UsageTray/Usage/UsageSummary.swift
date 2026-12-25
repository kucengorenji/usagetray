import Foundation
@preconcurrency import UsageTrayCore

/// How much of a limit is left, as the colour it is drawn in. The same bands
/// as the Rust apps (`tone_for_left`), so a number reads the same everywhere.
nonisolated enum UsageLevel: Equatable, Sendable {
    /// 50% or more left.
    case plenty
    /// 20% to 50% left.
    case low
    /// Under 20% left.
    case critical

    init(left: Double) {
        if left >= 50 {
            self = .plenty
        } else if left >= 20 {
            self = .low
        } else {
            self = .critical
        }
    }
}

/// How short of a weekly limit an account is, once it is worth a warning.
nonisolated enum UsageAlertLevel: Equatable, Sendable {
    /// 5% or less left.
    case low
    /// Shown as 0%: used up, as far as anyone looking at it can tell.
    case exhausted

    /// At or below this much of a weekly limit left, the notch warns.
    static let threshold: Double = 5

    init?(left: Double) {
        if left < 0.5 {
            self = .exhausted
        } else if left <= Self.threshold {
            self = .low
        } else {
            return nil
        }
    }

    /// The account's tightest weekly limit and how short of it it is, when
    /// that is worth a warning. Shorter limits come back on their own within
    /// hours and never warn.
    static func of(_ account: Account) -> (level: UsageAlertLevel, window: LimitWindow)? {
        let weekly = account.windows.filter { $0.kind == .weekly || $0.kind == .weeklyScoped }
        guard let tightest = weekly.min(by: { $0.leftPercent < $1.leftPercent }),
              let level = UsageAlertLevel(left: tightest.leftPercent)
        else { return nil }
        return (level, tightest)
    }
}

/// One account whose weekly limit is nearly gone or used up.
nonisolated struct UsageAlert: Equatable, Sendable, Identifiable {
    let id: String
    let provider: Provider
    /// What the account is called where room is short (`AccountNames`).
    let account: String
    let window: String
    let percentLeft: Double

    init(id: String, provider: Provider, account: String, window: String, percentLeft: Double) {
        self.id = id
        self.provider = provider
        self.account = account
        self.window = window
        self.percentLeft = max(0, percentLeft)
    }

    var level: UsageAlertLevel {
        UsageAlertLevel(left: percentLeft) ?? .low
    }

    var isExhausted: Bool {
        level == .exhausted
    }
}

/// The closed notch's reason to speak up about usage: every account whose
/// weekly limit is nearly gone (5% or less left) or used up, tightest first.
nonisolated struct UsageWarning: Equatable, Sendable {
    /// Never empty.
    let alerts: [UsageAlert]

    init?(alerts: [UsageAlert]) {
        guard !alerts.isEmpty else { return nil }
        self.alerts = alerts.sorted { $0.percentLeft < $1.percentLeft }
    }

    init?(accounts: [Account], names: AccountNames? = nil) {
        let names = names ?? AccountNames(accounts)
        self.init(alerts: accounts.compactMap { account in
            UsageAlertLevel.of(account).map { _, window in
                UsageAlert(
                    id: account.key,
                    provider: account.provider,
                    account: names.short(account),
                    window: window.label,
                    percentLeft: window.leftPercent
                )
            }
        })
    }

    /// Each alert as account, limit and how bad: a warning the user has
    /// seen comes back only when one of these is new.
    var keys: Set<String> {
        Set(alerts.map { "\($0.id)|\($0.window)|\($0.isExhausted ? "out" : "low")" })
    }

    /// Whether every alert in it is one of `seen`.
    func isCovered(by seen: Set<String>) -> Bool {
        keys.isSubset(of: seen)
    }

    /// The account the closed notch shows.
    var tightest: UsageAlert {
        alerts[0]
    }

    var provider: Provider {
        tightest.provider
    }

    var account: String {
        tightest.account
    }

    var window: String {
        tightest.window
    }

    var percentLeft: Double {
        tightest.percentLeft
    }

    var isExhausted: Bool {
        tightest.isExhausted
    }

    /// How many accounts are at or under the threshold.
    var count: Int {
        alerts.count
    }
}

/// One account on the Home tab: two rings, its 5-hour limit inside and its
/// weekly limit around it. Antigravity uses the shared Gemini pool for both
/// rings and shows warnings for other model pools separately.
nonisolated struct UsageGauge: Equatable, Sendable, Identifiable {
    /// One ring: what is left of a limit.
    struct Ring: Equatable, Sendable {
        /// e.g. "5-hour" or "Weekly".
        let window: String
        let percentLeft: Double

        init(_ limit: LimitWindow) {
            window = limit.label
            percentLeft = max(0, min(100, limit.leftPercent))
        }
    }

    let id: String
    let provider: Provider
    /// What the account is called under its ring (`AccountNames.short`).
    let title: String
    let inner: Ring?
    /// The tightest weekly limit, unless it is already the inner ring.
    let outer: Ring?
    /// Set while a displayed limit is nearly or fully used up.
    let alert: UsageAlertLevel?
    let otherModelLimit: Ring?
    /// When the numbers were read, once they are hours old: they may no
    /// longer hold, so the ring is drawn grey with its age.
    let staleSince: Date?

    /// Tightest of the displayed limits: what is actually left to use right now
    /// (what is left of five hours cannot outlast what remains of the week).
    var percentLeft: Double? {
        switch (inner, outer) {
        case let (inner?, outer?): min(inner.percentLeft, outer.percentLeft)
        case let (inner?, nil): inner.percentLeft
        case let (nil, outer?): outer.percentLeft
        case (nil, nil): nil
        }
    }

    /// Colour for the number under the rings, matching `percentLeft`.
    var level: UsageLevel? {
        percentLeft.map(UsageLevel.init(left:))
    }

    /// The inner (5-hour) ring's colour: its own level, except red whenever
    /// the weekly limit is red. What is left of five hours can't be used past
    /// what is left of the week.
    var innerLevel: UsageLevel? {
        guard let inner else { return nil }
        if let outer, UsageLevel(left: outer.percentLeft) == .critical {
            return .critical
        }
        return UsageLevel(left: inner.percentLeft)
    }

    /// How old a stale reading is, short enough to sit beside the number:
    /// "7h", "2d".
    func staleAge(now: Date) -> String? {
        guard let staleSince else { return nil }
        let hours = max(0, Int(now.timeIntervalSince(staleSince) / 3600))
        return hours < 24 ? "\(hours)h" : "\(hours / 24)d"
    }

    /// Every account with a limit, in `AccountOrder`.
    static func gauges(in accounts: [Account], names: AccountNames? = nil, limit: Int = 12) -> [UsageGauge] {
        let names = names ?? AccountNames(accounts)
        let gauges = AccountOrder.sorted(accounts, names: names).compactMap { account -> UsageGauge? in
            guard !account.windows.isEmpty else { return nil }
            func tightest(_ windows: [LimitWindow]) -> LimitWindow? {
                windows.min { $0.leftPercent < $1.leftPercent }
            }
            let ringWindows: [LimitWindow]
            var otherModelLimit: Ring?
            if account.provider == .antigravity {
                ringWindows = account.windows.filter(isAntigravityGeminiLimit)
                if let other = tightest(account.windows.filter { !isAntigravityGeminiLimit($0) }),
                   UsageAlertLevel(left: other.leftPercent) != nil {
                    otherModelLimit = Ring(other)
                }
            } else {
                ringWindows = account.windows
            }
            let shown = tightest(ringWindows.filter { $0.kind == .fiveHour }) ?? tightest(ringWindows)
            let weekly = tightest(ringWindows.filter { $0.kind == .weekly || $0.kind == .weeklyScoped })
            return UsageGauge(
                id: account.key,
                provider: account.provider,
                title: names.short(account),
                inner: shown.map(Ring.init),
                outer: weekly.flatMap { $0 == shown ? nil : Ring($0) },
                alert: shown.flatMap { UsageAlertLevel(left: min($0.leftPercent, weekly?.leftPercent ?? 100)) },
                otherModelLimit: otherModelLimit,
                staleSince: account.freshness == .stale ? account.observedAt : nil
            )
        }
        return Array(gauges.prefix(limit))
    }

    private static func isAntigravityGeminiLimit(_ window: LimitWindow) -> Bool {
        let label = window.label.lowercased()
        return label.hasPrefix("gemini models ")
            || (window.kind == .weekly && label == "weekly")
            || (window.kind == .fiveHour && label == "5-hour")
    }
}

nonisolated extension Provider {
    /// Where a provider's accounts go among the others, everywhere they are
    /// listed.
    var sortOrder: Int {
        switch self {
        case .codex: 0
        case .claude: 1
        case .grok: 2
        case .antigravity: 3
        case .cursor: 4
        }
    }

    /// Core's id, the start of every account and instance key.
    var coreID: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .antigravity: "antigravity"
        case .grok: "grok"
        case .cursor: "cursor"
        }
    }
}

/// The one order accounts are shown in: by provider, then by name, so a
/// ring or a card stays where it was when the numbers change.
nonisolated enum AccountOrder {
    static func sorted(_ accounts: [Account], names: AccountNames) -> [Account] {
        accounts.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element, rhs.element)
            if a.provider.sortOrder != b.provider.sortOrder {
                return a.provider.sortOrder < b.provider.sortOrder
            }
            let order = names.short(a).localizedStandardCompare(names.short(b))
            return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
        }
        .map(\.element)
    }
}

/// What each account is called. An account is its email, or its profile's
/// title; two accounts of one provider that share an email — two Codex
/// workspaces signed in with one address — are told apart by the profile
/// each is signed in from (`~/.codex-work` is "work",
/// plain `~/.codex` is "codex").
nonisolated struct AccountNames: Equatable, Sendable {
    /// Account key → profile name, only for accounts that need one.
    private let profiles: [String: String]

    init(_ accounts: [Account]) {
        var profiles: [String: String] = [:]
        let clashes = Dictionary(grouping: accounts) { "\($0.provider.coreID)|\($0.title.lowercased())" }.values.filter { $0.count > 1 }
        for group in clashes {
            let candidates = group.map { account in
                Self.orderedInstances(account).compactMap { Self.profile(of: $0, provider: account.provider) }
            }
            for (index, account) in group.enumerated() {
                let others = Set(candidates.enumerated().filter { $0.offset != index }.flatMap(\.element).map { $0.lowercased() })
                profiles[account.key] = candidates[index].first { !others.contains($0.lowercased()) }
                    ?? Self.fallback(for: account)
            }
        }
        self.profiles = profiles
    }

    /// The profile name, when this account shares its title with another.
    func profile(_ account: Account) -> String? {
        profiles[account.key]
    }

    /// A card's title.
    func title(_ account: Account) -> String {
        profile(account) ?? account.title
    }

    /// A card's subtitle: the email a profile name stands in for, and the
    /// plan, without parts that only repeat the title ("a@b.c's
    /// Organization") or core's workspace id.
    func subtitle(_ account: Account) -> String? {
        var parts = profile(account) != nil ? [account.title] : []
        let who = Self.localPart(account.title)
        for part in account.subtitle?.components(separatedBy: " · ") ?? [] {
            let repeatsTitle = part.contains(account.title) || part.hasPrefix("\(who)'")
            if !repeatsTitle, !part.hasPrefix("workspace ") {
                parts.append(part)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Where room is short, under a ring: the profile name, or an email's
    /// name part ("me@…" is the account, the domain isn't).
    func short(_ account: Account) -> String {
        profile(account) ?? Self.localPart(account.title)
    }

    private static func localPart(_ title: String) -> String {
        title.split(separator: "@").first.map(String.init) ?? title
    }

    /// Command-line profiles first: they are what a user names.
    private static func orderedInstances(_ account: Account) -> [Instance] {
        account.instances.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element.kind == .cli ? 0 : 1, rhs.element.kind == .cli ? 0 : 1)
            return a == b ? lhs.offset < rhs.offset : a < b
        }
        .map(\.element)
    }

    /// `codex-cli:/Users/me/.codex-work` → "work"; `…/.codex` → "codex";
    /// `claude-desktop:/…/Claude-Blue` → "Blue". Nil for an instance without
    /// a folder of its own.
    static func profile(of instance: Instance, provider: Provider) -> String? {
        guard let name = folderName(of: instance.id) else { return nil }
        return profileSuffix(of: instance.id, provider: provider) ?? name
    }

    /// Only a named profile's part: "work" for `…/.claude-work`, "Blue" for
    /// `…/Claude-Blue`; nil for the provider's default folder.
    static func profileSuffix(of instanceID: String, provider: Provider) -> String? {
        guard let name = folderName(of: instanceID) else { return nil }
        for prefix in [provider.coreID, provider == .antigravity ? "agy" : provider.coreID] {
            guard name.lowercased().hasPrefix(prefix), name.count > prefix.count else { continue }
            let rest = name.dropFirst(prefix.count)
            guard let separator = rest.first, "-_. ".contains(separator) else { continue }
            let suffix = rest.trimmingCharacters(in: CharacterSet(charactersIn: "-_. "))
            if !suffix.isEmpty { return suffix }
        }
        return nil
    }

    private static func folderName(of instanceID: String) -> String? {
        guard let slash = instanceID.firstIndex(of: "/") else { return nil }
        let folder = String(instanceID[slash...]).split(separator: "/").last.map(String.init) ?? ""
        let name = folder.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return name.isEmpty ? nil : name
    }

    /// No profile tells them apart: the workspace core names, or the key.
    private static func fallback(for account: Account) -> String {
        if let workspace = account.subtitle?.components(separatedBy: " · ").first(where: { $0.hasPrefix("workspace ") }) {
            return workspace
        }
        return String(account.key.split(separator: ":").last?.prefix(8) ?? Substring(account.key))
    }
}

/// What the closed notch widens to show, when anything.
nonisolated enum NotchActivity: Equatable, Sendable {
    case usage(UsageWarning)
    case media
    case tray

    /// A used-up limit beats everything; playing media beats a limit that
    /// is only low; the Tray count shows when nothing else does.
    static func choose(warning: UsageWarning?, isMediaLive: Bool, trayCount: Int) -> NotchActivity? {
        if let warning, warning.isExhausted {
            return .usage(warning)
        }
        if isMediaLive {
            return .media
        }
        if let warning {
            return .usage(warning)
        }
        return trayCount > 0 ? .tray : nil
    }
}

nonisolated extension CoreState {
    /// The same state apart from when it was generated. Core republishes
    /// every few seconds to keep relative times current; one that changes
    /// nothing else is not worth redrawing for.
    func isSameContent(as other: CoreState) -> Bool {
        var mine = self
        mine.generatedAt = other.generatedAt
        return mine == other
    }
}
