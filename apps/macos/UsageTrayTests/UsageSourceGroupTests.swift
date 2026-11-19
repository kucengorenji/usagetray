@testable import UsageTray
@preconcurrency import UsageTrayCore
import XCTest

@MainActor
final class UsageSourceGroupTests: XCTestCase {
    func testSourcesAreGroupedUnderTheAccountTheyRead() {
        let found = [
            source("claude-cli:/h/.claude"),
            source("claude-cli:/h/.claude-work"),
            source("claude-desktop:/d"),
            source("codex-cli:/h/.codex")
        ]
        let accounts = [
            account("claude:a", title: "Personal", instances: ["claude-cli:/h/.claude", "claude-desktop:/d"]),
            account("claude:b", title: "Work", instances: ["claude-cli:/h/.claude-work"])
        ]
        let groups = UsageSourceGroup.groups(found: found, accounts: accounts, names: AccountNames(accounts))

        XCTAssertEqual(groups.map(\.title), ["Personal", "Work", String(localized: "No Account Read Yet")])
        XCTAssertEqual(groups[0].sources.map(\.id), ["claude-cli:/h/.claude", "claude-desktop:/d"])
        XCTAssertEqual(groups[1].sources.map(\.id), ["claude-cli:/h/.claude-work"])
        XCTAssertEqual(groups[2].sources.map(\.id), ["codex-cli:/h/.codex"])
    }

    func testOneAccountSignedInFromSeveralProfilesIsSplitByProfile() {
        let found = [
            source("claude-cli:/h/.claude"),
            source("claude-cli:/h/.claude-work"),
            source("claude-desktop:/L/Claude"),
            source("claude-desktop:/L/Claude-Blue")
        ]
        let ids = found.map(\.id)
        let accounts = [account("claude:a", title: "me@x.test", instances: ids)]
        let groups = UsageSourceGroup.groups(found: found, accounts: accounts, names: AccountNames(accounts))

        XCTAssertEqual(groups.map(\.title), ["me@x.test", "me@x.test · work", "me@x.test · Blue"])
        XCTAssertEqual(groups[0].sources.map(\.id), ["claude-cli:/h/.claude", "claude-desktop:/L/Claude"])
    }

    func testASourceReadByTwoAccountsIsListedOnce() {
        let found = [source("claude-desktop:/d")]
        let accounts = [
            account("claude:a", title: "Personal", instances: ["claude-desktop:/d"]),
            account("claude:b", title: "Team", instances: ["claude-desktop:/d"])
        ]
        let groups = UsageSourceGroup.groups(found: found, accounts: accounts, names: AccountNames(accounts))

        XCTAssertEqual(groups.map(\.title), ["Personal"])
    }

    func testNoSourcesMeansNoGroups() {
        XCTAssertTrue(UsageSourceGroup.groups(found: [], accounts: [], names: AccountNames([])).isEmpty)
    }

    private func source(_ id: String) -> FoundSource {
        FoundSource(
            id: id, provider: .claude, label: "CLI", kind: .cli, path: "/h",
            running: true, canStart: false, hidden: false, problem: nil
        )
    }

    private func account(_ key: String, title: String, instances: [String]) -> Account {
        Account(
            key: key,
            provider: .claude,
            title: title,
            subtitle: nil,
            freshness: .fresh,
            observedAt: Date(timeIntervalSince1970: 0),
            live: true,
            instances: instances.map { Instance(id: $0, label: "CLI", kind: .cli, known: true, running: true, problem: nil) },
            windows: [],
            extras: [],
            resets: [],
            note: nil,
            noSource: false,
            syncing: false,
            leftPercent: nil,
            rules: []
        )
    }
}
