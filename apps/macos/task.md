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

## Fase 10 — Parity (P1)

Ordered by value per unit of work, not by Dropover's tip numbering.

- [ ] **T10.1 — Copy vs. move on drag out** (P1.7, Tip #9). Small, mechanical,
      used constantly.
- [ ] **T10.2 — New shelf from clipboard** (P1.10, Tip #3). Small; the item
      initializers and hotkey infrastructure already exist.
- [ ] **T10.3 — Persist extra shelves** (P2). Currently session-only by
      design; with the status-menu shelf list in place it now makes sense.
- [ ] **T10.4 — Dock a shelf to a screen edge** (P2, Tip #12). The largest
      remaining parity item: new placement modes and edge hit zones.

## Backlog — known, unscheduled

- Whole-shelf drag is a lazy zip, not true simultaneous multi-item drag; it
  fails outright on a text-or-links-only shelf ("No file items to compress").
- The notch target only exists on a screen that has a notch — no top-edge
  fallback for external displays.
- Changing the staging directory needs a restart and doesn't migrate what's
  already staged.
- No UI-level tests at all; every AppKit seam is verified by hand.
- `deinit` on the two singletons is unreachable, so teardown has never run.
