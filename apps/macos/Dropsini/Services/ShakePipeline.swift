import Foundation

/// The stages summoning by shake has to pass, as something that can be
/// *asked*.
///
/// Twelve stages, one symptom: nothing happens (`design.md` §10.1). Stages
/// 1–3 were broken for days while stage 8 was broken too, so fixing either
/// changed no observable evidence. This type exists so "nothing happened"
/// always resolves to a named stage.
enum ShakeStage: String, CaseIterable, Identifiable {
    case codeIdentity
    case accessibility
    case inputMonitoring
    case eventTap
    case eventsArriving
    case gestureRecognised
    case modifierTrigger

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .codeIdentity: "Code identity"
        case .accessibility: "Accessibility"
        case .inputMonitoring: "Input Monitoring"
        case .eventTap: "Event tap"
        case .eventsArriving: "Events arriving"
        case .gestureRecognised: "Gesture recognised"
        case .modifierTrigger: "Hold-a-key trigger"
        }
    }

    /// What this stage being broken looks like from the outside — always
    /// "nothing happens", which is the whole problem.
    var explanation: String {
        switch self {
        case .codeIdentity:
            "An ad-hoc signature ties each permission to one exact binary, so every rebuild silently revokes it."
        case .accessibility:
            "Without it the event tap is created but never receives anything."
        case .inputMonitoring:
            "A separate grant from Accessibility. Missing it fails exactly the same way."
        case .eventTap:
            "Created and enabled. macOS can disable a tap it judges too slow; the detector re-enables it."
        case .eventsArriving:
            "Only mouse *drag* events count — shake is a mid-drag gesture, so a button has to be held."
        case .gestureRecognised:
            "Events are arriving but no sample clears the thresholds. Read the counters below."
        case .modifierTrigger:
            "The other way in: hold the key mid-drag. It needs no gesture recognition, so it works even when the one above doesn't."
        }
    }
}

/// One stage's current state.
enum ShakeStageState: Equatable {
    case ok
    case blocked
    /// Nothing has been observed yet — not the same as broken.
    case unknown

    var symbol: String {
        switch self {
        case .ok: "checkmark.circle.fill"
        case .blocked: "exclamationmark.triangle.fill"
        case .unknown: "questionmark.circle"
        }
    }
}

enum ShakePipeline {
    /// Reads every stage. Cheap enough to poll from Settings.
    static func state(of stage: ShakeStage, diagnostics: ShakeDiagnostics.Snapshot) -> ShakeStageState {
        switch stage {
        case .codeIdentity:
            return CodeSignature.isAdHoc ? .blocked : .ok
        case .accessibility:
            return ShakePermission.accessibility.isTrusted ? .ok : .blocked
        case .inputMonitoring:
            return ShakePermission.inputMonitoring.isTrusted ? .ok : .blocked
        case .eventTap:
            guard CursorShakeDetector.shared.isTapCreated else { return .blocked }
            return CursorShakeDetector.shared.isTapEnabled ? .ok : .blocked
        case .eventsArriving:
            // Only meaningful while recording — without counters there's
            // nothing to have observed.
            guard ShakeDiagnostics.shared.isRecording else { return .unknown }
            return diagnostics.eventsReceived > 0 ? .ok : .unknown
        case .gestureRecognised:
            guard ShakeDiagnostics.shared.isRecording else { return .unknown }
            return diagnostics.fires > 0 ? .ok : .unknown
        case .modifierTrigger:
            return AppPreferences.modifierTriggerEnabled ? .ok : .blocked
        }
    }

    /// The first stage that is actually blocked — the one worth fixing.
    static func firstBlockedStage(diagnostics: ShakeDiagnostics.Snapshot) -> ShakeStage? {
        ShakeStage.allCases.first { state(of: $0, diagnostics: diagnostics) == .blocked }
    }
}
