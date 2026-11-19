# Design — Dropsini

A menu-bar-only macOS app (no Dock icon) that reimplements Dropover's shelf:
a floating card you summon mid-drag, drop files onto, and drag back out
somewhere else. macOS 14+, SwiftUI for the shelf's contents, AppKit for
everything that has to sit above other apps.

This document is the *why*. `README.md` is the *how to run it*, and
`docs/roadmap/` is what's left to do.

---

## 1. Shape of the app

```
DropsiniApp (@main, Settings scene only — never actually shown)
└── AppDelegate                    app lifetime, permissions, global input
    ├── ShelfManager               owns every open shelf
    │   └── ManagedShelf           one shelf: name, pin, expand state, selection
    │       ├── ShelfStore         the items (@Published, single source of truth)
    │       └── FloatingPanel      the NSPanel it lives in
    │           └── ShelfView      SwiftUI: collapsed card ⇄ expanded detail
    ├── CursorShakeDetector        CGEventTap → ShakeGestureRecognizer
    ├── GlobalHotkeyManager        Carbon RegisterEventHotKey
    ├── DropTargetView (menu bar)  drag destination over the status button
    └── NotchDropTarget            borderless window over the notch
```

Services that don't belong to a shelf are singletons with one job each:
`ShelfStagingService` (copies), `ShelfPersistenceService` (shelves.json),
`InstantActionsService` (zip, pasteboard, OCR), `AppPreferences`
(UserDefaults), `ShakePermission` + friends (TCC).

### The layer rule

AppKit facts stay out of SwiftUI views, and SwiftUI stays out of the
services. Where the two have to meet, the seam is `ShelfManager.makeShelf`:
it subscribes to `ManagedShelf.$isExpanded` and drives
`FloatingPanel.animateResize` from there, rather than letting `ShelfView`
reach for its own window. Same reasoning behind `ShelfDropLoader` (providers
and pasteboards → `ShelfItem`s, no view state) and
`ShakeGestureRecognizer` (pure geometry + a clock, no CGEvent).

That split is also what makes 73 unit tests possible on a project whose
headline feature is a global mouse gesture: the parts worth testing —
placement geometry, notch geometry, shake recognition, drop ordering, zip
path flattening, dedup, filename sanitizing — are all reachable without a
window, a screen, or a permission.

---

## 2. The four ways to open a shelf

| Trigger | Mechanism | Permission | Target shelf |
|---|---|---|---|
| Shake the cursor while dragging | `CGEventTap` (session-level, listen-only) | Accessibility **and** Input Monitoring | reuses the last unpinned shelf, else a new one |
| Hotkey (⌥Space, rebindable) | Carbon `RegisterEventHotKey` | none | always the default shelf |
| Drop on the menu bar icon | `DropTargetView` over the status button | none | always a brand-new shelf |
| Drop on the notch | borderless window at `.statusBar` level | none | always a brand-new shelf |

Shake *reuses*, the drop targets *create*. Dropping onto the notch is an
explicit "collect this somewhere new"; shaking is "give me a shelf", and the
one already on screen is a fine answer.

### Why a CGEventTap and not NSEvent monitors

`NSEvent.addGlobalMonitorForEvents` is only delivered while the run loop is
in `.default` mode, and macOS switches to `NSEventTrackingRunLoopMode` for
the entire duration of a drag session — i.e. exactly the gesture this app
exists for. The tap's run loop source is added to `.commonModes` and keeps
firing through the switch. A session-level tap also sees our own windows and
every other app's, so there's no local/global split to keep in sync.

The tap is `.listenOnly` and only watches `.leftMouseDragged` /
`.rightMouseDragged`. `.mouseMoved` is excluded on purpose: waving the
cursor with nothing held shouldn't summon anything. There is no way for a
background process to see into another app's `NSDraggingSession` — an
earlier attempt at reading `NSPasteboard(name: .drag)` always read empty,
because that pasteboard is visible only to the drag's own source and target,
and it took shake detection out entirely. "Some button is held" is the
closest reliable approximation available.

### Why Carbon for the hotkey

`NSEvent`'s global monitor can only *observe* a keypress; it can't consume
it, so ⌥Space kept typing a non-breaking space into whatever was focused.
`RegisterEventHotKey` claims the combo at the OS level, consumes it, and —
unlike the NSEvent route — needs no Accessibility grant at all.

---

## 3. Timing, permissions, and the two bugs that were invisible

Two failures in this app's history looked identical from the outside (the
shake gesture silently does nothing) and had nothing to do with the gesture
code. Both are now load-bearing comments in the source.

**`CGEvent.timestamp` is mach absolute time, not nanoseconds.** Dividing by
1e9 is only correct where the timebase is 1:1; on Apple Silicon it's 125/3,
so every `dt` came out ~41.67× too small. The speed filter passed everything
(so the sensitivity slider did nothing), the 0.4 s idle reset became ~9.6 ms
(so unrelated moves accumulated into a "shake"), and the 1.5 s cooldown
became ~36 ms (so one gesture fired repeatedly).
`CursorShakeDetector.seconds(fromMachTime:)` converts via
`mach_timebase_info` and is a static pure function so a test can prove it.

**A TCC switch being on is not the same as the grant applying.** macOS stores
each grant against the app's *designated requirement*. Under an ad-hoc
signature (`codesign --sign -`) there's no certificate, so that requirement
degrades to a literal `cdhash H"…"` — one exact binary. Rebuild and the
switch still reads on while `AXIsProcessTrusted()` returns false. The fix is
a real code-signing identity, even a local self-signed one:
`scripts/create-signing-cert.sh` creates it, writes it into
`Signing.xcconfig` so `build.sh` **and** Xcode produce the same identity, and
`build.sh` resolves it *before* `xcodebuild` runs — signing only the staged
copy afterwards left DerivedData's product (the one Xcode runs) ad-hoc, so
the two bundles disagreed. `CodeSignature.isAdHoc` detects the remaining
case at runtime and says so in the alert and in Settings, because that
contradiction is otherwise unguessable from the UI.

### The permission flow

Both permissions are one enum, `ShakePermission`, so the onboarding alert,
the "don't ask again" memory and the Settings pane all iterate rather than
special-case. Rules:

- **At most one alert per permission per launch**, and a "Later" is
  persisted. The old code re-ran the whole check from
  `applicationDidBecomeActive`, so declining once meant the same alert on
  every activation, forever — and since the alert calls `NSApp.activate`
  before `runModal()`, it could re-enter and stack a second copy of itself.
- **Everything that repeats is silent**: a 2 s poll on `.common` mode,
  which stops itself once the gesture is live.
- **The standing way back** is Settings → Permissions, plus a
  "⚠️ Shake needs …" row in the status menu while anything is missing.

---

## 4. The floating panel

`FloatingPanel<Content: View>` is an `NSPanel` with
`[.borderless, .nonactivatingPanel]` — `.utilityWindow` and `.hudWindow`
both imply a titled window and quietly contradict `.borderless`. It's shown
with `orderFrontRegardless()`, never `NSApp.activate()`: activating mid-drag
cancels the drag session the user is in the middle of, which is the one
moment this panel exists for.

`isMovableByWindowBackground` is **off**. AppKit's window-background drag
wins the race against a SwiftUI `.onDrag`, so dragging a row *out* of the
shelf got reinterpreted as dragging the window. `WindowDragHandle` gives the
convenience back through one small bounded area (the grab bar) via
`performDrag(with:)`.

Placement is `PanelPlacement`, a standalone enum holding pure geometry so
it's testable without a screen:

- `.beside` (cursor) puts the panel *left of* the anchor, not centred on it.
  macOS renders the drag image down-and-right of the pointer, so a centred
  panel is both covered by it and instantly in its own drop-targeted state.
  It mirrors right only when the left has no room.
- `.below` (menu bar icon, notch) hangs it under the anchor.
- Both clamp to the screen the *cursor* is on — `NSScreen.main` is whichever
  screen owns the key window, which on a multi-monitor setup is usually the
  wrong one.

Both states are **explicitly sized** (`ShelfMetrics`) rather than sized to
fit. The panel animates between them, and a content view whose fitting size
the panel has to chase is what produced the oversized-header bug documented
on `WindowDragHandle`.

Esc is `cancelOperation(_:)`; Space is `keyDown` → Quick Look, which reaches
the window override only after the first responder declines it, so typing a
space into the rename field still types a space.

---

## 5. Items, staging, persistence

A `ShelfItem` is a `Codable` value with a type (`file` / `text` / `url` /
`image`), a name, an optional original `url`, and an optional `stagedURL`.
`resolvedURL` prefers the staged copy.

**Everything that touches disk gets a private copy.** `ShelfStagingService`
copies each dropped file into
`~/Library/Application Support/Dropsini/Staging/<item-uuid>/`. Sources
disappear — a Mail attachment's temp file, a cleaned-up download — and
without a copy there'd be nothing to persist or drag back out. Files are
staged **asynchronously** (a dropped folder can be large); images are staged
synchronously as PNG at init, since there's no other source to fall back to.

`ShelfPersistenceService` writes `shelves.json` — **every** shelf, since 3.0
— debounced after changes, and drops entries whose file has since vanished on
load. It used to persist only the default shelf, on the reasoning that extra
shelves were for right now; once the menu bar listed them and a closed one
could be reopened, being the only thing that evaporated at quit made them the
odd part.

**A staging directory has exactly one owner.** It is named after the item's
ID, so an item must never sit on two shelves at once, and every path that
enumerates "live" items has to cover every shelf. Each rule was a data-loss
bug once:

- The launch sweep deletes staging directories no live item claims. It kept
  only the default shelf's items after every shelf became persistent, and so
  deleted the other shelves' files at each launch.
- Moving an item between shelves is `detach` then `add`. `remove` deletes
  the staged copy, and the moved item still pointed at it. Reopening a closed
  shelf brings back that shelf, not a copy of its items on a new one.
- `add` stages only an item with no `stagedURL`. Restored items went through
  `add` and were re-copied from their source at every launch, undoing renames.
- A drag-out "move" settles when the drag session ends
  (`DragReportingHostingView`), and only an accepted drop removes the item —
  not the next mouse up, which a cancelled drag also produces.

Staging copies run on one serial queue shared by every shelf, so an item
handed over mid-copy can't have two copies racing into one directory.

**Drops are collected before any of them is added.** `ShelfDropLoader` fans
the providers out, indexes the results, and hands back one ordered array —
adding each from its own callback meant the row order was whatever the
concurrent loads happened to finish in. Provider class order
(`NSURL` → `NSString` → `NSImage`) matters too: a file drag also carries its
path as a string, and a browser link also carries its title.

Dedup is by **content**, not identity: same file URL, same text, same image
bytes.

---

## 6. Multi-shelf and lifetime

`summonShelf()` returns the last **unpinned** shelf, or creates one. Pinning
is therefore the whole multi-shelf gesture: pin what you have, shake again,
get a second surface.

Closing a shelf **releases its pin** — `summonShelf` skips pinned shelves
and there's no shelf switcher, so a pinned-then-closed shelf would be
unreachable. An **empty** non-default shelf on close is discarded outright
and `teardownContent()` breaks the `FloatingPanel → NSHostingView →
ShelfView → ManagedShelf` chain; without that, every pin-then-shake cycle
leaked a whole NSPanel and SwiftUI tree for the rest of the run. A shelf
with items is only hidden, so shaking again still finds it.

---

## 7. Dismissal, and the mouse monitors

**A shelf is not dismissed by clicking elsewhere.** It used to be — four
`NSEvent` monitors drove a careful set of rules about mouse-up, travel
distance and the status button — and it was wrong twice over: Dropover keeps
a shelf until you close it, and here a shelf could vanish while you were
reaching for the very window you meant to drag something into. Esc, the ✕
and the menu bar item close one.

The monitors that remain do three things, all on real gestures:

- **A click on a shelf gives it the keyboard.** The panel is
  `.nonactivatingPanel` so that a shelf appearing mid-drag never steals
  focus; that also meant a clicked shelf never received a key press, and ⌘C,
  Space and the arrows went on being handled by whatever app was actually
  active. Showing still doesn't activate; clicking does.
- **Mouse up settles a drag out of the shelf** — hiding it unless ⇧ was held
  (Dropover's Tip #10). Ordering the panel out at the drag's *start* would
  cancel that very drag.
- **Mouse up parks a shelf** that was let go near an edge.

---

## 8. Build

XcodeGen (`project.yml` → `.xcodeproj`, not tracked); `build.sh` wraps
`xcodebuild`, resolves the signing identity first, keeps `Signing.xcconfig`
in step, and re-signs the staged copy with the fixed bundle identifier and
entitlements. SwiftLint + SwiftFormat configs are checked in. The app is
**not sandboxed** — an event tap and arbitrary file staging both rule it out.

## 9. Deliberate non-goals

Sandboxing and notarization; iCloud/network sync; persisting extra shelves;
a shelf switcher UI; true simultaneous multi-item drag (would mean rewriting
the item views as a `List` with a selection binding — a materially riskier
change than the lazy-zip approach it would replace).

---

## 10. Why the shake gesture kept not working

Written after four sessions spent on one symptom. The value here is the
*shape* of the failure, which is more general than the bug.

### 10.1 One symptom, twelve causes

Summoning by shake passes through twelve stages, and **every one of them
fails the same way: nothing happens.**

```
 1  code identity stable        →  a TCC grant can apply at all
 2  Accessibility granted
 3  Input Monitoring granted
 4  CGEvent.tapCreate succeeds
 5  tap enabled, not disabled by timeout
 6  a mouse button is held      →  the mask excludes .mouseMoved
 7  timestamp converted from mach units
 8  sample clears minDistance
 9  sample clears minSpeed
10  direction reversal detected
11  3 reversals inside the idle window
12  not in cooldown             →  shelf appears
```

Stages 1–3 were broken for days (ad-hoc signing pinned each grant to a
cdhash that every rebuild invalidated). Fixing them changed nothing visible,
because stage 8 was *also* broken — so the evidence after each fix was
identical to the evidence before it. That is what made this expensive: not
the difficulty of any one bug, but that the pipeline had **no way to report
where it stopped**. We bisected twelve stages by guessing.

The structural lesson is `PRD.md` Q1: a feature that can fail in twelve
places must say which one. Diagnostics are not a debugging aid to add when
stuck — for this feature they are part of the feature.

### 10.2 The algorithmic bug: thresholds tied to polling rate

`ShakeGestureRecognizer` gates every sample on `minDistance = 12pt` — the
distance between **two consecutive events**. That makes the threshold a
function of the device's event rate, which the algorithm never sees:

| Device rate | Gap between events | Speed needed to clear 12 pt |
|---|---|---|
| 60 Hz | 16.7 ms | 719 pt/s |
| 125 Hz | 8 ms | **1500 pt/s** |
| 1000 Hz gaming mouse | 1 ms | 12000 pt/s |

Meanwhile `minSpeed` — the only thing the sensitivity slider controls — sits
at 239 pt/s at the user's setting. So `minDistance` is 3–6× stricter than
`minSpeed` on ordinary hardware: **it dominates, and the slider is
decorative.** Dragging it to maximum changes nothing the user can feel.

Worse, the faster the device reports, the harder the gesture becomes. A
shake stroke of ~100 pt over ~80 ms is a real, vigorous shake; sampled at
125 Hz it arrives as ten ~10 pt deltas, each rejected, and not one reversal
is ever counted. The gesture is *physically correct and algorithmically
invisible*.

### 10.3 Why 96 green tests never caught it

The recognizer's tests feed **one sample per direction change**:

```swift
for dx: CGFloat in [20, -20, 20, -20, 20] {
    x += dx
    t += 0.01                       // 20 pt per 10 ms = 2000 pt/s
    results.append(recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: t))
}
```

That is a square wave at 100 Hz with the direction inverting on every single
sample. No pointing device produces it. Real input is a smooth oscillation
sampled far faster than it turns, so consecutive deltas are *small* and
mostly *same-direction* — precisely the case the tests never construct.

The suite therefore verifies the algorithm against a caricature of its own
input, and passes with complete confidence while the feature is dead. This
is `PRD.md` Q2: an algorithm that consumes a hardware event stream has to be
tested against a **recording** of that stream. Synthetic points can only
confirm the assumptions we already made — including the wrong ones.

### 10.4 The fix: strokes, not samples

Counting samples is the mistake. The gesture is about **strokes** — runs of
motion in one direction — and a stroke is the same physical thing whether it
arrives as 5 events or 500.

```
for each sample:
    delta = position - lastPosition
    if |delta| < noiseFloor: ignore          # jitter, rate-independent
    projection = delta · currentDirection
    if projection >= 0:
        strokeLength += |delta|              # still going the same way
    else:
        if strokeLength >= minStrokeLength:  # a real stroke just ended
            reversals += 1
        currentDirection = normalize(delta)
        strokeLength = |delta|
    if reversals >= requiredReversals within window: FIRE
```

Properties this buys:

- **Rate invariance** (`PRD.md` Q5). Ten 10 pt deltas and one 100 pt delta
  are the same stroke. A 60 Hz mouse and a 1000 Hz mouse need the identical
  physical gesture.
- **A slider that works.** `minStrokeLength` is the amplitude of the gesture
  in points — the thing the user is actually adjusting — so sensitivity maps
  onto it directly and legibly (roughly 80 pt at 0, 25 pt at 1).
- **Deliberate drags stay safe.** Dragging a slider is one long stroke; it
  never accumulates reversals. The old speed filter existed to reject that,
  and stroke amplitude plus the time window rejects it more honestly.
- **Testability against reality.** Strokes are what a recorded trace
  contains, so traces become the natural test input.

### 10.5 Postscript: the same mistake, twice, in the same function

§10.2 blamed `minDistance`. Measurement said otherwise, and the real answer
was one layer below it.

With `ShakeDiagnostics` in place, a single shake produced:

```
events=1526  rate=79/s  rejected(distance)=357  rejected(speed)=1165
strokes=3  reversals=0  fires=0  clockRatio=41.671
```

`clockRatio` compares elapsed time as the recognizer measures it against the
wall clock. It should read 1.000. **41.671 is exactly 125/3** — this Mac's
mach timebase. `CGEvent.timestamp` is already in nanoseconds, and T4.1 had
added a mach-timebase conversion to it, inflating every `dt` by 41.67×.

Everything follows from that one line: every speed read 41.67× too small (so
`minSpeed` was unreachable), and the 0.4 s idle reset became 9.6 ms of real
time — shorter than the 12.7 ms between events — so **every single sample
reset the reversal streak**. `reversals=0` across 1526 events was not a
threshold being missed. It was the streak being wiped between every pair of
samples.

Note the shape. T4.1 was itself a fix for "shake fires unpredictably", and it
made things worse in a way nothing could see. Three commits before it
(`91d7c97`, `27f4575`, `78877b3`) had tried to fix the same symptom by
changing the *gating*. Five attempts, all reasoning about the wrong layer,
because the layer below was unobservable.

And the tests could not have helped. `ShakeTimestampTests` built its input
with `machTime(fromSeconds:)` — the exact inverse of the function under test:

```swift
let converted = CursorShakeDetector.seconds(fromMachTime: machTime(fromSeconds: seconds))
XCTAssertEqual(converted, seconds)          // tautology
```

A test cannot check a unit it also invents. §10.3 said the same thing about
the recognizer's square-wave inputs; this is the second instance in the same
feature. The rule worth keeping: **when a value's unit comes from outside,
verify it against a reference you did not derive** — here, the wall clock.
`clockRatio` stays in the diagnostics permanently for that reason.

The distance gate from §10.2 is still wrong — it is still tied to polling
rate, and Fase 8 still replaces it. It just was not what was killing the
gesture.

### 10.6 What the recorded corpus actually said

Fase 7 replaced argument with evidence: six gestures, performed by hand on
this Mac, recorded as raw event streams and replayed. The result reordered
the whole of Fase 8.

| trace | rate | median step | verdict wanted | verdict today |
|---|---|---|---|---|
| brisk shake | 75/s | 12.9 pt | fire | fires |
| gentle shake | 61/s | 8.9 pt | fire | fires |
| slow drag | 75/s | 3.6 pt | silent | silent |
| finder → finder | 42/s | 7.2 pt | silent | silent (fires when resampled) |
| **window drag** | 75/s | **27.0 pt** | **silent** | **fires** |

Two findings, neither of them the one §10.2 predicted.

**The gentle shake was never the problem.** It fires today, despite a median
step below the 12 pt gate, because the peak of each stroke clears it even
when the median doesn't. The distance gate is still wrong — it is still tied
to polling rate — but it was not suppressing the gesture.

**Dragging a window summons a shelf.** That is the real defect, and the
corpus explains it. A window drag's median step is 27 pt — *more than twice*
a brisk shake's 12.9 pt — so no threshold on distance or speed can separate
them. What separates them is how tightly the direction changes are packed:

```
reversals in the busiest 0.6 s window
  brisk shake    7
  gentle shake   3
  window drag    2
  finder drag    1
  slow drag      1
```

`requiredReversals = 3` has **no bound on the time those three reversals may
span**. `idleResetInterval` only resets when two consecutive *samples* are
0.4 s apart, which during continuous dragging never happens. So the counter
accumulates across seconds, and any drag that wanders enough eventually
reaches three. Three reversals over two seconds is not a shake; three within
0.6 s is.

That gives Fase 8 a separator derived from data rather than intuition, with
margin on both sides: **≥3 reversals inside a 0.6 s window** admits brisk (7)
and gentle (3), rejects window (2), finder (1) and slow (1).

**A note on the sixth trace.** `diagonal-shake` was recorded as a shake, but
the recording disagrees: 5 direction changes across 4.4 s, roughly one every
0.7 s, against the brisk shake's 13 in 1.8 s. By reversal density it is
indistinguishable from the window drag. It fires today for exactly the reason
the window drag does. It is left in the corpus, labelled and unmodified,
rather than quietly reclassified — a corpus is only evidence for as long as
nobody edits it to agree with them. It needs re-recording as a genuinely
rapid diagonal shake before it can assert anything.

### 10.7 The rewrite, and what the corpus verified

Fase 8 replaced the sample-based recognizer with a stroke-based one. The
thresholds are not guesses — every one of them comes from the twelve recorded
gestures.

**Direction is sampled per unit of travel, not per event.** Raw movement
accumulates until it reaches `directionQuantum` (6 pt) before a direction is
taken from it. At 1000 Hz that takes many samples and at 60 Hz it takes one,
but either way a direction arrives every 6 pt. This is what removes the
polling rate from the algorithm entirely: there is no longer any threshold
measured between two consecutive events.

**A stroke has to be plausible.** A completed stroke under 25 pt is jitter;
over 400 pt it is travel rather than oscillation. Those bounds sit in the gap
the recordings left:

```
median stroke length
   gentle shake    140 pt
   brisk shake     165 pt
   slow drag       183 pt
  ─────────────────────────  400 pt
   Finder drags    305…551 pt
   window drags   1255…2102 pt
   "diagonal"     1509 pt
```

**Reversals only count together if they are close in time.** This is the
bound the old version lacked completely, and the reason a window drag
summoned a shelf: `requiredReversals = 3` with no window, and an idle reset
that only fired on a 0.4 s gap between *samples* — which during a continuous
drag never happens. Counting reversals inside a 0.6 s window separates the
corpus cleanly:

```
counted reversals in the busiest 0.6 s
   brisk shake     7   ← fires
   gentle shake    3   ← fires
  ─────────────────────
   slow drag       2
   window drags    0…2
   Finder drags    0…1
   "diagonal"      0
```

**The slider finally controls something.** It maps onto `requiredReversals`,
3…5. At maximum sensitivity a gentle shake (3) is enough; at minimum only a
deliberate one (7) is. Every recorded piece of ordinary work tops out at 2,
so no setting turns work into a shelf — which is the property that makes it a
sensitivity control rather than a false-positive dial.

What the corpus verified, as assertions rather than intuitions: two shakes
fire, ten drags stay silent, one recorded gesture gives the same verdict
replayed at 60, 125 and 1000 Hz, and the slider changes which shakes count
without changing which drags do.

**The `diagonal-shake` trace does not fire, and that is correct.** Its median
stroke is 1509 pt and it produces one direction change every 0.7 s — by every
measure that separates a shake from a drag, it is a drag. It fired under the
old recognizer for precisely the reason a window drag did. It stays in the
corpus, unedited, asserted as it actually behaves; a real rapid diagonal
shake still needs recording before anything here proves diagonal shakes work.

### 10.8 What the four sessions actually cost, and why

Five bugs, one symptom, in strict order of discovery:

1. Ad-hoc signing pinned each TCC grant to a cdhash every rebuild invalidated
2. `tccutil reset` re-granted to a still-running old binary
3. A persisted "Later" suppressed the prompt entirely after a reset
4. `CGEvent.timestamp` was multiplied by the mach timebase it was already in
5. Three reversals with no time bound made any wandering drag a shake

Each was invisible behind the next. Fixing 1–3 changed nothing observable
because 4 was also broken; fixing 4 revealed 5 rather than fixing the
feature. Four separate rounds of reasoning produced four wrong answers,
because the pipeline could not say where it stopped.

Two instruments ended it, and neither was a fix:

- **`clockRatio`** — the conversion compared against a clock we did not
  derive. It read 41.671 and settled a question that documentation,
  reasoning, and a green test suite had all got wrong.
- **the recorded corpus** — real gestures, replayed. It overturned the
  prediction in §10.2, found a false positive nobody had reported, and
  supplied every threshold in the rewrite.

The generalisation is in `PRD.md` Q1 and Q2, and it is the only part of this
worth carrying to another project: **a feature that can fail in many places
must report which one, and an algorithm fed by hardware must be tested
against a recording of that hardware.** Both times the tests were green, they
were green because they were built from the same assumption the code was
wrong about.

---

## 11. 5.0 — Dropsini

### 11.1 Renaming without losing anything

A new bundle ID starts from nothing: a fresh defaults domain, and code that
looks for its data under a new folder name. `LegacyMigration` bridges both
on the first launch as Dropsini, and it has to run before anything touches
`~/Library` — it is `AppDelegate`'s first stored property, because stored
properties initialise in declaration order and `shelfManager`, the next one,
is what loads the shelves (and creates the new support folder).

Moving the folder isn't enough on its own. `shelves.json` refers to staged
files by absolute URL, and a restored item whose file isn't where it says is
dropped at load — so the paths are rewritten, in the form `JSONEncoder`
writes them (slashes escaped, spaces percent-encoded). If something already
made the new folder, the old one is merged in without overwriting anything.
Settings are copied once, never over a value set under the new name.

What can't carry over is a TCC grant: macOS keys those to the bundle ID.
The existing `DropoverCloneDev` certificate is reused (`build.sh` falls back
to it), so the one re-grant is the last. `dropoverclone://` is still
answered so existing Shortcuts keep working.

### 11.2 Reorder and rubber band

The drop is handled in AppKit (§4), so reordering is too: the hosting view
asks its `ShelfReorderHandling` whether the drag in flight came out of this
shelf (`ShelfItemDrag.origin`, set when the drag starts). If so it's a
reorder — no drop-target border, a `.move` cursor, an accent bar at the
landing place, and on release a `store.move` — and it clears the drag-out
bookkeeping so the shelf neither hides nor removes anything on mouse up.

The landing place needs the tiles' frames, which only SwiftUI knows. Each
tile reports its frame in `.global` space through a preference; in a
hosting view that is the view's own top-left-origin coordinates, which is
what the drop point is converted into. The grid is lazy, so the index is
counted from the last *visible* item before the point, not by counting every
frame before it. Both the index and the rubber band's hit test are pure
functions (`ShelfGridGeometry`) with their own tests; the gestures around
them are verified by hand.

### 11.3 Watched folders and custom actions

A directory's file descriptor says only that something changed, so each
event rescans and diffs against what was there. A file is handed over once
its size holds still for one interval — the simplest test that catches a
download or a large copy mid-write — and files that settle together are
delivered together. Hidden files are skipped (a screenshot is written as one
and then renamed), as are in-progress download extensions.

Custom actions run in a login shell so the user's own PATH applies. Output
is collected by readability handlers rather than read to EOF: a command that
backgrounds something keeps the pipe open after it exits, and a blocking
read would never return — nor would a timeout implemented after it.

### 11.4 Localisation

The compiler lists every localizable key (`SWIFT_EMIT_LOC_STRINGS`), and
`Localizable.xcstrings` translates them. The work was making strings
findable: a `Text` given a `String` variable is verbatim, and a plural built
by appending "s" can't be translated at all — so display names go through
`String(localized:)`, toasts take a `LocalizedStringResource`, and each
plural form is spelled out. A test holds every translation to its source's
placeholders; a mismatch there is a crash, not a typo.

### 11.5 Liquid Glass

On macOS 26+ the shelf's backdrop is `NSGlassEffectView` instead of the HUD
`NSVisualEffectView`. Three things came with it:

- `ShelfGlass`'s sheen and lit edge are switched off — they were an
  imitation of what Liquid Glass draws for real, and on top of it they
  double into a visible border. A shelf's colour goes into the glass as its
  `tintColor`, with a 1pt line of it kept for identification.
- A faint scrim (`ShelfInk.recessed(0.22)`) sits between glass and content.
  Liquid Glass is much clearer than the HUD material and the shelf's text is
  light; over a white window it would wash out.
- The glass sits inside a `PassThroughView` that declines every hit test.
  It is a real subview of the hosting view, and interactive glass handles
  the mouse — without that, a press on the card's empty space could stop
  reaching SwiftUI, taking the rubber band and click-to-deselect with it.

Settings → General → Appearance turns it off; the views rebuild on the
switch (`.id`), since the two backdrops are different kinds of view.
Offscreen snapshots can't show real glass (it samples the screen), so this
look is judged on the running app.


### 11.6 Collapse and expand: animate the card, not the window

The window's frame used to be the animation — a bezier on
`NSWindow.animator().setFrame` — with the SwiftUI content filling it. Three
things came of that: the detail grid's adaptive columns reflowed on every
frame (one column, two, three, as the shelf widened); the window's curve
and the content crossfade's spring never agreed; and the bezier overshot,
reflowing everything twice.

Now `ManagedShelf.animateCard(to:)` resizes the window only where it can't
be seen: at once to hold the card both before and after (the extra is
transparent, and the card is pinned in place in the same screen update),
then the card moves on one SwiftUI spring — size, position, corners — and
once that has settled the window shrinks to fit, again atomically. Each
state's content is laid out at its final size throughout and revealed by
the card; the leaving state fades fast and the arriving one follows a beat
later. A frame whose content is bigger than it must say `minWidth: 0` /
`minHeight: 0`, or it takes the content's size — which is how the first
attempt jumped straight to full width.

**Then: a mask over a still card.** Animating the card's frame still
resized the glass `NSView` behind it on every frame, and Liquid Glass
renders asynchronously — its edge trailed the card by a frame, which read
as shaking and flicker — while a drop of several files restarted the
transition once per file. Now nothing that is an `NSView` changes size
while anything moves: the backdrop is laid out once at a *canvas* holding
the card before and after, the contents are laid out once and only
translate, and the spring moves a rounded mask. Size changes are one
Combine stream with `removeDuplicates`, so only a real change animates;
the settle step doesn't touch a window that's already the right size; and
the arrival's grow-in is a SwiftUI scale rather than a window resize. The
hosting view sits in a plain container view — as a window's content view
it resized the window itself on every animated change
(`NSHostingView.updateAnimatedWindowSize`), which a swept clear turned
into a runaway layout loop and a crash.

Doing this found that the card had filled its whole window since v3.9,
when `.padding(shadowPadding)` went missing: the shadow was clipped and the
card was 44pt bigger than `ShelfMetrics` said. The metrics are now the
sizes that were actually on screen, and the margin is back.

## 12. The notch (6.0)

The plan and every decision behind it are in `docs/roadmap/v1-notch.md`; this
section keeps only what isn't obvious from the code.

### 12.1 Two windows per notch

A window ignores the mouse entirely or not at all. The closed notch has to
take hover, clicks and drags from other apps while letting the menu bar
beside it work, and the open notch has to let clicks beside its shape
through. So a small sensor window covers exactly the closed notch (opaque
hardware, or our own simulated one), and the panel that draws the shape ignores the
mouse until the notch opens — and then only outside the shape, toggled by
mouse-moved monitors, which need no permission.

### 12.2 Now Playing through perl

Since macOS 15.4 MediaRemote only answers Apple-entitled processes.
`/usr/bin/perl` is one, so the vendored mediaremote-adapter
(`ThirdParty/mediaremote-adapter/VENDORED.md`) runs its script in perl, which
loads the adapter framework — embedded in the app but never linked — and
streams JSON lines. Built from source by the `MediaRemoteAdapter` target, so
there is no binary in the repo to trust. The stream is diffed; the merge is
`NowPlayingStream` and is tested against real output. Everything about it
sits behind `NowPlayingSource`, so if Apple closes this door, only that one
type changes.

### 12.3 The visualizer is Core Animation

It doesn't show the audio — that needs a capture permission — only that
something plays. Written as a repeating SwiftUI animation it cost ~8% CPU,
permanently, while music played: SwiftUI re-evaluates the view every frame
in-process. As `CABasicAnimation`s on layers it runs in the render server
and the app sits at 0%.

### 12.4 YouTube Music comes first, and is pressed, not commanded

The YouTube Music web app (installed from Chrome) is shown whenever it is
open, playing or paused, ahead of whatever the system last heard from.

*Reading* it: MediaRemote keeps every client apart. The web app is
`com.google.Chrome.app.cinhimbnkkaeohfgghhklpknlkffjgod` ("YouTube Music"),
a YouTube tab is `com.google.Chrome`. mediaremote-adapter reports only the
active client, so `MediaHelper/MediaClients.m`, our own small framework run
in `/usr/bin/perl` the same way, polls every client once a second and
prints a line when something changes. The private calls' shapes were
measured: `MRMediaRemoteGetNowPlayingClients(queue, ^(clients))`,
`MRNowPlayingPlayerPathCreate(origin, client, player)`,
`MRMediaRemoteGetNowPlayingInfoForPlayer(path, NULL, queue, ^(info, _))`.
Per-client info carries no artwork. The cover appears when YouTube Music
is the active client, whose report the notch then uses.

*Controlling* it: MediaRemote can't. `MRMediaRemoteSendCommandToPlayer`,
`…ToClient` and `…ToApp`, even with a fully resolved player path
(`MRMediaRemoteGetNowPlayingPlayerForClient(client, origin, queue, ^(player, error))`),
all reached the paused YouTube video instead: the browser owns both
sessions and hands every command to the one it considers active. A first
attempt drove the page with JavaScript over Apple Events. It works, but it
needs the browser's "Allow JavaScript from Apple Events" switch, which is off
by default, so it was replaced: `YouTubeMusicControl` presses the player's
own buttons through Accessibility, the permission shake already holds. It
finds them by DOM class rather than by label, so the UI language doesn't
matter, and caches them because the first walk takes about 250ms. Measured: a
press toggled YouTube Music and left the YouTube tab alone. Seeking stays
MediaRemote-only, so the scrubber is read-only while YouTube Music is
controlled through its buttons. `MediaPriority` holds the rule and its
tests.

### 12.5 The queue is read with JavaScript, after all

The Music tab can show YouTube Music's queue ("Up next") under the player,
behind a toggle, off until asked for. Accessibility can't read it: the page
builds the queue into its accessibility tree only while the full player page
is open, and under the mini player there is no queue in the tree at all
(measured: about 3,500 nodes, none of them a queue item). The page always
has it in its DOM, so `YouTubeMusicQueue` runs a line of JavaScript in the
web app's window over Apple Events, through `osascript` so it can run off
the main thread. This brings back the browser's "Allow JavaScript from Apple
Events" switch that §12.4 got rid of for the controls — but only for this
one feature, chosen by the user, and the list says how to turn it on when
it's off. Playing a song from the list clicks it on the page. The list is
read again every 3 seconds while it is shown and at once when the song
changes; the panel's window keeps room for it, so showing it is only the
shape growing.

Measured on a 74-song queue, a read takes about 250 ms. Only about 60 ms of
that is starting `osascript`; the rest is the browser. So it stays
`osascript` rather than an in-process `NSAppleScript`, which would have to
run on the main thread. The time goes elsewhere:

- **No unchanged resend.** The script hashes the list it builds, and answers
  only `=` when the hash is the one the app already has. An unchanged queue
  costs no 10 KB of JSON and no decode every 3 seconds.
- **Failures and timeouts.** A read gets 2 seconds before it is killed, and
  reads never overlap. The queue shown is kept through one or two failed
  reads, and kept while hidden or closed too, so showing it again needs no
  spinner.
- **Thumbnails the page hasn't loaded.** The page loads queue thumbnails as
  they scroll into view, so most rows carry a 1×1 `data:` GIF (50 of the
  74). The rows don't hold the video id either: the script runs in the
  page's isolated world, which can't see YouTube Music's own data. So
  `QueueArtworkCache` remembers each song's picture by title and artist
  once the page has loaded it.
- **The thumbnail cache.** It shrinks each thumbnail to 64 px and keeps it
  in memory and in `Caches/…/QueueArtwork` (50 MB, least recently used
  first out). It fetches a new queue's thumbnails ahead, four at a time.

## 13. Alcove as the style reference

[Alcove](https://tryalcove.com/) is the reference for how the notch *moves and feels*; `docs/merge-plan.md` ("UI direction") still decides what is in it.
Nothing of Alcove's name, branding or assets is used.
Its site has no screenshots, but its hero is a working web replica of the notch, and that code carries the real numbers.
They were read from it in November 2026 (site v1.7), together with the public changelog.

### 13.1 What Alcove does, measured

- **Closed:** 112×40 pt at the replica's scale, every corner a squircle (continuous curve, smoothing 0.65) of radius 12, so the bottom radius is 0.3 of the height.
  The top is flat and flush with the screen edge.
- **Hover:** the whole notch scales to 1.075 from its top edge on a bouncy spring (stiffness 250, damping 14: response ≈ 0.40 s, damping fraction ≈ 0.44), the radius goes 12 → 13, and a soft shadow appears (y 2, blur 16, 25%).
  Leaving uses a calmer spring (200 / 20, fraction ≈ 0.71).
- **Press:** the notch squashes to 0.94 (160 / 18, fraction ≈ 0.71) and springs back on release.
- **Live activity:** the closed notch widens 112 → 186 pt, about one notch-height of wing on each side (150 / 20, fraction ≈ 0.82); it shrinks back on a springier 175 / 17.5 (fraction ≈ 0.66).
  Wing content enters from opacity 0, blur 10 and `scaleX` 0 over 0.3 s, and leaves to blur and `scaleX` 0.25 over 0.25 s.
- **Music, closed:** a 22 pt cover with 6 pt corners on the left, 9 pt from the edge; while paused it shrinks to 0.85 and fades to 60%.
  On the right, four 2 pt bars 1.5 pt apart, bouncing between 3 and 12 pt on unequal periods (0.95, 1.46, 0.82, 1.24 s), filled with a vertical gradient between two colours of the cover; paused, they flatten to 2 pt.
  Hovering the bars blurs them and shows play/pause in their place; a click toggles playback.
- **QuickPeek:** hovering a live activity drops the notch from 40 to 72 pt (top radius 13, bottom 19; spring 250 / 21, fraction ≈ 0.66) and fades in one line under the wings: a note glyph, the title, `∙`, the artist, in 12 pt semibold at 85% grey, scrolling at 30 pt/s with faded edges.
  It enters from blur 10 and `scaleX` 0.75, 50 ms after the shape starts moving.
- **Elsewhere:** content arriving scales from 0.8, rises from a third of its height and un-blurs (150 / 14); the changelog adds a "simulated notch" for displays without one (alongside a pill), with reduced width, and later lowered the shadow's opacity.

### 13.2 Where UsageTray differed

1. **Corners.** `NotchShape` drew its bottom corners as quadratic curves, which are neither circular nor continuous; Alcove's are squircles.
2. **One spring for everything.** Open, close, peek and live activities all used `Motion.notch` (0.38 / 0.82); Alcove uses a bouncy spring for hover, a near-critical one for growing and a springier one for shrinking.
3. **Peek.** Ours grew 36×8 pt and showed nothing new; Alcove's hover is a small bouncy scale with a shadow, and hovering a live activity is a QuickPeek that says what the activity is.
4. **No press feedback** on the closed notch.
5. **Live activity transitions** were plain fades; Alcove blurs and squeezes content in and out.
6. **Music wings.** Our cover filled the height minus 10 pt and never showed pause; the bars were 2.5 pt wide, a solid accent, and couldn't be used as a play/pause button.
7. **Open content** switched tabs with opacity and a 0.96 scale; Alcove un-blurs content as it arrives.
8. **Player.** Elapsed and remaining time sat under the scrubber; the reference player puts them either side of it, on one line, under the title.
9. **Shadow** under the open notch was 50% black; Alcove's is lighter.
10. **Displays without a notch** got a 180 pt pill with fully round ends, and the default display mode didn't show a notch on the external display you work on while the built-in one was open but not main.

### 13.3 What changed, and what didn't

Items 1–9 were adopted; each is its own commit on `feat/alcove-polish`, and the springs live in `NotchMotion.swift`, as `Motion` extensions.
Two numbers differ on purpose.
The press spring is quicker than Alcove's (0.3 s instead of about 0.5 s), because the notch opens on release and the squash has to land within a quick click.
The QuickPeek line is 24 pt rather than Alcove's 32 pt on a 40 pt notch: it holds one line and nothing else.
A press now opens on release rather than on the way down, which is what lets it squash first; the rule is `NotchState`'s (`pressed`, `released(inside:)`), and a press released off the notch does nothing.
The simulated notch (item 10) follows the hardware rather than Alcove's pill: same proportions as the built-in notch, flat top, the hardware's bottom radius (§13.4).
Later the springs were calmed down from Alcove's numbers: on a panel as big as the open notch, the hover's bounce (fraction 0.44) and the springier shrink (0.66) read as wobble, so every size change now damps at 0.68 or more (hover) and 0.85 or more (everything else).
The blur on content arriving was dropped too: blurring a whole tab every frame dropped frames while the shape grew, so content fades and scales in, and a tab switch slides the way the tabs went.
Not adopted: Alcove's lock screen widgets, HUDs, notifications and notch outlines are features, not style, and UsageTray has no counterpart for them.
The Liquid Glass / Classic choice stays; Alcove's own glass option is close to our Liquid Glass.

### 13.4 The simulated notch

A display without a notch gets one drawn the way the hardware is: as tall as that display's menu bar, as wide as the built-in notch is for its height (measured from the built-in display when one is attached, otherwise 185 : 32, a 14" MacBook Pro's), with the hardware's bottom corner radius scaled to the height.
It is black and flush with the top edge, so the only thing telling it apart from a real one is that a screenshot shows it.
It is the same `NotchPlacement` as a hardware notch with `isHardware == false`: peek, open, drops and live activities go through exactly the same code.
The default display mode shows the notch on every display with one *and* on the main display (the one with the menu bar), so a Mac docked to an external display, lid open or closed, has a notch where the work is.

### 13.5 Deliberate edge push before clicking

Pointer activation now requires upward travel into the top edge, then a separate click while the notch is peeking.
Ordinary hover and sideways menu-bar travel leave it closed, preventing accidental activation.
`NotchEdgePush` accumulates upward travel within the target and arms only at the edge, so a slow approach works without requiring mouse events after the pointer is clamped.
The existing peek scale and shadow provide spring feedback, using `Motion.notchHover` with a 0.25 s response and 0.78 damping fraction; Reduce Motion keeps the state change without movement.
A click squashes the ready notch and opens it on release.
The hit region includes the exact top coordinate: `CGRect.contains` excludes `maxY`, which previously made that position fail the window controller's hit test.
Global mouse-up joins the existing local monitor so a click delivered to the system menu bar still completes an armed press.
Unarmed clicks remain inert; accessibility, links, gestures and file drops keep their explicit entry points.

### 13.6 Home reset badges and compact music controls

Each Home ring reads reset grants from its own account key, with one compact count across the still-standing grants.
Hovering the count shows each reset kind, status and deadline through the same detail view as Usage.
The hover overlay lives outside the open content's mask so Home's short height does not cut the details off.
YouTube Music adds a 44 pt control row under the rings, with previous, play/pause and next; pausing keeps the row available for resuming.
Other media keeps its full controls in Music.
The notch's AppKit backdrop now stays at the panel's fixed size, while a mask follows its shape, avoiding asynchronous glass resizing during open and close.
Opening uses a 0.3 s spring response at 0.9 damping, closing uses 0.25 s at critical damping, and content fades out before the shell finishes closing.
Shift-scroll tab navigation reverses the previous mapping; sideways trackpad swipes retain their direction.

### 13.7 Fullscreen changes, pinned displays and quiet badges

A Home reset badge appears only when the account has an unspent, unexpired reset grant.
No reset data or a zero active count leaves that corner empty; a short-window or weekly quota warning gets its own sign at the ring's top right.
The fullscreen policy stays per display: VLC fullscreen on the external monitor hides that monitor's notch while the Mac's remains available.
Workspace notifications are supplemented by a coalesced half-second window check while fullscreen hiding is enabled and the session is unlocked, because a player can resize without activating another app or changing Space.
Detection uses the display's Quartz bounds directly, and accepts regular applications' normal/floating windows while excluding Dock and other system panels.
Mac built-in and first external display modes stay attached to that display role when the menu bar moves; if the selected role is unavailable, the menu bar icon stays available for Settings.
The outgoing tab and header keep their selected tab during removal, avoiding a layout jump to Home before the close fade finishes.
The shell opens and closes with critically damped springs; hiding a display's notch fades its panel while removing its input sensor immediately, with stale completions unable to hide a newer reveal.
Screen lock still removes the windows immediately.
