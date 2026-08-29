import Foundation
import Security

/// Whether the running app is ad-hoc signed — the one thing that makes a
/// granted TCC permission read back as *not* granted.
///
/// macOS stores each grant against the app's designated requirement. With a
/// real certificate that requirement names the certificate, so it keeps
/// matching across rebuilds. An ad-hoc signature has no certificate, so the
/// requirement degrades to a literal `cdhash H"…"` — the hash of that exact
/// binary. Rebuild, or run a different bundle (Xcode's Debug product vs.
/// `build/DropoverClone.app`), and the hash no longer matches what TCC
/// recorded: `AXIsProcessTrusted()` and `CGPreflightListenEventAccess()`
/// both return false while System Settings still shows the switch turned on,
/// because the row and its stored requirement are separate things.
///
/// That combination is unguessable from the UI — the user sees a granted
/// permission and an app insisting it isn't — so the permission copy says so
/// explicitly whenever this is true.
enum CodeSignature {
    /// Resolved once: the signature of the running binary can't change under
    /// us, and this feeds view bodies.
    static let isAdHoc: Bool = {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(rawValue: 0), &code) == errSecSuccess, let code else {
            return false
        }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(rawValue: 0), &staticCode) == errSecSuccess,
              let staticCode
        else {
            return false
        }

        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: 0), &info) == errSecSuccess,
              let attributes = info as? [String: Any],
              let flags = attributes[kSecCodeInfoFlags as String] as? UInt32
        else {
            return false
        }

        // kSecCodeSignatureAdhoc — not bridged into Swift as a constant.
        return flags & 0x0002 != 0
    }()

    /// Appended to the permission copy when a grant can't stick, so "I
    /// already turned this on" has an explanation attached to it.
    static let adHocWarning = """
    This build is ad-hoc signed, so macOS ties each grant to this exact \
    binary and drops it on the next build. If the switch already looks \
    on, remove Dropover Clone from the list, then add it back. Run \
    ./scripts/create-signing-cert.sh once to stop this recurring.
    """
}
