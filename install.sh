#!/bin/sh
# Build and install UsageTray from this clone.
#
#   ./install.sh               terminal app (`usagetray`) into ~/.local/bin
#   ./install.sh --app         also the macOS notch app into /Applications
#                              (needs Xcode and XcodeGen as well as Rust)
#   ./install.sh --legacy-app  the old Rust menu bar app instead, as a fallback
#   ./install.sh --uninstall   remove both (keeps your data; add --purge to delete it)
#
# Options: --bin-dir DIR (or USAGETRAY_BIN_DIR). Update with: git pull && ./install.sh

set -eu

cd "$(dirname "$0")"
BIN_DIR="${USAGETRAY_BIN_DIR:-$HOME/.local/bin}"
WANT_APP=0
WANT_LEGACY_APP=0
UNINSTALL=0
PURGE=0

say() { printf '%s\n' "$*"; }
err() { printf 'install: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --app) WANT_APP=1 ;;
        --legacy-app) WANT_LEGACY_APP=1 ;;
        --bin-dir) [ $# -ge 2 ] || err "--bin-dir needs a value"; BIN_DIR="$2"; shift ;;
        --uninstall) UNINSTALL=1 ;;
        --purge) PURGE=1 ;;
        -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
        *) err "unknown option $1" ;;
    esac
    shift
done

OS="$(uname -s)"
if [ "$OS" = Darwin ]; then
    DATA_DIR="$HOME/Library/Application Support/UsageTray"
else
    DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/usagetray"
fi
DATA_DIR="${USAGETRAY_DATA_DIR:-$DATA_DIR}"
APP_DIR=/Applications
[ -w "$APP_DIR" ] || APP_DIR="$HOME/Applications"

quit_app() {
    if pkill -f "UsageTray.app/Contents/MacOS/UsageTray" 2>/dev/null; then sleep 1; fi
}

if [ "$UNINSTALL" = 1 ]; then
    rm -f "$BIN_DIR/usagetray" && say "removed $BIN_DIR/usagetray"
    if [ "$OS" = Darwin ]; then
        quit_app
        for d in /Applications "$HOME/Applications"; do
            if [ -d "$d/UsageTray.app" ]; then rm -rf "$d/UsageTray.app" && say "removed $d/UsageTray.app"; fi
        done
    fi
    if [ "$PURGE" = 1 ]; then
        rm -rf "$DATA_DIR" && say "removed $DATA_DIR"
    else
        say "kept your data in $DATA_DIR (add --purge to delete it)"
    fi
    exit 0
fi

if [ "$WANT_APP" = 1 ] || [ "$WANT_LEGACY_APP" = 1 ]; then
    [ "$OS" = Darwin ] || err "--app is only available on macOS"
fi
[ "$WANT_APP" = 0 ] || [ "$WANT_LEGACY_APP" = 0 ] || err "choose --app or --legacy-app, not both"
if [ "$WANT_APP" = 1 ]; then
    if ! xcode-select -p >/dev/null 2>&1 || ! command -v xcodebuild >/dev/null 2>&1; then
        err "--app needs Xcode (from the App Store), then: sudo xcode-select -s /Applications/Xcode.app"
    fi
    command -v xcodegen >/dev/null 2>&1 || err "--app needs XcodeGen. Install it with: brew install xcodegen"
fi
command -v cargo >/dev/null 2>&1 || err "needs Rust. Install it with: curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh"

say "Building usagetray (release)..."
cargo build --release --locked -p usagetray-tui
mkdir -p "$BIN_DIR"
# Replace atomically so a running copy keeps working.
cp target/release/usagetray "$BIN_DIR/.usagetray.new"
chmod 755 "$BIN_DIR/.usagetray.new"
mv -f "$BIN_DIR/.usagetray.new" "$BIN_DIR/usagetray"
say "Installed $("$BIN_DIR/usagetray" --version) to $BIN_DIR/usagetray"
mkdir -p "$DATA_DIR"
rm -f "$DATA_DIR/usage-repo.txt"
if [ -n "${USAGETRAY_SYNC_DIR:-}" ]; then
    printf '%s\n' "$USAGETRAY_SYNC_DIR" > "$DATA_DIR/sync-dir.txt"
fi

install_bundle() {
    mkdir -p "$APP_DIR"
    quit_app
    rm -rf "$APP_DIR/UsageTray.app"
    ditto "$1" "$APP_DIR/UsageTray.app"
    say "Installed UsageTray.app to $APP_DIR"
    env -i HOME="$HOME" USER="$USER" LOGNAME="$LOGNAME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
        open "$APP_DIR/UsageTray.app"
}

if [ "$WANT_APP" = 1 ]; then
    say "Building UsageTray.app (the notch app)..."
    (cd apps/macos && xcodegen generate --quiet && ./build.sh >/dev/null) \
        || err "building the app failed; run apps/macos/build.sh to see why"
    # Dropsini became this app: it has to be closed for its shelves, Tray and
    # settings to move over on the first launch.
    if osascript -e 'application id "com.mikelrisyad.dropsini" is running' 2>/dev/null | grep -q true; then
        osascript -e 'tell application id "com.mikelrisyad.dropsini" to quit' >/dev/null 2>&1 || true
        # Until it has really gone: it saves its shelves as it quits, and
        # UsageTray leaves the move to a later launch while it still runs.
        tries=0
        while osascript -e 'application id "com.mikelrisyad.dropsini" is running' 2>/dev/null | grep -q true; do
            tries=$((tries + 1))
            [ "$tries" -le 20 ] || err "Dropsini didn't quit; quit it, then run this again"
            sleep 0.5
        done
        say "Quit Dropsini; UsageTray takes over its shelves, Tray and settings."
    fi
    install_bundle apps/macos/build/UsageTray.app
    say "Grant Accessibility and Input Monitoring again if you use the shake gesture:"
    say "the new app is a different app to macOS."
fi

if [ "$WANT_LEGACY_APP" = 1 ]; then
    say "Building the legacy UsageTray.app (menu bar)..."
    cargo xtask bundle-macos --out dist >/dev/null
    install_bundle dist/UsageTray.app
fi

case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *)
        say ""
        say "$BIN_DIR is not on your PATH. Add this to your shell profile:"
        say "  export PATH=\"$BIN_DIR:\$PATH\""
        ;;
esac
say ""
say "Run \`usagetray\` for the terminal UI, or \`usagetray --once\` for a quick summary."
