#!/bin/bash
set -euo pipefail

# Packs build/Dropsini.app into a disk image: open it, drag Dropsini onto
# Applications. Uses only what ships with macOS (hdiutil, codesign).
#
#   ./scripts/make-dmg.sh            # builds first if there's no app yet
#   REBUILD=1 ./scripts/make-dmg.sh  # always builds first
#
# Output: build/Dropsini-<version>.dmg
#
# Signed with the same local certificate as the app, which is all this
# machine needs. On another Mac, Gatekeeper still treats it as coming from
# an unidentified developer: that takes a Developer ID and notarization,
# which need a paid Apple Developer account (see README → Installing).

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

APP="build/Dropsini.app"
if [ "${REBUILD:-0}" = "1" ] || [ ! -d "$APP" ]; then
  ./build.sh
fi

VERSION="$(defaults read "$REPO_ROOT/$APP/Contents/Info" CFBundleShortVersionString)"
DMG="build/Dropsini-${VERSION}.dmg"
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/dropsini-dmg.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT

echo "📦 Staging Dropsini ${VERSION}…"
# ditto keeps the signature, extended attributes and symlinks intact.
ditto "$APP" "$STAGING/Dropsini.app"
ln -s /Applications "$STAGING/Applications"

# The app's own icon on the mounted volume, so the disk reads as Dropsini
# in the Finder sidebar and on the desktop.
cp "$APP/Contents/Resources/AppIcon.icns" "$STAGING/.VolumeIcon.icns"
SetFile -a C "$STAGING" 2>/dev/null || true

rm -f "$DMG"
hdiutil create \
  -volname "Dropsini ${VERSION}" \
  -srcfolder "$STAGING" \
  -fs HFS+ \
  -format UDZO \
  -imagekey zlib-level=9 \
  -ov \
  "$DMG" >/dev/null 2> >(grep -v deprecated >&2)

# Same identity build.sh signs the app with, when there is one.
IDENTITY="$(sed -n 's/^LOCAL_CODE_SIGN_IDENTITY *= *//p' Signing.xcconfig 2>/dev/null | tail -1)"
if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ]; then
  codesign --sign "$IDENTITY" --timestamp=none "$DMG"
  echo "🔏 Signed with '${IDENTITY}'."
fi

# hdiutil still works on macOS 27, which only warns that it's deprecated —
# and it keeps working on the older systems Dropsini supports.
hdiutil verify "$DMG" >/dev/null 2> >(grep -v deprecated >&2)
echo "✅ $(du -h "$DMG" | cut -f1) → $DMG"
