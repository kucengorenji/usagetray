# PRD — Dropsini

> Kept for history. This was Dropsini's product document before it became UsageTray's macOS app in 1.0.0.
> The product is now described by the workspace `README.md`, and the merge by `docs/merge-plan.md` there.

**Status:** draft 2 · 2026-11-15 (6.0, the notch) · branch `feature/foundation`
**Companion docs:** `design.md` (how it's built and why), `docs/roadmap/` (what's next, and every 6.0 decision with its reason)

---

## 1. What this is

**Since 6.0:** a macOS app that lives in the notch, in the spirit of
[NotchNook](https://getnotchnook.com/). The notch opens into a **Tray** for
files and a **Home** tab with the media player, and shows live content
(what's playing, how full the Tray is) while closed. Displays without a
notch get a virtual one. The product decisions for this are D1–D20 in
`docs/roadmap/v1-notch.md`, which supersede this document where they
disagree. v2 (Calendar, Mirror, battery, HUDs) is in `docs/roadmap/v2.md`.

The Dropover shelf this document was written for is still part of the app,
as an optional mode: a floating card you summon mid-drag, drop things onto,
and drag back out somewhere else. Everything from §2 on describes that
shelf, and still holds for it.

**Goal:** make the notch the most useful square centimetre of the screen
(files, media, at a glance), natively, on macOS 14+, and keep the shelf for
work that needs a surface of its own.

**Explicitly not the goal:** a product. No cloud, no accounts, no network,
no App Store. Direct distribution only, which is what lets Now Playing use
a private framework (D4).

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

Re-derived on 2026-08-29 from **Dropover 5.2.5** installed on this Mac, by
reading its public bundle metadata — `Info.plist`, English localisation
strings, its `UserDefaults` domain, and the extensions it ships. No binary
was disassembled and nothing was copied; the point was to learn what the
product *does*, which its own UI labels state plainly. See §10 for what that
turned up and how it changed this list.

### P0 — the app is meaningless without these

| # | Feature | Definition of working |
|---|---|---|
| C1 | **Summon a shelf** | Shake, modifier-key-while-dragging, hotkey, drop on menu bar icon, drop on notch. Each puts a shelf on screen within 100 ms. |
| C2 | **Receive a drop** | Files, folders, text, URLs, images land in drag order, with a private copy taken so the source can vanish. |
| C3 | **Drag back out** | Any item, or the whole shelf, into any app that accepts files. |
| C4 | **Shelf lifecycle** | Show, hide, close, pin, clear — and never lose track of a shelf that holds something. |
| C5 | **Survive a relaunch** | The default shelf's contents are still there after a quit. |

### P1 — parity a user notices within a day

Ordered by value per unit of work. ✅ = done, ◻︎ = not started.

| # | Feature | Dropover's own label | State |
|---|---|---|---|
| P1.1 | Multi-select ⌘/⇧-click | — | ✅ |
| P1.2 | Quick Look on Space | Quick Look | ✅ |
| P1.3 | Reveal, open, rename, move, share | Reveal in Finder, Rename File… | ✅ |
| P1.4 | Keep shelf open while dragging out (⇧) | Keep shelf open | ✅ |
| P1.5 | Clear shelf with ⌥-click | Hold ⌥ to remove single shelve | ✅ |
| P1.6 | Multi-shelf + a way back to every shelf | Recent Shelves | ✅ partial |
| P1.7 | Grid / list view | Show files as icons / in a list | ✅ |
| **P1.8** | **Modifier key as an alternative trigger** | Activate with modifier key · Using ⇧/⌃/⌘ | ◻︎ |
| **P1.9** | **Adding-files behaviour, as a setting** | Add to Last Active Shelf · Add to Visible Shelf · Create new shelf for each file | ◻︎ |
| **P1.10** | **Copy vs. move on drag out** | Always copy items when dragging out | ◻︎ |
| P1.11 | New shelf from clipboard | New Shelf From Clipboard | ◻︎ |
| **P1.12** | **Reopen last closed shelf** | Reopen Last Closed Shelf · Restore Previous Shelf | ◻︎ |
| P1.13 | Close all shelves | Close All Shelves | ◻︎ |
| P1.14 | Default shelf position | Near Cursor · four corners · Center | ◻︎ |
| P1.15 | Per-shelf keyboard actions | close, quickLook, clearContents, copyContents, actionMenu | ◻︎ partial |
| P1.16 | Instant actions: zip, OCR | Compress, Instant Actions | ✅ partial |
| P1.17 | Settings: hotkey, sensitivity, permissions, staging | — | ✅ |

### P2 — real parity, materially more work

| # | Feature | Dropover's own label |
|---|---|---|
| P2.1 | Dock a shelf to a screen edge, retract, snap | Dock to Left/Right/Nearest Edge · Automatically retract · Snap into place |
| P2.2 | Name, icon and colour per shelf | Change Name… · Change Icon… · Use color to distinguish shelves |
| P2.3 | Persist every shelf, not only the default | Recent Shelves |
| P2.4 | Command bar / action menu | Open Command Bar · Open Action Menu · Customize action menu |
| P2.5 | Image actions beyond OCR | annotate, format, quality, merge |
| P2.6 | Move item to a new shelf | Move to New Shelf · Show in New Shelf |
| P2.7 | Screenshot shelf | Screenshot shelf |
| P2.8 | Space behaviour | Keep Shelf in Own Space · Restrict to current Space |
| P2.9 | Per-app exclusions | Ignored applications |
| P2.10 | Menu bar icon styles | Minimalistic · Traditional · Traditional (Fill) |

### P3 — cheap local integrations, worth having eventually

Services menu entry (`Add to Dropover`) · `dropover://` URL scheme ·
share extension · Shortcuts / App Intents (`Add Files to Shelf`,
`Get Files from Current Shelf`, `Create Shelf from Clipboard`,
`Reopen Last Shelf`) · Recent Shelves widget.

These are all local and none needs a network. They were previously written
off as "out of scope" alongside the cloud features; the bundle shows they are
a separate, much cheaper class.

### Out of scope — decided, not deferred

Everything that needs a network or a business model:
**Dropover Cloud**, Amazon S3 / S3-compatible providers, Google Drive,
OneDrive, Dropbox, Imgur, iCloud links, link expiry and ACLs · licensing,
trials, purchases, receipt validation · crash telemetry (Dropover embeds
Sentry; this app has no network code and will keep none) · Alfred and Raycast
extensions · localisation · **folder monitoring with rule sets** (a whole
rules engine: begins-with / contains / ends-with / greater-than on name,
extension, size, kind and date) · **custom scripts and actions** ·
sandboxing and notarization.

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
  `~/Library/Application Support/Dropsini`. Every service that owns a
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

---

## 10. What the shipped app actually does

Read on 2026-08-29 from **Dropover 5.2.5** in `/Applications`, via public
bundle metadata only: `Info.plist`, the English `.strings` files, its
`UserDefaults` domain, and the extensions in `Contents/PlugIns`. Nothing was
disassembled, no asset or code was taken. The method is worth stating because
a product's own UI labels are the most honest statement of its feature set —
better than its marketing page and far better than guessing, which is what
§4 had been doing.

### 10.1 Three things that settle open questions here

**Dropover makes "which shelf does a drop go to" a setting, not a rule.**
Its options are *Add to Last Active Shelf*, *Add to Visible Shelf*, and
*Create new shelf for each file*. This is exactly the argument this project
had after T5.1 — the original code created a new shelf on every drop, which
scattered items, and T5.6 changed it to reuse. The shipped app agrees that
reuse is the sane default *and* that the other behaviour is worth offering.
That makes it P1.9 rather than a settled design decision.

**Sensitivity is discrete, not continuous.** Dropover offers *Default*,
*High*, *Highest* — three steps. This project arrived independently at three
(`requiredReversals` 3…5, `design.md` §10.7) after the corpus showed a
continuous speed slider couldn't do anything. Converging on the same shape
from measurement is a decent sign the shape is right.

**Shake is not the only trigger, and by default not even the main one.**
`ShelfTriggerModifierKeyEnabled = 1` with `ShelfTriggerModifierKey = shift`:
holding a modifier while dragging opens a shelf, alongside *Activate with
shake gesture*. That is a significant omission here, and — given four
sessions were lost to shake alone — an important one: a second trigger that
needs no gesture recognition at all would have made the whole failure far
less costly. It is now P1.8.

### 10.2 The surface, grouped

- **Activation** — shake · modifier key while dragging · global hotkey ·
  drop on the menu bar icon · drop on the notch (with highlight-behaviour
  options) · from clipboard · from a screenshot.
- **Placement** — near cursor, any of four corners, centre; dock to left,
  right or nearest edge; auto-retract; snap into place; per-Space behaviour.
- **The shelf itself** — name, icon and colour per shelf; pin/unpin; grid or
  list; detail view; recent shelves; reopen last closed; close all; move an
  item to a new shelf.
- **Actions** — a customisable action menu and a command bar, with actions
  grouped as Image / Text / Share / Cloud / Other; compress; convert text to
  plain text; annotate, format, quality, merge for images; custom scripts;
  an output folder for action results.
- **Keyboard** — global shortcuts plus per-shelf ones: `newShelf`, `close`,
  `quickLook`, `dockLeft`, `dockRight`, `commandBar`, `clearContents`,
  `copyContents`, `pasteContents`, `actionMenu`.
- **Automation** — Services menu (*Add to Dropover*), `dropover://` scheme, a
  share extension, App Intents / Shortcuts, a Recent Shelves widget, Control
  Center widgets, Alfred and Raycast extensions.
- **Folder monitoring** — watched folders with a rule engine over file name,
  extension, size, kind and date.
- **Cloud** — Dropover Cloud, S3 and S3-compatible, Google Drive, OneDrive,
  Dropbox, Imgur, iCloud, with link expiry, presigned URLs and ACLs.
- **Product** — licensing, trial, one-time purchase, update checks,
  onboarding, troubleshooting, file logging, Sentry.

### 10.3 What this changed

Three items moved **into** scope because the bundle showed they are local and
cheap, having previously been dismissed alongside the cloud work: the
Services entry, the URL scheme, and the share extension (now P3).

Two moved **up**: modifier-key activation (P1.8) and adding-files behaviour
(P1.9), both because the shipped app treats them as core rather than
advanced.

Everything requiring a network or a business model stayed out, and is now
listed explicitly rather than vaguely — including two things that had been
underestimated: folder monitoring is a rules engine, and custom scripts are a
scripting host. Neither is a weekend's work.
