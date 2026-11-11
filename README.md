# UsageTray

See how much of each AI plan you have left: every Claude, Codex, Antigravity and Grok account signed in on your machine, with no extra login.

- **`usagetray`** is a terminal app for macOS, Linux, WSL and Windows.
  It has an interactive UI plus `--once`, `--json` and `--usage` output.
- **UsageTray.app** is a native macOS menu bar app (AppKit, no webview).
  It shows the lowest remaining percentage in the menu bar, a popover with every account, and a full window with Limits, Usage and Settings tabs.
- **UsageTray for Windows** is a notch at the top of your screen (Win32, Direct2D and DirectComposition, no webview).
  Closed, it shows the lowest percentage left and one bar per account.
  Hover it and it opens into pages for every account, token usage and cost, and settings.

All three are pure Rust and share one core (`crates/core`) and one local database.

## Install

Needs [Rust](https://rustup.rs) (stable 1.87+) and the CLIs you already use (`claude`, `codex`, `agy`).

```sh
git clone https://github.com/kucengorenji/usagetray.git
cd usagetray
./install.sh          # terminal app → ~/.local/bin/usagetray
./install.sh --app    # macOS: also the menu bar app → /Applications/UsageTray.app
```

Update: `git pull && ./install.sh` (add `--app` on macOS).
Uninstall: `./install.sh --uninstall` (keeps your data; add `--purge` to delete it).

On Windows, from the clone in PowerShell (Rust with the MSVC toolchain):

```powershell
.\install.ps1               # notch app and terminal app → %LOCALAPPDATA%\Programs\UsageTray
.\install.ps1 -Uninstall    # keeps your data; add -Purge to delete it
```

The installer needs no administrator rights.
It adds a Start menu shortcut, an entry in Settings > Apps, and the install folder to your user `PATH` for `usagetray`.
It replaces the earlier Tauri build of UsageTray if that is installed.
Update with `git pull; .\install.ps1`.

For a prepared Windows build, `install.ps1 -BinaryDir <folder>` installs the two executables without invoking Cargo.
When the clone is accessed from WSL and `dist/windows/sha256.json` is present, run `scripts/apply-prebuilt.ps1` from Windows PowerShell.
It verifies the prepared hashes, installs the app, refreshes quota metadata, captures native UI snapshots and opens the updated notch.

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

Keys: `Tab` / `1-3` switch tabs, `↑↓` / `jk` select, `r` refresh, `s` start the selected account's stopped instance, `c` cost mode, `t` / `g` change the usage range and grouping, `?` help, `q` quit.
You can also click tabs, cards and **[Start]** with the mouse.
Colors use the 16 ANSI colors of your terminal theme, and `NO_COLOR` turns them off.

The menu bar app accepts `--demo`, plus `--window` to open the full window at launch.

### The Windows notch

The notch sits at the top centre of your main display.
Hover it to open it; move away and it closes.
Click it, or click the tray icon, to pin it open until you click somewhere else.
It has four pages, shown as dots at the bottom (hover the dots to see them as icons):

- **Overview**: one row per account with its 5-hour and weekly bars, time to reset and pace.
- **Accounts**: the full card for each account, as in the macOS popover, with every limit, its instances and **Start** buttons.
- **Usage**: tokens and estimated cost for 24 hours to 90 days, by provider, model or agent, with a daily chart.
- **Settings**: notifications, start with Windows, hide in full screen, minimal notch, refresh intervals, and every source found on this PC.

Switch pages with the dots or arrows, the mouse wheel with `Shift`, or `←` `→` and `1`–`4` while pinned.
`R` refreshes and `Esc` closes.
When a limit crosses 80% or 95%, or resets, the notch drops a short message instead of a toast.
It steps aside for full-screen games, videos and slides, and then uses a normal Windows notification.
The tray icon shows the lowest percentage left; right-click it for the menu.
The notch draws only while something moves, so it uses no CPU when idle.

`UsageTrayNotch.exe` accepts `--demo`, `--open` (open pinned at launch) and `--snapshot <dir>`, which renders every state to PNG for design review and exits.

**Fast by design.**
All apps open on the last snapshot from the local database, so there is no wait. Opening or focusing the UI does not trigger a refresh.
At the scheduled interval, or when you press Refresh, fresh numbers load in the background: each probe runs in parallel, a spinner (`⟳ syncing` in the terminal) marks the accounts being updated, and each card changes as soon as its own probe returns.

**Provider logos.**
The apps show each provider's logo using the icon of the matching installed app: on a Mac `Claude.app`, `Codex.app` or `ChatGPT.app`, and `Antigravity.app`; on Windows the Claude, Codex (ChatGPT) and Antigravity apps from the Start menu.
They read them at runtime, so the repository ships no brand artwork.
If an app is not installed, a colored dot or initial is shown instead.

**Reading a bar.**
The fill is how much of the limit is used.
The vertical line marks how far through the 5-hour or weekly window you are.
If the fill is left of the line, the limit will last until it resets.
The pill on the right shows the time until reset.

## What it reads, and from where

| Source | macOS | Linux / WSL | Windows |
|---|---|---|---|
| Claude CLI | `~/.claude`, `~/.claude-*`; identity from `.claude.json` (`~/.claude.json` for the default dir) | same, plus `.credentials.json` as the "signed in" marker | `%USERPROFILE%\.claude`, plus running WSL distros |
| Claude desktop | `~/Library/Application Support/Claude*/plan-usage-history.json` | — | `%LOCALAPPDATA%\Claude-Data\claude_*`, `%APPDATA%\Claude`, `%USERPROFILE%\ClaudeProfiles\*\UserData` |
| Codex | `~/.codex`, `~/.codex-*` with `auth.json` | same | same, plus `Documents\Codex\Profiles\*\codex-home` and running WSL distros |
| Antigravity | `agy` on `PATH` or in `~/.local/bin`; `~/.gemini/antigravity*/conversations` | same | `agy` in running WSL distros; IDE conversations for token history |
| Grok: Grok Bot | `~/Library/Application Support/Grok Bot` | `${XDG_CONFIG_HOME:-~/.config}/Grok Bot` | `%APPDATA%\Grok Bot` |
| Grok: Cursor | `cursor-agent` on `PATH`, `~/Library/Application Support/Cursor` | CLI and `${XDG_CONFIG_HOME:-~/.config}/Cursor` | CLI, `%APPDATA%\Cursor`, plus CLI in running WSL distros |
| Grok: CLI | `~/.grok`, CLI on `PATH` or in `~/.grok/bin` | same | `%USERPROFILE%\.grok`, plus CLI in running WSL distros |

- **Claude limits** come from `claude` in stream-json mode with the `get_usage` control request, run once per config dir.
  Reset badges distinguish Fable and full resets, with each grant's expiry shown on hover.
  Badges with no resets left are hidden.
  The terminal also prints expiry details below each account and in `--once` output.
  Reset status is read separately with that profile's existing OAuth login; no reset is consumed.
- **Codex limits** come from `codex app-server` (`account/rateLimits/read`).
  Banked-reset tooltips list each credit's expiry, including separate dates when multiple credits are available.
  If detail data is unavailable, the tooltip says so instead of estimating an expiry.
  If that fails, they fall back to the newest rollout file.
  On Windows without `codex` on `PATH`, the copy the Codex desktop app keeps in `%USERPROFILE%\.codex` is used.
- **Antigravity limits** come from `agy -p /usage --output-format json`.
- **Grok limits**: Grok Bot, Cursor and the Grok CLI draw on one shared xAI plan quota, so they show as one Grok card with a chip per source.
  - The weekly percentage comes from Grok Bot's schema-v2 `weekly-usage.cache` persistence blob, for the account Grok Bot is signed in to.
    Only filenames decoding to that exact quota key (and the account slot) are opened; other blobs, secrets and conversation data are skipped.
    It keeps the app's original read time and reset time; open Grok Bot's **Usage & Billing** to refresh its cache.
    Signed-out, invalid or expired quota data never becomes a zero-percent bar.
  - Cursor names the account and plan through `cursor-agent about --format json`; it exposes no quota percentage.
  - The Grok CLI keeps no local copy of the quota (`grok usage <session-id>` reports session tokens, not plan quota).
  - UsageTray never sends a model prompt to either CLI.
- **Token history** comes from `projects/**/*.jsonl` (Claude), `sessions/**/*.jsonl` (Codex) and the Antigravity conversation DBs.
  Files are scanned incrementally.
- **WSL from Windows**: only distros that are already running are read, because touching a stopped one would boot it.
  One script finds every config dir and each CLI's path, then probes run with `wsl.exe --exec`, never through a shell.

The same account seen in several places (CLI, desktop, WSL) becomes one card, keyed by organization id (Claude) or account id (Codex).
Each card lists its instances as chips, for example `CLI ● up` or `Desktop ○ off`.
A stopped instance gets a **Start** button.

**Privacy**

- Claude reset status uses the existing profile's OAuth token read from its local credentials file or its matching macOS Keychain item.
  UsageTray never refreshes, copies to disk, or logs that token, and never consumes a reset.
  Other provider logins continue to be handled by their CLIs.
- It never sends a prompt, so checking limits uses no quota.
- From Antigravity databases it decodes only token counts, model names and timestamps.
  Conversation text is never stored or logged; a test checks this.
- Direct network requests read Claude reset status, the LiteLLM price catalog, and the USD→IDR rate from frankfurter.dev.

Costs are estimates, not what your plan bills.
Grok has no token-history collector yet.
Modes: USD at API prices (LiteLLM, first-party providers), Codex credits (`crates/core/data/codex-credit-rates.json`), IDR (fetched rate or a manual "Rupiah per US dollar"), or tokens only.

## Device history and AI Dashboard import

Choose **Device** on the Usage page to compare Mac, Windows and Linux.
WSL usage belongs to its Windows computer.
New transcript records are tagged automatically; `USAGETRAY_DEVICE` can override the device label.
Existing records are migrated without deleting history.

Import the dashboard HTML (or its exported `usage-data` JSON) on each computer that needs the combined history:

```sh
usagetray --import-dashboard /path/to/ai-dashboard/usage/index.html --device windows --mac-before 2026-10-26
usagetray --usage --range all --group device --mode tokens --json
```

`--device` identifies the source computer, not the computer running the import.
`--mac-before` explicitly attributes earlier days to Mac; omit it for a single-device snapshot.
For a Linux dashboard use `--device linux`, and for a Mac dashboard use `--device mac`.
Imports are local and repeatable; usage data is never uploaded to GitHub.
There is no automatic cross-computer synchronization.

For each device, day, provider and model, the dashboard snapshot replaces overlapping transcript counts through its collection time.
Transcript records after that time remain additive.
Imported rows appear as AI Dashboard when grouped by agent because daily snapshots do not preserve agent identities.
Daily snapshots have no event times: a range boundary includes or excludes the whole imported day, so use the daily chart or `--range all` for exact snapshot totals.
Cache-inclusive providers (Codex, Gemini and Cline) have cached input subtracted once, and reasoning is not added to output again.
Keep the original source timezone when importing history from another machine.

## Data

| Platform | Location |
|---|---|
| macOS | `~/Library/Application Support/UsageTray` |
| Linux / WSL | `${XDG_DATA_HOME:-~/.local/share}/usagetray` |
| Windows | `%LOCALAPPDATA%\UsageTray` |

The directory holds `usage-tray.db` (SQLite in WAL mode, shared safely by the app and the terminal app), `litellm-prices.json` and `usage-tray.log`.
The Windows app also keeps its own switches (hide in full screen, minimal notch) in `windows.json`; "Start with Windows" is the `Run` registry value itself.
Snapshots are kept for 60 days.
Override the location with `USAGETRAY_DATA_DIR`.

Auto-refresh runs only after the selected interval has elapsed since the last completed refresh, whether the UI is open or closed. A manual refresh starts a new interval; restarting the app preserves the last refresh time. With no previous refresh, the first launch fetches usage automatically.
Choose 1, 2 or 3 hours in Settings (default: 1 hour); in the terminal press `b` on the Settings tab.
The header always shows when the last refresh ran and when the next one is due, and while a refresh runs it shows "Updating 3 of 7 sources" with a progress bar.
Token scans run with the scheduled or manual refresh. Previous minute-based settings migrate to the 1-hour default.
Notifications fire at 80% and 95% used (once per window cycle) and when an exhausted limit resets.

## Build

Requires stable Rust 1.87 or newer.

```sh
cargo build --release -p usagetray-tui                 # target/release/usagetray
cargo xtask bundle-macos                               # dist/UsageTray.app (macOS)
cargo build --release -p usagetray-windows             # target\release\UsageTrayNotch.exe (Windows)
cargo test --workspace && cargo clippy --workspace --all-targets -- -D warnings && cargo fmt --check
```

For a single static Linux binary that runs on any distro and in WSL, build with `--target x86_64-unknown-linux-musl`.
TLS uses rustls with `ring`, which needs no C crypto toolchain.

The Windows app icon is drawn in code: `cargo xtask icon` regenerates `crates/windows/assets/usagetray.ico`.
When the clone lives in WSL, `scripts/wsl-win.sh <cargo args>` mirrors it to an NTFS folder and runs the Windows `cargo.exe` there, for example `scripts/wsl-win.sh build --release -p usagetray-windows`.

Workspace layout:

```
crates/core      discovery, liveness, probes, parsers, store, pricing, pace, alerts, scheduler
crates/tui       the `usagetray` binary (ratatui + crossterm)
crates/macos     the menu bar app (objc2 + AppKit)
crates/windows   the notch app (windows-rs: Win32, Direct2D, DirectWrite, DirectComposition)
xtask            app bundling and signing, Windows icon
```

## Next steps

- Bring the notch design to the macOS app.
- Detect Windows desktop instances from inside WSL (`/mnt/c/Users/<user>`, `tasklist.exe`).

## License

MIT. The way limits are read follows [T3 Code](https://github.com/pingdotgg/t3code) (MIT); see `NOTICE`.
