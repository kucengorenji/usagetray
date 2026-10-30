# Platform notes

Findings from the spike on 2026-10-30 (macOS 27, Apple Silicon; Claude Code 2.1.314, codex-cli 0.164.0, agy 1.4.5).
Each finding lists the command that proves it.

## 1. Claude `get_usage` with Keychain login and non-default config dirs

Works for both `~/.claude` and `~/.claude-work`, with the token in the Keychain. UsageTray never reads the Keychain.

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

## Not tested on this machine

- Linux, WSL and Windows native.
- WSL discovery from Windows (`wsl.exe -l --running`, `\\wsl.localhost\...`) and the `wsl.exe -d <distro> -- bash -lc` probe wrapper.
