# v1 — Dropsini in the notch

> Dropsini 6.0's task list, kept for its decisions and the items still open.
> The app is UsageTray's macOS app since 1.0.0, and its code is under `UsageTray/` now.

The live task list for 6.0.
It replaces `task.md` and `TASKS.md`; their history is in git, and the items still open there are carried over below.
`v2.md` holds what comes after.

## Goal

Dropsini stops being a Dropover clone and becomes a notch app in the spirit of NotchNook.
The notch is the app's home: it expands from the hardware notch into a black panel with a **Home** tab (media player plus a Tray summary) and a **Tray** tab (the file shelf).
The shake-summoned floating shelf stays as an optional mode, because NotchNook has nothing like it.

## Decisions (settled, don't re-open)

D6, D10 and D19 are superseded by "UI direction" in the UsageTray workspace's `docs/merge-plan.md` (Liquid Glass with a Classic option, a tab pill under the panel, a size per tab).

| # | Decision |
|---|---|
| D1 | Notch is the primary surface. Shelf engine (items, actions, persistence) is reused as the Tray. Shake shelf stays, can be switched off. |
| D2 | v1 = notch shell + Tray + Media. v2 = Calendar, Mirror, battery/charging activity, volume/brightness HUD. v3 = launcher, clipboard history, widget system. |
| D3 | Macs and displays without a notch get a virtual notch (black pill, top centre). Settings picks: main display / all displays / notched displays only. |
| D4 | Direct distribution (DMG) only, never the App Store. Private APIs are allowed where they earn it. |
| D5 | macOS 14+, Swift 6 language mode with main-actor default isolation. New models use `@Observable`; `ShelfStore` / `ManagedShelf` stay `ObservableObject` (see Chunk 0). Liquid Glass stays on macOS 26 where it fits. |
| D6 | Notch body is pure black, blends into the hardware, inward-curving top corners, continuous bottom corners, spring from the notch. Accent colour comes from content (album art). Glass only on the shake shelf and Settings. |
| D7 | Hover = peek (slight widen), click = open fully. A drag nearing the notch opens the Tray. Haptics on. All configurable. |
| D8 | Name, bundle ID and icon stay Dropsini. |
| D9 | Incremental: upgrade the toolchain first, then build `Notch/` as a new module on top of the existing shelf code. No greenfield rewrite. |
| D10 | Open layout: tab bar top-left, Home and Tray tabs, built on a module protocol so v2 tabs plug in. |
| D11 | Closed state: while media plays the notch widens slightly, artwork left, visualizer right. Tray badge shows item count. Idle = exactly the hardware notch, invisible. |
| D12 | Now Playing via vendored [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter), behind a `NowPlayingSource` protocol so it can be swapped. |
| D13 | Tray = one dedicated, permanent `ManagedShelf` ("Notch Tray") that survives restarts. Shake shelves stay separate. Items drag between them. Tray has an AirDrop drop zone. |
| D14 | Notch hides while an app is fullscreen on that display (configurable), and never shows on the login or lock screen. |
| D15 | Unit tests for pure logic only (geometry, state machine, parsers, display rules). UI is tested by hand. Existing tests stay green. |
| D16 | Docs: this file and `v2.md`. `PRD.md`, `design.md`, `README.md` are rewritten in the last chunk. |
| D17 | Menu bar icon stays (Settings, Quit, shake shelf), with an option to hide it; the notch's right-click menu then reaches Settings. |
| D18 | Gestures: two-finger swipe down on the notch opens, swipe up or click outside closes, swipe left/right on the player skips tracks. All can be switched off. |
| D19 | Open size is fixed at about 640×190 pt. No user resizing and no size slider in v1. |
| D20 | Settings gets **Notch** and **Media** panes, the existing shelf panes merge into **Shake Shelf**. Onboarding introduces the notch first and asks for a permission only when the feature that needs it is turned on. |

## Rules for every chunk

Each chunk ends with an app you can build, open and test by hand.
Done means: `./build.sh` succeeds, tests green, `swiftlint` clean, one commit (or a few small ones) per chunk, and the "Check by hand" list passes.
New user-facing strings are added in both English and Indonesian (`Localizable.xcstrings`).

---

## Chunk 0 — Toolchain baseline

Nothing visible changes; the app has to behave exactly as 5.0 does.

- [x] `project.yml`: deployment target `14.0`, `SWIFT_VERSION: "6.0"`, `SWIFT_DEFAULT_ACTOR_ISOLATION: MainActor`, approachable concurrency, `MARKETING_VERSION` `6.0`.
- [x] Fix every Swift 6 strict-concurrency error properly: background-queue code made `nonisolated` (drop loading, staging, custom actions, zip, OCR), main-hopping completions typed `@MainActor`, every `nonisolated(unsafe)` / `@unchecked Sendable` commented. Rules written down in `CLAUDE.md` → Concurrency.
- [x] Remove the macOS 13 `@available` annotations.
- [x] Delete `task.md` and `TASKS.md`; point `CLAUDE.md`, `PRD.md`, `README.md` and `design.md` at `docs/roadmap/`.
- [x] Update `README.md` requirements (macOS 14+, Swift 6).
- [x] ~~Migrate every `ObservableObject` to `@Observable`~~ — **decided against for the shelf models.** `ShelfManager` drives persistence and panel sizing from Combine publishers on `ManagedShelf` / `ShelfStore`; on macOS 14 the only `@Observable` replacement is the one-shot `withObservationTracking` (`Observations` needs macOS 26). Rewriting that layer risks the panel-sizing fixes for no user-visible gain. New code (`Notch/`) uses `@Observable`.

**Check by hand:** shake, hotkey, drop and drag-out, Quick Look, Settings and the welcome flow all work as before.

## Chunk 1 — Notch geometry and display model ✅

Pure logic, no UI yet. Code: `UsageTray/Notch/NotchGeometry.swift`.

- [x] Virtual notch rect for screens without one: top centre, as tall as the menu bar (24pt when it auto-hides), 180pt wide.
- [x] Display policy as a pure function, `NotchGeometry.placements(for:mode:)`. `notchedDisplays` (the default) falls back to the main display when no display has a notch, so a Mac without one still gets the app.
- [x] Re-evaluated on `NSApplication.didChangeScreenParametersNotification` (`NotchCoordinator`).
- [x] Unit tests: `NotchPlacementTests`, plus the existing `NotchGeometryTests`.

## Chunk 2 — Notch window and shape ✅

Code: `NotchWindows.swift`, `NotchShape.swift`, `NotchCoordinator.swift`.

- [x] Two windows per notch. A **sensor** window exactly over the closed notch (and its activity wings) takes hover, clicks, right-clicks and drags. A **panel** (borderless, non-activating, one level above) draws the shape and ignores the mouse while closed.
- [x] Clicks outside the shape fall through: while open, the panel's `ignoresMouseEvents` follows whether the pointer is inside the shape (global + local mouse-moved monitors, no permission needed).
- [x] `NotchShape`: concave top flare, rounded bottom, both radii animatable. No flare on a closed hardware notch, where it would show as a bump on the menu bar.
- [x] One `NotchWindowController` per placement, rebuilt by `NotchCoordinator` when displays change.
- [x] `NotchDropTarget` only installs when the notch app is switched off (`NotchPreferences.isEnabled == false`), as the 5.0 fallback.

**Check by hand:** on the built-in display the black shape sits exactly over the hardware notch with no visible edge. An external display (in "all displays" mode) shows the virtual pill. Clicks beside the open notch reach the menu bar and apps.

## Chunk 3 — State machine and interaction ✅

Code: `NotchState.swift` (pure reducer), `NotchModel.swift`, `NotchSwipe.swift`.

- [x] `NotchState` reducer, tested in `NotchStateTests`: phases `closed` (with `showsActivity`), `peek`, `open`. It returns effects (dwell and collapse timers, haptic) and does no work itself.
- [x] Pointer and drag are tracked per source (sensor, panel), and the notch counts as "inside" while either one reports it. Otherwise the sensor's exit, arriving just after the panel opens over it, would start closing it.
- [x] Two-finger swipe: down over the closed notch opens it, up over the open notch's top band closes it. Normal scrolling in the Tray is left alone. Tested in `NotchSwipeTests`.
- [x] `Motion.notch` spring; Reduce Motion turns it off.
- [x] Haptic on open and on a drag reaching the notch.
- [x] Right-click menu on the notch: Open Notch, Show Shelf, Settings…, Quit.
- [x] Esc closes (but cancels a rename instead, if one is in progress); the panel takes the keyboard on open and gives it back on close.

**Check by hand:** hover peeks, click opens, click outside and Esc close, swipes work and normal scrolling doesn't trigger them, nothing flickers when the mouse grazes the edge.

## Chunk 4 — Open layout and module system (partly)

- [x] Tab bar on the left of the camera, Settings on the right, nothing under the hardware. Home and Tray; the last tab is remembered.
- [x] Fixed open size of 640×190 pt.
- [x] Closed-state wings: tray icon on the left, item count on the right. Media takes the leading wing in chunk 7.
- [ ] `NotchModule` protocol. Deferred until a third tab exists (v2): today the tabs are a `NotchTab` enum switched over in `NotchOpenView`, which two modules don't justify abstracting.

**Check by hand:** switching tabs is instant and keeps the shape steady; the tab bar never sits under the hardware notch.

## Chunk 5 — Tray ✅ (two items moved later)

Code: `TrayModel.swift`, `NotchViews.swift`.

- [x] **Changed from D13:** the Tray is its own `ShelfStore`, persisted to `tray.json` (`ShelfPersistenceService.tray`), not a `ManagedShelf`. A managed shelf comes with a floating panel and a lifecycle (shown, hidden, discarded when empty, listed in the menu bar), and the Tray has none of that. Items are staged exactly as on a shelf. The launch sweep keeps the Tray's staged files (`AppDelegate`).
- [x] Tray tab: one scrolling row of `ShelfItemTile`s with their full context menu: select (⌘ and ⇧ too), remove, rename, move to folder, move to a new shelf, share, OCR, convert, resize, Markup, copy as plain text, drag out.
- [x] Drag-in: a drag reaching the notch opens it on the Tray. Dropping there, or on the closed notch itself, adds the items. Promised files are claimed synchronously, as on shelves.
- [x] AirDrop zone at the end of the Tray: a drop on it goes to AirDrop and stays out of the Tray.
- [x] Home tab: the latest four Tray items (draggable) plus "Open Tray".
- [x] Closed wings with the Tray item count (gone at 0). Clear button in the header on the Tray tab.
- [x] Dragging between the Tray and shake shelves follows the copy/move preference (done later, see "Still open in v1").
- [x] Quick Look (Space) and keyboard selection in the Tray (done later, see "Still open in v1").

**Check by hand:** drop from Finder, a browser image and text; drag out to Finder, Mail and Slack; AirDrop to a phone; quit and relaunch and the Tray is still full.

## Chunk 6 — Now Playing source ✅

Code: `UsageTray/Media/`, `ThirdParty/mediaremote-adapter/`.

- [x] mediaremote-adapter vendored at a pinned commit (BSD 3-Clause, licence bundled). It is built from source by the `MediaRemoteAdapter` target and embedded but not linked. Details in `VENDORED.md` and `design.md` §12.2.
- [x] `NowPlayingSource` protocol; `MediaRemoteAdapterSource` runs `stream --micros --debounce=60` in `/usr/bin/perl`. If perl dies it is restarted with backoff (1s doubling to 60s), and the backoff resets after a healthy run. Commands go through one-off `send` / `seek` runs.
- [x] `NowPlaying` with elapsed time computed from the timestamp.
- [x] Tests (`NowPlayingStreamTests`): full payload, diff merge, null removal, empty payload, malformed lines, base64 artwork, elapsed interpolation, lines split across reads.
- [x] Verified on macOS 27.2: a YouTube video in Chrome reaches `MediaModel` (log "Now playing … in com.google.Chrome").

## Chunk 7 — Media UI ✅

- [x] Home player: artwork (click opens the source app) with the app's icon in its corner, marquee title and artist, a scrubber that seeks by click or drag, and previous / play-pause / next.
- [x] Accent colour from the artwork: the most-covered saturated hue, lifted to stay readable on black (`ArtworkAccent`, tested).
- [x] Visualizer bars in the accent colour, animated with Core Animation. App CPU is 0% while music plays, against 8% for the first SwiftUI version.
- [x] Two-finger swipe left/right on the open Home tab skips tracks.
- [x] Closed live activity: the cover on the left and bars on the right while playing. It stays 4s after a pause, then falls back to the Tray badge, or to nothing.
- [x] "Nothing playing" empty state.

**Check by hand:** artwork and accent change on each track; seeking is accurate; the activity appears and disappears cleanly; prev/next/play work in Music, Spotify and a browser.

## Chunk 8 — Fullscreen, lock screen, Spaces ✅

Code: `NotchVisibility.swift`, `NotchCoordinator.observeVisibility()`.

- [x] Fullscreen detection per display. A layer-0 window of another app that covers the whole display, menu bar area included, counts as fullscreen; a maximised window never covers that area. It reads bounds and owner only, so no Screen Recording permission is needed. It is checked on Space and front-app changes, and again 0.9s later, once the fullscreen animation has finished.
- [x] Hidden on screen lock and screensaver, shown again on unlock or stop. An open notch closes first.
- [x] Spaces and Mission Control: both windows use `.canJoinAllSpaces` + `.stationary` + `.fullScreenAuxiliary`.
- [x] Tests: `NotchVisibilityTests` (fullscreen vs maximised, own windows and overlays, other displays, coordinate flip, the rule).

**Check by hand:** a fullscreen video and a game hide the notch; Exposé, Mission Control and Space switches don't break it; the lock screen shows nothing.

## Chunk 9 — Settings and onboarding ✅ (one item changed)

- [x] **Notch** pane: on/off, Show On (D3), Hide in Full Screen, Open With (click, hover peeks / hover), Swipe gestures, Haptics. Every change applies live.
- [x] Media section: Show What's Playing. Off stops the perl helper.
- [x] Show Icon in Menu Bar (D17). The icon can only be hidden while the notch is on, so Settings always stays reachable.
- [x] Shelves pane: the old "drop on notch" toggle is hidden while the notch app owns the notch.
- [x] Welcome: "Meet your notch" comes first, and shake is labelled optional. Permissions were already asked only from their own Allow… buttons.
- [x] Indonesian for every new string (the catalog doesn't sync from `xcodebuild`; keys were taken from the build's `.stringsdata`).
- [ ] ~~Merge the Shelves and Shake panes into one "Shake Shelf" pane~~. **Dropped:** both panes are already organised and sized to fit their contents, so merging them would only shuffle existing UI around without making anything easier to find.

**Check by hand:** a fresh install (`defaults delete com.mikelrisyad.dropsini` and an empty staging dir) walks through onboarding without a single permission prompt you didn't ask for.

## Chunk 10 — Polish, docs, release ✅ (except the soak)

- [x] Performance: no timers or polling while closed and idle; the scrubber redraws only while open and playing. App CPU is 0% at idle and 0% while music plays, thanks to the Core Animation visualizer. The perl helper uses about 0% CPU and 24 MB.
- [x] VoiceOver: the closed notch is a button ("Open Notch"); tabs, player controls, the AirDrop zone and the activity wings have labels. Reduce Motion turns off the notch spring and the visualizer.
- [x] `PRD.md` (draft 2: the product is the notch), `design.md` §12 (two windows, perl, Core Animation), `README.md` (usage, 6.0 notes, parity with NotchNook, limitations), `CLAUDE.md` (architecture and concurrency).
- [x] Version 6.0; `scripts/make-dmg.sh` builds `build/Dropsini-6.0.dmg` with the adapter inside, and `codesign --verify --deep --strict` passes.
- [ ] Multi-display soak: plug and unplug, clamshell, different resolutions. Needs hands.

**Check by hand:** a full day of real use.

## Added after v1: YouTube Music first ✅

While the YouTube Music app is open, the notch shows it, playing or paused, and controls it. YouTube Music is told apart from YouTube.

- [x] `MediaSource.classify`: the web app by its Chromium app ID, or a desktop app's bundle ID. Browser media counts as YouTube while a browser window shows a YouTube page.
- [x] `MediaClients.m` + `dropsini-media-clients.pl`: every MediaRemote client's now playing, so a paused YouTube Music is visible while a YouTube video is the system's active session.
- [x] `MediaPriority.choose`: an open YouTube Music wins, whatever played last. When the system's active session is YouTube Music, its report (with the cover) and MediaRemote are used.
- [x] `YouTubeMusicControl`: presses the player's buttons through Accessibility. MediaRemote can't target one of a browser's sessions (measured, `design.md` §12.4). Verified: play/pause toggled YouTube Music twice and left the YouTube tab alone.
- [x] The first version, JavaScript over Apple Events, was replaced, since it needed a browser switch that is off by default.
- [x] Tests: `MediaPriorityTests`, `MediaClientsStreamTests`.
- [ ] Not yet: the cover while YouTube Music isn't the active session (per-client info has none), and seeking it (the scrubber is read-only then). Next/previous use the same buttons but weren't pressed in testing, to avoid changing your track.

## Still open in v1

Small things, found while building, that are worth doing before v2:

- [x] Dragging out of the Tray follows the shelf preference, Settings → Shelves → copy or move (⌘ flips it). A move takes items off the Tray only once a drop has been accepted, and never when they were let go back over the Tray.
- [x] Quick Look (Space) and the keyboard in the Tray: ← → step the selection or the preview, ⌘A ⌘C ⌘V ⌘⌫. The notch stays open while a preview is up.
- [ ] Media: an app to ignore list in Settings → Notch → Media (planned in Chunk 9, not yet needed).

## Carried over from `task.md`

Still open from 5.0, to do by hand alongside the chunks:

- [ ] T8.6 — re-record the `diagonal-shake` trace (the current one is really a drag).
- [ ] T8.7 — confirm the shake recognizer feels right in use and that the slider makes sense from the UI.
- [ ] Try by hand: drag to reorder, the rubber band, Markup's round trip.

Known backlog, not scheduled:

- Dragging one item out of an expanded shelf drags only that item, even with several selected.
- Changing the staging directory needs a restart and doesn't migrate what's already staged.
- `deinit` on the two singletons is unreachable, so teardown has never run.
- Share extension stays blocked: it needs an App Group, which needs an Apple Developer team.

Still out of scope: anything cloud, licensing and telemetry. The app has no network code, and mediaremote-adapter and EventKit don't change that.
