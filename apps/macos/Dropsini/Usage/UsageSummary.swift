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

/// The closed notch's reason to speak up about usage (`docs/merge-plan.md`,
/// Behaviour): a limit at or below 20% left, or used up.
nonisolated struct UsageWarning: Equatable, Sendable {
    let provider: Provider
    let account: String
    let window: String
    let percentLeft: Double

    /// At or below this much left, the closed notch shows the limit.
    static let threshold: Double = 20

    /// Shown as 0%: used up, as far as anyone looking at it can tell.
    var isExhausted: Bool {
        percentLeft < 0.5
    }

    init?(lowest: Lowest?) {
        guard let lowest, lowest.percentLeft <= Self.threshold else { return nil }
        provider = lowest.provider
        account = lowest.account
        window = lowest.window
        percentLeft = max(0, lowest.percentLeft)
    }
}

/// One tall card on the Home tab: an account's tightest limit.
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
    static func lowest(in accounts: [Account], limit: Int = 3) -> [UsageGauge] {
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
