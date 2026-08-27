#!/bin/bash
set -e

# Builds Dropover Clone via xcodebuild and stages a signed .app under build/.
# Requires the Xcode project — run `xcodegen generate` first if project.yml changed.

PROJECT="DropoverClone.xcodeproj"
SCHEME="DropoverClone"
CONFIGURATION="${CONFIGURATION:-Release}"
BUILD_DIR="build"
DERIVED_DATA_DIR="${BUILD_DIR}/DerivedData"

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

# Ad-hoc sign with a stable identifier so TCC (Accessibility) permission
# survives across rebuilds instead of resetting every time.
codesign --force --deep --sign - \
  --identifier "com.mikelrisyad.dropover-clone" \
  --entitlements "DropoverClone/DropoverClone.entitlements" \
  "$APP_DEST"

echo "🎉 Build completed successfully!"
echo "📍 Application Bundle: ${APP_DEST}"
