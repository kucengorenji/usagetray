#!/bin/bash
set -euo pipefail

# Packs build/UsageTray.app into a disk image that opens as an install
# window: the app on the left, Applications on the right, an arrow between.
#
#   ./scripts/make-dmg.sh            # builds first if there's no app yet
#   REBUILD=1 ./scripts/make-dmg.sh  # always builds first
#
# Output: build/UsageTray-<version>.dmg
#
# The window layout is written by dmgbuild (MIT, pip), installed on first
# run into build/.dmg-tools — a throwaway virtualenv, nothing global. That
# is what makes it work without scripting Finder, which needs an Automation
# permission and a click nobody is there to give in a build.
#
# Signed with the same local certificate as the app, which is all this
# machine needs. Elsewhere Gatekeeper still treats it as coming from an
# unidentified developer — see README → Installing.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

APP="build/UsageTray.app"
if [ "${REBUILD:-0}" = "1" ] || [ ! -d "$APP" ]; then
  ./build.sh
fi

TOOLS="build/.dmg-tools"
if [ ! -x "$TOOLS/bin/dmgbuild" ]; then
  echo "🧰 Setting up dmgbuild in ${TOOLS}…"
  python3 -m venv "$TOOLS"
  "$TOOLS/bin/pip" install --quiet dmgbuild
fi

VERSION="$(defaults read "$REPO_ROOT/$APP/Contents/Info" CFBundleShortVersionString)"
DMG="build/UsageTray-${VERSION}.dmg"
BACKGROUND="build/dmg"

echo "🎨 Drawing the install window…"
swift scripts/dmg/render-background.swift "$BACKGROUND" "$VERSION"

echo "📦 Building UsageTray ${VERSION}.dmg…"
rm -f "$DMG"
"$TOOLS/bin/dmgbuild" \
  -s scripts/dmg/settings.py \
  -D app="$REPO_ROOT/$APP" \
  -D background_dir="$REPO_ROOT/$BACKGROUND" \
  -D volume_name="UsageTray ${VERSION}" \
  "UsageTray ${VERSION}" "$DMG" >/dev/null 2> >(grep -v deprecated >&2)

# Same identity build.sh signs the app with, when there is one.
IDENTITY="$(sed -n 's/^LOCAL_CODE_SIGN_IDENTITY *= *//p' Signing.xcconfig 2>/dev/null | tail -1)"
if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ]; then
  codesign --sign "$IDENTITY" --timestamp=none "$DMG"
  echo "🔏 Signed with '${IDENTITY}'."
fi

# The .dmg file's own icon, after signing: it lives in extended
# attributes, which the signature doesn't cover.
swift scripts/dmg/set-file-icon.swift "$REPO_ROOT/$APP" "$REPO_ROOT/$DMG"
echo "🖼  Gave the disk image UsageTray's icon."

# hdiutil still works on macOS 27, which only warns that it's deprecated.
hdiutil verify "$DMG" >/dev/null 2> >(grep -v deprecated >&2)
echo "✅ $(du -h "$DMG" | cut -f1) → $DMG"
