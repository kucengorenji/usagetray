# UsageTray

See how much of each AI plan you have left: every Claude, Codex, Antigravity and Grok account signed in on your machine, with no extra login.

| App | Platform | Interface |
|---|---|---|
| **UsageTray.app** | macOS | Notch with Home, Music, Usage and file Tray tabs |
| **UsageTray for Windows** | Windows | Notch with Home, Music, Usage, Report and Settings pages |
| **`usagetray`** | macOS, Linux, WSL, Windows | Interactive terminal UI, text and JSON output |

All three share one Rust core and a local SQLite database on each device.
The macOS notch app already combines UsageTray's account monitoring with Dropsini's files and media features.
It takes over Dropsini's shelves, Tray and settings on first launch.

[Install](#install) · [Use](#use) · [Features](#product-checklist) · [Sources](#what-it-reads-and-from-where) · [Data](#data) · [Build](#build)

## Install

### macOS, Linux and WSL

Needs [Rust](https://rustup.rs) (stable 1.87+) and the CLIs you already use (`claude`, `codex`, `agy`).
The macOS app also needs Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
git clone https://github.com/kucengorenji/usagetray.git
cd usagetray
./install.sh          # terminal app → ~/.local/bin/usagetray
./install.sh --app    # macOS: also the notch app → /Applications/UsageTray.app
```

Update: `git pull && ./install.sh` (add `--app` on macOS).
`--app` quits Dropsini if it is running, so its data can move over.
macOS sees the app as new, so grant Accessibility and Input Monitoring again if you use the shake gesture.
Run `./scripts/create-signing-cert.sh` before the first macOS build to create a local signing certificate (or reuse Dropsini's), so those grants survive rebuilds.
Uninstall: `./install.sh --uninstall` (keeps your data; add `--purge` to delete it).

### Windows

From the clone in PowerShell, with Rust and the MSVC toolchain:

```powershell
.\install.ps1               # notch app and terminal app → %LOCALAPPDATA%\Programs\UsageTray
.\install.ps1 -Uninstall    # keeps your data; add -Purge to delete it
```

The installer needs no administrator rights.
It adds a Start menu shortcut, an entry in Settings > Apps, and the install folder to your user `PATH` for `usagetray`.
It replaces the earlier Tauri build of UsageTray if that is installed.
Update with `git pull; .\install.ps1`.

## Product checklist

`[x]` means implemented in this repository; `[ ]` means not implemented on that platform.
These describe the current source; an older installed binary may differ.

### Shared usage features

- [x] Claude, Codex, Antigravity and Grok accounts, with stable provider ordering and profile / workspace disambiguation when accounts share an email.
- [x] Multi-profile discovery across custom dot-folders (`.claude-*`, `.codex-*`, `.grok-*`), active terminal env vars (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `GROK_HOME`) and `AgentMemoryBank/kit/profiles.conf`.
- [x] Cached limits on open, background refresh, progress and manual refresh.
- [x] Refresh every 5, 10, 15, 30 or 45 minutes, or 1, 2 or 3 hours.
- [x] Warnings at 80% / 95% used and on exhausted-limit reset.
- [x] Reset-grant badges with counts, status and expiry details on hover.
- [x] Token totals, estimated cost and daily charts.
- [x] Reports grouped by provider, model, agent or device, from 24 hours through all history.
- [x] Repository-owned cross-device token history through committed per-device JSON files.
- [x] Usage needs no app open: CLI sources are probed directly; cards show no Start button.
- [x] Settings lists every source with an active dot, and offers Start only for a stopped source whose account has nothing else running.
- [x] Global rules (`AGENTS.md`) quick-open and per-agent symlink / Markdown pointer status checks across profiles.

<details>
<summary><strong>macOS features</strong></summary>

- [x] Home, Music, Usage and file Tray tabs; Settings and Report in separate windows.
- [x] Icon tabs beside the camera notch, with prewarmed keep-alive tabs, directional transitions and sideways swipe.
- [x] Home quota rings for each account's short and weekly limits.
- [x] Home reset-count badges only for remaining grants, with per-kind status and expiry details on hover; empty badges stay hidden.
- [x] Warning / exhausted icons at the top right of Home rings for short or weekly limits.
- [x] Global rules (`AGENTS.md`) header button and per-account symlink badges in Usage, with an in-notch hover card listing unlinked profiles.
- [x] Push upward against the display edge, spring feedback, then click to open.
- [x] Ordinary hover and unarmed clicks leave the notch closed.
- [x] Now Playing artwork, previous / play / next controls and seeking.
- [x] YouTube Music Up Next queue and track selection.
- [x] Animated visualizer while playing.
- [ ] Visualizer driven by actual audio levels.
- [x] Compact YouTube Music player on Home, including while paused.
- [ ] Shuffle and repeat controls in Music.
- [x] Liquid Glass blur or solid black appearance.
- [x] Critically damped open/close transitions, a fixed glass backdrop, and fades when hiding or showing a display's notch.
- [x] File Tray, drag-and-drop, shake shelves and rebindable ⌥Space.
- [x] Quick Look, file actions, watched folders and custom actions.
- [x] Automatic / main / all-display placement, plus pinning to the Mac built-in or first external display.
- [x] Fullscreen hiding per display, including VLC and same-app window resizing; other displays stay available.
- [x] Launch at login and a fallback menu bar icon when the pinned display is disconnected.
- [x] Optional menu bar icon with the lowest quota remaining.
- [ ] Discover Windows WSL accounts from macOS.

</details>

<details>
<summary><strong>Windows features</strong></summary>

- [x] Home, Music, Usage, Report and Settings pages inside the notch.
- [x] Icon navigation centred at the top of the notch.
- [x] Home quota rings, alert/reset badges and a mini music player.
- [x] Global rules (`AGENTS.md`) header button and per-account symlink / pointer badges in Usage, with hover tooltips and click-to-open.
- [x] Push upward against the display edge, spring feedback, then click to open.
- [x] Ordinary hover and unarmed clicks leave the notch closed.
- [ ] Pinning the notch to a specific display role (built-in vs external) instead of all monitors.
- [x] Now Playing artwork, previous / play / next controls and seeking.
- [x] Shuffle and repeat when supported by the media session.
- [x] YouTube Music Up Next queue and track selection through UI Automation.
- [x] Audio-driven visualizer through WASAPI loopback.
- [x] Translucent black or solid appearance, plus minimal closed-notch mode.
- [ ] Liquid Glass / background blur.
- [ ] File Tray, drag-and-drop shelves, shake shelves and Quick Look.
- [ ] Watched folders and custom file actions.
- [x] Notch on all monitors, fullscreen hiding and launch at login.
- [x] System tray icon with the lowest quota remaining.
- [x] Read Claude, Codex, Antigravity and Grok accounts from the Windows desktop apps and the CLIs installed for PowerShell; WSL distros are not probed.

</details>

The terminal app supports limits, reports, notifications, refresh settings, global rules status (`o` to open `AGENTS.md`), passive Windows discovery from inside WSL, and instance launching.
Update this checklist whenever a change adds or removes a feature.

## Use

### Terminal

```sh
usagetray                         # interactive UI
usagetray --once                  # text summary, then exit
usagetray --json                  # full state as JSON
usagetray --usage --range 7d      # token usage and estimated cost (24h, 7d, 30d, 90d, all)
usagetray --usage --group agent --mode idr --json
usagetray --demo                  # labelled demo data, touches nothing
```

The exit code is non-zero when no account could be read.

Keys: `Tab` / `1-3` switch tabs, `↑↓` / `jk` select, `r` refresh, `s` (Settings tab) start a stopped source, `o` open global rules (`AGENTS.md`), `c` cost mode, `t` / `g` change the usage range and grouping, `?` help, `q` quit.
You can also click tabs and cards with the mouse.
Colors use the 16 ANSI colors of your terminal theme, and `NO_COLOR` turns them off.

### The macOS notch

Push the pointer upward against the screen's top edge over the notch.
After a short amount of upward travel, it springs out to show that it is ready; click and release to open Home.
Ordinary hover, sideways travel along the menu bar and clicks before that feedback do not open it.
Moving away lets it settle closed.
The topmost screen coordinate remains clickable, including when macOS delivers that click through the menu bar.
Accessibility actions, keyboard/URL entry points and file drops remain available without an edge push.
Reduced Motion removes the spring movement while preserving the ready state.

### The Windows notch

The notch appears at the top centre of every connected display.
Push the pointer upward against the screen's top edge over the notch to make it spring out, then click and release to open it.
Ordinary hover, sideways travel along the top edge and unarmed clicks leave it closed.
Move away, click outside, or press `Esc` to close it.
Click the system tray icon to open or dismiss it directly.
Its top-centred icon navigation opens Home, Music, Usage, Report and Settings.
Home combines quota rings and a mini player; Music includes the player and YouTube Music queue; Usage shows account cards; Report shows token totals, cost and daily charts.
Settings includes fullscreen hiding, startup, transparency, minimal mode, media, live visualizer and refresh intervals.

Switch pages with the icons, Shift-wheel, or arrow/number keys while pinned.
`R` refreshes and `Esc` closes.
Quota warnings drop a short message from the notch, with normal Windows notifications while fullscreen.
The tray icon shows the lowest remaining percentage; right-click it for the menu.

`UsageTrayNotch.exe` accepts `--demo`, `--open` and `--snapshot <dir>` for design-review PNGs.

### Refresh behavior

All apps open on the last snapshot from the local database.
Opening or focusing the UI does not trigger a quota refresh.
At the scheduled interval, or when you press Refresh, fresh numbers load in the background: each probe runs in parallel, a spinner (`⟳ syncing` in the terminal) marks the accounts being updated, and each card changes as soon as its own probe returns.

### Provider logos

The apps show each provider's logo using the icon of the matching installed app: on a Mac `Claude.app`, `Codex.app` or `ChatGPT.app`, `Antigravity.app` and `Grok Bot.app`; on Windows the Claude, Codex (ChatGPT) and Antigravity apps from the Start menu.
They read them at runtime, so the repository ships no brand artwork.
If an app is not installed, a colored dot or initial is shown instead.

### Reading a bar

The fill is how much of the limit is used.
The vertical line marks how far through the 5-hour or weekly window you are.
If the fill is left of the line, the limit will last until it resets.
The pill on the right shows the time until reset.

## What it reads, and from where

| Source | macOS | Linux / WSL | Windows |
|---|---|---|---|
| Claude CLI | `~/.claude`, `~/.claude-*`, `CLAUDE_CONFIG_DIR`, `profiles.conf`; identity from `.claude.json` | same, plus `.credentials.json` as the "signed in" marker | `%USERPROFILE%\.claude*`, `CLAUDE_CONFIG_DIR`, `profiles.conf`, plus running WSL distros |
| Claude desktop | `~/Library/Application Support/Claude*/plan-usage-history.json` | `~/.config/Claude*/plan-usage-history.json` (plus `/mnt/c/Users/*` from WSL) | `%LOCALAPPDATA%\Claude-Data\claude_*`, `%APPDATA%\Claude`, `%USERPROFILE%\ClaudeProfiles\*\UserData` |
| Codex | `~/.codex`, `~/.codex-*`, `CODEX_HOME`, `profiles.conf` (`auth.json` or Keychain) | same (plus passive `/mnt/c/Users/*` rollouts from WSL) | same, plus `Documents\Codex\Profiles\*\codex-home` and running WSL distros |
| Antigravity | `agy` on `PATH` or in `~/.local/bin`; `~/.gemini/antigravity*/conversations` | same | `agy` on the Windows `PATH` or `%LOCALAPPDATA%\agy\bin`; local SSH `agy*.cmd` wrappers in `%USERPROFILE%\.local\bin`; IDE conversations for token history; extra accounts via `%PROGRAMDATA%\UsageTray\snapshots\agy-*.json` |
| Grok | CLI: `~/.grok*` (`GROK_HOME`) sessions and billing logs; Bot: `~/Library/Application Support/Grok Bot*/sand-client-persistence` | CLI logs (plus `/mnt/c/Users/*` Bot caches and CLI logs from WSL) | CLI logs (native and running WSL distros); Bot: `%APPDATA%\Grok Bot*\sand-client-persistence` |
| Global rules | `~/Developer/AgentMemoryBank/AGENTS.md` and symlinks in `.claude*/CLAUDE.md`, `.codex*/AGENTS.md`, `.gemini/GEMINI.md`, `.grok*/AGENTS.md`, `.agents/AGENTS.md`, `.cursorrules`, `.config/opencode/AGENTS.md` | same (plus `/mnt/c/Users/*/Developer/AgentMemoryBank` fallback in WSL) | `%USERPROFILE%\Developer\AgentMemoryBank\AGENTS.md` (or WSL bank pointer) and symlinks / Markdown pointers |

- **Claude limits** come from `claude` in stream-json mode with the `get_usage` control request, run once per config dir.
  When the CLI is signed out or rate limited, Claude Desktop's newer percentages keep the reset times and reset grants of the last CLI probe until they pass or expire; the last grant status and the 429 wait are kept in `claude-resets.json` in the data directory (no credentials).
- **Codex Desktop and the Antigravity app** share the login of their CLI (`~/.codex`, `agy`), so one probe reads both and the source chip says `CLI + Desktop`.
- **Codex limits** come from `codex app-server` (`account/rateLimits/read`).
  If that fails, they fall back to the newest rollout file.
  On Windows without `codex` on `PATH`, the copy the Codex desktop app keeps in `%USERPROFILE%\.codex` is used.
- **Antigravity limits** come from `agy -p /usage --output-format json`.
  On Windows, local SSH `agy*.cmd` wrappers in `%USERPROFILE%\.local\bin` (such as `agy2.cmd`) are probed live over local SSH; extra accounts without SSH can publish passive snapshots into `%PROGRAMDATA%\UsageTray\snapshots\agy-*.json` using `scripts\install-agy-snapshot-task.ps1`.
- **Grok** reads the CLI's logged `creditUsagePercent` and Grok Bot's cached weekly percentage and reset time.
  Bot caches are selected by the active account slot, with separate quota pools for teams.
  Readings retain the original timestamp; open Grok Bot to update an old cache.
  Each CLI profile has its own key.
  Link clients sharing a quota with `profiles.json` (below).
- **Token history** comes from `projects/**/*.jsonl` (Claude), `sessions/**/*.jsonl` (Codex), the Antigravity conversation DBs and Grok's `sessions/**/updates.jsonl`.
  Files are scanned incrementally.
- **Windows reads only Windows sources**: the desktop apps and the CLIs installed for PowerShell.
  WSL distros are never probed, so a CLI used only inside WSL does not show up; readings saved from WSL earlier stay as history.

The same account seen in several places (CLI, desktop) becomes one card, keyed by organization id (Claude) or account id (Codex).
Each card lists its instances as chips, for example `CLI ● up` or `Desktop ○ off`.
Cards have no Start button: CLI sources are read without opening anything.
A card whose account has no source left on this machine shows **No active source**, linking to Settings.
Settings lists the sources with a green (active) or grey dot; **Start** appears only on a stopped source (Claude Desktop, a WSL distro) whose account has no other running source.

### Account profiles

Providers stay in this order: Claude, Codex, Antigravity, Grok.
Usage changes update the bars without moving cards.
Inside a card, 5-hour limits precede weekly limits.
The header still highlights the lowest remaining quota.

For clients without a common account identifier, create `profiles.json` in UsageTray's data directory (see [Data](#data)).
Use the account `key` values from `usagetray --json` to explicitly link clients that share the same quota pool:

```json
[
  {
    "name": "personal",
    "provider": "grok",
    "title": "Personal",
    "subtitle": "your personal account",
    "account_keys": ["grok:cli:grok-cli:/home/you/.grok", "grok:bot:YOUR_PERSONAL_SCOPE"]
  },
  {
    "name": "work",
    "provider": "grok",
    "title": "Work",
    "subtitle": "your work account",
    "account_keys": ["grok:bot:YOUR_WORK_SCOPE"]
  }
]
```

Restart UsageTray after editing the file.
Profiles appear in file order within each provider; unlisted accounts follow by title.
A profile appears only when it has an observation.
UsageTray uses the newest reading for a shared pool, keeps the original timestamps and history, and never adds percentages together.
Unlisted accounts and team pools stay separate.
Account keys may appear only once, and must match the profile's provider; invalid files produce a startup error.
Add `"hidden": true` to a profile to leave its accounts out of the list, for a login you keep but don't want to watch; its token history is still counted.
This file contains labels and account identifiers, never credentials.

### Privacy and cost estimates

- UsageTray never reads, refreshes or stores OAuth or API tokens, and never touches the Keychain or Credential Manager.
- It never sends a prompt, so checking limits uses no quota.
- From Antigravity databases it decodes only token counts, model names and timestamps.
  Conversation text is never stored or logged; a test checks this.
- Its only network requests are the LiteLLM price catalog and the USD→IDR rate from frankfurter.dev.

Costs are estimates, not what your plan bills.
Modes: USD at API prices (LiteLLM, first-party providers), Codex credits (`crates/core/data/codex-credit-rates.json`), IDR (fetched rate or a manual "Rupiah per US dollar"), or tokens only.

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

Auto-refresh runs only after the selected interval has elapsed since the last completed refresh, whether the UI is open or closed.
A manual refresh starts a new interval; restarting the app preserves the last refresh time.
With no previous refresh, the first launch fetches usage automatically.
Choose 5, 10, 15, 30 or 45 minutes, or 1, 2 or 3 hours in Settings (default: 1 hour); in the terminal press `b` on the Settings tab.
The header always shows when the last refresh ran and when the next one is due, and while a refresh runs it shows "Updating 3 of 7 sources" with a progress bar.
Token scans run with the scheduled or manual refresh.
A saved interval that is no longer offered migrates to the 1-hour default.
Notifications fire at 80% and 95% used (once per window cycle) and when an exhausted limit resets.

### Cross-device history in this repository

UsageTray reads its own transcripts and exports hourly token totals into `crates/core/data/usage/mac.json`, `windows.json` or `linux.json` after a scheduled or manual token scan.
Each platform writes only its own file and reads the other files.
Windows and WSL belong to the Windows bucket.
The original `crates/core/data/usage-history.json` remains a read-only historical baseline.
Repeated imports and overlapping local history are deduplicated by device, hour, provider and model.
There is no AI Dashboard or AgentMemoryBank dependency.
Only token counts, timestamps, provider/model and agent labels are exported; credentials, account identities and conversation text stay out.

The installers remember the clone location in `usage-repo.txt` beside the local database.
Otherwise keep the clone at `~/Developer/usagetray`, run from the clone, or set `USAGETRAY_REPO` to its absolute path.
Before pushing, refresh the token snapshot and commit the generated device file:

```sh
cargo run --locked -q -p usagetray-tui -- --usage --range all --group device --mode tokens
git add crates/core/data/usage/
git commit -m "Update device usage history"
git push
```

The same commands work in PowerShell from the Windows clone.
On the other device, `git pull` obtains the committed history; open Report (Device / All), restart, or press Refresh to import it.
A running report reloads when reopened or its range/group changes.
A rebuild is unnecessary for pulled JSON data once this version is installed.
Git only transfers committed snapshots: UsageTray does not silently commit, pull or push code.

## Build

Requires stable Rust 1.87 or newer.

```sh
cargo build --release -p usagetray-tui                 # target/release/usagetray
cargo build --release -p usagetray-windows             # target\release\UsageTrayNotch.exe (Windows)
cargo test --workspace && cargo clippy --workspace --all-targets -- -D warnings && cargo fmt --check
```

To build the macOS notch app without installing it:

```sh
(cd apps/macos && xcodegen generate && ./build.sh)
open apps/macos/build/UsageTray.app
```

The notch app in `apps/macos` reaches core through `crates/ffi` (UniFFI).
`scripts/build-xcframework.sh` builds it into the Swift package in `crates/ffi/swift` (add `--debug` for a faster build), and `swift test` there runs the Swift side against demo data.
It needs Xcode as well as Rust.

For a single static Linux binary that runs on any distro and in WSL, build with `--target x86_64-unknown-linux-musl`.
TLS uses rustls with `ring`, which needs no C crypto toolchain.

The Windows app icon is drawn in code: `cargo xtask icon` regenerates `crates/windows/assets/usagetray.ico`.
When the clone lives in WSL, `scripts/wsl-win.sh <cargo args>` mirrors it to an NTFS folder and runs the Windows `cargo.exe` there, for example `scripts/wsl-win.sh build --release -p usagetray-windows`.

Workspace layout:

```
crates/core      discovery, liveness, probes, parsers, store, pricing, pace, alerts, scheduler
crates/ffi       core for Swift (UniFFI), plus the UsageTrayCore Swift package in crates/ffi/swift
crates/tui       the `usagetray` binary (ratatui + crossterm)
crates/macos     legacy menu bar fallback (objc2 + AppKit)
crates/windows   the notch app (windows-rs: Win32, Direct2D, DirectWrite, DirectComposition)
xtask            app bundling and signing, Windows icon
apps/macos       UsageTray.app (Swift, SwiftUI and AppKit)
```

### Legacy macOS fallback

The earlier Rust menu bar app remains in `crates/macos` and can be installed with `./install.sh --legacy-app`.
It is a fallback for the current Swift notch app; installing either replaces `/Applications/UsageTray.app`.
Its `--demo` flag uses demo data, and `--window` opens the full window at launch.
`cargo xtask bundle-macos` builds this legacy app into `dist/UsageTray.app`.

The [merge plan](docs/merge-plan.md) records the integration stages and the criteria for removing the fallback.
The remaining cleanup is separate from the integration already shipped in the notch app.

## Next steps

- Retire the legacy macOS fallback after the merge plan's validation criteria are met.
- Live Windows desktop process status (`tasklist.exe`) from inside WSL (passive history and cache discovery under `/mnt/c/Users/<user>` is already supported).

## License

MIT. The way limits are read follows [T3 Code](https://github.com/pingdotgg/t3code) (MIT); see `NOTICE`.
