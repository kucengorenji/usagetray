# mediaremote-adapter, vendored

Upstream: https://github.com/ungive/mediaremote-adapter
Commit: 14eed9389241d06e29f7326c19e9ebc6ec8a5f36 (2026-11-11)
Licence: BSD 3-Clause (`LICENSE`, shipped inside the app bundle).

Why it is here: since macOS 15.4 only Apple-entitled binaries can read
MediaRemote's now-playing data. `/usr/bin/perl` is one; the script loads this
framework into it and streams JSON on stdout (`docs/roadmap/v1-notch.md` D12).

What is copied: `include/`, `src/adapter`, `src/private`, `src/utility`,
`bin/mediaremote-adapter.pl`. Not the test client or the CMake build — the
framework is built by the `MediaRemoteAdapter` target in `project.yml` and
embedded in the app *without* being linked.

Updating: replace these files from a newer upstream commit, update the commit
above, and check the `stream` output format against `NowPlayingStream`'s
tests.
