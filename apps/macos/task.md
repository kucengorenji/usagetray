# task.md — Dropover Clone

The live task list. `PRD.md` says what we're building and what "done" means;
`design.md` says how it's built and why. `TASKS.md` is the frozen historical
log of T0.1–T4.6 and is not added to any more.

**Status:** 2026-08-29 · branch `feature/foundation` · last commit `d1caa77`
· build clean · 125 tests green, 0 expected-failures outstanding · SwiftLint
+ SwiftFormat clean · PRD §7.1–§7.5 all met.

**Definition of done, per task:** build succeeds + tests green + lint clean +
surgical diff + one commit.

---

## Where we actually are

| PRD ref | Area | State |
|---|---|---|
| C1 | Shake | ✅ Fixed and verified against recordings — `design.md` §10.7 |
| C1 | Hotkey / menu bar / notch | ✅ |
| C2 | Receive a drop | ✅ |
| C3 | Drag out | ✅ (P1.7 copy-vs-move missing) |
| C4 | Shelf lifecycle | ✅ |
| C5 | Persistence | ✅ |
| X1 | Permissions & signing | ✅ Solved — certificate-based, survives rebuilds |
| X2 | Observability | ✅ Diagnostics window + `clockRatio` guard |
| Q2 | Realistic tests | ✅ 12-gesture recorded corpus |
| Q4 | Commit gate | ❌ Absent |

The next three phases are ordered so that **we can see what we're doing
before we change what we're doing.**

---

## Fase 6 — See the failure (X2, Q1) ✅

- [x] **T6.1–T6.3** — `ShakeDiagnostics` counters, the Shake Diagnostics
      window, and `ShakePipeline` reporting all six observable stages. This
      is what ended the guessing: `clockRatio` read 41.671 and settled a
      question that documentation, reasoning and a green suite had all got
      wrong.

## Fase 7 — Record reality (Q2) ✅

- [x] **T7.1** — `ShakeTraceRecorder` writes the raw event stream to JSON,
      started and labelled from the diagnostics window.
- [x] **T7.2** — twelve traces captured: 2 shakes, 9 drags, 1 mislabelled.
      In `DropoverCloneTests/Traces/`.
- [x] **T7.3** — `ShakeTrace.replay` and `.resampled(to:)`, so one recorded
      gesture can be judged at 60, 125 and 1000 Hz.

## Fase 8 — Fix the algorithm (C1.1–C1.3, Q5) ✅

- [x] **T8.0** — `CGEvent.timestamp` is nanoseconds; the mach conversion was
      inflating every interval 41.67x.
- [x] **T8.1** — stroke-based recognizer: direction sampled per 6pt of
      travel, strokes bounded to 25–400pt, reversals counted inside a 0.6s
      window. Every threshold from the corpus.
- [x] **T8.2** — sensitivity maps onto `requiredReversals` (3…5), the first
      version of the slider that changes anything.
- [x] **T8.3** — rate invariance proven against resampled recordings.
- [x] **T8.4** — square-wave tests retired.
- [ ] **T8.5** — say in Settings that shake needs a mouse button held (C1.4).
      Still only a code comment, and it is the first thing a user gets wrong.
- [ ] **T8.6** — re-record `diagonal-shake`. The existing trace is a drag by
      every measure (median stroke 1509pt, one direction change per 0.7s), so
      nothing currently proves diagonal shakes work.
- [ ] **T8.7** — confirm by hand that the rewrite feels right in use, and
      that the slider is legible from the UI rather than only from a test.

## Fase 9 — Stop the bleeding (Q4)

Small, and every item here has already cost real time once.

- [ ] **T9.1 — Pre-commit hook**: `swiftformat --lint`, `swiftlint`, and the
      test suite. A compile error reached a commit because SwiftFormat's
      `--self remove` stripped a `self.` an `os.Logger` autoclosure needed,
      and nothing ran before the commit.
- [ ] **T9.2 — `Signing.xcconfig` churn.** It's committed, machine-specific,
      and rewritten in place by `build.sh`. Either gitignore it and generate
      from a template, or accept the diff noise — but decide.
- [ ] **T9.3 — Audit remaining real-data reach in tests** (Q3). T5.6 fixed
      `ShelfManager` and the archive sweep; `ShelfStagingService.shared` is
      still a singleton pointing at the real staging directory.
- [ ] **T9.4 — A persisted "Later" hides the permission prompt entirely.**
      After a `tccutil reset` the app goes silent with no alert — correct by
      design, baffling in practice. Re-prompt when a permission goes from
      granted back to missing.

## Fase 10 — Parity, re-derived from Dropover 5.2.5

Re-ordered on 2026-08-29 after reading the shipped app's public bundle
metadata (`PRD.md` §10). Ordered by value per unit of work, not by Dropover's
tip numbering.

- [ ] **T10.1 — Modifier key as a second trigger** (P1.8). Hold ⇧ (or ⌃/⌘)
      while dragging and a shelf opens. Dropover ships this **on by default**,
      alongside shake. The event tap already sees the flags, so this is
      small — and four sessions were lost to shake being the only gesture
      path, which is the argument for having a second one that needs no
      recognition at all.
- [ ] **T10.2 — Adding-files behaviour as a setting** (P1.9). Dropover's
      three options: *Add to Last Active Shelf* (what T5.6 made us do),
      *Add to Visible Shelf*, *Create new shelf for each file* (what we did
      before T5.6). We have the two ends already; this is exposing the
      choice.
- [ ] **T10.3 — Copy vs. move on drag out** (P1.10, Tip #9). Dropover keeps
      both as first-class file operations (`file_op_copy`, `file_op_move`).
      Small and mechanical.
- [ ] **T10.4 — Reopen last closed shelf** (P1.12) and **Close all shelves**
      (P1.13). Cheap, and the first is the natural completion of the
      status-menu shelf list from T5.1.
- [ ] **T10.5 — New shelf from clipboard** (P1.11, Tip #3). The item
      initialisers and hotkey infrastructure already exist.
- [ ] **T10.6 — Default shelf position** (P1.14): near cursor, four corners,
      centre. `PanelPlacement` already holds the geometry; this is a
      preference and two more cases.
- [ ] **T10.7 — Per-shelf keyboard actions** (P1.15). Dropover registers
      `close`, `quickLook`, `clearContents`, `copyContents`, `pasteContents`,
      `actionMenu`. We have Esc and Space; the rest is wiring.

## Fase 11 — Bigger parity (P2)

- [ ] **T11.1 — Dock to a screen edge**, retract, snap (P2.1). The largest
      single item: new placement modes, edge hit zones, and a retracted
      state.
- [ ] **T11.2 — Name, icon and colour per shelf** (P2.2). Rename exists;
      icon and colour are new, and colour is what makes several open shelves
      tellable apart.
- [ ] **T11.3 — Persist every shelf** (P2.3), not only the default. Now that
      the status menu lists shelves, session-only extras are the odd part.
- [ ] **T11.4 — Action menu / command bar** (P2.4), with actions grouped
      Image / Text / Share / Other.
- [ ] **T11.5 — Move item to a new shelf** (P2.6).

## Fase 12 — Local integrations (P3)

None of these needs a network. They were previously dismissed alongside the
cloud features; the bundle shows they are a much cheaper class.

- [ ] **T12.1 — Services menu entry** (`Add to Dropover Clone`).
- [ ] **T12.2 — `dropoverclone://` URL scheme.**
- [ ] **T12.3 — Share extension.**
- [ ] **T12.4 — App Intents / Shortcuts**: add files, get files from the
      current shelf, new shelf from clipboard, reopen last shelf.

## Backlog — known, unscheduled

- Whole-shelf drag is a lazy zip, not true simultaneous multi-item drag; it
  fails outright on a text-or-links-only shelf ("No file items to compress").
- The notch target only exists on a screen that has a notch — no top-edge
  fallback for external displays. (Dropover ships notch-highlight behaviour
  options, so it treats the notch as a first-class target too.)
- Changing the staging directory needs a restart and doesn't migrate what's
  already staged.
- No UI-level tests at all; every AppKit seam is verified by hand.
- `deinit` on the two singletons is unreachable, so teardown has never run.

## Out of scope, and now specific about why

From the teardown (`PRD.md` §10.3), two of these had been underestimated
rather than decided:

- **Folder monitoring** is a rules engine — begins-with / contains /
  ends-with / greater-than over file name, extension, size, kind and date,
  with nested-subfolder and case-sensitivity options. Not a weekend.
- **Custom scripts / actions** is a scripting host with an output folder.
- Everything cloud (Dropover Cloud, S3, Drive, OneDrive, Dropbox, Imgur,
  iCloud links, expiry, presigned URLs, ACLs), licensing, and telemetry stay
  out permanently: this app has no network code and will keep none.
