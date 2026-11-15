#!/bin/bash
set -e

# Builds UsageTray via xcodebuild and stages a signed .app under build/.
# Requires the Xcode project — run `xcodegen generate` first if project.yml changed.

PROJECT="UsageTray.xcodeproj"
SCHEME="UsageTray"
CONFIGURATION="${CONFIGURATION:-Release}"
BUILD_DIR="build"
DERIVED_DATA_DIR="${BUILD_DIR}/DerivedData"
BUNDLE_ID="dev.kucengorenji.usagetray"
XCCONFIG="Signing.xcconfig"
# A local self-signed identity, if ../../scripts/create-signing-cert.sh has
# been run. See the signing step below for why it matters.
CERT_NAME="${CERT_NAME:-UsageTrayDev}"
# Certificates made under the app's earlier names are still perfectly good
# identities; the same lookup as create-signing-cert.sh.
for legacy in DropsiniDev DropoverCloneDev; do
  if ! security find-identity -v -p codesigning | grep -q "$CERT_NAME" \
     && security find-identity -v -p codesigning | grep -q "$legacy"; then
    CERT_NAME="$legacy"
  fi
done

# Machine-specific and rewritten below, so it is generated rather than tracked.
if [ ! -f "$XCCONFIG" ]; then
  echo "📝 ${XCCONFIG} not found — creating it from the template."
  cp "${XCCONFIG}.template" "$XCCONFIG"
fi

# One version for the whole workspace (docs/merge-plan.md): the app's has to
# match the crates'.
CARGO_VERSION="$(sed -n 's/^version = "\(.*\)"$/\1/p' ../../Cargo.toml | head -1)"
APP_VERSION="$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"$/\1/p' project.yml | head -1)"
if [ "$CARGO_VERSION" != "$APP_VERSION" ]; then
  echo "❌ project.yml says ${APP_VERSION}, Cargo.toml says ${CARGO_VERSION}. Make them match."
  exit 1
fi

# usagetray-core, which the app links as a Swift package. Always rebuilt:
# cargo is incremental, and a stale core is a bug nobody would think to
# look for. SKIP_CORE=1 skips it when only Swift changed.
if [ "${SKIP_CORE:-0}" != "1" ]; then
  ../../scripts/build-xcframework.sh
fi

if [ ! -d "$PROJECT" ]; then
  echo "⚙️  ${PROJECT} not found — generating via xcodegen..."
  xcodegen generate
fi

# Resolved *before* the build, not after it: xcodebuild has to sign the
# product with the real identity too. Signing only the staged copy left the
# bundle inside DerivedData ad-hoc — and that's the one Xcode runs — so a
# grant given to either bundle never applied to the other.
#
# macOS keys TCC grants (Accessibility, Input Monitoring) to the app's code
# identity. An ad-hoc signature has no certificate behind it, so that identity
# reduces to the code hash — which changes on every rebuild, revoking both
# grants and leaving the shake gesture silently dead while System Settings
# still shows the switches on. A real certificate, even a self-signed local
# one, keeps the designated requirement stable across rebuilds. The identifier
# stays fixed either way.
if security find-identity -v -p codesigning | grep -q "$CERT_NAME"; then
  echo "🔏 Signing with '${CERT_NAME}' (permissions persist across rebuilds)."
  SIGN_IDENTITY="$CERT_NAME"
else
  echo "⚠️  No '${CERT_NAME}' code-signing identity found — falling back to ad-hoc."
  echo "    Accessibility + Input Monitoring will need re-granting after every build."
  echo "    Run ../../scripts/create-signing-cert.sh once to fix that for good."
  SIGN_IDENTITY="-"
fi

# Keep the Xcode path in step: Signing.xcconfig is what a build started from
# Xcode reads, and a stale value there is invisible until a permission
# quietly stops applying.
CONFIGURED_IDENTITY="$(sed -n 's/^LOCAL_CODE_SIGN_IDENTITY *= *//p' "$XCCONFIG" | tail -1)"
if [ "$CONFIGURED_IDENTITY" != "$SIGN_IDENTITY" ]; then
  echo "✏️  ${XCCONFIG}: ${CONFIGURED_IDENTITY:-(unset)} -> ${SIGN_IDENTITY}"
  sed -i '' "s/^LOCAL_CODE_SIGN_IDENTITY *=.*/LOCAL_CODE_SIGN_IDENTITY = ${SIGN_IDENTITY}/" "$XCCONFIG"
fi

# The signing identity comes from Signing.xcconfig, kept in step above. Not
# passed here as well: command-line settings reach every target, including
# the usagetray-core package, which would then demand a development team.
#
# The app can only be built for the architectures usagetray-core was.
CORE_LIB="$(find ../../crates/ffi/swift/UsageTrayCoreFFI.xcframework -name '*.a' | head -1)"
ARCHS="$(lipo -archs "$CORE_LIB")"

echo "🔨 Building UsageTray (${CONFIGURATION}, ${ARCHS})..."

xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED_DATA_DIR" \
  ARCHS="$ARCHS" \
  build

APP_SRC="${DERIVED_DATA_DIR}/Build/Products/${CONFIGURATION}/${SCHEME}.app"
APP_DEST="${BUILD_DIR}/${SCHEME}.app"

rm -rf "$APP_DEST"
cp -R "$APP_SRC" "$APP_DEST"

# Re-signed rather than left as xcodebuild produced it: this is what pins the
# stable bundle identifier and the entitlements onto the staged copy.
codesign --force --deep --sign "$SIGN_IDENTITY" \
  --identifier "$BUNDLE_ID" \
  --entitlements "UsageTray/UsageTray.entitlements" \
  "$APP_DEST"

# The signature is verified on the *product*, not inferred from the identity
# we asked for: CODE_SIGNING_REQUIRED=NO means every signing failure above is
# non-fatal, so a build can quietly end up ad-hoc even when the certificate
# exists. An ad-hoc designated requirement is a bare `cdhash H"..."`, and it
# is the single thing that makes a granted permission read back as denied —
# so it gets said here, loudly, rather than discovered later as a dead shake
# gesture.
if codesign -d -r- "$APP_DEST" 2>&1 | grep -q 'designated => cdhash'; then
  echo
  echo "⚠️  ${APP_DEST} is AD-HOC SIGNED."
  echo "    Accessibility + Input Monitoring will stop applying on the next build,"
  echo "    while System Settings keeps showing the switches on. Fix it once with:"
  echo
  echo "      ../../scripts/create-signing-cert.sh && ./build.sh"
  echo
else
  echo "🔏 Verified: stable designated requirement — TCC grants survive rebuilds."
fi

echo "🎉 Build completed successfully!"
echo "📍 Application Bundle: ${APP_DEST}"
