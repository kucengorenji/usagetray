# task.md — Dropover Clone

The live task list. `PRD.md` says what we're building and what "done" means;
`design.md` says how it's built and why. `TASKS.md` is the frozen historical
log of T0.1–T4.6 and is not added to any more.

**Status:** 2026-08-29 · branch `feature/foundation` · last commit `3a1089a`
· build clean · 96 tests green · SwiftLint + SwiftFormat clean.

**Definition of done, per task:** build succeeds + tests green + lint clean +
surgical diff + one commit.

---

## Where we actually are

| PRD ref | Area | State |
|---|---|---|
| C1 | Shake | ❌ Broken — `design.md` §10 |
| C1 | Hotkey / menu bar / notch | ✅ |
| C2 | Receive a drop | ✅ |
| C3 | Drag out | ✅ (P1.7 copy-vs-move missing) |
| C4 | Shelf lifecycle | ✅ |
| C5 | Persistence | ✅ |
| X1 | Permissions & signing | ✅ Solved — certificate-based, survives rebuilds |
| X2 | Observability | ❌ Absent — the thing that cost the most |
| Q2 | Realistic tests | ❌ Absent — 96 green while C1 is broken |
| Q4 | Commit gate | ❌ Absent |

The next three phases are ordered so that **we can see what we're doing
before we change what we're doing.**

---

## Fase 6 — See the failure (X2, Q1)

Do this first. Every subsequent task is guesswork without it, which is the
mistake that produced §10.

- [ ] **T6.1 — `ShakeDiagnostics`.** A counter set the recognizer and the
      detector both write to: events received, events/sec, samples below the
      noise floor, strokes closed (with lengths), reversals counted, fires,
      and the reason the last sample was rejected. Off by default, enabled by
      a preference so no rebuild is needed to turn it on.
- [ ] **T6.2 — Surface it.** A "Shake Diagnostics" section in Settings
      showing those counters live, plus a periodic `os_log` summary. Target:
      shake a few times, read one line, know which of the twelve stages is
      dead.
- [ ] **T6.3 — Stage reporting for the whole pipeline.** Stages 1–6 (identity,
      both permissions, tap created, tap enabled, events arriving) each report
      state, so "nothing happened" always resolves to a named stage.

**Exit:** a single command answers "why didn't it fire?" for any of stages
1–12.

## Fase 7 — Record reality (Q2)

- [ ] **T7.1 — Trace capture.** A debug-only mode that writes the raw
      `(position, timestamp)` stream to a JSON file. Capture from this Mac at
      its real event rate.
- [ ] **T7.2 — Capture the corpus.** At minimum: a deliberate shake; a gentle
      shake; a slow drag of a slider; dragging a window; a normal
      Finder-to-Finder file drag; a diagonal shake. Check the traces into
      `DropoverCloneTests/Traces/`.
- [ ] **T7.3 — Trace-driven tests.** Replay each trace through the recognizer
      and assert fires / doesn't fire. Add a resampler so one trace can be
      replayed at 60 Hz, 125 Hz and 1000 Hz, asserting the verdict is
      identical (PRD §7.3).

**Exit:** PRD §7 criteria 1–3 are executable. Note the ordering: the traces
must be captured against the **current** recognizer, so they record what the
device really sends rather than what the new algorithm hopes for.

## Fase 8 — Fix the algorithm (C1.1–C1.3, Q5)

Only after Fase 7 can this be verified rather than believed.

- [ ] **T8.1 — Rewrite `ShakeGestureRecognizer` stroke-based**, per
      `design.md` §10.4. Keep it pure and AppKit-free.
- [ ] **T8.2 — Map sensitivity onto stroke amplitude** so the slider controls
      the gesture size in points (~80 pt at 0, ~25 pt at 1) and no hardcoded
      gate can dominate it (C1.3). Delete `minSpeed`/`minDistance`.
- [ ] **T8.3 — Prove rate invariance** against the resampled traces (Q5).
- [ ] **T8.4 — Retire the synthetic square-wave tests**, or keep them
      explicitly labelled as algebraic edge cases, never as evidence the
      feature works.
- [ ] **T8.5 — Say that shake needs a button held** (C1.4) in Settings, next
      to the sensitivity slider. It's currently only a code comment, and it's
      the first thing a user gets wrong.

**Exit:** PRD §7, all five criteria.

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
