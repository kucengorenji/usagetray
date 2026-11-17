#!/bin/sh
# Run cargo on Windows for a clone that lives in WSL. Cargo is slow and unreliable on
# \\wsl$ paths, so the source is mirrored to an NTFS folder and built there with the
# Windows (MSVC) toolchain. Arguments go straight to cargo.exe.
#
#   scripts/wsl-win.sh build --release -p usagetray-windows
#   scripts/wsl-win.sh test --workspace
#
# USAGETRAY_WIN_BUILD overrides the NTFS folder (default %USERPROFILE%\.usagetray-build).

set -eu

root="$(cd "$(dirname "$0")/.." && pwd)"
win_home="$(wslpath "$(cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r')")"
build="${USAGETRAY_WIN_BUILD:-$win_home/.usagetray-build}"
cargo="$win_home/.cargo/bin/cargo.exe"

[ -x "$cargo" ] || { echo "wsl-win: $cargo not found; install Rust on Windows (rustup)" >&2; exit 1; }

mkdir -p "$build"
rsync -a --delete --exclude target --exclude .git --exclude dist "$root/" "$build/"
cd "$build"
PATH="$win_home/.cargo/bin:/mnt/c/Windows/system32:/mnt/c/Windows:/mnt/c/Windows/System32/Wbem:/mnt/c/Windows/System32/WindowsPowerShell/v1.0"
export PATH
exec "$cargo" "$@" < /dev/null
