import AppKit
import Observation
@preconcurrency import UsageTrayCore
import UserNotifications

/// Plan usage for every signed-in AI account, from `usagetray-core`.
///
/// Owns the core for the app's lifetime. Core does the probing, scheduling
/// and alert rules on its own threads; this holds the latest state for the
/// views, on the main actor. A state that differs from the last one only in
/// when it was generated is dropped, so nothing redraws while the notch is
/// closed and nothing changed.
@Observable
final class UsageModel {
    private(set) var state: CoreState?
    /// Cached derived projections updated once per received state, avoiding
    /// repeated sorting and string allocations during 120 fps notch animations.
    private(set) var accounts: [Account] = []
    private(set) var names = AccountNames([])
    private(set) var gauges: [UsageGauge] = []
    private(set) var warning: UsageWarning?
    /// Core couldn't open its data (a bad `profiles.json`, an unreadable
    /// database). Shown in the Usage tab instead of the accounts.
    private(set) var failure: String?
    /// Accounts the user pressed Start on, until the refresh after it lands.
    private(set) var starting: Set<String> = []
    /// The alerts that were up when the notch last opened
    /// (`UsageWarning.keys`): seen, so the closed notch stops showing them.
    /// One that goes away and comes back, or gets worse, is new again.
    private(set) var seenAlerts: Set<String> = []

    /// Called after every state that changed something, for the parts of the
    /// app outside SwiftUI (the menu bar title, the closed notch).
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private var core: UsageCore?
    @ObservationIgnored private let notifier = UsageNotifier()

    /// Opens core and starts its scheduler. Not in the test host, which is
    /// this app: it would probe the real CLIs mid-test.
    func start(demo: Bool = UsageModel.launchedInDemoMode) {
        guard core == nil, !NotchCoordinator.isUnderTest else { return }
        do {
            let observer = UsageObserver(model: self, notifier: notifier)
            let core = try UsageCore(config: CoreConfig(dataDir: nil, demo: demo), observer: observer)
            self.core = core
            core.startScheduler()
            Log.app.info("Usage core started\(demo ? " (demo)" : "", privacy: .public).")
        } catch {
            failure = error.localizedDescription
            Log.app.error("Usage core failed to start: \(error.localizedDescription, privacy: .public)")
            onChange?()
        }
    }

    /// `--demo` on the command line, as the Rust apps take it.
    static var launchedInDemoMode: Bool {
        CommandLine.arguments.contains("--demo")
    }

    fileprivate func receive(_ new: CoreState) {
        if let state, state.isSameContent(as: new) { return }
        let computedNames = AccountNames(new.accounts)
        let sortedAccounts = AccountOrder.sorted(new.accounts, names: computedNames)
        let computedGauges = UsageGauge.gauges(in: new.accounts, names: computedNames)
        let computedWarning = UsageWarning(accounts: new.accounts, names: computedNames)
        state = new
        names = computedNames
        accounts = sortedAccounts
        gauges = computedGauges
        warning = computedWarning
        failure = nil
        seenAlerts.formIntersection(computedWarning?.keys ?? [])
        onChange?()
    }

    // MARK: - Reading

    var globalRules: GlobalRules? {
        state?.globalRules
    }

    /// The warning, unless the notch has been opened since all of it came
    /// up: what the closed notch shows.
    var unseenWarning: UsageWarning? {
        guard let warning, !warning.isCovered(by: seenAlerts) else { return nil }
        return warning
    }

    /// The notch was opened: whatever is warning now has been seen.
    func markWarningSeen() {
        guard let warning, !warning.isCovered(by: seenAlerts) else { return }
        seenAlerts.formUnion(warning.keys)
    }

    var isRefreshing: Bool {
        state?.refreshing ?? false
    }

    // MARK: - Actions

    func refresh() {
        guard let core else { return }
        Task { await core.refresh() }
    }

    /// Refreshes global rule symlink checks and opens `path` (or the canonical
    /// `AGENTS.md`) in the user's default editor/viewer.
    func openRulesFile(_ path: String? = nil) {
        if let core {
            Task.detached(priority: .userInitiated) { core.refreshRules() }
        }
        let target = path
            ?? state?.globalRules.canonicalPath
            ?? state?.globalRules.checks.first(where: { $0.state != .missing })?.path
        guard let target else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: target))
    }

    func startInstance(_ instance: Instance) {
        guard let core, !starting.contains(instance.id) else { return }
        starting.insert(instance.id)
        Task {
            do {
                try await core.startInstance(id: instance.id)
            } catch {
                Log.app.error("Starting \(instance.label, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
            starting.remove(instance.id)
        }
    }

    var settings: CoreSettings? {
        core?.settings()
    }

    func setSettings(_ settings: CoreSettings) {
        core?.setSettings(settings: settings)
    }

    /// Changes one setting, keeping the others as core has them.
    func updateSettings(_ change: (inout CoreSettings) -> Void) {
        guard var settings = core?.settings() else { return }
        change(&settings)
        core?.setSettings(settings: settings)
    }

    /// Rupiah per US dollar in effect, for the placeholder of the manual rate.
    var idrRate: Double? {
        core?.idrRate()
    }

    /// The refresh intervals offered, in seconds.
    static let refreshChoices: [UInt64] = UsageTrayCore.refreshChoices()

    /// Token usage and cost; reads the database, so off the main thread.
    func usageReport(range: String, group: String, mode: CostMode) async -> UsageReport? {
        guard let core else { return nil }
        return await Task.detached { core.usageReport(range: range, group: group, mode: mode) }.value
    }
}

/// Core's callbacks, which arrive on core's own threads. Holds the model
/// weakly: the model owns the core, and the core owns this.
private final nonisolated class UsageObserver: CoreObserver, @unchecked Sendable {
    // Written once in init, then only read; `UsageModel` itself is only
    // touched on the main actor below.
    private weak var model: UsageModel?
    private let notifier: UsageNotifier

    init(model: UsageModel, notifier: UsageNotifier) {
        self.model = model
        self.notifier = notifier
    }

    func onState(state: CoreState) {
        Task { @MainActor [weak model] in model?.receive(state) }
    }

    func notify(title: String, body: String) {
        notifier.post(title: title, body: body)
    }
}

/// Limit alerts as UsageTray's own notifications, not `osascript`'s.
/// Permission is asked for the first time one is due, so a user who never
/// gets near a limit is never asked.
final nonisolated class UsageNotifier: Sendable {
    func post(title: String, body: String) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            guard granted else {
                if let error {
                    Log.app.error("Notifications not allowed: \(error.localizedDescription, privacy: .public)")
                }
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
