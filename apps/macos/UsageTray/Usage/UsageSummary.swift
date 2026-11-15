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

/// The closed notch's reason to speak up about usage: an account whose
/// weekly limit is nearly gone (5% or less left) or used up. Shorter limits
/// come back on their own within hours and stay out of the notch.
nonisolated struct UsageWarning: Equatable, Sendable {
    let provider: Provider
    let account: String
    let window: String
    let percentLeft: Double
    /// How many accounts are at or under the threshold, this one included.
    let count: Int

    /// At or below this much of a weekly limit left, the closed notch warns.
    static let threshold: Double = 5

    /// Shown as 0%: used up, as far as anyone looking at it can tell.
    var isExhausted: Bool {
        percentLeft < 0.5
    }

    init(provider: Provider, account: String, window: String, percentLeft: Double, count: Int = 1) {
        self.provider = provider
        self.account = account
        self.window = window
        self.percentLeft = max(0, percentLeft)
        self.count = count
    }

    /// The tightest weekly limit at or under the threshold, if any account
    /// has one.
    init?(accounts: [Account]) {
        let low = accounts.compactMap { account -> (Account, LimitWindow)? in
            let weekly = account.windows.filter { $0.kind == .weekly || $0.kind == .weeklyScoped }
            guard let tightest = weekly.min(by: { $0.leftPercent < $1.leftPercent }),
                  tightest.leftPercent <= Self.threshold
            else { return nil }
            return (account, tightest)
        }
        guard let (account, window) = low.min(by: { $0.1.leftPercent < $1.1.leftPercent }) else { return nil }
        self.init(
            provider: account.provider,
            account: account.title,
            window: window.label,
            percentLeft: window.leftPercent,
            count: low.count
        )
    }
}

/// One ring on the Home tab: an account's tightest limit.
nonisolated struct UsageGauge: Equatable, Sendable, Identifiable {
    let id: String
    let provider: Provider
    let title: String
    /// The limit this gauge shows, e.g. "5h" or "Weekly".
    let window: String
    let percentLeft: Double

    var level: UsageLevel {
        UsageLevel(left: percentLeft)
    }

    /// The accounts closest to running out, tightest first.
    static func lowest(in accounts: [Account], limit: Int = 8) -> [UsageGauge] {
        let gauges = accounts
            .compactMap { account -> UsageGauge? in
                guard let tightest = account.windows.min(by: { $0.leftPercent < $1.leftPercent }) else { return nil }
                return UsageGauge(
                    id: account.key,
                    provider: account.provider,
                    title: account.title,
                    window: tightest.label,
                    percentLeft: max(0, min(100, tightest.leftPercent))
                )
            }
            .sorted { $0.percentLeft < $1.percentLeft }
        return Array(gauges.prefix(limit))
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
