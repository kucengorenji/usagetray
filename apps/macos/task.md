# task.md — Dropover Clone

The **live** task list: open bugs and what's next. `TASKS.md` is the
historical log of T0.1–T4.6 (all done, all committed); it isn't being added
to any more. Design rationale lives in `design.md`.

**Status as of 2026-08-29** — branch `feature/foundation`, 7 phases of work
committed through `7755be9`.

- ✅ `./build.sh` succeeds (Release, signed with the local `DropoverCloneDev`
  identity)
- ✅ 73 unit tests pass, 0 failures
- ⚠️ Uncommitted work in the tree: the Xcode-vs-`build.sh` signing-identity
  fix (`Signing.xcconfig`, `project.yml`, `build.sh`,
  `scripts/create-signing-cert.sh`) plus `CodeSignature.swift` and the
  ad-hoc warnings that use it. See T5.0.

Definition of done, unchanged: build succeeds + tests green + surgical diff
+ one commit per task.

---

## Fase 5 — Open bugs

Found by reading the current tree, not by running the UI; each names the
file and line it lives at. Ordered by how much damage it does.

### 🔴 B-1 — "Move to Folder…" can move the user's original file

`ShelfItem.resolvedURL` (`Models/ShelfItem.swift:47`) falls back to the
original source `url` while background staging is still in flight.
`ShelfView.moveToFolder` (`Views/ShelfView.swift:222`) hands that straight to
`FileManager.moveItem`. Drop a large file or folder and pick "Move to
Folder…" before the copy finishes and the app relocates the user's **actual**
file out of its real location, then removes the row — with no way back.

`ShelfStore.rename` already guards against exactly this (it re-reads
`items[index].stagedURL` and no-ops when it's nil, with a comment explaining
why); `moveToFolder` never got the same treatment.

*Fix:* require `stagedURL` before moving, and either disable the menu item or
show "still copying…" until it lands.

### 🟠 B-2 — clearing a shelf mid-copy orphans the staged file

`ShelfStore.remove`/`clear` (`Models/ShelfStore.swift:33`, `:39`) call
`removeStaged(itemID:)` immediately, but `stageFileAsync`
(`Models/ShelfStore.swift:86`) may still be running on the utility queue. It
then re-creates `Staging/<uuid>/` and writes the copy into it. The item is
already gone from `items`, so nothing will ever call `removeStaged` for that
id again — the copy is unreachable and permanent. Repeats every time,
unbounded.

*Fix:* have staging check the item is still present before writing (or record
cancelled ids and re-delete after the copy returns), plus a sweep at launch
for staging directories with no matching item.

### 🟠 B-3 — rebinding the hotkey is a no-op if the first registration failed

`GlobalHotkeyManager.register` only restarts monitoring
`if hotKeyRef != nil` (`Services/GlobalHotkeyManager.swift:55`).
`RegisterEventHotKey` fails when the combo is already claimed by another app,
and that path only logs (`:86`). So: ⌥Space is taken at launch → the hotkey
is dead → the user records a new combo in Settings → it's saved to
UserDefaults and shown in the pane, but never registered. Nothing works until
the app is relaunched, and nothing on screen says why.

*Fix:* always `startMonitoring()` on rebind, and surface a failed
registration in the Settings pane instead of only in the log.

### 🟠 B-4 — the hotkey recorder accepts a combo with no modifiers

`HotkeyRecorderView.RecorderNSView.keyDown` captures whatever key is pressed,
modifiers or not. Recording a bare `A` registers `A` as a global hotkey, and
Carbon then swallows that key **system-wide, in every app**, until it's
rebound or Dropover Clone quits. There's also no Esc-to-cancel once recording
has started.

*Fix:* reject a capture with no modifier (and probably reject bare Space
too), let Esc cancel, and say so in the pane.

### 🟡 B-5 — rebound keys display as "Key 12"

`HotkeyRecorderControl.keyName(for:)`
(`Views/HotkeyRecorderView.swift:95`) maps five key codes and falls through to
`"Key \(keyCode)"` for everything else, so rebinding to ⌥D reads "⌥Key 2".

*Fix:* resolve the character from the current keyboard layout via
`UCKeyTranslate` / `TISCopyCurrentKeyboardLayoutInputSource`, keeping the
hardcoded names for the keys that have no printable character.

### 🟡 B-6 — Settings shows the wrong staging path after a restart

`chooseStagingFolder` appends `"DropoverClone Staging"` for display
(`Views/SettingsView.swift:161`), but the `@State` initializer reads the
override raw (`:13`). So it's right until you quit, then the pane shows
`/chosen/folder` while `ShelfStagingService` actually uses
`/chosen/folder/DropoverClone Staging`.

*Fix:* derive the displayed path from the same expression the service uses —
ideally by making that a shared static on `ShelfStagingService`.

### 🟡 B-7 — the last change before quitting can be lost

`ShelfPersistenceService.save` is fire-and-forget on a private queue
(`Services/ShelfPersistenceService.swift:43`) and there's no
`applicationWillTerminate` flush. Quit right after a drop, rename or delete
and that write may never land.

*Fix:* a synchronous flush from `applicationWillTerminate`.

### 🟡 B-8 — stale ids left in the selection

`ShelfStore.remove` doesn't prune `ManagedShelf.selectedItemIDs`, and the
hover ✕ path (`onDelete`) never clears it either — only the multi-select
branch of `deleteSelectionOrJust` does (`Views/ShelfView.swift:198`). The
detail header's "n selected" subtitle can then count items that no longer
exist.

*Fix:* intersect the selection with the live item ids whenever the store
changes.

### 🟡 B-9 — one spurious reversal after every shake cooldown

`ShakeGestureRecognizer.feed` returns at the cooldown guard
(`Services/ShakeGestureRecognizer.swift:68`) *before* it updates
`lastDirection`, so the first sample after the 1.5 s cooldown expires is
compared against a direction up to 1.5 s old. In practice it makes the shake
right after a shake very slightly easier to trigger.

*Fix:* clear `lastDirection` when entering (or leaving) cooldown. It's a
pure function with an existing test file — cheap to prove.

### 🟡 B-10 — archives are never cleaned up

Every Compress action and every whole-shelf drag-out writes a new zip into
`~/Library/Application Support/DropoverClone/Archives`
(`Services/InstantActionsService.swift:53`) and nothing ever deletes them.
Deliberately not the temp directory (the OS would sweep an archive the user
hasn't moved yet), so it needs its own expiry.

*Fix:* age out archives older than N days at launch.

---

## Fase 5 — Tasks

- [ ] **T5.0 — commit the pending signing fix.** The working tree carries the
      Xcode-vs-`build.sh` identity fix and `CodeSignature` unreviewed and
      uncommitted. Verify (`./build.sh`, then check
      `codesign -d -r- build/DropoverClone.app` and DerivedData's product
      report the same requirement), then commit as T4.7. Everything else here
      is built on top of it.
- [ ] **T5.1 — B-1 + B-2**: staging-lifecycle correctness. One task; both are
      the same async-copy race seen from two sides, and both touch
      `ShelfStore` + `ShelfStagingService`. Tests: move-before-staged no-ops;
      clear-before-staged leaves nothing behind.
- [ ] **T5.2 — B-3 + B-4 + B-5**: make the hotkey pane honest. Always
      re-register, require a modifier, allow Esc, show a real key name,
      surface a failed registration.
- [ ] **T5.3 — B-7 + B-8 + B-9 + B-10**: the small correctness batch. Each is
      a few lines; B-9 and B-8 get unit tests, B-7 and B-10 don't have a
      sensible one.
- [ ] **T5.4 — B-6** plus a pass over Settings: the staging path is the only
      wrong thing in that pane, but it's worth confirming nothing else there
      drifts from what the services actually do.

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
