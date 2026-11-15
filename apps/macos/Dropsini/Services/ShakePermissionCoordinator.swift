import AppKit

/// Owns the whole "does the shake gesture have what it needs" question:
/// checking both permissions, asking for them at most once, remembering a
/// "Later", noticing a revocation, and polling quietly until the answer
/// changes.
///
/// Extracted from `AppDelegate`, which had grown past the file-length limit
/// as new triggers were added — and this was the largest block in it that
/// nothing else touches. `AppDelegate` now just says what to do when the
/// answer changes.
final class ShakePermissionCoordinator {
    /// Called whenever the gesture becomes usable, or stops being usable.
    var onReadinessChanged: ((Bool) -> Void)?

    /// Permissions already alerted about since launch — one alert each, at
    /// most, per run. The alert deliberately doesn't repeat: this used to
    /// re-run from `applicationDidBecomeActive`, so choosing "Later" meant
    /// the same alert on every activation, forever.
    private var prompted: Set<ShakePermission> = []
    /// What was granted last time we looked, so a permission going away can
    /// be told apart from one that was never given.
    private var granted: Set<ShakePermission> = []
    private var pollTimer: Timer?
    private var wasReady = false

    /// Checks now, prompts for the first missing one, and starts watching.
    ///
    /// `prompting: false` on the first launch, when the welcome page shows
    /// both permissions together; an alert for each on top of it would be
    /// the same question asked twice.
    func start(prompting: Bool = true) {
        guard !refresh() else { return }
        if prompting {
            promptForFirstMissing()
        }
        startPolling()
    }

    /// Re-reads both permissions and reports whether the gesture is good to
    /// go. Never prompts — safe to call from anywhere, including
    /// `applicationDidBecomeActive`.
    @discardableResult
    func refresh() -> Bool {
        // Seeing a permission granted clears any "Later" given for it, so
        // revoking it later still earns one fresh prompt.
        for permission in ShakePermission.allCases where permission.isTrusted {
            AppPreferences.setPermissionPromptDeclined(false, for: permission)
        }

        let revoked = ShakePermission.allCases.filter { granted.contains($0) && !$0.isTrusted }
        granted = Set(ShakePermission.allCases.filter(\.isTrusted))
        if !revoked.isEmpty {
            handleRevoked(revoked)
        }

        let missing = ShakePermission.missing
        let ready = missing.isEmpty
        if !ready {
            Log.app.warning("⚠️ Shake gesture disabled — missing: \(missing.map(\.displayName).joined(separator: ", "), privacy: .public)")
        }

        if ready != wasReady {
            wasReady = ready
            onReadinessChanged?(ready)
        }
        if ready {
            pollTimer?.invalidate()
            pollTimer = nil
        }
        return ready
    }

    /// A permission that was granted and now isn't earns one fresh prompt,
    /// even if it was already prompted for this launch.
    ///
    /// Without this the app goes completely silent after a `tccutil reset` or
    /// a revocation in System Settings. "At most once per launch" and a
    /// persisted "Later" between them mean no alert, no explanation, and a
    /// gesture that just stops — and the poll that would have noticed the
    /// grant coming back has already stopped itself, because at the time
    /// everything was fine.
    private func handleRevoked(_ permissions: [ShakePermission]) {
        for permission in permissions {
            Log.app.warning("\(permission.displayName, privacy: .public) was revoked — asking again.")
            prompted.remove(permission)
            AppPreferences.setPermissionPromptDeclined(false, for: permission)
        }
        startPolling()
        promptForFirstMissing()
    }

    private func promptForFirstMissing() {
        guard let permission = ShakePermission.missing.first else { return }
        guard !prompted.contains(permission) else { return }
        guard !AppPreferences.isPermissionPromptDeclined(permission) else {
            Log.app.info("Skipping \(permission.displayName, privacy: .public) prompt — previously dismissed.")
            return
        }
        prompted.insert(permission)
        showOnboarding(for: permission)
    }

    /// Watches for the permission being granted in System Settings, without
    /// requiring the user to switch back to this app and without any further
    /// UI. Stops itself the moment the gesture is live.
    private func startPolling() {
        guard pollTimer == nil else { return }

        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard refresh() else {
                // Still missing something — if the first of the two has just
                // been granted, ask about the second one now.
                promptForFirstMissing()
                return
            }
        }
        // .common so it keeps ticking while a menu is open or a drag is in
        // progress, the same reason the event tap's run loop source is.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func showOnboarding(for permission: ShakePermission) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = permission.onboardingTitle
        alert.informativeText = permission.onboardingMessage
        alert.addButton(withTitle: String(localized: "Open System Settings"))
        alert.addButton(withTitle: String(localized: "Later"))

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            AppPreferences.setPermissionPromptDeclined(true, for: permission)
            Log.app.info("\(permission.displayName, privacy: .public) prompt dismissed — Settings → Permissions can still grant it.")
            return
        }

        // requestPrompt() first: it's what registers the app in the TCC list,
        // so System Settings has a row to switch on. Opening System Settings
        // as well is a fallback for when that prompt doesn't appear — deferred
        // so the two don't stack in the common case.
        permission.requestPrompt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard !permission.isTrusted else { return }
            permission.openSystemSettings()
        }
    }

    /// Isolated: a timer has to be invalidated on the run loop it was
    /// scheduled on, which is the main one.
    isolated deinit {
        pollTimer?.invalidate()
    }
}
