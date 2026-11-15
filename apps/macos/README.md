# UsageTray for macOS

The macOS app of [UsageTray](../../README.md): a notch app that shows how much of each AI plan you have left, keeps files you drop on it, and plays what's playing.
Hover the notch and it peeks; click and it opens into Liquid Glass (or classic black) with **Home**, **Music**, **Usage** and **Tray** tabs, and a tab pill under it.
On a Mac or display without a notch, a small black pill at the top of the screen stands in for it.

Usage comes from the same Rust core as the terminal and Windows apps (`crates/core`, through `crates/ffi`).
The rest grew out of Dropsini (`docs/history.md`), which began as a [Dropover](https://dropoverapp.com/) clone; that is still in here as an optional mode: a floating shelf you summon by shaking the cursor mid-drag (or with a hotkey), drop things on, and drag back out anywhere.

No Dock icon, no main window. The notch and the menu bar are the whole app.

## Requirements

- macOS 14.0+
- Xcode 26+ (Swift 6.2 or later: the app is built in Swift 6 language mode with main-actor default isolation; tested with Xcode 27.0 / Swift 6.4)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- Rust (stable 1.87+), for usagetray-core
- Optional, for the lint/format step: `brew install swiftlint swiftformat`

The Xcode project (`UsageTray.xcodeproj`) is generated from `project.yml` and is gitignored.

## Building

To install it, run `./install.sh --app` from the workspace root; the rest of this section is for working on it.

Once, before the first build, so permission grants survive later rebuilds (see [Permissions](#permissions)):

```sh
../../scripts/create-signing-cert.sh
```

Then, any time:

```sh
./build.sh                 # usagetray-core, then a signed Release build at build/UsageTray.app
SKIP_CORE=1 ./build.sh     # the same, without rebuilding the Rust core
open build/UsageTray.app --args --demo   # demo usage data; nothing is probed
```

`build.sh` builds usagetray-core into an XCFramework (`../../scripts/build-xcframework.sh`), generates the Xcode project if it is missing, builds for the architectures the core was built for, and signs `build/UsageTray.app` with a fixed identifier (`dev.kucengorenji.usagetray`) and the local certificate, falling back to ad-hoc with a warning.
It refuses to build when `project.yml`'s version differs from the workspace's (`../../Cargo.toml`).

In Xcode instead: build the core once (`../../scripts/build-xcframework.sh --debug`), then `xcodegen generate && open UsageTray.xcodeproj`.
Re-run `xcodegen generate` after adding, removing or renaming a source file.

### Tests

```sh
xcodebuild -project UsageTray.xcodeproj -scheme UsageTray -configuration Debug test
```

### Lint / format

```sh
swiftlint lint
swiftformat --lint .   # drop --lint to apply
```

### A disk image

`./scripts/make-dmg.sh` packs `build/UsageTray.app` into `build/UsageTray-<version>.dmg`: an install window with the app, Applications and an arrow between them, laid out by [dmgbuild](https://github.com/dmgbuild/dmgbuild).
On another Mac, Gatekeeper treats the app as from an unidentified developer, because it is signed with a local certificate rather than a Developer ID: open it with right-click → Open the first time.

## Permissions

The **shake gesture** needs **two separate** permissions — it's implemented as a `CGEventTap`, which needs both, and is silently inert (no crash, no error) with either one missing:

1. **Accessibility** (System Settings → Privacy & Security → Accessibility)
2. **Input Monitoring** (System Settings → Privacy & Security → Input Monitoring) — a distinct TCC category, specifically required for a `CGEventTap` to actually *receive* events, not just be trusted

The app asks for each one at most **once per launch**, and remembers a "Later" across launches rather than nagging. Once dismissed, the way back is the menu bar icon (which shows a "⚠️ Shake needs …" item while anything is missing) or **Settings → Permissions**, which shows live status and a Grant… button for each. Granting is picked up within a couple of seconds without switching back to the app or relaunching.

**Run `../../scripts/create-signing-cert.sh` once**, before anything else. macOS keys TCC grants to the app's *code identity*, and an ad-hoc signature (`codesign --sign -`) has no certificate behind it — the identity reduces to the code hash, which changes on every single rebuild, revoking both permissions every time you build. The script creates a local self-signed code-signing certificate (no paid Apple Developer account, never leaves this Mac) and points `Signing.xcconfig` at it, so `build.sh` **and** builds started from Xcode produce the same code identity. Without it both fall back to ad-hoc, with a warning.

### Coming from Dropsini or DropoverClone

The first launch as UsageTray moves everything over by itself: shelves, the Tray, staged files, archives and settings, from `Application Support/Dropsini` (or `DropoverClone`) into `Application Support/UsageTray`.
`dropsini://` and `dropoverclone://` URLs keep working.
A permission can't move: macOS grants those per app, so Accessibility and Input Monitoring have to be switched on once more for UsageTray.
The old entries in those lists can be removed.

### "I already granted it, and the app still says it's missing"

That's the ad-hoc signature, and it's worth recognising because the two halves of a grant come apart: System Settings shows a **row with a switch**, while TCC separately stores the **designated requirement** that row was granted to. Under an ad-hoc signature that requirement is a literal `cdhash H"…"` — one specific binary. Rebuild, or run Xcode's Debug product instead of `build/UsageTray.app`, and the switch still reads on while `AXIsProcessTrusted()` and `CGPreflightListenEventAccess()` return false. The app is not confused; the grant genuinely doesn't apply to it.

You can see it directly:

```bash
# the requirement each grant was actually given to
sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" \
  "select service, hex(csreq) from access where client='dev.kucengorenji.usagetray';"
# ...against the bundle you're running
codesign -d -r- build/UsageTray.app
```

The fix is the certificate above. Since the old grants point at hashes that no longer exist, clear them once, rebuild, and grant again:

```bash
../../scripts/create-signing-cert.sh
tccutil reset Accessibility dev.kucengorenji.usagetray
tccutil reset ListenEvent dev.kucengorenji.usagetray
./build.sh && open build/UsageTray.app
```

While the app is ad-hoc signed it says so itself, in the permission alert and in Settings → Permissions, rather than leaving you to toggle a switch that was never the problem.

Neither the **hotkey** (⌥Space by default, rebindable in Settings) nor the **menu bar / notch drop targets** need any permission at all. The hotkey is registered via the Carbon Event Manager (`RegisterEventHotKey`), which — unlike `NSEvent`-based approaches — can actually consume the keypress instead of leaking it through to whatever app is focused; the drop targets are ordinary AppKit drag destinations.

## Using it

### The notch

| Action | How |
|---|---|
| Peek | Hover the notch. It widens a little |
| Open | Click it, or swipe two fingers down over it. Settings → Notch can make hovering open it fully |
| Close | Click anywhere outside it, press **Esc**, swipe two fingers up over its top band, or move away from it |
| Keep files | Drag anything to the notch. It opens straight to the **Tray**; drop there, or on the closed notch itself. The Tray keeps items until you remove them, across restarts |
| Use what's in the Tray | **Space** previews, **← →** step through, **⌘A ⌘C ⌘V ⌘⌫** as on a shelf. Every shelf item action is here: drag out, right-click for Rename / Move to Folder / Share / Convert / Resize / Markup / OCR / Move to a New Shelf, hover ✕ to remove, 🗑 in the header to clear |
| AirDrop | Drop files on the **AirDrop** zone at the end of the Tray. They go to AirDrop and stay out of the Tray |
| Tabs | The pill under the open notch: **Home** (a card each for what's playing, the limits closest to running out, and the Tray), **Music**, **Usage** and **Tray**; the gear opens Settings. The notch reopens on the tab you left it on |
| Usage | **Usage** lists every signed-in Claude, Codex, Antigravity and Grok account with what's left, its next reset and a **Start** button for a stopped instance; select one to see each limit's bar, reset and pace. ↻ refreshes, the chart button opens the token and cost report |
| Media | **Music** (and the Home card) shows what any app is playing: cover (click it to open the app), title, artist, a scrubber you can click or drag to seek, previous / play-pause / next. Swipe two fingers left or right over it to skip |
| YouTube Music first | While the YouTube Music app (installed from Chrome) is open, the notch shows its track, playing or paused, and play/pause/next/previous go to YouTube Music, even when a YouTube video played more recently. Without it, the notch follows whatever the system is playing, as before. The player says where it plays: **YouTube Music**, **YouTube** or the app's name. The buttons are pressed through the Accessibility permission shake already uses. Off: Settings → Notch → Prefer YouTube Music |
| At a glance | The closed notch shows a limit at or below 20% left (provider on the left, what's left on the right); a used-up limit shows even over music. Otherwise, while something plays, the cover and bars in its colour; otherwise how many items the Tray holds |
| Look | Settings → Notch → Look: **Liquid Glass** (dark glass over what's behind the open notch) or **Classic** (solid black). Closed, the notch is black either way |
| Menu | Right-click the notch: Open Notch, Show Shelf, Settings…, Quit |

The notch hides itself while an app is fullscreen on that display, and on the lock screen.

### The shelf

The shelf has two states. It opens **collapsed** — a small square card with a ✕ at the top left, an actions menu (⌄) at the top right, a grab bar between them, your items fanned in the middle, and a pill along the bottom ("5 Documents ›") that **expands** it into the full detail view: every item as a grid (or a list), with whatever's selected called out in the header.

| Action | How |
|---|---|
| Summon the shelf | Shake the cursor while holding a mouse button down (shaking with nothing held does nothing, by design — see the design notes), or press **⌥Space** any time |
| Open a shelf from anywhere else | Drop files onto the **menu bar icon**, or onto the **notch** — each opens a *new* shelf with what you dropped. Both switchable in Settings → Shelf Activation |
| Stage something | Drag a file, folder, text selection, image, or link onto the shelf, in either state |
| Expand / collapse | The "N Documents ›" pill, and the ‹ button in the expanded header |
| Grid or list | The two buttons in the expanded header |
| Take something out | Drag an item out to Finder/Mail/Slack/a browser. The shelf gets out of the way afterwards — hold **⇧** while dragging to keep it open |
| Take the whole shelf | Drag the fanned stack on the collapsed card — every item leaves as itself, under its own name. Hold **⌥** to get a zip instead |
| Move the shelf | Drag the grab bar at the top |
| Select | Click an item; **⌘-click** toggles one, **⇧-click** selects a range, **⌘A** selects everything, or drag a rubber band across the space between items. Click empty space to deselect |
| Reorder | Drag an item (or a selection) to a new place on its own shelf — an accent bar shows where it lands |
| Send to your iPhone | Select, then the **AirDrop** button in the expanded header — the AirDrop window opens with exactly those items |
| Paste | **⌘V**, or the **Paste Clipboard** tile at the end of the grid (a pill on an empty shelf). It says what it added, and dims when there's nothing to paste |
| Preview | Select something, press **Space** (Quick Look), then **←/→** to step through the shelf |
| Reveal / Open / Rename / Copy / Markup / Resize / Convert / Move to Folder / Share | Right-click an item. Hovering a tile shows Extract Text (OCR) and Open |
| Remove | Hover an item → ✕ (just that one), or right-click → Remove from Shelf (the whole selection, if more than one is selected) |
| Empty the shelf without closing it | **⌥-click** the ✕ |
| Open With / Show in Finder / Quick Look / AirDrop / Messages / Share / Add From Clipboard / Copy / Copy to… / Move to… / ZIP / Batch Rename / Copy Path / Get Info / Move to Trash / Clear / Pin / Rename Shelf / Settings | The ⌄ actions menu, ordered the way Dropover orders it. It acts on the selection if there is one, on the whole shelf otherwise — its labels say which |
| Tell pinned shelves apart | Pinning gives a shelf a colour no other shelf is using — its grab handle and its border carry it. Pick a different one from ⌄ → This Shelf → Colour |
| Pin a shelf | ⌄ → Pin Shelf — keeps it open and excludes it from the next shake, which opens a *new* shelf instead (this is how multiple shelves exist at once) |
| Close a shelf | ✕ (also unpins it) |
| Quit / Settings / manual toggle | Menu bar icon (left-click toggles the default shelf, right-click for the menu) |

Settings (the gear in the tab pill, right-click the notch, or the menu bar icon → Settings…) has seven tabs: **General** (Launch at Login, Liquid Glass or classic shelves, the hotkey, where items are staged), **Notch** (on/off, which displays, its look, how it opens, gestures, haptics, hide in fullscreen, media, the menu bar icon), **Usage** (refresh interval, alerts, how costs are shown, the sources found, the data folder), **Shelves** (hold-a-key, the menu bar and notch targets, where shelves appear and drops go, copy vs move), **Shake** (on/off, sensitivity, permissions, diagnostics), **Automation** (watched folders, custom actions) and **Excluded Apps**.

UsageTray is in English and Indonesian. It follows the system language, or pick one for it alone in System Settings → General → Language & Region → Applications.

## Feature parity with NotchNook

| NotchNook | UsageTray |
|---|---|
| Notch that expands on hover / click | ✅ peek on hover, open on click (or hover, in Settings) |
| File tray | ✅ the Tray, plus every shelf action |
| AirDrop drop zone | ✅ |
| Now Playing with controls and artwork | ✅ any app, with seek and accent colour from the cover |
| Live activity in the closed notch | ✅ cover and visualizer, Tray count |
| Non-notch Macs and external displays | ✅ virtual notch, per-display choice |
| Gestures, haptics | ✅ |
| Calendar, Mirror (camera), battery and volume / brightness HUDs | Planned for v2 ([`docs/roadmap/v2.md`](docs/roadmap/v2.md)) |
| Shake-to-summon floating shelves | UsageTray only |

## Feature parity with Dropover

Measured against [Dropover's tips](https://dropoverapp.com/tips) and the feature list on its overview page. This is a clone of the core interaction, not of the product.

| Dropover feature | Status | Notes |
|---|---|---|
| Shake to open a shelf | ✅ | Both axes, sensitivity slider in Settings |
| Keyboard shortcut to open a shelf | ✅ | ⌥Space, rebindable |
| Drop to menu bar (Tip #1) | ✅ | Lands where Settings → *Adding files* says: last shelf, visible shelf, or a new one |
| Drop to notch (Tip #2) | ✅ | Notched displays only; toggle in Settings |
| Select multiple files (Tip #8) | ✅ | ⌘-click and ⇧-click |
| Keep shelf open while dragging out (Tip #10) | ✅ | Hold ⇧ |
| Pin shelves (Tip #11) | ✅ | Every shelf, pinned or not, is listed in the menu bar and survives a relaunch |
| Clear a shelf (Tip #13) | ✅ | ⌥-click the ✕ |
| Quick Look | ✅ | Space, via `QLPreviewPanel`; ←/→ step through the shelf |
| Built-in file actions | ✅ | Open With, Show in Finder, Copy to…, Move to…, ZIP, Batch Rename, Copy Path, Get Info, Move to Trash, OCR, convert image to PNG/JPEG, resize image, Markup (the system editor), copy as plain text |
| Share to Mail/Messages/AirDrop | ✅ | The system share sheet |
| Clipboard support | ✅ | Copy / Copy All, ⌘V or the **Paste Clipboard** button into a shelf (end of the grid/list, and on an empty shelf), new shelf from clipboard (menu bar, Shortcuts) |
| Copy vs. move on drag out (Tip #9) | ✅ | A setting, and ⌘ at drag start inverts it once. A cancelled move leaves the item on the shelf |
| Dock shelves to a screen edge (Tip #12) | ❌ | Removed in 5.0 — it was never finished to a usable standard. A shelf stays where you put it |
| Recent shelves, shelf switcher (Tip #7) | ✅ | The menu bar lists shelves On Screen and Recently Closed (newest first, with how long ago); any of them reopens with a click |
| Watched folders (Tip #6) | ✅ | New files land on a shelf once they've finished arriving. No rules engine (filter by name/size/kind) — every new file comes |
| Custom scripts / actions (Tip #14) | ✅ | Shell commands run on the selection, from ⌄ → Custom Actions |
| Instant AirDrop | ✅ | A button in the expanded header, for the selection |
| Terminal + Shortcuts integration (Tips #4, #5) | ⚠️ Partial | `usagetray://` URL scheme, Shortcuts actions and a Services entry; no share extension (needs an Apple Developer team — see `docs/roadmap/v1-notch.md`) |
| Dropover Cloud, S3/Drive/OneDrive uploads | ❌ | Out of scope — this app never talks to a network |
| Desktop widgets, Alfred/Raycast extensions | ❌ | |
| Colour-coded shelves | ✅ | A fixed palette, per shelf; pinning assigns an unused colour automatically, since that is when two shelves share a screen |
| Drags from Photos / Mail / Safari images (file promises) | ✅ | The promise is claimed and staged before its temporary file goes away |
| App exclusions, localisation | ✅ | Settings → Excluded Apps; English and Indonesian |

## Architecture

More detail, for working on the code, is in `CLAUDE.md`. In short:

```
UsageTray/
├── UsageTrayApp.swift     entry point; hosts the Settings scene
├── AppDelegate*.swift     app lifetime, menu bar item, permissions, wiring
├── Notch/                 the notch: geometry, state machine, windows, views, Tray
├── Media/                 Now Playing (mediaremote-adapter, YouTube Music)
├── Usage/                 usage from usagetray-core: model, tab, settings, report
├── Models/ Views/ Panels/ the shake shelves
└── Services/              hotkey, shake, permissions, staging, persistence, migration
```

**Where things live on disk** (`~/Library/Application Support/UsageTray/`, shared with usagetray-core's database):
- `shelves.json`: every shelf (its items, name, colour and pin state); `tray.json`: the Tray
- `Staging/<item-uuid>/`: each staged item's own copy
- `Archives/`: zips from Compress to ZIP or an ⌥-drag of a whole shelf
- `usage-tray.db`, `litellm-prices.json`, `usage-tray.log`, `profiles.json`: usagetray-core's (see the workspace README)

## Design notes worth knowing before touching this code

- **`ShelfStore` is the only source of truth for a shelf's items**, published via `@Published`. The very first version of this app instead threaded a plain `var` through a custom `Binding(get:set:)`, which has no publisher SwiftUI can subscribe to — the shelf silently never updated no matter how many items were added. If you're refactoring state here, keep it flowing through a `@Published`/`ObservableObject`, not a hand-rolled binding.
- **`ShelfItem.resolvedURL` (`stagedURL ?? url`) is what everything that touches disk should use** — never `item.url` directly for file access. `url` is kept only as a stable identity for dedup and may point at a source that's since been deleted by whatever created it (a Mail attachment, a browser download).
- **The shake detector only watches `.leftMouseDragged`/`.rightMouseDragged`, deliberately not `.mouseMoved`** — a plain shake with nothing held down doesn't trigger it. It can't go further than that and require an actual drag-and-drop payload: an earlier attempt gated samples on `NSPasteboard(name: .drag)` having content, on the assumption that pasteboard reflects any active system-wide drag — it doesn't. That pasteboard is only visible to a drag's actual source/target, not arbitrary background observers, so the check always read empty and shake stopped firing at all. There's no general API for a background process to see into another app's `NSDraggingSession`; requiring *some* mouse button held is the closest reliable approximation available.
- **The shake detector is a `CGEventTap`, not `NSEvent.addGlobalMonitorForEvents`** — NSEvent monitors are only delivered while the run loop is in `.default` mode, and macOS switches to `NSEventTrackingRunLoopMode` for the duration of any active drag-and-drop session — exactly the state the app's core gesture (shake while holding a dragged file) needs to work in. `CursorShakeDetector`'s tap adds its run loop source to `.commonModes` specifically so it keeps receiving events through that mode switch; don't go back to NSEvent monitors here, they silently stop firing during a drag.
- **The hotkey is Carbon, not `NSEvent.addGlobalMonitorForEvents`** — the NSEvent approach can only observe a keypress, not consume it, so it leaked through to whatever app was focused. Unlike shake, the hotkey works regardless of whether a drag is in progress — it's a deliberate keypress, not a drag-based gesture.
- **`FloatingPanel.isMovableByWindowBackground` is `false` on purpose** — with it on, dragging a row to drag an item *out* of the shelf kept getting interpreted as "drag the window" instead. Repositioning the shelf manually goes through `WindowDragHandle` instead — attached via `.background(...)` to a small grip icon in the header, using `NSWindow.performDrag(with:)`. It's deliberately attached to a small, explicitly-sized SwiftUI view rather than given a frame of its own (e.g. `.frame(maxWidth: .infinity, ...)`) — an `NSViewRepresentable` with no intrinsic content size and an unconstrained frame throws off the hosting content's fitting-size calculation (an earlier version did this and visibly inflated the whole header).
- **`CGEvent.timestamp` is already nanoseconds, not mach absolute time** — `CursorShakeDetector.seconds(fromMachTime:)` is a plain `/ 1e9`. Applying the mach timebase on top inflated every interval ~41.67× on Apple Silicon and defeated every time-based guard in the recognizer. This was settled by measuring against an independent clock (Shake Diagnostics' `clockRatio`, `design.md` §10.5); an earlier version of this note said the opposite and was wrong.
- **Clicking elsewhere doesn't dismiss a shelf.** It used to, on mouse *up* and only when the pointer had barely moved — but a shelf that disappears while you are reaching for the window you meant to drag into is worse than one you have to close. Dropover keeps its shelves until you close them, and so does this: Esc, the ✕, or the menu bar item.
- **The shelf is placed *beside* the cursor (`PanelPlacement.beside`), never centred under it.** macOS draws the drag image down and to the right of the pointer, so a panel centred on the cursor appears underneath it — and starts out already drop-targeted, which flickers. The geometry is a pure function with tests, including one that sweeps the screen asserting the panel never covers the anchor.
- **The notch drop window covers the notch and nothing more.** It sits above `.mainMenu` level, so any extra margin would swallow clicks on real menus; the notch itself is opaque hardware where a click can't land. The consequence is that a highlight drawn *in* that window would be invisible, which is why the drag indicator is a second window just below it, on screen only during a drag.
- **Permission alerts are shown at most once per launch and never re-shown after a "Later"** (persisted). The old flow re-ran the whole check — alerts included — from `applicationDidBecomeActive`, so declining once meant getting the same alert on every activation forever; and because the alert calls `NSApp.activate(...)` before `runModal()`, it could re-enter and stack a second copy of itself. Everything that repeats now is a silent poll. If you add a permission, add it to `ShakePermission` rather than growing a third near-identical alert path.
- **`build.sh` prefers a real signing identity over ad-hoc, and the identifier is fixed either way.** TCC keys grants to code identity; an ad-hoc signature has no certificate, so the identity comes down to the code hash and every rebuild revokes both permissions. `../../scripts/create-signing-cert.sh` creates the local self-signed certificate that fixes this.
- **The identity is resolved before `xcodebuild` runs, and lives in `Signing.xcconfig` so Xcode uses it too.** Signing only the staged copy afterwards left the DerivedData product — the bundle Xcode actually runs — ad-hoc, so the two bundles had different code hashes and a grant given to one never applied to the other.

## Known limitations

- Changing the staging directory in Settings takes effect after a restart; it doesn't migrate already-staged files for shelves that are currently open.
- Dragging *one* item out of the expanded shelf drags only that item, even when several are selected — the whole-shelf stack is the only multi-item drag.
- Now Playing depends on a private framework reached through `/usr/bin/perl`. If a macOS update closes that route, Home shows "Nothing playing" and everything else keeps working.
- The visualizer moves while something plays, but it doesn't follow the audio: following it would need an audio capture permission.
