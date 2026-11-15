# UsageTray

See how much of each AI plan you have left: every Claude, Codex, Antigravity and Grok account signed in on your machine, with no extra login.

- **`usagetray`** is a terminal app for macOS, Linux, WSL and Windows.
  It has an interactive UI plus `--once`, `--json` and `--usage` output.
- **UsageTray.app** is a macOS notch app (SwiftUI and AppKit, `apps/macos`).
  The notch opens into Home, Music, Usage and Tray tabs, warns when a limit runs low, and keeps files you drop on it; the menu bar shows the lowest percentage left.
  It grew out of Dropsini 6.0, a notch app for files and media, and takes over its shelves, Tray and settings on first launch.
- **UsageTray for Windows** is a notch at the top of your screen (Win32, Direct2D and DirectComposition, no webview).
  Closed, it shows the lowest percentage left and one bar per account.
  Hover it and it opens into pages for every account, token usage and cost, and settings.

All three share one Rust core (`crates/core`) and one local database; the macOS app reaches it through `crates/ffi`.
How the macOS app came together, from the earlier Rust menu bar app and Dropsini, is in `docs/merge-plan.md`.

## Platforms

What each app does today.

| Feature | macOS | Windows | Terminal |
|---|---|---|---|
| **Usage and limits** | | | |
| Limits for every account | ✅ notch Usage tab | ✅ notch | ✅ |
| Closed-notch quota warning | ✅ | ✅ | — |
| Menu bar or tray icon with the lowest percentage | ✅ | ✅ | — |
| Token usage and cost report | ✅ report window | ✅ | ✅ |
| Notifications at 80% / 95% and on reset | ✅ | ✅ | ✅ |
| Auto-refresh interval | ✅ | ✅ | ✅ |
| Start a stopped instance | ✅ | ✅ | ✅ |
| **From Dropsini** | | | |
| Tray for files in the notch | ✅ | — | — |
| Now Playing | ✅ | — | — |
| Shake shelf and ⌥Space | ✅ | — | — |
| Quick Look | ✅ | — | — |
| **System** | | | |
| Launch at login | ✅ | ✅ | — |
| Hide in full screen | ✅ | ✅ | — |
| Accounts in WSL | — | ✅ running distros | ✅ inside WSL |

Update this table in every PR that changes a feature.

## Install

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
Before the first build, `scripts/create-signing-cert.sh` makes a local signing certificate (or reuses Dropsini's), so those grants survive rebuilds.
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

### The macOS notch

Hover the notch to peek, click it to open; a file dragged to it opens the Tray.
The tab pill under the open notch switches between **Home** (what's playing, the limits closest to running out, the Tray), **Music**, **Usage** (every account's limits, with **Start** for a stopped instance) and **Tray**.
Closed, the notch shows a limit at or below 20% left, and a used-up one even while music plays.
The menu bar icon shows the lowest percentage left; its menu lists every account and opens the usage report.
Settings → Notch → Look switches between Liquid Glass and the classic black notch.

`UsageTray.app` accepts `--demo`, plus `--report` or `--settings` to open those windows at launch.
`usagetray://notch/usage` (or `home`, `music`, `tray`) opens the notch on a tab.

### The Windows notch

The notch sits at the top centre of your main display.
Hover it to open it; move away and it closes.
Click it, or click the tray icon, to pin it open until you click somewhere else.
It has four pages, shown as dots at the bottom (hover the dots to see them as icons):

- **Overview**: one row per account with its 5-hour and weekly bars, time to reset and pace.
- **Accounts**: the full card for each account, with every limit, its instances and **Start** buttons.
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
The apps show each provider's logo using the icon of the matching installed app: on a Mac `Claude.app`, `Codex.app` or `ChatGPT.app`, `Antigravity.app` and `Grok Bot.app`; on Windows the Claude, Codex (ChatGPT) and Antigravity apps from the Start menu.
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
| Grok | CLI: `~/.grok*` sessions and billing logs; Bot: `~/Library/Application Support/Grok Bot*/sand-client-persistence` | CLI logs | CLI logs; Bot: `%APPDATA%\Grok Bot*\sand-client-persistence` |

- **Claude limits** come from `claude` in stream-json mode with the `get_usage` control request, run once per config dir.
- **Codex limits** come from `codex app-server` (`account/rateLimits/read`).
  If that fails, they fall back to the newest rollout file.
  On Windows without `codex` on `PATH`, the copy the Codex desktop app keeps in `%USERPROFILE%\.codex` is used.
- **Antigravity limits** come from `agy -p /usage --output-format json`.
- **Grok** reads the CLI's logged `creditUsagePercent` and Grok Bot's cached weekly percentage and reset time. Bot caches are selected by the active account slot, with separate quota pools for teams. Readings retain the original timestamp; open Grok Bot to update an old cache. Each CLI profile has its own key. Link clients sharing a quota with `profiles.json` (below).
- **Token history** comes from `projects/**/*.jsonl` (Claude), `sessions/**/*.jsonl` (Codex), the Antigravity conversation DBs and Grok's `sessions/**/updates.jsonl`.
  Files are scanned incrementally.
- **WSL from Windows**: only distros that are already running are read, because touching a stopped one would boot it.
  One script finds every config dir and each CLI's path, then probes run with `wsl.exe --exec`, never through a shell.

The same account seen in several places (CLI, desktop, WSL) becomes one card, keyed by organization id (Claude) or account id (Codex).
Each card lists its instances as chips, for example `CLI ● up` or `Desktop ○ off`.
A stopped instance gets a **Start** button.

### Account profiles

Providers stay in this order: Claude, Codex, Antigravity, Grok. Usage changes update the bars without moving cards. Inside a card, 5-hour limits precede weekly limits. The header still highlights the lowest remaining quota.

For clients without a common account identifier, create `profiles.json` in UsageTray's data directory (see **Data**). Use the account `key` values from `usagetray --json` to explicitly link clients that share the same quota pool:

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

Restart UsageTray after editing the file. Profiles appear in file order within each provider; unlisted accounts follow by title. A profile appears only when it has an observation. UsageTray uses the newest reading for a shared pool, keeps the original timestamps and history, and never adds percentages together. Unlisted accounts and team pools stay separate. Account keys may appear only once, and must match the profile's provider; invalid files produce a startup error. This file contains labels and account identifiers, never credentials.

**Privacy**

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
On macOS it also holds the notch app's shelves and Tray (`shelves.json`, `tray.json`), the files on them (`Staging/`) and zipped drag-outs (`Archives/`); the app's other settings are in the `dev.kucengorenji.usagetray` defaults.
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
cargo build --release -p usagetray-windows             # target\release\UsageTrayNotch.exe (Windows)
cargo test --workspace && cargo clippy --workspace --all-targets -- -D warnings && cargo fmt --check
```

The macOS app is an Xcode project in `apps/macos`; `apps/macos/build.sh` builds it to `apps/macos/build/UsageTray.app` (see its README).
It reaches core through `crates/ffi` (UniFFI): `scripts/build-xcframework.sh` builds that into the Swift package in `crates/ffi/swift` (add `--debug` for a faster build), and `swift test` there runs the Swift side against demo data.
It needs Xcode and XcodeGen as well as Rust.

For a single static Linux binary that runs on any distro and in WSL, build with `--target x86_64-unknown-linux-musl`.
TLS uses rustls with `ring`, which needs no C crypto toolchain.

The Windows app icon is drawn in code: `cargo xtask icon` regenerates `crates/windows/assets/usagetray.ico`.
When the clone lives in WSL, `scripts/wsl-win.sh <cargo args>` mirrors it to an NTFS folder and runs the Windows `cargo.exe` there, for example `scripts/wsl-win.sh build --release -p usagetray-windows`.

Workspace layout:

```
crates/core      discovery, liveness, probes, parsers, store, pricing, pace, alerts, scheduler
crates/ffi       core for Swift (UniFFI), plus the UsageTrayCore Swift package in crates/ffi/swift
crates/tui       the `usagetray` binary (ratatui + crossterm)
crates/windows   the notch app (windows-rs: Win32, Direct2D, DirectWrite, DirectComposition)
xtask            the Windows icon, the workspace version
apps/macos       the macOS notch app (Swift, SwiftUI and AppKit); see its README
```

## Next steps

- Detect Windows desktop instances from inside WSL (`/mnt/c/Users/<user>`, `tasklist.exe`).

## License

MIT. The way limits are read follows [T3 Code](https://github.com/pingdotgg/t3code) (MIT); see `NOTICE`.
