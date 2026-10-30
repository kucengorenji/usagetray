# UsageTray

See how much of each AI plan you have left: every Claude, Codex and Antigravity account signed in on your machine, with no extra login.

- **`usagetray`** is a terminal app for macOS, Linux, WSL and Windows. It has an interactive UI plus `--once`, `--json` and `--usage` output.
- **UsageTray.app** is a native macOS menu bar app (AppKit, no webview). It shows the lowest remaining percentage in the menu bar, a popover with every account, and a full window with Limits, Usage and Settings tabs.

Both are pure Rust and share one core (`crates/core`) and one local database.

## Install

macOS, Linux, WSL (terminal app):

```sh
curl -fsSL https://raw.githubusercontent.com/kucengorenji/usagetray/main/install.sh | sh
```

macOS, menu bar app plus terminal app:

```sh
curl -fsSL https://raw.githubusercontent.com/kucengorenji/usagetray/main/install.sh | sh -s -- --app
```

Windows (PowerShell):

```powershell
irm https://raw.githubusercontent.com/kucengorenji/usagetray/main/install.ps1 | iex
```

From source (any platform with Rust):

```sh
cargo install --git https://github.com/kucengorenji/usagetray usagetray-tui --locked
```

The installers download only from this repository's GitHub Releases and check every file against `SHA256SUMS` before installing anything. The terminal app goes to `~/.local/bin` (Windows: `%LOCALAPPDATA%\Programs\usagetray`), without sudo. The app goes to `/Applications`, or `~/Applications` when `/Applications` is not writable.

Installer options: `--version v0.1.0`, `--bin-dir DIR` (or `USAGETRAY_BIN_DIR`), `--app`. On Windows, set `USAGETRAY_VERSION` or `USAGETRAY_BIN_DIR` before running.

**Update:** run the same install command again.

**Uninstall:**

```sh
curl -fsSL https://raw.githubusercontent.com/kucengorenji/usagetray/main/install.sh | sh -s -- --uninstall          # keeps your data
curl -fsSL https://raw.githubusercontent.com/kucengorenji/usagetray/main/install.sh | sh -s -- --uninstall --purge  # also deletes it
```

On Windows: `$env:USAGETRAY_UNINSTALL=1; irm https://raw.githubusercontent.com/kucengorenji/usagetray/main/install.ps1 | iex`.

> **macOS signing.** Release builds are notarized when the repository has Apple Developer secrets. Otherwise the app is ad-hoc signed. `install.sh` does not set the quarantine flag, so the app opens normally. If you download the zip in a browser instead, right-click the app and choose **Open** the first time.

## Use

```sh
usagetray                         # interactive UI
usagetray --once                  # text summary, then exit
usagetray --json                  # full state as JSON
usagetray --usage --range 7d      # token usage and estimated cost (24h, 7d, 30d, 90d)
usagetray --usage --group agent --mode idr --json
usagetray --demo                  # labelled demo data, touches nothing
```

The exit code is non-zero when no account could be read.

Keys: `Tab` / `1-3` switch tabs, `↑↓` / `jk` select, `r` refresh, `s` start the selected account's stopped instance, `c` cost mode, `t` / `g` change the usage range and grouping, `?` help, `q` quit. You can also click tabs, cards and **[Start]** with the mouse. Colors use the 16 ANSI colors of your terminal theme, and `NO_COLOR` turns them off.

The menu bar app accepts `--demo`, plus `--window` to open the full window at launch.

## What it reads, and from where

| Source | macOS | Linux / WSL | Windows |
|---|---|---|---|
| Claude CLI | `~/.claude`, `~/.claude-*`; identity from `.claude.json` (`~/.claude.json` for the default dir) | same, plus `.credentials.json` as the "signed in" marker | `%USERPROFILE%\.claude` |
| Claude desktop | `~/Library/Application Support/Claude*/plan-usage-history.json` | — | `%LOCALAPPDATA%\Claude-Data\claude_*`, `%APPDATA%\Claude`, `%USERPROFILE%\ClaudeProfiles\*\UserData` |
| Codex | `~/.codex`, `~/.codex-*` with `auth.json` | same | same, plus running WSL distros |
| Antigravity | `agy` on `PATH` or in `~/.local/bin`; `~/.gemini/antigravity/conversations` | same | — |

- **Claude limits** come from `claude` in stream-json mode with the `get_usage` control request, run once per config dir.
- **Codex limits** come from `codex app-server` (`account/rateLimits/read`). If that fails, they fall back to the newest rollout file.
- **Antigravity limits** come from `agy -p /usage --output-format json`.
- **Token history** comes from `projects/**/*.jsonl` (Claude), `sessions/**/*.jsonl` (Codex) and the Antigravity conversation DBs. Files are scanned incrementally.

The same account seen in several places (CLI, desktop, WSL) becomes one card, keyed by organization id (Claude) or account id (Codex). Each card lists its instances as chips, for example `CLI ● up` or `Desktop ○ off`. A stopped instance gets a **Start** button.

**Privacy**

- UsageTray never reads, refreshes or stores OAuth or API tokens, and never touches the Keychain or Credential Manager.
- It never sends a prompt, so checking limits uses no quota.
- From Antigravity databases it decodes only token counts, model names and timestamps. Conversation text is never stored or logged; a test checks this.
- Its only network requests are the LiteLLM price catalog and the USD→IDR rate from frankfurter.dev.

Costs are estimates, not what your plan bills. Modes: USD at API prices (LiteLLM, first-party providers), Codex credits (`crates/core/data/codex-credit-rates.json`), IDR (fetched rate or a manual "Rupiah per US dollar"), or tokens only.

## Data

| Platform | Location |
|---|---|
| macOS | `~/Library/Application Support/UsageTray` |
| Linux / WSL | `${XDG_DATA_HOME:-~/.local/share}/usagetray` |
| Windows | `%LOCALAPPDATA%\UsageTray` |

The directory holds `usage-tray.db` (SQLite in WAL mode, shared safely by the app and the terminal app), `litellm-prices.json` and `usage-tray.log`. Snapshots are kept for 60 days. Override the location with `USAGETRAY_DATA_DIR`.

Refresh runs every 5 minutes in the background, and every minute while the popover, window or terminal UI is focused. Token scans run every 15 minutes. Notifications fire at 80% and 95% used (once per window cycle) and when an exhausted limit resets.

## Build

Requires stable Rust 1.87 or newer.

```sh
cargo build --release -p usagetray-tui                 # target/release/usagetray
cargo xtask bundle-macos                               # dist/UsageTray.app (macOS)
cargo xtask bundle-macos --target aarch64-apple-darwin --target x86_64-apple-darwin   # universal
cargo test --workspace && cargo clippy --workspace --all-targets -- -D warnings && cargo fmt --check
```

Linux release builds use static musl (`x86_64-unknown-linux-musl`, `aarch64-unknown-linux-musl`), so one binary works on any distro and in WSL. TLS uses rustls with `ring`, which needs no C crypto toolchain.

Workspace layout:

```
crates/core    discovery, liveness, probes, parsers, store, pricing, pace, alerts, scheduler
crates/tui     the `usagetray` binary (ratatui + crossterm)
crates/macos   the menu bar app (objc2 + AppKit)
xtask          app bundling and signing
```

Releases are built by `.github/workflows/release.yml` when a `v*` tag is pushed. It publishes six terminal builds, the universal macOS app and `SHA256SUMS`. To have the app notarized, add the `APPLE_CERT_P12`, `APPLE_CERT_PASSWORD`, `APPLE_ID`, `APPLE_APP_PASSWORD` and `APPLE_TEAM_ID` secrets.

## Next steps

- Move the existing Windows tray app (`usage-tray`, Tauri) onto `crates/core`.
- Detect Windows desktop instances from inside WSL (`/mnt/c/Users/<user>`, `tasklist.exe`).

## License

MIT. The way limits are read follows [T3 Code](https://github.com/pingdotgg/t3code) (MIT); see `NOTICE`.
