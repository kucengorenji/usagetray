#!/bin/sh
# Build and install UsageTray from this clone.
#
#   ./install.sh               terminal app (`usagetray`) into ~/.local/bin
#   ./install.sh --app         also the macOS menu bar app into /Applications
#   ./install.sh --uninstall   remove both (keeps your data; add --purge to delete it)
#
# Options: --bin-dir DIR (or USAGETRAY_BIN_DIR). Update with: git pull && ./install.sh

set -eu

cd "$(dirname "$0")"
BIN_DIR="${USAGETRAY_BIN_DIR:-$HOME/.local/bin}"
WANT_APP=0
UNINSTALL=0
PURGE=0

say() { printf '%s\n' "$*"; }
err() { printf 'install: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --app) WANT_APP=1 ;;
        --bin-dir) [ $# -ge 2 ] || err "--bin-dir needs a value"; BIN_DIR="$2"; shift ;;
        --uninstall) UNINSTALL=1 ;;
        --purge) PURGE=1 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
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

[ "$WANT_APP" = 0 ] || [ "$OS" = Darwin ] || err "--app is only available on macOS"
command -v cargo >/dev/null 2>&1 || err "needs Rust. Install it with: curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh"

say "Building usagetray (release)..."
cargo build --release --locked -p usagetray-tui
mkdir -p "$BIN_DIR"
# Replace atomically so a running copy keeps working.
cp target/release/usagetray "$BIN_DIR/.usagetray.new"
chmod 755 "$BIN_DIR/.usagetray.new"
mv -f "$BIN_DIR/.usagetray.new" "$BIN_DIR/usagetray"
say "Installed $("$BIN_DIR/usagetray" --version) to $BIN_DIR/usagetray"

if [ "$WANT_APP" = 1 ]; then
    say "Building UsageTray.app..."
    cargo xtask bundle-macos --out dist >/dev/null
    mkdir -p "$APP_DIR"
    quit_app
    rm -rf "$APP_DIR/UsageTray.app"
    ditto dist/UsageTray.app "$APP_DIR/UsageTray.app"
    say "Installed UsageTray.app to $APP_DIR"
    open "$APP_DIR/UsageTray.app"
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
