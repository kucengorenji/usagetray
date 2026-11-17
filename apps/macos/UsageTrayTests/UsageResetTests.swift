@testable import UsageTray
@preconcurrency import UsageTrayCore
import XCTest

@MainActor
final class UsageResetTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func grant(_ kind: String, _ count: UInt64, expiresIn hours: Double?, noExpiry: Bool = false) -> ResetGrant {
        ResetGrant(
            kind: kind,
            count: count,
            startsAt: nil,
            expiresAt: hours.map { now.addingTimeInterval($0 * 3600) },
            noExpiry: noExpiry,
            paused: false,
            usableNow: true
        )
    }

    func testGrantsGroupByKindSoonestFirst() {
        let groups = UsageResetGroup.groups([
            grant("Banked", 1, expiresIn: 72),
            grant("Full", 2, expiresIn: 24),
            grant("Banked", 1, expiresIn: 24),
            grant("Banked", 1, expiresIn: nil, noExpiry: true)
        ], now: now)
        XCTAssertEqual(groups.map(\.kind), ["Banked", "Full"], "in the order core lists them")
        XCTAssertEqual(groups[0].count, 3)
        XCTAssertEqual(groups[0].badgeText, "3")
        XCTAssertEqual(groups[0].grants.map(\.expiresAt), [now.addingTimeInterval(24 * 3600), now.addingTimeInterval(72 * 3600), nil])
        XCTAssertEqual(groups[1].badgeText, "Full 2")
    }

    func testSpentAndExpiredGrantsAreLeftOut() {
        let groups = UsageResetGroup.groups([
            grant("Banked", 0, expiresIn: 24),
            grant("Banked", 1, expiresIn: -1),
            grant("Full", 1, expiresIn: 0)
        ], now: now)
        XCTAssertTrue(groups.isEmpty)
    }
}
