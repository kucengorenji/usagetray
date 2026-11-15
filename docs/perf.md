# Performance

Measured on 2026-10-30, Apple Silicon Mac, release build (`lto = "fat"`, `codegen-units = 1`, `strip`, `panic = "abort"`), against real data:

- 2 Claude, 2 Codex and 1 Antigravity account.
- About 4.2 GB of transcripts: 1.6 GB Claude, 2.1 GB Codex, 0.5 GB Antigravity.

The "menu bar app", `UsageTray.app` and popover rows measure the earlier Rust menu bar app, which the notch app replaced in 1.0.0 (`docs/merge-plan.md`).
The notch app has not been measured yet.

| Metric | Target | Measured | How |
|---|---|---|---|
| Terminal app start from cache, then exit | < 100 ms | 30 ms (median of 10; includes an incremental scan) | `time usagetray --usage --range 24h` |
| Terminal app RSS while idle | < 20 MB | 21.5 MB | `ps -o rss` on the interactive UI after 45 s |
| Terminal app CPU while idle | ~0% | 0.0% (0.12 s CPU in 45 s, including the first refresh) | `ps -o %cpu,time` |
| Menu bar app RSS while idle | < 30 MB | 35 MB settled; 54–59 MB during the first full token scan | `ps -o rss` |
| Menu bar app CPU while idle | ~0% | 0.0% | `ps -o %cpu` |
| `usagetray` binary (stripped, arm64) | < 10 MB | 4.9 MB | `ls -l target/release/usagetray` |
| `UsageTray.app` | < 20 MB universal | 12 MB arm64-only (app + bundled CLI); a universal build is roughly double | `du -sh dist/UsageTray.app` |
| First token scan | < 5 s for 1 GB | 1.5 s for 4.2 GB (3.1 B tokens) | first `usagetray --usage` |
| Incremental token scan | < 200 ms | 36 ms | second `usagetray --usage` |
| Popover click → shown | < 50 ms | 32 ms on repeat clicks; 110–160 ms for the first open after launch (700 pt two-column popover, pre-rendered from snapshot) | `USAGETRAY_TRACE=1 UsageTray --popover` |
| Refresh all accounts | about the slowest probe | 6.5–7.9 s total; `agy /usage` alone takes 4.0 s and Claude about 3–5 s | `time usagetray --once` |

## Misses

- **Menu bar app RSS (35 MB vs 30 MB).** AppKit alone is about 25 MB. On top of that come a tokio runtime with 2 workers, the rayon pool used by the token scan, and the macOS allocator keeping freed scan buffers. Possible fixes: give the scan a smaller rayon pool, or run the first scan in the `usagetray` helper process.
- **Universal app size.** Two architectures plus the bundled CLI come to about 24 MB. Dropping the bundled CLI from the app (the installer puts it in `~/.local/bin` anyway) would bring it to about 12 MB.
- **Terminal app RSS (21.5 MB vs 20 MB).** This is within noise of the target.

Peak RSS of `usagetray --once` shows about 350 MB in `/usr/bin/time -l`. That number includes the `claude`, `codex` and `agy` child processes it waits for. UsageTray itself stays at about 14 MB (`usagetray --usage`, no probes).

## Windows notch app

Measured on 2026-11-02, Windows 11, release build, 1080p at 100%, real data (2 Claude, 2 Codex, 1 Antigravity account across desktop apps and WSL, 1.2 B tokens in the last 7 days).

| Metric | Measured | How |
|---|---|---|
| `UsageTrayNotch.exe` | 5.4 MB | file size |
| Private memory, idle after the first refresh and token scan | 25 MB (working set 64 MB, mostly shared system DLLs) | `Get-Process` |
| CPU while idle | 16 ms in 60 s (the periodic state publish) | `TotalProcessorTime` |
| CPU for one open animation | about 0.2 s on WARP, 0.08 s on the GPU | demo data, second launch opens the running notch |
| Draw time per animation frame | 0.5 ms average, 3 ms worst | `USAGETRAY_TRACE=1` |
| Private memory with `USAGETRAY_RENDERER=gpu` | 67–73 MB | same, NVIDIA driver |
| Refresh all accounts, Windows and WSL | about 11 s | `usagetray --once` on Windows |
