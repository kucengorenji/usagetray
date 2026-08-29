# PRD — Dropover Clone

**Status:** draft 1 · 2026-08-29 · branch `feature/foundation`
**Companion docs:** `design.md` (how it's built and why), `task.md` (what's next)

---

## 1. What this is

A menu-bar-only macOS app that reimplements [Dropover](https://dropoverapp.com)'s
shelf: a floating card you summon mid-drag, drop things onto, and drag back
out somewhere else. It exists to remove the "open two Finder windows and line
them up" step from moving files between places.

**Goal:** clone Dropover's *core interaction* as closely as we can, natively,
on macOS 13+.

**Explicitly not the goal:** clone Dropover the *product*. No cloud, no
accounts, no network, no distribution.

## 2. Why this document exists

The project reached the point where every session was spent chasing one
symptom — "the shake gesture does nothing" — through an undiagnosed stack.
Each fix was locally correct and none of them fixed the feature, because the
feature is a pipeline of twelve stages and there was no way to see which
stage was dead. §6 is the structural answer to that; the rest of this
document exists so we stop re-deciding what the app is supposed to do every
time we open it.

## 3. Users and jobs

One user: a developer on their own Mac. Three jobs, in frequency order:

1. **Collect** — grab files from somewhere awkward (a deep Finder path, a
   web page, a Slack thread) without losing my place.
2. **Ferry** — carry them to a different app or folder and drop them there.
3. **Hold** — park something for a few minutes and come back to it.

Everything in §4 earns its place by serving one of those three.

## 4. Feature classification

### P0 — the app is meaningless without these

| # | Feature | Definition of working |
|---|---|---|
| C1 | **Summon a shelf** | Four routes: shake, hotkey, drop on menu bar icon, drop on notch. Each puts a shelf on screen within 100 ms, near where the user is looking. |
| C2 | **Receive a drop** | Files, folders, text, URLs, images land on the shelf in the order dragged, with a private copy taken so the source can vanish. |
| C3 | **Drag back out** | Any item, or the whole shelf, drags into any app that accepts files. |
| C4 | **Shelf lifecycle** | Show, hide, close, pin, clear — and never lose track of a shelf that holds something. |
| C5 | **Survive a relaunch** | The default shelf's contents are still there after a quit. |

### P1 — parity a user notices within a day

| # | Feature | Dropover ref |
|---|---|---|
| P1.1 | Multi-select (⌘-click, ⇧-click) | Tip #8 |
| P1.2 | Quick Look on Space | — |
| P1.3 | Item actions: reveal, open, rename, move to folder, share | — |
| P1.4 | Keep shelf open while dragging out (⇧) | Tip #10 |
| P1.5 | Clear shelf with ⌥-click | Tip #13 |
| P1.6 | Multi-shelf + a way back to every open shelf | Tips #7, #11 |
| P1.7 | Copy vs. move on drag out (⌥/⌘) | Tip #9 |
| P1.8 | Instant actions: zip, OCR | — |
| P1.9 | Settings: hotkey, sensitivity, permissions, staging location | — |
| P1.10 | New shelf from clipboard | Tip #3 |

### P2 — worth having, not worth blocking on

Dock a shelf to a screen edge (Tip #12) · colour-coded shelves · persist
extra shelves across launches · image resizing · app exclusions.

### Out of scope — decided, not deferred

Dropover Cloud / S3 / Drive uploads · Shortcuts actions, URL scheme, share
extension (Tips #4, #5) · watched folders (Tip #6) · custom scripts
(Tip #14) · desktop widgets · Alfred/Raycast extensions · localisation ·
sandboxing and notarization (an event tap and arbitrary file staging rule
both out) · any network traffic whatsoever.

## 5. Functional requirements

### C1 — Summon

- **C1.1** Shake: while dragging, a back-and-forth cursor motion of ≥3
  direction changes, each stroke ≥ the sensitivity-derived amplitude, all
  within 1 s, summons a shelf.
- **C1.2** Shake must behave identically regardless of the pointing device's
  event rate. A 60 Hz mouse, a 125 Hz mouse and a trackpad must all need the
  *same physical gesture*.
- **C1.3** The sensitivity slider must measurably change how big a gesture has
  to be. Every threshold the algorithm uses is derived from it or is a noise
  floor — no independent hardcoded gate may dominate it.
- **C1.4** Shake requires a mouse button held (it is a mid-drag gesture). This
  is deliberate and must be stated in the UI, not just in a code comment.
- **C1.5** Hotkey, menu-bar drop and notch drop require no permission and must
  keep working when shake cannot.
- **C1.6** Every route resolves to a shelf through one shared policy. No route
  may have its own idea of which shelf it means.

### C2 — Receive

- **C2.1** Every dropped item is copied into private staging before it is
  relied on. Nothing that touches the user's original file may run before
  that copy completes.
- **C2.2** Multi-item drops preserve drag order.
- **C2.3** A drop in flight can never be discarded by a concurrent close.

### C4 — Lifecycle

- **C4.1** No shelf holding items may become unreachable by any sequence of
  pin, close, and hide.
- **C4.2** Clicking outside dismisses; starting a drag elsewhere does not.

### Cross-cutting

- **X1 — Permissions.** Shake needs Accessibility *and* Input Monitoring.
  The app must state which are missing, offer a route to grant each, and
  never nag. A grant must survive a rebuild.
- **X2 — Observability.** Every P0 feature must be able to report *where* it
  stopped, without a debugger and without a rebuild. See §6.
- **X3 — One version string.** Read from the bundle, never hardcoded.

## 6. Quality requirements — the part we keep paying for

These are requirements, not nice-to-haves. Each maps to real time lost.

- **Q1 — Silent-failure budget: zero.** A P0 feature that can fail must log
  which stage failed. "Nothing happened" is not an acceptable end state for
  any code path in C1–C5.
- **Q2 — Tests must model the real device.** A unit test that feeds an
  idealised input proves nothing about a feature driven by hardware. Any
  algorithm consuming a device event stream must be tested against a
  **recorded trace** of that stream, not synthetic points. See §7.
- **Q3 — Tests never touch user data.** No test may read or write
  `~/Library/Application Support/DropoverClone`. Every service that owns a
  location takes it as an argument.
- **Q4 — Lint and tests gate the commit.** Not a habit — a hook.
- **Q5 — Device-rate invariance.** No algorithm may have a threshold whose
  meaning changes with polling rate.

## 7. Acceptance criteria

The shake gesture is "done" when all of these hold:

1. A recorded trace of a real shake, captured from this Mac at its real event
   rate, fires the recognizer in a unit test.
2. A recorded trace of a slow deliberate drag (dragging a slider, moving a
   window) does **not** fire it.
3. The same traces resampled to 60 Hz, 125 Hz and 1000 Hz all give the same
   verdict.
4. Moving the sensitivity slider from 0 to 1 measurably changes the amplitude
   needed, verified in a test.
5. With the feature failing for any reason, one command reports which stage
   of the pipeline it died at.

C2–C5 are covered by the existing suite plus Q3.

## 8. Current state

| Area | State |
|---|---|
| C1 shake | **Broken.** Recognizer never fires on real input — see `design.md` §10. |
| C1 hotkey / menu bar / notch | Working. Rebind is honest about failure since T5.4. |
| C1.6 one shelf policy | Done (T5.1, T5.6). |
| C2 receive | Working. Staging races closed (T5.2). |
| C3 drag out | Working. Copy-vs-move (P1.7) not implemented. |
| C4 lifecycle | Working. Every shelf reachable from the status menu. |
| C5 persistence | Working. Flushes on quit (T5.5). |
| X1 permissions | **Solved.** Certificate-based identity; grants survive rebuilds (T4.7, T5.7, T5.8). |
| X2 observability | **Absent.** This is the gap that cost the most. |
| Q2 realistic tests | **Absent.** 96 tests green while C1 is broken. |
| Q3 test isolation | Done (T5.6), after tests destroyed real shelf data once. |
| Q4 commit gate | Absent. A compile error reached a commit because of it. |
