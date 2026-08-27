#!/bin/bash
set -e

APP_NAME="DropoverClone"
BUILD_DIR="build"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "🔨 Compiling Dropover Clone (Native macOS Swift App)..."

mkdir -p "${MACOS_DIR}"
mkdir -p "${RESOURCES_DIR}"

cp DropoverClone/Info.plist "${CONTENTS_DIR}/Info.plist"

swiftc -target arm64-apple-macosx13.0 \
  -parse-as-library \
  -O \
  DropoverClone/DropoverCloneApp.swift \
  DropoverClone/AppDelegate.swift \
  DropoverClone/ContentView.swift \
  DropoverClone/Models/ShelfItem.swift \
  DropoverClone/Panels/FloatingPanel.swift \
  DropoverClone/Services/InstantActionsService.swift \
  DropoverClone/Services/CursorShakeDetector.swift \
  DropoverClone/Services/GlobalHotkeyManager.swift \
  DropoverClone/Views/ShelfItemRow.swift \
  DropoverClone/Views/ShelfView.swift \
  -o "${MACOS_DIR}/${APP_NAME}"

echo "🎉 Build completed successfully!"
echo "📍 Application Bundle: ${APP_BUNDLE}"
