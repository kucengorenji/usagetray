import AppKit

/// The two TCC permissions the shake gesture needs, behind one interface.
///
/// The gesture is a `CGEventTap`, and a tap needs *both* Accessibility and
/// Input Monitoring: `CGEvent.tapCreate` succeeds with either one missing,
/// it just never receives real events — silently, with no error of any kind.
/// The two used to be handled by a pair of near-identical methods on
/// `AppDelegate`; collapsing them here is what lets the onboarding flow, the
/// "don't ask again" memory and the Settings pane all iterate over them
/// uniformly instead of special-casing each one three times over.
enum ShakePermission: String, CaseIterable, Identifiable {
    /// Ordered: Accessibility is prompted for first, so the two system
    /// prompts don't compete for the user's attention at once.
    case accessibility
    case inputMonitoring

    var id: String {
        rawValue
    }

    var isTrusted: Bool {
        switch self {
        case .accessibility: AccessibilityPermission.isTrusted
        case .inputMonitoring: InputMonitoringPermission.isTrusted
        }
    }

    var displayName: String {
        switch self {
        case .accessibility: String(localized: "Accessibility")
        case .inputMonitoring: String(localized: "Input Monitoring")
        }
    }

    var onboardingTitle: String {
        String(localized: "\(displayName) Access Needed")
    }

    var onboardingMessage: String {
        let reason = switch self {
        case .accessibility:
            String(localized: "UsageTray listens for the shake gesture in the background, which macOS only allows once Accessibility access is granted.")
        case .inputMonitoring:
            String(localized: "The shake gesture also needs Input Monitoring access — a separate permission from Accessibility — to actually receive mouse movement in the background.")
        }

        // An ad-hoc build is the one case where the user can be looking at a
        // switch that's already on while this alert insists otherwise, so it
        // gets said here rather than leaving them to toggle it in vain.
        let closing = CodeSignature.isAdHoc
            ? CodeSignature.adHocWarning
            : String(localized: "Grant it in System Settings — no relaunch needed.")

        return "\(reason)\n\n\(closing)"
    }

    /// Triggers the system's own "add this app to the list" prompt. Worth
    /// calling even when the user is heading to System Settings anyway: it's
    /// what registers the app in the relevant TCC list, so there's a row
    /// there to switch on.
    @discardableResult
    func requestPrompt() -> Bool {
        switch self {
        case .accessibility: AccessibilityPermission.requestPrompt()
        case .inputMonitoring: InputMonitoringPermission.requestPrompt()
        }
    }

    func openSystemSettings() {
        switch self {
        case .accessibility: AccessibilityPermission.openSystemSettings()
        case .inputMonitoring: InputMonitoringPermission.openSystemSettings()
        }
    }

    /// Everything the shake gesture is still missing, in prompt order.
    static var missing: [ShakePermission] {
        allCases.filter { !$0.isTrusted }
    }
}
