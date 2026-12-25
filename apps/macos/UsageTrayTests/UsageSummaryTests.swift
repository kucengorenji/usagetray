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

    func testEveryWarningAccountIsListedTightestFirst() throws {
        let accounts = [
            account("a", windows: [window("Weekly", kind: .weekly, left: 4)]),
            account("b", windows: [window("Weekly", kind: .weekly, left: 0)]),
            account("c", windows: [window("Weekly", kind: .weekly, left: 60)])
        ]
        let warning = try XCTUnwrap(UsageWarning(accounts: accounts))
        XCTAssertEqual(warning.alerts.map(\.id), ["b", "a"])
        XCTAssertEqual(warning.alerts.map(\.level), [.exhausted, .low])
    }

    // MARK: - Gauges

    func testAGaugeShowsTheTightestDisplayedLimit() {
        let weeklyTighter = UsageGauge.gauges(in: [
            account("a", windows: [window("5-hour", left: 80), window("Weekly", kind: .weekly, left: 40)])
        ])
        XCTAssertEqual(weeklyTighter.first?.inner?.window, "5-hour")
        XCTAssertEqual(weeklyTighter.first?.inner?.percentLeft, 80)
        XCTAssertEqual(weeklyTighter.first?.outer?.percentLeft, 40)
        XCTAssertEqual(weeklyTighter.first?.percentLeft, 40)
        XCTAssertEqual(weeklyTighter.first?.level, .low)

        let fiveHourTighter = UsageGauge.gauges(in: [
            account("b", windows: [window("5-hour", left: 60), window("Weekly", kind: .weekly, left: 90)])
        ])
        XCTAssertEqual(fiveHourTighter.first?.percentLeft, 60)
        XCTAssertEqual(fiveHourTighter.first?.level, .plenty)
    }

    func testWithoutAFiveHourLimitAGaugeShowsTheTightest() {
        let gauges = UsageGauge.gauges(in: [
            account("a", windows: [window("Weekly", kind: .weekly, left: 70), window("Monthly", kind: .monthly, left: 30)])
        ])
        XCTAssertEqual(gauges.first?.inner?.window, "Monthly")
    }

    func testAGaugeHasTheFiveHourLimitInsideAndTheWeeklyOutside() throws {
        let gauge = try XCTUnwrap(UsageGauge.gauges(in: [
            account("a", windows: [
                window("5-hour", left: 80),
                window("Weekly", kind: .weekly, left: 60),
                window("Weekly · Opus", kind: .weeklyScoped, left: 40)
            ])
        ]).first)
        XCTAssertEqual(gauge.inner?.window, "5-hour")
        XCTAssertEqual(gauge.outer?.window, "Weekly · Opus")
        XCTAssertEqual(gauge.outer?.percentLeft, 40)
    }

    func testAWeeklyOnlyAccountHasOneRing() throws {
        let gauge = try XCTUnwrap(UsageGauge.gauges(in: [account("a", windows: [window("Weekly", kind: .weekly, left: 50)])]).first)
        XCTAssertEqual(gauge.inner?.window, "Weekly")
        XCTAssertNil(gauge.outer)
    }

    func testASeenWarningStaysSeenUntilSomethingNewWarns() throws {
        let low = try XCTUnwrap(UsageWarning(accounts: [account("a", windows: [window("Weekly", kind: .weekly, left: 4)])]))
        let seen = low.keys
        XCTAssertTrue(low.isCovered(by: seen))
        let lower = try XCTUnwrap(UsageWarning(accounts: [account("a", windows: [window("Weekly", kind: .weekly, left: 2)])]))
        XCTAssertTrue(lower.isCovered(by: seen), "a little lower is the same warning")
        let out = try XCTUnwrap(UsageWarning(accounts: [account("a", windows: [window("Weekly", kind: .weekly, left: 0)])]))
        XCTAssertFalse(out.isCovered(by: seen), "used up is new")
        let another = try XCTUnwrap(UsageWarning(accounts: [
            account("a", windows: [window("Weekly", kind: .weekly, left: 4)]),
            account("b", windows: [window("Weekly", kind: .weekly, left: 3)])
        ]))
        XCTAssertFalse(another.isCovered(by: seen), "another account is new")
    }

    func testARedWeeklyLimitTurnsTheFiveHourRingRed() throws {
        let red = try XCTUnwrap(UsageGauge.gauges(in: [
            account("a", windows: [window("5-hour", left: 90), window("Weekly", kind: .weekly, left: 10)])
        ]).first)
        XCTAssertEqual(red.innerLevel, .critical)
        XCTAssertEqual(red.level, .critical)
        let yellow = try XCTUnwrap(UsageGauge.gauges(in: [
            account("a", windows: [window("5-hour", left: 90), window("Weekly", kind: .weekly, left: 30)])
        ]).first)
        XCTAssertEqual(yellow.innerLevel, .plenty, "only red carries over to the 5-hour ring")
        XCTAssertEqual(yellow.level, .low, "the number reflects the tighter weekly limit")
    }

    func testGaugesKeepTheirPlaceByProviderThenName() {
        let accounts = [
            account("z@x.com", provider: .grok, windows: [window("Weekly", kind: .weekly, left: 10)]),
            account("b@x.com", provider: .claude, windows: [window("5-hour", left: 90)]),
            account("a@x.com", provider: .claude, windows: [window("5-hour", left: 95)]),
            account("c@x.com", provider: .codex, windows: [window("5-hour", left: 99)]),
            account("e", windows: [])
        ]
        XCTAssertEqual(UsageGauge.gauges(in: accounts).map(\.id), ["c@x.com", "a@x.com", "b@x.com", "z@x.com"])
    }

    func testAGaugeCarriesItsWeeklyWarning() {
        let gauges = UsageGauge.gauges(in: [
            account("a", windows: [window("5-hour", left: 97), window("Weekly", kind: .weekly, left: 0)])
        ])
        XCTAssertEqual(gauges.first?.alert, .exhausted)
    }

    func testHomeWarnsForAShortWindowEvenWhenTheWeekHasRoom() {
        let gauges = UsageGauge.gauges(in: [
            account("empty", windows: [window("5-hour", left: 0), window("Weekly", kind: .weekly, left: 60)]),
            account("low", windows: [window("5-hour", left: 3), window("Weekly", kind: .weekly, left: 60)])
        ])
        XCTAssertEqual(gauges.first { $0.id == "empty" }?.alert, .exhausted)
        XCTAssertEqual(gauges.first { $0.id == "low" }?.alert, .low)
    }

    func testGaugesClampOutOfRangeReadings() {
        let gauges = UsageGauge.gauges(in: [account("a", windows: [window("5h", left: -5)])])
        XCTAssertEqual(gauges.first?.percentLeft, 0)
    }

    func testAntigravityRingsUseGeminiAndWarnForTheTightestOtherModel() throws {
        let gemini = [
            window("Gemini Models · 5-hour", left: 100),
            window("Gemini Models · Weekly", kind: .weekly, left: 83)
        ]
        let argon = window("Gemini 4 Argon Weekly Limit", kind: .weekly, left: 5)
        let partner = window("Claude and GPT models · 5-hour", kind: .other, left: 0)
        let gauge = try XCTUnwrap(UsageGauge.gauges(in: [
            account("agy", provider: .antigravity, windows: [argon, partner] + gemini)
        ]).first)
        XCTAssertEqual(gauge.inner?.percentLeft, 100)
        XCTAssertEqual(gauge.outer?.window, "Gemini Models · Weekly")
        XCTAssertEqual(gauge.outer?.percentLeft, 83)
        XCTAssertEqual(gauge.percentLeft, 83)
        XCTAssertEqual(gauge.level, .plenty)
        XCTAssertNil(gauge.alert)
        XCTAssertEqual(gauge.otherModelLimit, UsageGauge.Ring(partner))

        let low = try XCTUnwrap(UsageGauge.gauges(in: [
            account("agy", provider: .antigravity, windows: gemini + [argon])
        ]).first)
        XCTAssertEqual(low.otherModelLimit, UsageGauge.Ring(argon))

        var available = argon
        available.leftPercent = 5.1
        let healthy = UsageGauge.gauges(in: [
            account("agy", provider: .antigravity, windows: gemini + [available])
        ]).first
        XCTAssertNil(healthy?.otherModelLimit)
    }

    func testAntigravityWithOnlyOtherModelLimitsShowsNoRingValue() throws {
        let argon = window("Gemini 4 Argon Weekly Limit", kind: .weekly, left: 0)
        let gauge = try XCTUnwrap(UsageGauge.gauges(in: [
            account("agy", provider: .antigravity, windows: [argon])
        ]).first)
        XCTAssertNil(gauge.inner)
        XCTAssertNil(gauge.outer)
        XCTAssertNil(gauge.alert)
        XCTAssertEqual(gauge.otherModelLimit, UsageGauge.Ring(argon))
    }

    // MARK: - Names

    func testAnEmailIsShortenedToItsName() {
        let one = account("me@example.com", windows: [])
        XCTAssertEqual(AccountNames([one]).short(one), "me")
        XCTAssertEqual(AccountNames([one]).title(one), "me@example.com")
    }

    func testAccountsSharingAnEmailAreNamedAfterTheirProfiles() {
        let plain = account("k1", title: "me@example.com", subtitle: "Team · workspace k1", instances: [cli("codex-cli:/Users/me/.codex")])
        let work = account("k2", title: "me@example.com", subtitle: "Team · workspace k2", instances: [cli("codex-cli:/Users/me/.codex-work")])
        let names = AccountNames([plain, work])

        XCTAssertEqual(names.short(plain), "codex")
        XCTAssertEqual(names.short(work), "work")
        XCTAssertEqual(names.title(work), "work")
        XCTAssertEqual(names.subtitle(work), "me@example.com · Team")
    }

    func testAProfileBothShareDoesNotNameEither() {
        let shared = cli("codex-cli:/Users/me/.codex")
        let first = account("k1", title: "me@example.com", subtitle: "Team · workspace k1", instances: [shared])
        let second = account("k2", title: "me@example.com", subtitle: "Team · workspace k2", instances: [shared, cli("codex-cli:/Users/me/.codex-work")])
        let names = AccountNames([first, second])

        XCTAssertEqual(names.short(first), "workspace k1")
        XCTAssertEqual(names.short(second), "work")
    }

    func testDifferentProvidersMayShareAnEmail() {
        let codex = account("k1", title: "me@example.com", instances: [cli("codex-cli:/Users/me/.codex")])
        let claude = account("k2", provider: .claude, title: "me@example.com", instances: [cli("claude-cli:/Users/me/.claude")])
        let names = AccountNames([codex, claude])

        XCTAssertNil(names.profile(codex))
        XCTAssertNil(names.profile(claude))
    }

    func testASubtitleDropsWhatRepeatsTheTitle() {
        let one = account("me@example.com", subtitle: "Pro · me@example.com's Organization", windows: [])
        XCTAssertEqual(AccountNames([one]).subtitle(one), "Pro")
    }

    // MARK: - Redraws

    func testAStateThatOnlyMovedItsClockIsTheSame() {
        let first = state(generatedAt: Date(timeIntervalSince1970: 1000))
        var later = state(generatedAt: Date(timeIntervalSince1970: 1015))
        XCTAssertTrue(later.isSameContent(as: first))
        later.status = "Refreshing"
        XCTAssertFalse(later.isSameContent(as: first))
    }

    func testRuleStatesMapLinkedAndUnlinkedCorrectly() {
        XCTAssertTrue(RuleState.linked.isLinked)
        XCTAssertFalse(RuleState.missing.isLinked)
        XCTAssertFalse(RuleState.brokenLink.isLinked)
        XCTAssertFalse(RuleState.unlinked.isLinked)
    }

    // MARK: - Fixtures

    private func lowest(_ left: Double) -> Lowest {
        Lowest(percentLeft: left, account: "Personal", provider: .claude, window: "5h")
    }

    private func warning(_ left: Double) -> UsageWarning {
        UsageWarning(alerts: [UsageAlert(id: "p", provider: .claude, account: "Personal", window: "Weekly", percentLeft: left)])!
    }

    private func cli(_ id: String) -> Instance {
        Instance(id: id, label: "CLI", kind: .cli, known: true, running: true, problem: nil)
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

    func testStaleGaugeCarriesItsAge() throws {
        var old = account("a@b.c", windows: [
            LimitWindow(label: "5-hour", kind: .fiveHour, usedPercent: 0, leftPercent: 100, resetsAt: nil,
                        resetSinceCheck: false, elapsedPercent: nil, pace: nil, history: [])
        ])
        XCTAssertNil(try XCTUnwrap(UsageGauge.gauges(in: [old]).first).staleAge(now: old.observedAt))
        old.freshness = .stale
        let gauge = try XCTUnwrap(UsageGauge.gauges(in: [old]).first)
        XCTAssertEqual(gauge.staleAge(now: old.observedAt.addingTimeInterval(7.5 * 3600)), "7h")
        XCTAssertEqual(gauge.staleAge(now: old.observedAt.addingTimeInterval(26 * 3600)), "1d")
    }

    private func account(
        _ key: String,
        provider: Provider = .codex,
        title: String? = nil,
        subtitle: String? = nil,
        instances: [Instance] = [],
        windows: [LimitWindow] = []
    ) -> Account {
        Account(
            key: key,
            provider: provider,
            title: title ?? (key.contains("@") ? key : key.uppercased()),
            subtitle: subtitle,
            freshness: .fresh,
            observedAt: Date(timeIntervalSince1970: 0),
            live: true,
            instances: instances,
            windows: windows,
            extras: [],
            resets: [],
            note: nil,
            noSource: false,
            syncing: false,
            leftPercent: windows.map(\.leftPercent).min(),
            rules: []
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
            globalRules: GlobalRules(canonicalPath: nil, displayPath: nil, checks: [], allLinked: false, linkedCount: 0),
            settings: CoreSettings(notifications: true, idrPerUsd: nil, costMode: .usd, refreshIntervalSecs: 3600)
        )
    }
}
