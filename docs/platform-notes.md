# Platform notes

Findings from the spike on 2026-10-30 (macOS 27, Apple Silicon; Claude Code 2.1.314, codex-cli 0.164.0, agy 1.4.5).
Each finding lists the command that proves it.

## 1. Claude `get_usage` with Keychain login and non-default config dirs

Works for both `~/.claude` and `~/.claude-work`, with the token in the Keychain. UsageTray reads that login for the usage endpoint and never writes it.

```sh
( printf '%s\n' '{"type":"control_request","request_id":"init","request":{"subtype":"initialize"}}' \
                '{"type":"control_request","request_id":"usage","request":{"subtype":"get_usage"}}'; sleep 12 ) |
  CLAUDE_CONFIG_DIR=$HOME/.claude-work DISABLE_AUTOUPDATER=1 claude --output-format stream-json --verbose \
  --input-format stream-json --strict-mcp-config --no-session-persistence --setting-sources "" \
  --no-chrome --disable-slash-commands | jq -c 'select(.type=="control_response")'
```

- **`CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` must not be set.** With it, `get_usage` returns `rate_limits: null`. The original spec listed this variable; it was dropped.
- The new-style `limits[]`, `spend`, `extra_usage` and `seven_day_breakdown` all sit inside `rate_limits`, next to the old `five_hour` and `seven_day`.
- For the default `~/.claude`, the live identity file is `~/.claude.json` in `$HOME`. A stale `~/.claude/.claude.json` with `oauthAccount: null` can also exist. Non-default dirs keep `.claude.json` inside the dir.
- An inherited `CLAUDE_CONFIG_DIR` (for example from a shell alias or a running Claude Code session) would point the default-dir probe at another account, so UsageTray removes it for that probe.
- **The usage endpoint allows about one request per login every 15 minutes** (2026-12-22, CLI 2.1.347). A second request seconds after a good one gets a 429, sometimes with `Retry-After: 3600`, and `get_usage` then returns `rate_limits: null`. UsageTray reads windows and reset grants in one request, at most every 15 minutes per login across all its processes, and runs the CLI only to refresh an expired login. `claude --debug-file <file>` shows the status as `fetchUtilization`.

## 2. Claude desktop `plan-usage-history.json`

Found in `~/Library/Application Support/Claude/` and `~/Library/Application Support/Claude-Blue/`. The format is as specified: `t` in milliseconds, `org`, `u.fh`, `u.sd`.

```sh
jq -c '{n: (.samples|length), last: .samples[-1]}' ~/Library/Application\ Support/Claude*/plan-usage-history.json
```

Extra profiles are separate `.app` copies whose `Contents/MacOS/<name>` shell script runs the real binary with `--user-data-dir=<dir>`:

```sh
cat "/Applications/Claude Blue.app/Contents/MacOS/ClaudeBlue"
```

Liveness: a process with `--user-data-dir=<dir>` on its command line. Helper processes carry it for the default profile too. Launcher: the `.app` whose script names that dir, or `Claude.app` for the default `Claude` dir. `Claude-3p` has no history file and is skipped.

## 3. Codex

`codex` is on `PATH` (`~/.local/bin`). The ChatGPT desktop app bundles its own copy at `/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex`, which UsageTray uses as a fallback.

```sh
( printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"usage_tray","title":"UsageTray","version":"0.1.0"},"capabilities":{"experimentalApi":true}}}' \
  '{"jsonrpc":"2.0","method":"initialized"}' '{"jsonrpc":"2.0","id":2,"method":"account/read","params":{}}' \
  '{"jsonrpc":"2.0","id":3,"method":"account/rateLimits/read","params":null}'; sleep 8 ) |
  CODEX_HOME=$HOME/.codex codex app-server | jq -c 'select(.id==2 or .id==3)'
```

- `account/read` has no `workspaceName`. The account id is in `rateLimits` → `accountId` and in `account/read` → `workspaceRouting.chatgptAccountId`. Two workspaces can share one email, so the subtitle shows `workspace <id prefix>`.
- A home without `auth.json` (`~/.codex-personal`) answers `account: null`, plus an error for rate limits. It is not listed as an instance.
- Rollout `token_count` events now also carry `cache_write_input_tokens`.

## 4. Antigravity

`agy` is at `~/.local/bin/agy`; conversations are at `~/.gemini/antigravity/conversations/*.db` (plus some `.pb`, ignored). `agy -p /usage --output-format json` matches the spec and takes about 4 s.

- Opening the DBs with `mode=ro` failed with "unable to open database file"; `mode=ro&immutable=1` works.
- Usage messages are at generation `1 → 4` (retries `1 → 17 → 2`) and step `9` (retries `28 → 2`), as specified.
- The display name is in generation field 21 (for example `Claude Opus 4.6 (Thinking)`) and the slug in field 19, so the `MODEL_IDS` table from the Windows repo is not needed. Unnamed ids show as `agy-model-<id>` with "no price".

```sh
sqlite3 "file:$HOME/.gemini/antigravity/conversations/<id>.db?mode=ro&immutable=1" .tables
```

## 5. AppKit menu bar (objc2)

- `NSStatusItem` with a template SF Symbol (`gauge.with.needle`) and a text title works.
- `NSPopover` (transient) anchors to the status button.
- The app is `LSUIElement` with `Accessory` activation, so it has no Dock icon.
- Opening the popover shows a view built in advance from the last snapshot. Measured from click to shown: about 85 ms in a release build. A refresh starts in the background when the data is older than 60 s, and each account shows a spinner until its probe returns.
- Bars mark how far through the 5-hour or weekly window you are with a vertical line, T3 style, and show the time to reset in a pill.
- The CLI inside the bundle lives in `Contents/Helpers/usagetray`, because on a case-insensitive APFS volume `MacOS/usagetray` would overwrite `MacOS/UsageTray`.
- Notifications use `osascript` (`display notification`) from both frontends; `UNUserNotificationCenter` needs a notarized bundle to be reliable.
- **Not checked:** popover placement on several monitors and under the notch. This session had no screen-recording permission. Layout was reviewed instead through `UsageTray --snapshot <dir>`, which renders the popover and every window tab in light and dark mode to PNG.

## 6. Builds

TLS uses `ring` instead of aws-lc-rs, so static musl and Windows ARM builds need no CMake or C crypto toolchain.
CI runs `fmt`, `clippy -D warnings` and the tests on Linux, macOS and Windows, all green.

## 7. Windows (2026-11-02)

Windows 11 with Smart App Control on, two 1080p displays at 100%, an NVIDIA GPU, WSL 2 Ubuntu.
Accounts: Claude in two desktop profiles and two WSL config dirs, Codex in the desktop app (two profiles) and two WSL homes, `agy` in WSL.

- **`wsl.exe -- <cmd>` re-parses the command line with the user's login shell.**
  With zsh as the login shell, the old `wsl.exe -d <distro> -- bash -lc '<script>'` wrapper lost its quoting, and every WSL probe failed with "process exited without a response".
  Probes now run `wsl.exe -d <distro> --cd ~ --exec env PATH=<cli dir>:... KEY=VALUE <cli> <args>`, which never goes through a shell.
- **A login `bash` does not see CLIs that `.zshrc` puts on `PATH`**, such as `codex` under nvm.
  One `sh` script per running distro (`--exec sh -c`) prints `$HOME`, every config dir and each CLI's absolute path, so nothing depends on shell startup files.
  `PATH` for a probe starts with the CLI's own directory, so a Node CLI finds its `node`.
- **`agy` lives in WSL** (`~/.local/bin/agy`, data in `~/.gemini/antigravity-cli`), so it is probed through `wsl.exe` like the others.
  On Windows, `~/.gemini/antigravity/conversations` belongs to the Antigravity IDE and is read for token history only.
- **Codex on Windows** has no `codex` on `PATH`; the desktop app keeps a full `codex.exe` in `%USERPROFILE%\.codex\.sandbox-bin`, and the newest copy is used.
  Extra desktop profiles made by a `Codex - <Name>` launcher live in `Documents\Codex\Profiles\<Name>\codex-home` and open through their Start menu shortcut.
- **Claude desktop profiles** in `ClaudeProfiles\<name>\UserData` are labelled by `<name>` and opened through their `Claude (<name>)` shortcut.
  The default Store install opens through `shell:AppsFolder\Claude_<publisher>!Claude`.
  It runs without `--user-data-dir`, so it counts as running when a `claude.exe` from that package has neither `--user-data-dir` nor `--type=`.
- **Placeholder cards.**
  When a WSL probe failed once, the passive rollout reading created a `codex:instance:...` card that stayed after the live probe started working.
  A live reading now removes its instance's placeholder.
- **Smart App Control** can refuse to run an executable for about a second after it is written, while it checks it ("An Application Control policy has blocked this file").
  The same file runs a moment later, so `install.ps1` retries.
- **NTFS is case-insensitive**, so the notch app is `UsageTrayNotch.exe`; `UsageTray.exe` would replace the terminal app's `usagetray.exe` in `target\release`.

### The notch

- Win32 popup with `WS_EX_NOREDIRECTIONBITMAP`, drawn with Direct2D into a premultiplied composition swap chain on a DirectComposition visual, so the shape has real per-pixel transparency.
- Rendering uses WARP (Direct3D's software rasteriser) by default.
  With the GPU, the NVIDIA user-mode driver and shader compiler added about 45 MB of private memory and 17 threads; the notch draws a few frames now and then, so the GPU gains nothing visible.
  `USAGETRAY_RENDERER=gpu` switches to the graphics card.
- A composition swap chain does not block on vertical blank, so animation frames are paced with `DwmFlush`.
  Without it the notch drew about 170 frames per second while moving.
- The shadow is blurred once into a small bitmap and drawn as nine slices; the open page is drawn once into a bitmap while the shape animates.
  Together these took an open animation from about 1.1 s to about 0.2 s of CPU on WARP.
- Motion is one spring on a 0–1 reveal value; size, fades and shadow all derive from it, so the shape and its content never drift apart.
  Opening overshoots softly (damping 0.8); closing is critically damped, so it never dips below the closed size.
  Height changes while open have their own spring, pages crossfade, the open page scales with the shape's width while it grows, and the first frame of a motion steps one frame instead of the time since the last motion.
- A window region limits hit testing to the notch (and its shadow while open), so the rest of the top edge stays clickable.
- `SetCapture` and `ReleaseCapture` send `WM_MOUSELEAVE` although the pointer has not moved, so hover decisions read `GetCursorPos`.
- Calling `SetForegroundWindow` from inside a click handler makes `WM_ACTIVATE` arrive re-entrantly, and it was lost.
  Pinning now activates from a posted message and also installs a low-level mouse hook while pinned, so a click anywhere else always closes the notch.
- Provider logos come from `IShellItemImageFactory` on `shell:AppsFolder\<AppUserModelID>` (Store apps) or the installed `.exe`.
- `UsageTrayNotch.exe --snapshot <dir>` renders every state at 100% and 150% to PNG, which is how the layout was reviewed.
- `USAGETRAY_TRACE=1` writes open, close, activation and per-animation frame times to `trace.log` in the data folder.

## Not tested on this machine

- Linux and macOS for the changes above (CI covers both).
- The notch on a display scaled above 150%, and with the taskbar at the top of the screen.
