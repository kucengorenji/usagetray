# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

UsageTray's macOS app, in `apps/macos/` of the UsageTray workspace: an agent
app (no Dock icon, no main window) that lives in the notch, in the spirit of
NotchNook. The notch opens into Home, Music, Usage and Tray tabs
(`UsageTray/Notch/`, `UsageTray/Media/`, `UsageTray/Usage/`); usage comes
from the workspace's Rust core through `crates/ffi`. It was Dropsini until
UsageTray 1.0.0, which grew out of a reimplementation of
[Dropover](https://dropoverapp.com/)'s shelf — a floating card you summon
mid-drag (cursor shake or ⌥Space), drop things onto, and drag back out —
still here as an optional mode. macOS 14+, SwiftUI for content, AppKit for
everything that has to float above other apps.

These docs carry the context, keep them in sync when the relevant thing changes:
- `README.md` — how to build/run, the permissions story, feature parity.
- `design.md` — the *why*: app shape, and the rationale behind each non-obvious choice.
- `../../README.md` — the product, its Platforms table (update it in every PR
  that changes a feature), and the data folder.
- `../../docs/merge-plan.md` — every decision behind the merge into UsageTray,
  including the UI direction, which overrides D6, D10 and D19 in
  `docs/roadmap/v1-notch.md`.
- `docs/roadmap/v1-notch.md` (Dropsini 6.0's list; its open items still
  stand) and `docs/roadmap/v2.md` (the next modules). `docs/history.md` and
  `docs/dropsini-prd.md` are history.

## Commands

```sh
../../scripts/create-signing-cert.sh   # ONCE, before the first build — see Signing below
./build.sh                          # usagetray-core (Rust) + xcodegen (if needed) + xcodebuild Release + staged signed .app at build/UsageTray.app
SKIP_CORE=1 ./build.sh              # the same, without rebuilding the Rust core
open build/UsageTray.app --args --demo   # usage from core's demo data, nothing probed
open build/UsageTray.app --args --demo --report   # or --settings: open that window at launch
open -a "$PWD/build/UsageTray.app" usagetray://notch/usage   # open the notch on a tab (home, music, usage, tray)
open build/UsageTray.app

xcodegen generate                   # regenerate the (gitignored) .xcodeproj — required after add/remove/rename of any source file
xcodebuild -project UsageTray.xcodeproj -scheme UsageTray -configuration Debug test   # all tests

swiftlint lint
swiftformat --lint .                # drop --lint to apply
```

Run a single test:
```sh
xcodebuild -project UsageTray.xcodeproj -scheme UsageTray -configuration Debug \
  test -only-testing:UsageTrayTests/ShakeGestureRecognizerTests/testCooldownPreventsImmediateRetrigger
```

`build.sh` does NOT run `xcodegen generate` on every run (only if the project is
missing). After touching `project.yml` or adding/removing/renaming a file, run
`xcodegen generate` yourself first.

## Signing / permissions (the thing that bites)

macOS keys TCC grants (Accessibility, Input Monitoring) to the app's **code
identity**. An ad-hoc signature has no certificate, so the identity is just the
code hash, which changes every rebuild — silently revoking both permissions and
leaving the shake gesture dead while System Settings still shows the switches on.

`../../scripts/create-signing-cert.sh` creates a local self-signed cert
(`UsageTrayDev`, or reuses `DropsiniDev` / `DropoverCloneDev`; no Apple account) and writes it into `Signing.xcconfig`,
which **both** `build.sh` and Xcode-started builds read — so the two produce the
same identity. The identity is resolved *before* `xcodebuild` runs, and the
staged copy is re-signed afterward, so both the DerivedData product and
`build/UsageTray.app` end up with the same identity and entitlements.
`Signing.xcconfig` is gitignored-adjacent config, not a secret — do not commit
a stale `LOCAL_CODE_SIGN_IDENTITY`.

The shake gesture needs **two** permissions (Accessibility *and* Input
Monitoring — it's a `CGEventTap`); with either missing the tap is created fine
but never receives events. The hotkey (Carbon) and the menu-bar/notch drop
targets (plain AppKit drag destinations) need no permission.

## Architecture

Ownership chain: `UsageTrayApp` (@main, Settings scene only, never shown) →
`AppDelegate` (app lifetime, menu bar item, permission gating, wires
shake/hotkey/drop triggers) → `ShelfManager` (owns every open shelf) →
`ManagedShelf` (one shelf: name, pin, expand state, selection, its
`FloatingPanel`) → `ShelfStore` (the items).

- **`ShelfStore` is the single source of truth for a shelf's items**, via
  `@Published`. Never route shelf state through a hand-rolled `Binding(get:set:)`
  — SwiftUI can't subscribe to it and the shelf silently stops updating.
- **Multi-shelf**: `summonShelf()` (shake/hotkey) reuses the most recent
  non-pinned shelf; pinning one makes the next shake spawn a new shelf.
  Drops on the menu-bar/notch targets go to `shelfForDrop()`, which follows
  the *Adding files* setting (last active / visible / new each time). **Every
  shelf is persisted** (`shelves.json`) and restored at launch — anything that
  enumerates live items (e.g. the launch staging sweep) must cover all shelves,
  not only `shelves.first`. `discardIfEmpty` tears down empty
  non-default shelves — the `FloatingPanel`→`ShelfView`→`ManagedShelf` chain
  is a retain leak otherwise (`teardown()` breaks it).
- **`ShelfItem.resolvedURL` (`stagedURL ?? url`) is what anything touching disk
  must use** — never `item.url` directly. `url` is only a stable identity for
  dedup and may point at a since-deleted source (Mail attachment, download).
- **Staging**: `ShelfStagingService` copies every dropped item into
  `~/Library/Application Support/UsageTray/Staging/<uuid>/` (`AppIdentity`;
  usagetray-core's database is in the same folder). Also there:
  `shelves.json` (every shelf; `shelf.json` is the pre-2.2 file, read once to
  migrate), `tray.json`, `Archives/` (zips).
- **Staging directories are keyed by item ID, so an item has exactly one
  owning shelf.** Moving an item between shelves is `detach` + `add`, never
  `remove` (which deletes the staged copy). `add` stages only items with no
  `stagedURL` yet.
- **AppKit/SwiftUI split**: panel sizing on expand/collapse is driven from
  `ShelfManager.makeShelf` (a Combine sink on `$isExpanded`), not from inside
  `ShelfView`, keeping AppKit out of the SwiftUI tree.

- **`LegacyMigration` is `AppDelegate`'s first stored property on purpose**
  — it moves the support folders and defaults of the app's earlier names
  (Dropsini, then DropoverClone) to UsageTray's before `ShelfManager` loads
  anything, and rewrites the staged paths in the shelf files. Don't reorder
  it below `shelfManager`. It skips the test host: a test run must never move
  real data. A new earlier name goes in `LegacyMigration.generations`.
- **User-facing strings must be localizable** — `Text`/`Button` literals,
  `String(localized:)`, or `LocalizedStringResource` (toasts) — and get an
  Indonesian entry in `UsageTray/Localizable.xcstrings`. A plain `String`
  shown in a `Text` is verbatim and never translated. And a literal passed
  to one of *our own* view initialisers isn't extracted at all — hand it to
  `Text("…")` directly (e.g. `Text("…").settingsFooter()`).
- The app icon and menu bar glyph are drawn in code (`scripts/icon/`);
  change the script and re-render rather than editing the PNGs.

### The notch (`UsageTray/Notch/`, 6.0)

`AppDelegate.notch` (`NotchCoordinator`) → one `NotchWindowController` per
display chosen by `NotchGeometry.placements(for:mode:)` → `NotchModel`
(`@Observable`; holds the pure `NotchState` reducer and its timers) and the
shared `TrayModel` (its own `ShelfStore`, persisted to `tray.json`).

- **Two windows per notch.** A sensor window exactly over the closed notch
  takes hover, clicks and drags; the panel above it draws the shape and
  ignores the mouse while closed. While open, the panel lets the pointer
  through outside the shape (mouse-moved monitors toggle
  `ignoresMouseEvents`). Don't merge them: a window can't ignore the mouse
  in part, and a drag from another app only reaches a window that takes it.
- **Pointer and drag are per source** (`NotchInputSource`), "inside" while
  either says so — the sensor's exit lands after the panel opens over it.
- Rules about opening and closing go in `NotchState.handle` with a test in
  `NotchStateTests`, never in the window code.
- The Tray's staged files are kept by the launch sweep only because
  `AppDelegate` adds the Tray's IDs to it — anything else that holds items
  outside `ShelfManager` must do the same.

### Usage (`UsageTray/Usage/`)

`AppDelegate.usage` (`UsageModel`, `@Observable`) owns `UsageCore` from the
`UsageTrayCore` package (`../../crates/ffi/swift`, built by
`../../scripts/build-xcframework.sh`; the XCFramework and its Swift file are
build output). Core probes, schedules and decides alerts on its own threads.

- Core's callbacks (`CoreObserver`) arrive off the main actor; `UsageObserver`
  hops to it. A state that differs only in `generatedAt` is dropped
  (`isSameContent`): core republishes every few seconds, and redrawing for
  that would break "no work while closed".
- What the closed notch shows is `NotchActivity.choose` (used-up limit >
  media > low limit > Tray), tested in `UsageSummaryTests`.
- Import the package as `@preconcurrency import UsageTrayCore`: its generated
  types aren't marked `Sendable`.
- Debug builds only the active architecture; `build.sh` builds Release for
  whatever architectures the core was built for.

### Input-handling constraints — each was a real regression, don't undo them

- Shake detector is a **`CGEventTap` on `.commonModes`**, not an `NSEvent`
  global monitor — NSEvent monitors stop firing during a drag session
  (`NSEventTrackingRunLoopMode`), which is exactly when shake-while-dragging
  needs to work.
- It watches only `.leftMouseDragged`/`.rightMouseDragged` — a shake with
  nothing held does nothing, on purpose. It can't inspect another app's drag
  payload; `NSPasteboard(name: .drag)` is not visible to background observers
  (this caused a full outage once).
- **`CGEvent.timestamp` is already nanoseconds, not mach absolute time** — a
  plain `/ 1e9` (`CursorShakeDetector.seconds(fromMachTime:)`). Applying the
  mach timebase inflated every interval ~41.67× on Apple Silicon and defeated
  every time-based guard in the recognizer; it was measured against an
  independent clock (Shake Diagnostics' `clockRatio`, `design.md` §10.5). Earlier
  notes claiming the opposite were wrong — settle unit questions by measuring.
- Hotkey is **Carbon `RegisterEventHotKey`**, not NSEvent — NSEvent can observe
  but not consume the keypress, so it leaked to the focused app.
- **Clicking outside a shelf does not dismiss it** (Dropover doesn't either):
  a shelf stayed open only to vanish as you reached for the window you meant
  to drag into. Esc / ✕ / the menu bar item close one. A click *on* a shelf
  activates the app so it gets key presses — showing one still doesn't.
- The shelf's drop target is **AppKit**, on the panel's hosting view, not
  SwiftUI `.onDrop`: a drag from a browser or Photos is a file promise, and
  `NSItemProvider` can't claim one. `receivePromisedFiles` may only be called
  during `performDragOperation`, so the loader claims promises synchronously
  there — it cannot be unit-tested, and the drop path logs instead.
- Permission alerts: at most once per launch, not re-shown after "Later"
  (persisted) — except when a permission goes from granted back to missing,
  which asks again (T9.4). Add any new permission to `ShakePermission`, don't grow a
  third alert path.
- `FloatingPanel.isMovableByWindowBackground` is `false` — otherwise dragging a
  row out of the shelf gets read as "move the window". Repositioning goes
  through `WindowDragHandle`.
- A drag of a shelf's **own** items is a reorder, recognised by
  `ShelfItemDrag.origin` in `DragReportingHostingView` — not a drop. Treating
  it as a drop added the item a second time and hid the shelf.

The pure, unit-tested cores: `ShakeGestureRecognizer` (shake algorithm, no
AppKit), `ShelfItemSummary`, `NotchDropTarget` geometry, `PanelPlacement`.

## Concurrency (Swift 6)

The app target builds in Swift 6 language mode with
`SWIFT_DEFAULT_ACTOR_ISOLATION: MainActor`: every type is main-actor isolated
unless it says otherwise. The test target is nonisolated by default and each
`XCTestCase` is marked `@MainActor`.

- **Anything that runs on a background queue must be `nonisolated`** — the
  type, or the function. A closure *written* in main-actor code is isolated
  to the main actor, and when a framework calls it on another queue it traps
  at runtime (this is how `CustomActions` crashed the hang test). The ones
  that are: `ShelfDropLoader`, `ShelfItem`, `ShelfStagingService`,
  `CustomActions`, `AppPreferences`, `Log`, `FileSize`, `ImageDimensions`,
  the zip helpers in `InstantActionsService`, `ShelfArchivePromiseDelegate`.
- Completions that hop back to main are typed `@MainActor (…) -> Void`.
- `nonisolated(unsafe)` / `@unchecked Sendable` only with a comment saying
  why it is safe (NSCache, UserDefaults, a lock-guarded class).
- New observable models use `@Observable`. `ShelfStore` and `ManagedShelf`
  stay `ObservableObject`: `ShelfManager` drives persistence and panel sizing
  from their Combine publishers, and macOS 14 has no continuous replacement
  (`Observations` needs macOS 26).

## Conventions

- Run every command here from `apps/macos/`. The app's version is the
  workspace's (`../../Cargo.toml`); bump both, or `build.sh` refuses to build.
- Surgical diffs, one commit per task, on a branch off the workspace's `main`,
  one PR per merge stage.
- Definition of done: `./build.sh` succeeds + tests green + surgical diff.
- SwiftLint/SwiftFormat configs are deliberately light and match the existing
  hand-written style (`--self remove`, no trailing commas, short math names
  allowed). Don't let the formatter reflow unrelated code.
