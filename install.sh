#!/bin/sh
# UsageTray installer for macOS, Linux and WSL.
#
#   curl -fsSL https://raw.githubusercontent.com/kucengorenji/usagetray/main/install.sh | sh
#   curl -fsSL https://raw.githubusercontent.com/kucengorenji/usagetray/main/install.sh | sh -s -- --app
#
# Options:
#   --app              also install the macOS menu bar app (macOS only)
#   --version vX.Y.Z   install a specific release (default: latest)
#   --bin-dir DIR      where to put `usagetray` (default: ~/.local/bin, or $USAGETRAY_BIN_DIR)
#   --uninstall        remove the binary and the app (keeps your data)
#   --purge            with --uninstall, also delete the data directory
#
# Downloads only from this repository's GitHub Releases and checks SHA-256 before installing.
# Running it again updates to the newest release.

set -eu

REPO="kucengorenji/usagetray"
BIN_DIR="${USAGETRAY_BIN_DIR:-$HOME/.local/bin}"
VERSION="latest"
WANT_APP=0
UNINSTALL=0
PURGE=0

say() { printf '%s\n' "$*"; }
err() { printf 'usagetray install: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --app) WANT_APP=1 ;;
        --version) [ $# -ge 2 ] || err "--version needs a value"; VERSION="$2"; shift ;;
        --bin-dir) [ $# -ge 2 ] || err "--bin-dir needs a value"; BIN_DIR="$2"; shift ;;
        --uninstall) UNINSTALL=1 ;;
        --purge) PURGE=1 ;;
        -h|--help) sed -n '2,17p' "$0" 2>/dev/null || true; exit 0 ;;
        *) err "unknown option $1" ;;
    esac
    shift
done

OS="$(uname -s)"
case "$OS" in
    Darwin) PLATFORM=apple-darwin ;;
    Linux) PLATFORM=unknown-linux-musl ;;
    *) err "unsupported OS $OS (on Windows use install.ps1)" ;;
esac

ARCH="$(uname -m)"
case "$ARCH" in
    x86_64|amd64) ARCH=x86_64 ;;
    arm64|aarch64) ARCH=aarch64 ;;
    *) err "unsupported CPU $ARCH" ;;
esac
# An Intel shell under Rosetta still gets the native Apple Silicon build.
if [ "$OS" = Darwin ] && [ "$ARCH" = x86_64 ] && [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)" = 1 ]; then
    ARCH=aarch64
fi
TARGET="$ARCH-$PLATFORM"

app_dir() {
    if [ -w /Applications ]; then echo /Applications; else echo "$HOME/Applications"; fi
}

data_dir() {
    if [ "$OS" = Darwin ]; then
        echo "$HOME/Library/Application Support/UsageTray"
    else
        echo "${XDG_DATA_HOME:-$HOME/.local/share}/usagetray"
    fi
}

if [ "$UNINSTALL" = 1 ]; then
    rm -f "$BIN_DIR/usagetray" && say "removed $BIN_DIR/usagetray"
    if [ "$OS" = Darwin ]; then
        pkill -f "UsageTray.app/Contents/MacOS/UsageTray" 2>/dev/null || true
        for d in /Applications "$HOME/Applications"; do
            if [ -d "$d/UsageTray.app" ]; then rm -rf "$d/UsageTray.app" && say "removed $d/UsageTray.app"; fi
        done
    fi
    if [ "$PURGE" = 1 ]; then
        rm -rf "$(data_dir)" && say "removed $(data_dir)"
    else
        say "kept your data in $(data_dir) (use --purge to delete it)"
    fi
    exit 0
fi

[ "$WANT_APP" = 0 ] || [ "$OS" = Darwin ] || err "--app is only available on macOS"

if command -v curl >/dev/null 2>&1; then
    fetch() { curl -fsSL --retry 3 -o "$2" "$1"; }
elif command -v wget >/dev/null 2>&1; then
    fetch() { wget -q -O "$2" "$1"; }
else
    err "needs curl or wget"
fi
command -v tar >/dev/null 2>&1 || err "needs tar"
if command -v sha256sum >/dev/null 2>&1; then
    sha() { sha256sum "$1" | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then
    sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
else
    err "needs sha256sum or shasum"
fi

if [ "$VERSION" = latest ]; then
    BASE="https://github.com/$REPO/releases/latest/download"
else
    case "$VERSION" in v*) ;; *) VERSION="v$VERSION" ;; esac
    BASE="https://github.com/$REPO/releases/download/$VERSION"
fi

# Mirror or local test override.
BASE="${USAGETRAY_BASE_URL:-$BASE}"

TMP="$(mktemp -d 2>/dev/null || mktemp -d -t usagetray)"
trap 'rm -rf "$TMP"' EXIT INT TERM

say "Downloading checksums..."
fetch "$BASE/SHA256SUMS" "$TMP/SHA256SUMS" || err "no release found at $BASE"

# Asset names carry the version: usagetray-<ver>-<target>.tar.gz
verify_get() {
    pattern="$1"
    name="$(grep -E "  $pattern\$" "$TMP/SHA256SUMS" | awk '{print $2}' | head -n 1)"
    [ -n "$name" ] || err "this release has no asset matching $pattern"
    say "Downloading $name..."
    fetch "$BASE/$name" "$TMP/$name" || err "download failed: $name"
    want="$(grep -E "  $name\$" "$TMP/SHA256SUMS" | awk '{print $1}')"
    got="$(sha "$TMP/$name")"
    [ "$want" = "$got" ] || err "checksum mismatch for $name (expected $want, got $got)"
    ASSET="$TMP/$name"
}

verify_get "usagetray-[^ ]*-$TARGET\\.tar\\.gz"
mkdir -p "$TMP/cli"
tar -xzf "$ASSET" -C "$TMP/cli"
BIN="$(find "$TMP/cli" -type f -name usagetray | head -n 1)"
[ -n "$BIN" ] || err "archive has no usagetray binary"
mkdir -p "$BIN_DIR"
# Replace atomically so a running copy keeps working.
cp "$BIN" "$BIN_DIR/.usagetray.new"
chmod 755 "$BIN_DIR/.usagetray.new"
mv -f "$BIN_DIR/.usagetray.new" "$BIN_DIR/usagetray"
say "Installed $("$BIN_DIR/usagetray" --version) to $BIN_DIR/usagetray"

if [ "$WANT_APP" = 1 ]; then
    command -v ditto >/dev/null 2>&1 || err "needs ditto (macOS)"
    verify_get "UsageTray-[^ ]*-macos-universal\\.zip"
    mkdir -p "$TMP/app"
    ditto -x -k "$ASSET" "$TMP/app"
    [ -d "$TMP/app/UsageTray.app" ] || err "archive has no UsageTray.app"
    DEST="$(app_dir)"
    mkdir -p "$DEST"
    if pgrep -f "UsageTray.app/Contents/MacOS/UsageTray" >/dev/null 2>&1; then
        pkill -f "UsageTray.app/Contents/MacOS/UsageTray" || true
        sleep 1
    fi
    rm -rf "$DEST/UsageTray.app.new"
    ditto "$TMP/app/UsageTray.app" "$DEST/UsageTray.app.new"
    rm -rf "$DEST/UsageTray.app"
    mv "$DEST/UsageTray.app.new" "$DEST/UsageTray.app"
    say "Installed UsageTray.app to $DEST"
    say "Start it with: open \"$DEST/UsageTray.app\""
fi

case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *)
        say ""
        say "$BIN_DIR is not on your PATH. Add this line to your shell profile:"
        say "  export PATH=\"$BIN_DIR:\$PATH\""
        ;;
esac
say ""
say "Run \`usagetray\` for the terminal UI, or \`usagetray --once\` for a quick summary."
