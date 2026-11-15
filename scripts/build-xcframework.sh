#!/bin/bash
# Builds usagetray-ffi into crates/ffi/swift: UsageTrayCoreFFI.xcframework (the
# static library with its header and modulemap) and the generated
# Sources/UsageTrayCore/UsageTrayCore.swift. Both are build output, not tracked.
#
#   scripts/build-xcframework.sh           # release (what the app ships)
#   scripts/build-xcframework.sh --debug   # faster, for development
#
# Builds for every installed Apple target among arm64 and x86_64 and joins them
# with lipo; the app is then built for the same architectures (build.sh).
# Adding x86_64-apple-darwin to the Rust on PATH makes both universal.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PROFILE=release
PROFILE_FLAG=--release
if [[ "${1:-}" == "--debug" ]]; then
  PROFILE=debug
  PROFILE_FLAG=
fi

PACKAGE="$ROOT/crates/ffi/swift"
STAGE="$ROOT/target/xcframework"
LIB=libusagetray_ffi.a

# Asked of the rustc cargo will run, not of rustup: with a Homebrew Rust
# ahead of rustup on PATH, rustup can list a target this rustc can't build.
SYSROOT="$(rustc --print sysroot)"
TARGETS=()
for t in aarch64-apple-darwin x86_64-apple-darwin; do
  if [[ -d "$SYSROOT/lib/rustlib/$t/lib" ]]; then
    TARGETS+=("$t")
  fi
done
if [[ ${#TARGETS[@]} -eq 0 ]]; then
  echo "No macOS Rust target installed (aarch64-apple-darwin or x86_64-apple-darwin)." >&2
  exit 1
fi

# The app's deployment target; without it the library is built for the
# running OS and the linker warns on every object.
export MACOSX_DEPLOYMENT_TARGET=14.0

LIBS=()
for t in "${TARGETS[@]}"; do
  echo "🦀 usagetray-ffi ($PROFILE, $t)"
  cargo build $PROFILE_FLAG -p usagetray-ffi --lib --target "$t"
  LIBS+=("$ROOT/target/$t/$PROFILE/$LIB")
done

rm -rf "$STAGE"
mkdir -p "$STAGE/Headers" "$STAGE/swift"
lipo -create "${LIBS[@]}" -output "$STAGE/$LIB"

echo "🧬 Swift bindings"
cargo run -q -p usagetray-ffi --features bindgen --bin uniffi-bindgen -- \
  --swift-sources --headers --modulemap --module-name UsageTrayCoreFFI \
  --modulemap-filename module.modulemap \
  "${LIBS[0]}" "$STAGE/swift"
mv "$STAGE/swift/"*.h "$STAGE/swift/module.modulemap" "$STAGE/Headers/"

echo "📦 UsageTrayCoreFFI.xcframework"
rm -rf "$PACKAGE/UsageTrayCoreFFI.xcframework"
xcodebuild -create-xcframework \
  -library "$STAGE/$LIB" -headers "$STAGE/Headers" \
  -output "$PACKAGE/UsageTrayCoreFFI.xcframework" >/dev/null
mkdir -p "$PACKAGE/Sources/UsageTrayCore"
cp "$STAGE/swift/UsageTrayCore.swift" "$PACKAGE/Sources/UsageTrayCore/UsageTrayCore.swift"

echo "✅ $PACKAGE (${TARGETS[*]})"
