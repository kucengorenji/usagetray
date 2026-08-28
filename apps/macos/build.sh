#!/bin/bash
set -e

# Builds Dropover Clone via xcodebuild and stages a signed .app under build/.
# Requires the Xcode project — run `xcodegen generate` first if project.yml changed.

PROJECT="DropoverClone.xcodeproj"
SCHEME="DropoverClone"
CONFIGURATION="${CONFIGURATION:-Release}"
BUILD_DIR="build"
DERIVED_DATA_DIR="${BUILD_DIR}/DerivedData"
BUNDLE_ID="com.mikelrisyad.dropover-clone"
# A local self-signed identity, if ./scripts/create-signing-cert.sh has been
# run. See the signing step at the bottom for why it matters.
CERT_NAME="${CERT_NAME:-DropoverCloneDev}"

if [ ! -d "$PROJECT" ]; then
  echo "⚙️  ${PROJECT} not found — generating via xcodegen..."
  xcodegen generate
fi

echo "🔨 Building Dropover Clone (${CONFIGURATION})..."

xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED_DATA_DIR" \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=YES \
  build

APP_SRC="${DERIVED_DATA_DIR}/Build/Products/${CONFIGURATION}/${SCHEME}.app"
APP_DEST="${BUILD_DIR}/${SCHEME}.app"

rm -rf "$APP_DEST"
cp -R "$APP_SRC" "$APP_DEST"

# Sign with the local self-signed identity when it exists, ad-hoc otherwise.
#
# macOS keys TCC grants (Accessibility, Input Monitoring) to the app's code
# identity. An ad-hoc signature has no certificate behind it, so that identity
# reduces to the code hash — which changes on every rebuild, revoking both
# grants and leaving the shake gesture silently dead until they're given
# again. A real certificate, even a self-signed local one, keeps the
# designated requirement stable across rebuilds. The identifier stays fixed
# either way.
if security find-identity -v -p codesigning | grep -q "$CERT_NAME"; then
  echo "🔏 Signing with '${CERT_NAME}' (permissions persist across rebuilds)."
  SIGN_IDENTITY="$CERT_NAME"
else
  echo "⚠️  No '${CERT_NAME}' code-signing identity found — falling back to ad-hoc."
  echo "    Accessibility + Input Monitoring will need re-granting after every build."
  echo "    Run ./scripts/create-signing-cert.sh once to fix that for good."
  SIGN_IDENTITY="-"
fi

codesign --force --deep --sign "$SIGN_IDENTITY" \
  --identifier "$BUNDLE_ID" \
  --entitlements "DropoverClone/DropoverClone.entitlements" \
  "$APP_DEST"

echo "🎉 Build completed successfully!"
echo "📍 Application Bundle: ${APP_DEST}"
