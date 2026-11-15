import Foundation
import Testing
import UsageTrayCore

/// Collects what core reports, from whatever thread it reports on.
private final class Recorder: CoreObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var states: [CoreState] = []

    func onState(state: CoreState) {
        lock.withLock { states.append(state) }
    }

    func notify(title: String, body: String) {}

    var latest: CoreState? { lock.withLock { states.last } }

    /// Polls briefly: the first state arrives on a core thread.
    func waitForState(where match: (CoreState) -> Bool = { _ in true }) async -> CoreState? {
        for _ in 0..<100 {
            if let s = latest, match(s) { return s }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}

@Suite struct DemoTests {
    @Test func demoCoreReportsAccountsWithLimits() async throws {
        let recorder = Recorder()
        let core = try UsageCore(config: CoreConfig(dataDir: nil, demo: true), observer: recorder)
        let state = try #require(await recorder.waitForState())
        #expect(state.demo)
        #expect(!state.accounts.isEmpty)
        let window = try #require(state.accounts.flatMap(\.windows).first)
        #expect((0...100).contains(window.leftPercent))
        #expect(core.state().accounts.count == state.accounts.count)
    }

    @Test func settingsRoundTripAndArePublished() async throws {
        let recorder = Recorder()
        let core = try UsageCore(config: CoreConfig(dataDir: nil, demo: true), observer: recorder)
        var settings = core.settings()
        settings.notifications.toggle()
        settings.costMode = .tokens
        core.setSettings(settings: settings)
        #expect(core.settings() == settings)
        let published = await recorder.waitForState { $0.settings == settings }
        #expect(published != nil)
    }

    @Test func refreshReturnsAndUsageReportHasRows() async throws {
        let core = try UsageCore(config: CoreConfig(dataDir: nil, demo: true), observer: Recorder())
        await core.refresh()
        let report = core.usageReport(range: "7d", group: "provider", mode: .usd)
        #expect(report.demo)
        #expect(report.total.total > 0)
    }
}
