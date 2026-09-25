# task.md — Dropsini

The live task list. `PRD.md` says what we're building and what "done" means;
`design.md` says how it's built and why. `TASKS.md` is the frozen historical
log of T0.1–T4.6 and is not added to any more.

**Status:** v5.0 "Dropsini" · 2026-09-25 · branch `feature/foundation` ·
build clean · 319 tests green · lint clean · a pre-commit hook enforces all
three · PRD §7.1–§7.5 all met. See Fase 14 for what 5.0 added.

**Every planned task is done except two, both recorded with reasons below.**

**M1–M6 complete.** This is the point the
plan called "honestly a Dropover clone rather than the core of one".

The milestone that mattered most is met: **shake can be switched off entirely
and the app stays fully usable** — the insurance four lost sessions argued
for. Remaining: M0 still needs hands on the keyboard (try it in use, and
re-record the diagonal shake), then M5.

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
      In `DropsiniTests/Traces/`.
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
- [x] **T8.5** — Settings says shake is a mid-drag gesture, and the slider
      shows how many direction changes it is asking for.
- [ ] **T8.6** — re-record `diagonal-shake`. The existing trace is a drag by
      every measure (median stroke 1509pt, one direction change per 0.7s), so
      nothing currently proves diagonal shakes work.
- [ ] **T8.7** — confirm by hand that the rewrite feels right in use, and
      that the slider is legible from the UI rather than only from a test.

## Fase 9 — Stop the bleeding (Q4)

Small, and every item here has already cost real time once.

- [x] **T9.1 — Pre-commit hook**: `swiftformat --lint`, `swiftlint`, and the
      test suite. A compile error reached a commit because SwiftFormat's
      `--self remove` stripped a `self.` an `os.Logger` autoclosure needed,
      and nothing ran before the commit.
- [x] **T9.2 — `Signing.xcconfig`** — generated from a tracked template, gitignored. It's committed, machine-specific,
      and rewritten in place by `build.sh`. Either gitignore it and generate
      from a template, or accept the diff noise — but decide.
- [x] **T9.3 — Test isolation finished** (Q3). T5.6 fixed
      `ShelfManager` and the archive sweep; `ShelfStagingService.shared` is
      still a singleton pointing at the real staging directory.
- [x] **T9.4 — A persisted "Later" hides the permission prompt entirely.**
      After a `tccutil reset` the app goes silent with no alert — correct by
      design, baffling in practice. Re-prompt when a permission goes from
      granted back to missing.

## Execution plan

Milestones, in order. Each is one sitting's work and ends in a state worth
committing. `→ you` marks the steps I cannot do — they need hands on the
keyboard or a gesture performed.

### M0 — Close out shake before starting anything new

The recognizer is verified against recordings but not against a person.

| | Task | Notes |
|---|---|---|
| → you | **T8.7** try it in use | Shake while dragging; then drag a window around and confirm no shelf appears. This is the only claim not yet backed by evidence. |
| me | **T8.5** say shake needs a button held | One line in Settings. It's the first thing a new user gets wrong, and it's currently only a code comment. |
| → you | **T8.6** re-record `diagonal-shake` | The current trace is a drag by every measure, so nothing proves diagonal shakes work. |

**Risk if skipped:** we build five features on top of a gesture nobody has
confirmed feels right.

### M1 — Stop the bleeding (Fase 9)

Cheap, and every item has already cost real time once. Do this before the
feature work, not after.

- **T9.1 pre-commit hook** — first, and the highest-leverage thing on this
  whole list. A compile error reached a commit because SwiftFormat's
  `--self remove` stripped a `self.` an `os.Logger` autoclosure needed. Tests
  and lint must gate the commit, not depend on me remembering.
- **T9.4** re-prompt when a permission goes granted → missing. A persisted
  "Later" made the app silent after a `tccutil reset`, which cost most of one
  session.
- **T9.2** decide `Signing.xcconfig`: gitignore + template, or accept churn.
- **T9.3** finish the test-isolation audit — `ShelfStagingService.shared`
  still points at the real staging directory.

**Done when:** a deliberately broken commit is refused by the hook.

### M2 — A second trigger, and where drops land

The two highest-value items from the teardown, and they pair naturally.

- **T10.1 modifier key** — hold ⇧/⌃/⌘ while dragging to open a shelf. The
  tap already receives `event.flags` on the drag events it watches, so this
  needs no new permission and no gesture recognition.
  **Known conflict:** we already use ⇧ during a drag *out of* a shelf to keep
  it open (Tip #10). Dragging out with ⇧ held must not also summon a shelf —
  either default the trigger to ⌃, or suppress it while the drag originated
  from one of our own shelves. Decide with the behaviour in front of us.
- **T10.2 adding-files behaviour** — expose *Last Active* / *Visible* /
  *New each time*. Two of the three already exist as code paths
  (`summonShelf` and `createShelf`); *Visible* is a third lookup.

**Done when:** shake can be switched off entirely and the app is still fully
usable. That is the real test of M2 — and the insurance the last four
sessions argued for.

### M3 — Drag-out and getting a shelf back

- **T10.3 copy vs. move on drag out** — small, mechanical, used constantly.
- **T10.4 reopen last closed shelf + close all** — the natural completion of
  the status-menu shelf list from T5.1.
- **T10.5 new shelf from clipboard** — item initialisers and hotkey
  infrastructure already exist.

### M4 — Placement and keyboard

- **T10.6 default shelf position** — near cursor, four corners, centre.
  `PanelPlacement` already holds the geometry.
- **T10.7 per-shelf keyboard actions** — `close`, `clearContents`,
  `copyContents`, `pasteContents`, `actionMenu`. Esc and Space exist.

**After M4 the P1 list is done**, which is the point at which this is
honestly "a Dropover clone" rather than "the core of one".

### M5 / M6 — Bigger parity, then integrations

Fase 11 (dock to edge, colour/icon per shelf, persist every shelf, action
menu) and Fase 12 (Services entry, URL scheme, share extension, App Intents).
Not planned in detail yet — M2–M4 will change what matters here.

### Rules carried from the last four sessions

1. **One task, one commit**, build + tests + lint green.
2. **Anything driven by hardware gets a recorded trace**, never synthetic
   input (`PRD.md` Q2).
3. **Anything that can fail silently reports which stage failed** (Q1). New
   triggers in M2 go into `ShakePipeline` too.
4. **No test touches real user data** (Q3).
5. When a measurement disagrees with my reasoning, **the measurement wins** —
   that is how §10.5 and §10.6 were found, and both times my reasoning was
   confidently wrong.

## Fase 13 — Review against Dropover 5.2.5 (2026-09-17)

A code review after comparing with the shipped app turned up data-loss bugs
that 223 green tests hadn't caught — each now has a regression test.

- [x] **T13.1** — the launch staging sweep kept only the default shelf's
      items, deleting every other shelf's files at each launch.
- [x] **T13.2** — Move to New Shelf and Reopen Last Closed left two shelves
      owning one staged file; removing from either deleted it for both.
- [x] **T13.3** — a cancelled "move" drag still removed the item. Now settled
      by the drag session's end operation (`DragReportingHostingView`).
      → you: confirm by hand — move-drag to Finder removes the item, Esc or
      dropping nowhere keeps it.
- [x] **T13.4** — zipping dropped items that shared a name (every image
      snippet is `image.png`).
- [x] **T13.5** — restore re-copied every file from its source, undoing renames.
- [x] **T13.6** — menu bar / notch drops read the drag pasteboard after the
      drop had returned, and could arrive empty.
- [x] **T13.7** — a folder's size was its directory entry; sizes were read
      from disk on every render.
- [x] **T13.12** — the whole-shelf drag bundled everything into one zip, so
      a shelf of screenshots (all staged `image.png`) arrived renamed, and
      before T13.4 arrived as a single file. It is a real AppKit multi-item
      drag now; ⌥ still offers the archive, as a promise.
      → you: confirm by hand — drag the stack into Finder and check every
      file arrives under its own name.
- [x] **T13.8** — accept file promises. A web image *is* a promise: asking
      for its data failed with "Cannot load representation of type
      public.jpeg" and the item was dropped silently. The loader claims the
      file instead, for images and then for any type, and the drop path logs
      what it was handed (PRD Q1) — which is how this was found.
- [x] **T13.13** — pasted images were all called `Image.png`. Names now come
      from the promised file, the link, or the `src` in the copied HTML, and
      fall back to the arrival time. Nothing that arrives named is renamed.
- [x] **T13.14** — Quick Look answers ← and → (`QuickLookNavigation`).
- [x] **T13.15** — the ⌄ menu follows Dropover's: Open With, Show in Finder,
      Quick Look, AirDrop, Messages, Share, Add From Clipboard, Copy N,
      Copy to…, Move to…, All Actions (ZIP, Batch Rename, Copy Path, Get
      Info, Move to Trash), Clear, Dock to Edge, This Shelf, Settings.
      Not carried over: the cloud links and the Pro upsell (out of scope),
      and "Customize", which is a preference surface of its own.
      → you: Get Info asks macOS for permission to control Finder the first
      time; it reports rather than fails silently if that is declined.
- [x] **T13.9** — rename, pin and dock reach disk when they happen, not
      only at quit: `ShelfManager` watches them with the colour.
- [x] **T13.10** — image dedup compares file sizes first and hashes bytes
      only when two match, once per item; a rejected duplicate's staged copy
      is deleted on the spot.
- [x] **T13.11** — Release strips (`DEPLOYMENT_POSTPROCESSING` +
      `STRIP_STYLE: all`) and dead-code-strips: 5.6 MB → 2.4 MB. The trace
      recorder stays in — Shake Diagnostics is a shipped feature.

## Fase 10 — Parity, re-derived from Dropover 5.2.5

Re-ordered on 2026-08-29 after reading the shipped app's public bundle
metadata (`PRD.md` §10). Ordered by value per unit of work, not by Dropover's
tip numbering.

- [x] **T10.1 — Modifier key as a second trigger** (P1.8). Hold ⇧ (or ⌃/⌘)
      while dragging and a shelf opens. Dropover ships this **on by default**,
      alongside shake. The event tap already sees the flags, so this is
      small — and four sessions were lost to shake being the only gesture
      path, which is the argument for having a second one that needs no
      recognition at all.
- [x] **T10.2 — Adding-files behaviour as a setting** (P1.9). Dropover's
      three options: *Add to Last Active Shelf* (what T5.6 made us do),
      *Add to Visible Shelf*, *Create new shelf for each file* (what we did
      before T5.6). We have the two ends already; this is exposing the
      choice.
- [x] **T10.3 — Copy vs. move on drag out** (P1.10, Tip #9). Dropover keeps
      both as first-class file operations (`file_op_copy`, `file_op_move`).
      Small and mechanical.
- [x] **T10.4 — Reopen last closed shelf** (P1.12) and **Close all shelves**
      (P1.13). Cheap, and the first is the natural completion of the
      status-menu shelf list from T5.1.
- [x] **T10.5 — New shelf from clipboard** (P1.11, Tip #3). The item
      initialisers and hotkey infrastructure already exist.
- [x] **T10.6 — Default shelf position** (P1.14): near cursor, four corners,
      centre. `PanelPlacement` already holds the geometry; this is a
      preference and two more cases.
- [x] **T10.7 — Per-shelf keyboard actions** (P1.15). Dropover registers
      `close`, `quickLook`, `clearContents`, `copyContents`, `pasteContents`,
      `actionMenu`. We have Esc and Space; the rest is wiring.

## Fase 11 — Bigger parity (P2)

- [x] **T11.1 — Dock to a screen edge**, retract, snap (P2.1). The largest
      single item: new placement modes, edge hit zones, and a retracted
      state.
- [x] **T11.2 — Name and colour per shelf** (P2.2). Rename exists;
      icon and colour are new, and colour is what makes several open shelves
      tellable apart.
- [x] **T11.3 — Persist every shelf** (P2.3), not only the default. Now that
      the status menu lists shelves, session-only extras are the odd part.
- [x] **T11.4 — Actions grouped by kind** (command bar deferred, see below) (P2.4), with actions grouped
      Image / Text / Share / Other.
- [x] **T11.5 — Move item to a new shelf** (P2.6).

## Fase 12 — Local integrations (P3)

None of these needs a network. They were previously dismissed alongside the
cloud features; the bundle shows they are a much cheaper class.

- [x] **T12.1 — Services menu entry** (`Add to Dropsini`).
- [x] **T12.2 — `dropsini://` URL scheme.**
- [ ] **T12.3 — Share extension — blocked, see below.**
- [x] **T12.4 — App Intents / Shortcuts**: add files, get files from the
      current shelf, new shelf from clipboard, reopen last shelf.

## Not built, with reasons

- **Share extension (T12.3) — blocked, not skipped.** A share extension is
  sandboxed; handing files to this app needs an App Group, and an App Group
  ID has to be team-prefixed and authorised by a provisioning profile.
  `codesign` reports `TeamIdentifier=not set` — there is no Apple Developer
  account here, by choice. Same root cause as notarization. The Services
  entry and the URL scheme cover most of what it would have been for.
- **Command bar (part of T11.4).** A searchable palette over every action is
  its own UI surface, and the actions have to be worth searching before a
  search over them is. The grouped action menu shipped; this waits until
  there is more to find.
- **Shelf icons (part of T11.2).** Colour does the work of telling shelves
  apart, and did it with a fixed palette rather than a picker. An icon per
  shelf adds a second axis for the same job.
- **Screenshot shelf, ignored applications, menu bar icon styles.** Small,
  and none of them changes what the app is for.

## Fase 14 — 5.0: Dropsini ✅

- [x] Renamed to Dropsini (bundle ID, module, URL scheme, docs), with
      `LegacyMigration` carrying data and settings over — `design.md` §11.1.
- [x] New app icon and menu bar glyph, drawn in `scripts/icon/`.
- [x] AirDrop button; Paste Clipboard tile/pill with feedback; Reveal in
      Finder tile; image dimensions; marquee pill; ⌘A; hover parity.
- [x] Reorder by drag, rubber-band selection — `design.md` §11.2. Fixed:
      an item dropped back on its own shelf was added a second time.
- [x] Toasts carry success/failure/info and no longer clear each other.
- [x] Light Mode chrome (`ShelfInk`), VoiceOver labels.
- [x] Resize Image, Markup (system editor).
- [x] Watched folders, custom actions, excluded apps — `design.md` §11.3.
- [x] Settings in tabs; menu bar On Screen / Recently Closed.
- [x] Indonesian localisation — `design.md` §11.4.
- [x] T13.9, T13.10, T13.11.
- [ ] **T8.6 / T8.7** still need hands on the mouse: re-record the diagonal
      shake, and confirm the recognizer feels right in use.
- [x] **Dock to Edge removed** (T11.1 undone): it never reached a usable
      standard — the menu, the snap on release and the retract timer are
      gone. Old shelves.json files with a dockedEdge still load.
- [ ] **Try by hand** what tests can't reach: dragging to reorder, the
      rubber band, Markup's round trip, AirDrop to a phone.

## Backlog — known, unscheduled

- Dragging one item out of the expanded shelf drags only that item, even
  when several are selected. The whole-shelf stack drags everything (real
  multi-item drag since T13.12); a multi-selection still doesn't.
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

- **Folder monitoring's rules engine** — begins-with / contains / ends-with
  / greater-than over name, extension, size, kind and date, nested
  subfolders. 5.0 ships the useful core (every new file, top level only)
  without it.
- **Custom scripts' output folder** — 5.0 runs commands on the selection
  and shows what they print; results they write stay where they write them.
- Everything cloud (Dropover Cloud, S3, Drive, OneDrive, Dropbox, Imgur,
  iCloud links, expiry, presigned URLs, ACLs), licensing, and telemetry stay
  out permanently: this app has no network code and will keep none.
