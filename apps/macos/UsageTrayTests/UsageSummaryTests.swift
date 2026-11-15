@testable import UsageTray
@preconcurrency import UsageTrayCore
import XCTest

/// The rules about what usage the notch shows, without core or a window.
@MainActor
final class UsageSummaryTests: XCTestCase {
    // MARK: - Levels

    func testLevelsMatchTheRustApps() {
        XCTAssertEqual(UsageLevel(left: 100), .plenty)
        XCTAssertEqual(UsageLevel(left: 50), .plenty)
        XCTAssertEqual(UsageLevel(left: 49.9), .low)
        XCTAssertEqual(UsageLevel(left: 20), .low)
        XCTAssertEqual(UsageLevel(left: 19.9), .critical)
        XCTAssertEqual(UsageLevel(left: 0), .critical)
    }

    // MARK: - Warning

    func testNoWarningAboveFivePercentOfAWeeklyLimit() {
        XCTAssertNil(UsageWarning(accounts: [account("a", windows: [window("Weekly", kind: .weekly, left: 5.1)])]))
        XCTAssertNil(UsageWarning(accounts: []))
    }

    func testShortLimitsNeverWarn() {
        XCTAssertNil(UsageWarning(accounts: [account("a", windows: [window("5h", left: 0)])]))
    }

    func testWeeklyLimitAtFivePercentAndBelowWarns() throws {
        let warning = try XCTUnwrap(UsageWarning(accounts: [account("a", windows: [window("Weekly", kind: .weekly, left: 5)])]))
        XCTAssertFalse(warning.isExhausted)
        XCTAssertEqual(warning.provider, .codex)
        XCTAssertEqual(warning.count, 1)
    }

    func testTheTightestWeeklyLimitSpeaksAndTheOthersAreCounted() throws {
        let accounts = [
            account("a", windows: [window("Weekly", kind: .weekly, left: 4)]),
            account("b", windows: [window("5h", left: 90), window("Weekly · Opus", kind: .weeklyScoped, left: 1)]),
            account("c", windows: [window("Weekly", kind: .weekly, left: 60)])
        ]
        let warning = try XCTUnwrap(UsageWarning(accounts: accounts))
        XCTAssertEqual(warning.account, "B")
        XCTAssertEqual(warning.window, "Weekly · Opus")
        XCTAssertEqual(warning.count, 2)
    }

    func testExhaustedIsWhatRoundsToZero() {
        XCTAssertTrue(warning(0).isExhausted)
        XCTAssertTrue(warning(0.4).isExhausted)
        XCTAssertFalse(warning(0.6).isExhausted)
        XCTAssertEqual(warning(-3).percentLeft, 0)
    }

    // MARK: - Closed notch

    func testUsedUpLimitBeatsMedia() {
        let used = warning(0)
        XCTAssertEqual(NotchActivity.choose(warning: used, isMediaLive: true, trayCount: 3), .usage(used))
    }

    func testMediaBeatsALowLimit() {
        let low = warning(3)
        XCTAssertEqual(NotchActivity.choose(warning: low, isMediaLive: true, trayCount: 3), .media)
        XCTAssertEqual(NotchActivity.choose(warning: low, isMediaLive: false, trayCount: 3), .usage(low))
    }

    func testTrayOnlyWhenNothingElse() {
        XCTAssertEqual(NotchActivity.choose(warning: nil, isMediaLive: false, trayCount: 2), .tray)
        XCTAssertNil(NotchActivity.choose(warning: nil, isMediaLive: false, trayCount: 0))
    }

    // MARK: - Gauges

    func testGaugesAreTheTightestLimitsLowestFirst() {
        let accounts = [
            account("a", windows: [window("5h", left: 80), window("Weekly", left: 40)]),
            account("b", windows: [window("5h", left: 10)]),
            account("c", windows: [window("Weekly", left: 95)]),
            account("d", windows: [window("5h", left: 60)]),
            account("e", windows: [])
        ]
        let gauges = UsageGauge.lowest(in: accounts, limit: 3)
        XCTAssertEqual(gauges.map(\.id), ["b", "a", "d"])
        XCTAssertEqual(gauges[1].window, "Weekly", "an account shows its tightest limit")
        XCTAssertEqual(gauges[1].percentLeft, 40)
    }

    func testGaugesClampOutOfRangeReadings() {
        let gauges = UsageGauge.lowest(in: [account("a", windows: [window("5h", left: -5)])])
        XCTAssertEqual(gauges.first?.percentLeft, 0)
    }

    // MARK: - Redraws

    func testAStateThatOnlyMovedItsClockIsTheSame() {
        let first = state(generatedAt: Date(timeIntervalSince1970: 1000))
        var later = state(generatedAt: Date(timeIntervalSince1970: 1015))
        XCTAssertTrue(later.isSameContent(as: first))
        later.status = "Refreshing"
        XCTAssertFalse(later.isSameContent(as: first))
    }

    // MARK: - Fixtures

    private func lowest(_ left: Double) -> Lowest {
        Lowest(percentLeft: left, account: "Personal", provider: .claude, window: "5h")
    }

    private func warning(_ left: Double) -> UsageWarning {
        UsageWarning(provider: .claude, account: "Personal", window: "Weekly", percentLeft: left)
    }

    private func window(_ label: String, kind: WindowKind = .fiveHour, left: Double) -> LimitWindow {
        LimitWindow(
            label: label,
            kind: kind,
            usedPercent: 100 - left,
            leftPercent: left,
            resetsAt: nil,
            resetSinceCheck: false,
            elapsedPercent: nil,
            pace: nil,
            history: []
        )
    }

    private func account(_ key: String, windows: [LimitWindow]) -> Account {
        Account(
            key: key,
            provider: .codex,
            title: key.uppercased(),
            subtitle: nil,
            freshness: .fresh,
            observedAt: Date(timeIntervalSince1970: 0),
            live: true,
            instances: [],
            windows: windows,
            extras: [],
            note: nil,
            hint: nil,
            syncing: false,
            leftPercent: windows.map(\.leftPercent).min()
        )
    }

    private func state(generatedAt: Date) -> CoreState {
        CoreState(
            generatedAt: generatedAt,
            lastRefresh: nil,
            lastScan: nil,
            refreshing: false,
            status: "Idle",
            syncDone: 0,
            syncTotal: 0,
            nextRefresh: nil,
            refreshEverySecs: 3600,
            demo: true,
            os: "macos",
            dataDir: "/tmp",
            version: "1",
            lowest: lowest(42),
            providers: [],
            accounts: [account("a", windows: [window("5h", left: 42)])],
            found: [],
            settings: CoreSettings(notifications: true, idrPerUsd: nil, costMode: .usd, refreshIntervalSecs: 3600)
        )
    }
}
