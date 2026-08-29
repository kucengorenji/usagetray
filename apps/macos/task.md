# task.md — Dropover Clone

The **live** task list: open bugs and what's next. `TASKS.md` is the
historical log of T0.1–T4.6 (all done, all committed); it isn't being added
to any more. Design rationale lives in `design.md`.

**Status as of 2026-08-29** — branch `feature/foundation`, Fase 5 complete
through `ca6859f`.

- ✅ `./build.sh` succeeds; the build now verifies the *product's* signature
  and says so when it came out ad-hoc
- ✅ 94 unit tests pass, 0 failures
- ✅ SwiftLint and SwiftFormat both clean
- ⚠️ **The signing certificate has never been created on this machine.**
  `security find-identity -v -p codesigning` reports 0 valid identities, so
  every build — including the current one — is ad-hoc, and Accessibility +
  Input Monitoring stop applying on each rebuild while System Settings keeps
  showing the switches on. Nothing in the code can fix this; it needs
  `./scripts/create-signing-cert.sh` run once. **This is the reason the shake
  gesture doesn't work**, not the recognizer.

Definition of done, unchanged: build succeeds + tests green + surgical diff
+ one commit per task.

---

## Fase 5 — Done

- [x] **T4.7** — one code identity for both build paths (`Signing.xcconfig`
      read by Xcode *and* `build.sh`, identity resolved before `xcodebuild`),
      plus a post-build check that says outright when the product is ad-hoc,
      and `CodeSignature.isAdHoc` saying the same at runtime.
- [x] **T5.1 — the vanishing drop.** Three ways of asking for a shelf gave
      three different answers about which shelf was meant: the hotkey and
      menu bar item opened `shelves.first`, shake opened the most recent
      unpinned one, and a drop onto the menu bar icon or the notch created a
      brand-new one. Files dropped on the menu bar icon landed on a new
      shelf, and clicking that same icon afterwards opened the *empty
      default* — the drop looked lost. Everything now goes through
      `ShelfManager.shelfToReopen`, the status menu lists the open shelves so
      none can become unreachable, and `pendingDropCount` stops a shelf being
      discarded while a drop is still loading onto it.
- [x] **T5.2 — B-1 + B-2.** "Move to Folder…" required `stagedURL` instead of
      `resolvedURL`, so it can no longer move the user's original file; the
      staging completion cleans up after itself when its item has gone; and
      orphaned staging directories are swept at launch.
- [x] **T5.3 — B-9.** The shake cooldown no longer hands the next gesture a
      free reversal from a direction up to 1.5 s old.
- [x] **T5.4 — B-3 + B-4 + B-5.** The hotkey always re-registers (a failed
      first registration used to make every later rebind a silent no-op),
      rejects a modifier-less combo that would swallow a key system-wide,
      cancels on Esc, and names keys from the real keyboard layout. The
      status menu shares that formatter instead of hardcoding "Opt + Space",
      and now lives in its own file.
- [x] **T5.5 — B-6 + B-7 + B-8 + B-10.** Pending saves flush on quit; the
      selection follows the store; archives expire after a week; Settings
      shows the staging path actually in use.

## Fase 5 — Remaining

- [ ] **T5.6 — run `./scripts/create-signing-cert.sh`** (needs a real user at
      the keyboard: it writes to the login keychain and macOS asks for
      authorisation). Then `tccutil reset Accessibility com.mikelrisyad.dropover-clone`,
      the same for `ListenEvent`, rebuild, and grant both once more. The
      build stops printing its ad-hoc warning when this has worked.
- [ ] **T5.7 — verify by hand what tests can't reach.** Everything in Fase 5
      is covered by unit tests except the AppKit seams: drop on the menu bar
      icon → click it again → the files are still there; drag a large folder
      in and immediately pick "Move to Folder…"; rebind the hotkey to a taken
      combo and check the pane says so.
- [ ] **T5.8 — decide what to do about `Signing.xcconfig`.** It's committed
      and machine-specific, and `build.sh` rewrites it in place, so it will
      churn in the diff on any machine without the certificate. Either
      gitignore it and generate it from a template, or leave it and accept
      the noise.
- [ ] **T5.9 — nothing runs the linters.** No CI, no hooks; `build.sh`
      doesn't call them. T5.4 shipped a compile error past a green-looking
      check for exactly this reason (SwiftFormat's `--self remove` stripped a
      `self.` an os.Logger autoclosure required). A pre-commit hook or a
      `--lint` step in `build.sh` would have caught it.
- [ ] **T5.10 — `CODE_SIGN_STYLE: Automatic` alongside an explicit
      `CODE_SIGN_IDENTITY`** is a contradiction; with a manual identity it
      should be `Manual`. It only passes today because
      `CODE_SIGNING_REQUIRED=NO` makes every signing failure non-fatal.

## Fase 6 — Parity gaps (not bugs)

Deliberate omissions, listed so they aren't rediscovered as bugs. Also in
README's "Known limitations".

- [ ] Extra shelves don't survive a quit — only the default shelf is
      persisted (`ShelfManager`'s doc comment has the reasoning).
- [ ] Pinned shelves aren't listed in the menu bar, so a pinned shelf that's
      been closed can't be reopened from there.
- [ ] Changing the staging directory needs a restart and doesn't migrate
      what's already staged.
- [ ] "Drag the whole shelf" is a lazy zip of the collapsed card's stack, not
      true simultaneous multi-item drag. It also can't represent a
      text-or-links-only shelf, which fails with "No file items to compress".
- [ ] Drag-out always copies; Dropover's ⌥/⌘ copy-vs-move modifiers (Tip #9)
      aren't implemented.
- [ ] The notch target only exists on a screen that has a notch — no
      top-edge fallback for external monitors.

## Fase 7 — Hardening (nothing here is blocking)

- [ ] No UI-level tests at all: every trigger path (shake → panel, drop →
      item, drag-out) is verified by hand. The pure pieces are well covered;
      the AppKit seams aren't covered at all.
- [ ] `deinit` on `CursorShakeDetector` / `GlobalHotkeyManager` is
      unreachable in practice (both are singletons) — harmless, but it means
      teardown has never actually run.
- [ ] The app is unsandboxed and unnotarized by necessity (event tap +
      arbitrary file staging). Fine for local use; it's the wall between this
      and anything distributable.
