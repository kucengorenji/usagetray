# Dropover Clone

A native macOS agent app inspired by [Dropover](https://dropoverapp.com/): a floating shelf you can shake your cursor (or press a hotkey) to summon, drop files/text/links/images onto, and drag back out anywhere else — Finder, Mail, Slack, a browser.

No Dock icon, no main window — it lives in the menu bar.

## Requirements

- macOS 13.0+
- Xcode 15+ (built and tested with Xcode 26.6 / Swift 5.9 tools)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) — `brew install xcodegen`
- Optional, for the lint/format step: `brew install swiftlint swiftformat`

The Xcode project (`DropoverClone.xcodeproj`) is generated from `project.yml` and is gitignored — you don't edit it directly, and it's never committed.

## Building

```sh
./build.sh
```

This generates the Xcode project (if missing), builds a Release build via `xcodebuild`, and ad-hoc code-signs the result with a **stable bundle identifier** (`com.mikelrisyad.dropover-clone`) at `build/DropoverClone.app`. The stable identifier matters: it's what keeps the Accessibility permission grant (see below) from resetting every time you rebuild.

```sh
open build/DropoverClone.app
```

To open the project in Xcode instead of using the CLI:

```sh
xcodegen generate
open DropoverClone.xcodeproj
```

Re-run `xcodegen generate` any time you add/remove/rename a source file — XcodeGen picks up files by scanning the `DropoverClone/` and `DropoverCloneTests/` directories, so the generated project needs regenerating to see the change (`build.sh` does this automatically if the project is missing, but not on every run).

### Tests

```sh
xcodebuild -project DropoverClone.xcodeproj -scheme DropoverClone -configuration Debug test
```

### Lint / format

```sh
swiftlint lint
swiftformat --lint .   # add --lint to preview, drop it to apply
```

## Permissions

On first launch, the app needs **two separate** permissions for the shake gesture to work — it's implemented as a `CGEventTap`, which needs both, and is silently inert (no crash, no error) with either one missing:

1. **Accessibility** (System Settings → Privacy & Security → Accessibility)
2. **Input Monitoring** (System Settings → Privacy & Security → Input Monitoring) — a distinct TCC category from Accessibility, specifically required for a `CGEventTap` to actually receive events, not just Accessibility trust

The app shows an onboarding alert for each, one at a time (Accessibility first), with a button straight to the right pane; no relaunch is needed, switching back to the app after granting each is enough.

The **hotkey** (Option+Space by default, rebindable in Settings) needs *neither* — it's registered via the Carbon Event Manager (`RegisterEventHotKey`), which works without any special permission and, unlike `NSEvent`-based approaches, can actually consume the keypress instead of leaking it through to whatever app is focused.

## Using it

| Action | How |
|---|---|
| Summon/hide the shelf | Shake the cursor while holding a mouse button down (shaking with nothing held does nothing, by design — but any button held counts, not strictly "dragging a real file", see the design notes below), or press **⌥Space** any time |
| Stage something | Drag a file, folder, text selection, image, or link onto the shelf |
| Take something out | Drag a row out to Finder/Mail/Slack/a browser |
| Move the shelf | Drag the empty header space between the shelf name and its buttons |
| Select a row | Click it (Quick Look starts from whatever's selected) |
| Multi-select | ⌘-click to toggle a row, ⇧-click to select a range |
| Preview | Select a row, press **Space** (Quick Look) |
| Rename | Right-click a row → Rename… |
| Reveal / Open / Copy / Move to Folder / Share (AirDrop etc.) | Right-click a row |
| Remove | Hover a row → ✕ (just that row), or right-click → Remove from Shelf (the whole selection, if more than one row is selected) |
| Compress everything | Footer "ZIP" button, or drag the shelf's own header icon out (bundles the contents into a zip on the fly) |
| Copy everything to the clipboard | Footer "Copy All" button |
| Pin a shelf | Pin icon in the header — keeps it open and excludes it from the next shake, which opens a *new* shelf instead (this is how multiple shelves exist at once) |
| Rename a shelf | Double-click its name in the header |
| Close a shelf | ✕ in the header (also unpins it) |
| Quit / Settings / manual toggle | Menu bar icon (left-click toggles the default shelf, right-click for the menu) |

Settings (Menu bar icon → Settings…) covers: Launch at Login, the hotkey combo (click Record, then press the combo you want), shake enable/sensitivity, and where items get staged.

## Architecture

```
DropoverClone/
├── DropoverCloneApp.swift     entry point; hosts the Settings scene
├── AppDelegate.swift          menu bar item, permission gating, wires triggers to ShelfManager
├── Models/
│   ├── ShelfItem.swift        one staged entry (file/text/url/image); Codable
│   ├── ShelfStore.swift       @Published items for one shelf; dedup, persistence, staging
│   └── ShelfManager.swift     owns every open shelf (ManagedShelf); shake/pin logic
├── Views/
│   ├── ShelfView.swift        the shelf's SwiftUI content
│   ├── ShelfItemRow.swift     one row: selection, context menu, drag-out
│   ├── SettingsView.swift     the Settings scene's content
│   ├── HotkeyRecorderView.swift  small NSViewRepresentable for capturing a key combo
│   └── WindowDragHandle.swift    small NSViewRepresentable for repositioning the shelf
├── Panels/
│   └── FloatingPanel.swift    the borderless NSPanel that hosts a ShelfView; Quick Look glue
├── Services/
│   ├── GlobalHotkeyManager.swift     Carbon RegisterEventHotKey wrapper
│   ├── CursorShakeDetector.swift     AppKit event glue for the shake gesture
│   ├── ShakeGestureRecognizer.swift  the shake algorithm itself — pure, no AppKit, unit-tested
│   ├── AccessibilityPermission.swift wraps AXIsProcessTrusted
│   ├── InputMonitoringPermission.swift wraps CGPreflightListenEventAccess
│   ├── LaunchAtLogin.swift           wraps SMAppService.mainApp
│   ├── AppPreferences.swift          UserDefaults-backed settings
│   ├── ShelfStagingService.swift     copies dropped items into our own staging dir
│   ├── ShelfPersistenceService.swift saves/loads the default shelf's JSON
│   └── InstantActionsService.swift   zip / clipboard / OCR
└── Utilities/Log.swift        os.Logger categories
```

**Where things live on disk** (`~/Library/Application Support/DropoverClone/`):
- `shelf.json` — the default shelf's persisted items (extra shelves created by shake/pin are session-only, not persisted)
- `Staging/<item-uuid>/` — each staged item's own resilient copy
- `Archives/` — zips created via the footer "ZIP" button or the header drag-as-zip

## Design notes worth knowing before touching this code

- **`ShelfStore` is the only source of truth for a shelf's items**, published via `@Published`. The very first version of this app instead threaded a plain `var` through a custom `Binding(get:set:)`, which has no publisher SwiftUI can subscribe to — the shelf silently never updated no matter how many items were added. If you're refactoring state here, keep it flowing through a `@Published`/`ObservableObject`, not a hand-rolled binding.
- **`ShelfItem.resolvedURL` (`stagedURL ?? url`) is what everything that touches disk should use** — never `item.url` directly for file access. `url` is kept only as a stable identity for dedup and may point at a source that's since been deleted by whatever created it (a Mail attachment, a browser download).
- **The shake detector only watches `.leftMouseDragged`/`.rightMouseDragged`, deliberately not `.mouseMoved`** — a plain shake with nothing held down doesn't trigger it. It can't go further than that and require an actual drag-and-drop payload: an earlier attempt gated samples on `NSPasteboard(name: .drag)` having content, on the assumption that pasteboard reflects any active system-wide drag — it doesn't. That pasteboard is only visible to a drag's actual source/target, not arbitrary background observers, so the check always read empty and shake stopped firing at all. There's no general API for a background process to see into another app's `NSDraggingSession`; requiring *some* mouse button held is the closest reliable approximation available.
- **The shake detector is a `CGEventTap`, not `NSEvent.addGlobalMonitorForEvents`** — NSEvent monitors are only delivered while the run loop is in `.default` mode, and macOS switches to `NSEventTrackingRunLoopMode` for the duration of any active drag-and-drop session — exactly the state the app's core gesture (shake while holding a dragged file) needs to work in. `CursorShakeDetector`'s tap adds its run loop source to `.commonModes` specifically so it keeps receiving events through that mode switch; don't go back to NSEvent monitors here, they silently stop firing during a drag.
- **The hotkey is Carbon, not `NSEvent.addGlobalMonitorForEvents`** — the NSEvent approach can only observe a keypress, not consume it, so it leaked through to whatever app was focused. Unlike shake, the hotkey works regardless of whether a drag is in progress — it's a deliberate keypress, not a drag-based gesture.
- **`FloatingPanel.isMovableByWindowBackground` is `false` on purpose** — with it on, dragging a row to drag an item *out* of the shelf kept getting interpreted as "drag the window" instead. Repositioning the shelf manually goes through `WindowDragHandle` instead — attached via `.background(...)` to a small grip icon in the header, using `NSWindow.performDrag(with:)`. It's deliberately attached to a small, explicitly-sized SwiftUI view rather than given a frame of its own (e.g. `.frame(maxWidth: .infinity, ...)`) — an `NSViewRepresentable` with no intrinsic content size and an unconstrained frame throws off the hosting content's fitting-size calculation (an earlier version did this and visibly inflated the whole header).
- **`AppDelegate.checkShakePermissions()` guards against re-entrancy** — `showAccessibilityOnboarding`/`showInputMonitoringOnboarding` call `NSApp.activate(...)` before `runModal()`, which fires `applicationDidBecomeActive`, which also calls `checkShakePermissions()`. Without the `isCheckingShakePermissions` guard this re-enters mid-call (permission still ungranted, `shakeDetectorStarted` still false) and shows the exact same alert a second time before the first one's modal loop even starts.
- **`build.sh`'s ad-hoc codesign uses a fixed identifier on purpose.** Accessibility grants in TCC are keyed by (roughly) code identity; an unsigned or inconsistently-signed rebuild resets the grant, which makes the shake gesture silently stop working after every rebuild if this ever regresses.

## Known limitations

- Extra shelves (spawned by shaking while the default shelf is pinned) don't survive quitting the app — only the default shelf is persisted. See `ShelfManager`'s doc comment for the reasoning.
- Changing the staging directory in Settings takes effect after a restart; it doesn't migrate already-staged files for shelves that are currently open.
- "Drag the whole shelf at once" is implemented as dragging the header icon, which lazily zips the shelf's contents — true multi-item drag (each row dragged simultaneously) would need the row list to be a SwiftUI `List` with a selection binding rather than the current hand-styled `ScrollView`/`LazyVStack`, which was judged a materially riskier rewrite than it was worth for this project's scope.
