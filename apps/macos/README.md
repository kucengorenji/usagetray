# Dropsini

A native macOS app that puts the notch to work, in the spirit of [NotchNook](https://getnotchnook.com/).
Push the pointer upward against the notch at the screen edge to make it spring out, then click to open Home.
Ordinary hover and unarmed clicks leave it closed.
The current product checklist and cross-device usage workflow are in the [workspace README](../../README.md#product-checklist).
On a Mac or display without a notch, a notch is drawn at the top of the screen, shaped like the MacBook's, and works the same.

It began as a [Dropover](https://dropoverapp.com/) clone, and that is still in here: a floating shelf you summon by shaking the cursor mid-drag (or with a hotkey), drop things on, and drag back out anywhere.

No Dock icon, no main window. The notch and the menu bar are the whole app.

## Requirements

- macOS 14.0+
- Xcode 26+ (Swift 6.2 or later: the app is built in Swift 6 language mode with main-actor default isolation; tested with Xcode 27.0 / Swift 6.4)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) — `brew install xcodegen`
- Optional, for the lint/format step: `brew install swiftlint swiftformat`

The Xcode project (`Dropsini.xcodeproj`) is generated from `project.yml` and is gitignored — you don't edit it directly, and it's never committed.

## Building

Once, before the first build — so the permission grants survive later rebuilds (see [Permissions](#permissions)):

```sh
../../scripts/create-signing-cert.sh
```

Then, any time:

```sh
./build.sh
```

This generates the Xcode project (if missing), builds a Release build via `xcodebuild`, and code-signs the result at `build/Dropsini.app` with a **stable bundle identifier** (`com.mikelrisyad.dropsini`) and the local signing certificate above — falling back to an ad-hoc signature, with a warning, if that certificate doesn't exist.

```sh
open build/Dropsini.app
```

To open the project in Xcode instead of using the CLI:

```sh
xcodegen generate
open Dropsini.xcodeproj
```

Re-run `xcodegen generate` any time you add/remove/rename a source file — XcodeGen picks up files by scanning the `Dropsini/` and `DropsiniTests/` directories, so the generated project needs regenerating to see the change (`build.sh` does this automatically if the project is missing, but not on every run).

### Tests

```sh
xcodebuild -project Dropsini.xcodeproj -scheme Dropsini -configuration Debug test
```

### Lint / format

```sh
swiftlint lint
swiftformat --lint .   # add --lint to preview, drop it to apply
```

## Installing

`./scripts/make-dmg.sh` packs `build/Dropsini.app` into
`build/Dropsini-<version>.dmg` (building first if needed). It opens as an
install window — Dropsini on the left, Applications on the right, an arrow
between — and on first launch from there Dropsini offers to move itself
into Applications and then walks through setup. The window is laid out by
[dmgbuild](https://github.com/dmgbuild/dmgbuild), installed on first run
into a throwaway virtualenv under `build/`; the background is drawn by
`scripts/dmg/render-background.swift`, and the `.dmg` file gets Dropsini's
icon too (`scripts/dmg/set-file-icon.swift`).

The first launch shows a welcome page: how to open a shelf, the two
permissions shake needs (with live status), and Launch at Login. The menu
bar's Getting Started… brings it back.

On this Mac that's all there is to it. On another Mac, Gatekeeper treats
the app as coming from an unidentified developer, because it is signed with
a local certificate rather than a Developer ID: open it with right-click →
Open (or allow it under System Settings → Privacy & Security), then grant
Accessibility and Input Monitoring there too. Opening cleanly anywhere
takes a Developer ID and notarization, which need a paid Apple Developer
account.

## Permissions

The **shake gesture** needs **two separate** permissions — it's implemented as a `CGEventTap`, which needs both, and is silently inert (no crash, no error) with either one missing:

1. **Accessibility** (System Settings → Privacy & Security → Accessibility)
2. **Input Monitoring** (System Settings → Privacy & Security → Input Monitoring) — a distinct TCC category, specifically required for a `CGEventTap` to actually *receive* events, not just be trusted

The app asks for each one at most **once per launch**, and remembers a "Later" across launches rather than nagging. Once dismissed, the way back is the menu bar icon (which shows a "⚠️ Shake needs …" item while anything is missing) or **Settings → Permissions**, which shows live status and a Grant… button for each. Granting is picked up within a couple of seconds without switching back to the app or relaunching.

**Run `../../scripts/create-signing-cert.sh` once**, before anything else. macOS keys TCC grants to the app's *code identity*, and an ad-hoc signature (`codesign --sign -`) has no certificate behind it — the identity reduces to the code hash, which changes on every single rebuild, revoking both permissions every time you build. The script creates a local self-signed code-signing certificate (no paid Apple Developer account, never leaves this Mac) and points `Signing.xcconfig` at it, so `build.sh` **and** builds started from Xcode produce the same code identity. Without it both fall back to ad-hoc, with a warning.

### Renamed from DropoverClone

Up to 4.8 the app was called DropoverClone (`com.mikelrisyad.dropover-clone`).
The first launch as Dropsini moves everything over by itself — shelves,
staged files, archives, settings — and `dropoverclone://` URLs keep working.
The one thing that can't move is a permission: macOS grants those per app,
so Accessibility and Input Monitoring have to be switched on **once** for
Dropsini. The old DropoverClone entries in those lists can be removed.

### "I already granted it, and the app still says it's missing"

That's the ad-hoc signature, and it's worth recognising because the two halves of a grant come apart: System Settings shows a **row with a switch**, while TCC separately stores the **designated requirement** that row was granted to. Under an ad-hoc signature that requirement is a literal `cdhash H"…"` — one specific binary. Rebuild, or run Xcode's Debug product instead of `build/Dropsini.app`, and the switch still reads on while `AXIsProcessTrusted()` and `CGPreflightListenEventAccess()` return false. The app is not confused; the grant genuinely doesn't apply to it.

You can see it directly:

```bash
# the requirement each grant was actually given to
sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" \
  "select service, hex(csreq) from access where client='com.mikelrisyad.dropsini';"
# ...against the bundle you're running
codesign -d -r- build/Dropsini.app
```

The fix is the certificate above. Since the old grants point at hashes that no longer exist, clear them once, rebuild, and grant again:

```bash
../../scripts/create-signing-cert.sh
tccutil reset Accessibility com.mikelrisyad.dropsini
tccutil reset ListenEvent com.mikelrisyad.dropsini
./build.sh && open build/Dropsini.app
```

While the app is ad-hoc signed it says so itself, in the permission alert and in Settings → Permissions, rather than leaving you to toggle a switch that was never the problem.

Neither the **hotkey** (⌥Space by default, rebindable in Settings) nor the **menu bar / notch drop targets** need any permission at all. The hotkey is registered via the Carbon Event Manager (`RegisterEventHotKey`), which — unlike `NSEvent`-based approaches — can actually consume the keypress instead of leaking it through to whatever app is focused; the drop targets are ordinary AppKit drag destinations.

## Using it

### The notch

| Action | How |
|---|---|
| Peek | Push the pointer upward into the top edge over the notch; it springs out and shows its live activity details |
| Open | After the spring feedback, click and release; the exact top edge is clickable. A two-finger downward swipe also opens it |
| Close | Click anywhere outside it, press **Esc**, swipe two fingers up over its top band, or move away from it |
| Keep files | Drag anything to the notch. It opens straight to the **Tray**; drop there, or on the closed notch itself. The Tray keeps items until you remove them, across restarts |
| Use what's in the Tray | **Space** previews, **← →** step through, **⌘A ⌘C ⌘V ⌘⌫** as on a shelf. Every shelf item action is here: drag out, right-click for Rename / Move to Folder / Share / Convert / Resize / Markup / OCR / Move to a New Shelf, hover ✕ to remove, 🗑 in the header to clear |
| AirDrop | Drop files on the **AirDrop** zone at the end of the Tray. They go to AirDrop and stay out of the Tray |
| Media | **Home** shows what any app is playing: cover (click it to open the app), title, artist, a scrubber you can click or drag to seek, previous / play-pause / next. Swipe two fingers left or right over it to skip |
| YouTube Music first | While the YouTube Music app (installed from Chrome) is open, the notch shows its track, playing or paused, and play/pause/next/previous go to YouTube Music, even when a YouTube video played more recently. Without it, the notch follows whatever the system is playing, as before. The player says where it plays: **YouTube Music**, **YouTube** or the app's name. The buttons are pressed through the Accessibility permission shake already uses. Off: Settings → Notch → Prefer YouTube Music |
| At a glance | While something plays, the closed notch shows the cover on the left (smaller and dimmed while paused) and bars in its colours on the right; push the notch to peek, then click the bars to play or pause. Otherwise, if the Tray has items, it shows how many |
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
| Quit / Settings / manual toggle | Right-click the notch, or the notch's gear; with the menu bar icon switched on, it too (left-click toggles the default shelf, right-click for the menu) |

Settings (right-click the notch, or the menu bar icon → Settings…) has six tabs: **General** (Launch at Login, Liquid Glass or classic, the hotkey, where items are staged), **Notch** (on/off, which displays, how it opens, gestures, haptics, hide in fullscreen, media, the menu bar icon), **Shelves** (hold-a-key, the menu bar and notch targets, where shelves appear and drops go, copy vs move), **Shake** (on/off, sensitivity, permissions, diagnostics), **Automation** (watched folders, custom actions) and **Excluded Apps**.

Dropsini is in English and Indonesian. It follows the system language, or pick one for it alone in System Settings → General → Language & Region → Applications.

## What's new in 6.0

**Dropsini lives in the notch now.**
The notch opens into a Home tab of usage rings, a Music tab with a full media player, Usage and a Tray for files, and shows the cover and a visualizer while closed.
See [Using it → The notch](#the-notch).

- **Tray**: a permanent place for files, with every shelf action and an AirDrop zone.
- **Now Playing** from any app (Music, Spotify, a browser, a web app), through MediaRemote. Since macOS 15.4 only Apple-entitled binaries can read it, so it goes through `/usr/bin/perl` and the bundled, built-from-source [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) (BSD 3-Clause).
- **Every display**: a simulated notch, shaped like the MacBook's, where there is no real one. By default the notch is on every display with one and on the main display, so it follows you to an external monitor. Settings → Notch → Show On also offers the main display only, or every display.
- **Gestures and haptics**: swipe down to open, up to close, left and right to skip.
- **Out of the way**: hidden for fullscreen apps and the lock screen. The menu bar icon is off by default (the notch's gear and right-click menu reach Settings and Quit); Settings → Notch turns it on.
- Under the hood: macOS 14+, Swift 6 with main-actor default isolation.

The roadmap and every decision behind it are in [`docs/roadmap/`](docs/roadmap/v1-notch.md).

## Feature parity with NotchNook

| NotchNook | Dropsini 6.0 |
|---|---|
| Notch that expands on hover / click | ✅ deliberate edge push to peek, then click to open |
| File tray | ✅ the Tray, plus every shelf action |
| AirDrop drop zone | ✅ |
| Now Playing with controls and artwork | ✅ any app, with seek and accent colour from the cover |
| Live activity in the closed notch | ✅ cover and visualizer, Tray count |
| Non-notch Macs and external displays | ✅ virtual notch, per-display choice |
| Gestures, haptics | ✅ |
| Calendar, Mirror (camera), battery and volume / brightness HUDs | Planned for v2 ([`docs/roadmap/v2.md`](docs/roadmap/v2.md)) |
| Shake-to-summon floating shelves | Dropsini only |

## What's new in 5.0

**Dropover Clone is now Dropsini** — a new name, a new icon (a drop landing
on a shelf) and a menu bar glyph to match. Everything carries over by
itself on first launch: shelves, staged files, archives and settings, and
`dropoverclone://` URLs still work. Accessibility and Input Monitoring need
granting once for the new name — see *Renamed from DropoverClone* above.

On the shelf:
- **AirDrop button** in the expanded header: select some photos, click, send.
- **Paste Clipboard** as a tile/pill, with feedback on what it added.
- **Reorder** by dragging within a shelf; **rubber-band** selection; **⌘A**.
  Dragging an item back onto its own shelf used to add it a second time.
- **Reveal in Finder** tile beside a lone file, as in Dropover.
- Pictures show their **dimensions** ("159 KB • 735×1105").
- A renamed shelf's name **scrolls** in the collapsed pill when it doesn't fit.
- **Markup…** (the system editor) and **Resize Image** on pictures.
- Hover a grid tile for **Extract Text** and **Open**, as in the list.
- Toasts say when something **failed**, and no longer vanish early.
- The chrome holds up in **Light Mode**; **VoiceOver** can name every button.
- **Liquid Glass** shelves on macOS 26 and later (Settings → General →
  Appearance switches back to the classic look).

Around it:
- **Watched folders**: new files in, say, Downloads land on a shelf.
- **Custom actions**: your own shell commands, run on the selection.
- **Excluded apps**: no shake/hold-a-key shelves while they're in front.
- The menu bar lists shelves **On Screen** and **Recently Closed**, newest
  first, with how long ago.
- **Indonesian** throughout.
- Settings in **tabs**; renames and pins saved immediately; faster
  duplicate detection for pictures; a Release binary half the size.

## What's new in 4.3

- **The actions chevron had no cursor.** A `Menu` isn't a `Button`, so it
  never went through the style that gives every other control its pointing
  hand — it was the one thing on the shelf that didn't react to the pointer
  at all, sitting right next to a close button that did.
- **The corner controls sit back into the glass** rather than riding on top
  of it: smaller, dimmer, a dark recessed disc instead of a light one.
- **Selected grid/list reads as lit, not filled.** A bold accent-coloured
  disc in the header pulled the eye away from the items, which are the point
  of the view.
- **Grid thumbnails are bigger and page-shaped.** 52pt square was too small
  to identify a document by, and most of what lands on a shelf is a page.

## What's new in 4.2

Five differences, found by putting the two shelves side by side — and one of
them was a correction to a change made from reading the same screenshot
backwards.

- **The expanded shelf is as tall as what it holds.** It used to be a flat
  520×420 whatever was on it, so four items left most of the card empty. A
  shelf holding two things should look like it holds two things.
- **The glass is dark again.** 3.9 swapped it to popover material on the
  reading that the real shelf was the lighter of the two. It's the opposite:
  the real one is darker and higher-contrast, and popover material — designed
  to sit over a bright document — washes out to grey against a desktop.
- **The hairline is back.** Also removed in 3.9, also wrong. A faint light
  edge is what separates a dark card from a dark desktop. The mistake the
  first time was its weight, not its existence — this is a tenth of it.
- **Tighter corners**, which read as crisp rather than soft at this size.
- **The collapsed stack fills more of its card**, which was the most obvious
  difference of all at a glance.

## What's new in 4.1

Items in a shelf landed at visibly different sizes, and some showed a plain
icon where others showed a preview. Two unrelated causes.

- **Fitting looks right for one item and wrong for several.** A file's icon
  is square and fills its frame; a Quick Look preview of a page is portrait
  and shrinks to about three-quarters of the width to fit. A pile of both
  therefore lands at different apparent sizes. Every item now fills the same
  footprint, so a stack reads as a stack of cards.
- **Whether an item got a preview was a race.** Files are copied into staging
  in the background, and asking Quick Look before that finishes — or while
  the original was a temporary the source app had already cleaned up — fails
  and falls back to the file's icon. That was then cached forever, decided
  differently per item. A fallback is now retried once the staged copy
  exists.

## What's new in 4.0

The drop, watched frame by frame against the real thing. Three faults, and
they compounded into exactly the sequence you'd notice: pause, item appears,
icon changes by itself later.

- **Items entered from above.** They should rise into the shelf from below —
  you're putting something *onto* a surface, and things that land on one
  arrive at it rather than descending onto it. Flipped, in both the collapsed
  pile and the detail view.
- **There was a dead moment after letting go.** Reading a drop is
  asynchronous, and since the card stopped lifting in 3.8 nothing at all
  happened between the release and the item appearing. The drop border now
  stays lit until what you dropped is actually there, so the gesture is
  continuous.
- **The icon changed by itself, later.** An item appeared with a generic
  glyph and the real preview replaced it with no animation whenever it
  finished — which reads as the icon changing at random, because what
  triggers it is a background thumbnail, not anything you did. Previews are
  now started the moment a drop is read, the placeholder is the file's own
  icon rather than a generic glyph, and the two crossfade.

## What's new in 3.9

Held next to the real Dropover, two things gave this away — and neither was
the blur.

- **It was outlined, not lit.** A half-point near-white stroke ran all the
  way around the card, which is a border drawn on a dark rectangle. Real
  glass has no outline: it catches light along its top edge, loses it by the
  middle, and carries a faint sheen through the pane. The resting outline is
  gone entirely.
- **The material was HUD, which is nearly opaque.** That is meant for a black
  overlay panel, and it is what made the shelf read as "a dark rectangle with
  a blur behind it". It uses popover material now — the translucent frosted
  one AppKit gives menus — and stays emphasised, so it keeps its saturation
  on a panel that is never the key window.
- **The insertion was a web animation.** Items came in from 46pt away, turned
  14°, scaled from 0.55, and overshot on landing. AppKit insertions are
  quick, small and mostly a fade: the movement says where a thing came from,
  it doesn't perform. Toned down across the board, and the springs settle
  instead of bouncing.
- The icon fan is wider with lighter shadows — a heavy shadow on a tight fan
  turned three documents into one dark blob.

## What's new in 3.8

- **The shelf no longer zooms when you drag over it.** Lifting the card moved
  the close button and the actions menu with it, and watching the chrome
  shuffle is more distracting than the feedback is useful. The border and
  shadow carry the message; nothing you might be aiming at moves.
- **Items look dropped in.** They arrive from above and outside the card,
  turned further than the pile they're joining, and straighten as they land.
  The detail view uses the same gesture, so a shelf catches things the same
  way whether it's small or open. Leaving is quieter than arriving.
- **The pile takes the weight, not the frame.** Something landing compresses
  the stack of icons rather than the whole shelf.

## What's new in 3.7

**Dropped items looked rough for a moment, then sharpened.** Two causes, both
in the same line of code.

The view drew `Image(nsImage: item.icon)`, and `icon` is a *computed*
property: for an image it ran `NSImage(contentsOf:)` — a disk read and a
decode — and for a file it asked `NSWorkspace` for a fresh icon. Every time
the body evaluated, which during a spring animation is **every frame**. What
you saw was AppKit drawing whichever representation happened to be ready,
usually a small one magnified, until the animation stopped and one last
render had time to resolve the full-resolution version.

The arrival transition then scales the item up from 0.6, and Core Animation
magnifies the bitmap it already has rather than redrawing at each size — so
even a correct image is soft while it grows.

Items are now resolved **once** and held, and rendered at twice their display
size so the growth has pixels to magnify. And since the work happens once,
it can afford to be better work: files get a real **Quick Look preview** of
their contents where one exists, instead of a generic document icon.

## What's new in 3.6

**The drag strip covered the buttons.** Widening it in 3.5 made it span the
whole top of the shelf — and it was the last child of its stack, so it was
drawn *over* the close button and the actions menu and swallowed their
clicks. It sits behind them now and stops clear of both corners. Dragging
also took two attempts, because the shelf is a nonactivating panel and the
first click was spent making it key; the strip accepts the first mouse now.

**Springs instead of durations, everywhere interactive.** This is most of why
the app felt unfinished, and no amount of tuning durations would have fixed
it. A duration curve can't be interrupted sensibly — move the pointer quickly
across three buttons and each restarts its ease from wherever it was, which
the eye reads as stutter. A spring is solved from position *and* velocity, so
an interruption continues instead of restarting. Three springs now, and
everything picks one.

**Bigger things move slower.** Motion that ignores size makes everything feel
like it weighs the same.

**The card is one shape, not four properties.** Corner radius, border,
shadow and lift each animated off their own trigger on their own curve, so
expanding popped the corners part-way through and a drag recoloured the
border before the lift caught up.

## What's new in 3.5

Five things reported from actually using it:

- **Expanding walked the shelf across the screen.** It anchored its top-left
  corner, so growing pushed the card rightward. It now grows about its top
  centre: evenly to left and right, downward for the height.
- **The drag area was the visible grip and nothing more** — 38×5 points. The
  whole strip across the top of the shelf drags it now, and the cursor
  becomes an open hand over it.
- **The close and collapse buttons had no pointer cursor** and no weight.
  Both now show a pointing hand, lift further under it, and press deeper.
- **The glass was wrong.** SwiftUI's material blurs what is inside the same
  window, which on a transparent panel is nothing — the shelf came out flat
  and grey. It uses a real behind-window visual effect now, so it frosts the
  desktop underneath, with a hairline of light along its top edge.
- **The summary pill scrolled its label like a billboard.** It was being
  given a new identity every time the count changed, so SwiftUI replaced the
  whole pill and slid the old text out as the new one came in. Only the
  digits animate now.

## What's new in 3.4

Three versions of adding animation didn't make the shelf smooth, because two
of the animations were never being drawn and a third was being drawn twice.

- **The card had no room to move.** It filled its window exactly, so the lift
  that greets a drag only cropped its own edges, and the shadow under it was
  clipped away entirely. The window now carries a transparent margin, and
  both effects are visible for the first time.
- **AppKit was recomputing the window's shadow every frame.** A borderless
  transparent window rebuilds its shadow mask from its alpha channel on every
  frame of any animation. That shadow is off; the shelf draws its own, which
  costs nothing per frame and can be animated.
- **Expanding was animated twice, on two different curves.** Core Animation
  moved the window while SwiftUI moved the content, which is why the card
  appeared to slide inside its own frame. The window animates; the card fills
  it.

The shelf also has a resting shadow now, so it reads as floating above the
desktop rather than pasted onto it.

## What's new in 3.3

The drop itself, refined. Three things were breaking it apart:

- **Items landed in one frame.** Five files dropped together were added
  inside a single runloop turn, so they appeared as one lump. They now arrive
  a beat apart — a cascade rather than a jump cut. A large drop still lands
  together; the stagger exists to make a handful feel like a handful, not to
  make fifty files slow.
- **Nothing acknowledged the catch.** The shelf gives under each item and
  settles with a little overshoot, which is what reads as weight.
- **The two halves were disconnected.** Loading is asynchronous, so releasing
  dropped the card back to rest *before* the items existed, and the give then
  read as an unrelated bounce afterwards. The shelf now holds its lifted pose
  until the drop has actually been read, so the whole thing is one gesture.

Icons landing on the collapsed card drop in from above, slightly turned, onto
the pile they are joining.

## What's new in 3.2

More motion, aimed at the two places the app still felt inert.

- **Dropping feels received.** The card lifts to meet an incoming drag
  instead of only changing colour, an empty shelf leans toward the file, and
  a drop that takes a moment to read says "Adding…" — the gap between letting
  go and the items appearing used to be silent, which is exactly when a drop
  feels like it missed. Fast drops still say nothing.
- **Every control responds.** Buttons lift under the pointer and give way
  when pressed; the grab handle widens; hover controls slide in from the edge
  they live on. On a panel that never takes focus, that feedback is the only
  confirmation a click landed.

## What's new in 3.1

Motion. Everything visible used to happen instantly — a shelf appeared and
vanished between frames, items materialised in the list, the drop border
flipped colour, the notch indicator blinked.

- Shelves fade up from slightly small and fade out again. Summoning one that
  is already on screen slides it rather than teleporting.
- Items grow into place and shrink out.
- The drop border crossfades in 0.12s — fast enough to still answer "will
  this land here?", slow enough not to flicker.
- Docked shelves start retracting within 100ms instead of 250.
- All of it respects **Reduce Motion** in System Settings → Accessibility.

## What's new in 3.0

- **Dock a shelf to the side of the screen.** It parks when you let it go near
  an edge, slides away when you move off, and comes back when the pointer
  returns to the strip it leaves showing.
- **Every shelf survives a quit**, with its name, colour and pin state — not
  just the first one.
- **Colour per shelf**, so several open at once can be told apart from across
  the screen and in the menu bar.
- **Move an item to a shelf of its own**, for splitting a pile that turned out
  to be two errands.
- **"Add to Dropsini" in the Services menu**, and a `dropsini://`
  URL scheme for scripts and launchers.
- **Shortcuts actions**: add files, get the current shelf's files, new shelf
  from clipboard, reopen last closed.
- **Copy as plain text** and **convert an image** to PNG or JPEG.

## What's new in 2.1

- **Shelves can appear in a fixed place** — any corner or the centre — instead
  of following the cursor. Settings → Shelf Activation.
- **Keyboard commands while a shelf is focused**: ⌘C copies it, ⌘V pastes into
  it, ⌘⌫ clears it, alongside Space for Quick Look and Esc to close.

## What's new in 2.0

- **A second way to open a shelf.** Hold ⌃ (or ⌥/⌘/⇧) while dragging and a
  shelf opens. It recognises no gesture at all, so it keeps working when the
  shake gesture can't — which, after several sessions spent with shake as the
  only mid-drag route, is the point.
- **The shake gesture works, and its sensitivity slider does something.** Both
  are verified against twelve gestures recorded on a real Mac rather than
  synthetic input. See `design.md` §10 for why that distinction mattered.
- **Where a dropped file lands is a choice**: the last shelf you used, a shelf
  that's on screen, or a new one each time.
- **Dragging an item out can move it**, not only copy it. Hold ⌘ as the drag
  starts to do the opposite of your setting, once.
- **Reopen the last closed shelf**, close all shelves, and start a shelf from
  the clipboard.
- **A revoked permission asks again** instead of leaving the app silent.
- **Shake Diagnostics** (Settings → Diagnostics): every stage between launch
  and a shelf appearing, with live counters and a trace recorder.
- A pre-commit hook runs format, lint, build and tests. Install it with
  `./scripts/install-hooks.sh`.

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
| Terminal + Shortcuts integration (Tips #4, #5) | ⚠️ Partial | `dropsini://` URL scheme, Shortcuts actions and a Services entry; no share extension (needs an Apple Developer team — see `docs/roadmap/v1-notch.md`) |
| Dropover Cloud, S3/Drive/OneDrive uploads | ❌ | Out of scope — this app never talks to a network |
| Desktop widgets, Alfred/Raycast extensions | ❌ | |
| Colour-coded shelves | ✅ | A fixed palette, per shelf; pinning assigns an unused colour automatically, since that is when two shelves share a screen |
| Drags from Photos / Mail / Safari images (file promises) | ✅ | The promise is claimed and staged before its temporary file goes away |
| App exclusions, localisation | ✅ | Settings → Excluded Apps; English and Indonesian |

## Architecture

```
Dropsini/
├── DropsiniApp.swift     entry point; hosts the Settings scene
├── AppDelegate.swift          menu bar item, permission gating, wires triggers to ShelfManager
├── Models/
│   ├── ShelfItem.swift        one staged entry (file/text/url/image); Codable
│   ├── ShelfStore.swift       @Published items for one shelf; dedup, persistence, staging
│   └── ShelfManager.swift     owns every open shelf (ManagedShelf); shake/pin logic
├── Views/
│   ├── ShelfView.swift        the shelf card: switches states, owns selection + drop handling
│   ├── ShelfCollapsedView.swift  the small square card (default state)
│   ├── ShelfDetailView.swift     the expanded grid/list view
│   ├── ShelfItemTile.swift    one item as a grid tile
│   ├── ShelfItemRow.swift     one item as a list row
│   ├── ShelfItemInteractions.swift  tap/context-menu/drag shared by tile and row
│   ├── ShelfItemSummary.swift  "11 Images", "Selected: 3 · 22,3 MB" — pure, unit-tested
│   ├── ShelfActionsMenu.swift  the ⌄ menu (pin, rename, Copy All, ZIP, clear, close)
│   ├── ShelfChrome.swift      sizes, round buttons, grab bar, summary pill
│   ├── ShelfDropLoader.swift  turns providers/pasteboards into ShelfItems, in drag order
│   ├── DropTargetView.swift   drag destination for the menu bar icon and the notch
│   ├── SettingsView.swift     the Settings scene's content
│   ├── HotkeyRecorderView.swift  small NSViewRepresentable for capturing a key combo
│   └── WindowDragHandle.swift    small NSViewRepresentable for repositioning the shelf
├── Panels/
│   └── FloatingPanel.swift    the borderless NSPanel that hosts a ShelfView; placement,
│                              resize animation, Quick Look glue
├── Services/
│   ├── GlobalHotkeyManager.swift     Carbon RegisterEventHotKey wrapper
│   ├── CursorShakeDetector.swift     AppKit event glue for the shake gesture
│   ├── ShakeGestureRecognizer.swift  the shake algorithm itself — pure, no AppKit, unit-tested
│   ├── ShakePermission.swift         the two TCC permissions the gesture needs, as one type
│   ├── AccessibilityPermission.swift wraps AXIsProcessTrusted
│   ├── InputMonitoringPermission.swift wraps CGPreflightListenEventAccess
│   ├── NotchDropTarget.swift         the notch's drop window + notch geometry (unit-tested)
│   ├── LaunchAtLogin.swift           wraps SMAppService.mainApp
│   ├── AppPreferences.swift          UserDefaults-backed settings
│   ├── ShelfStagingService.swift     copies dropped items into our own staging dir
│   ├── ShelfPersistenceService.swift saves/loads every shelf's JSON
│   └── InstantActionsService.swift   zip / clipboard / OCR
└── Utilities/Log.swift        os.Logger categories
```

**Where things live on disk** (`~/Library/Application Support/Dropsini/`):
- `shelves.json` — every shelf: its items, name, colour and pin state (`shelf.json` is the pre-2.2 single-shelf file, read once to migrate)
- `Staging/<item-uuid>/` — each staged item's own resilient copy
- `Archives/` — zips created via the ⌄ menu's Compress to ZIP, or by ⌥-dragging the collapsed card's stack out

## Design notes worth knowing before touching this code

- **`ShelfStore` is the only source of truth for a shelf's items**, published via `@Published`. The very first version of this app instead threaded a plain `var` through a custom `Binding(get:set:)`, which has no publisher SwiftUI can subscribe to — the shelf silently never updated no matter how many items were added. If you're refactoring state here, keep it flowing through a `@Published`/`ObservableObject`, not a hand-rolled binding.
- **`ShelfItem.resolvedURL` (`stagedURL ?? url`) is what everything that touches disk should use** — never `item.url` directly for file access. `url` is kept only as a stable identity for dedup and may point at a source that's since been deleted by whatever created it (a Mail attachment, a browser download).
- **The shake detector only watches `.leftMouseDragged`/`.rightMouseDragged`, deliberately not `.mouseMoved`** — a plain shake with nothing held down doesn't trigger it. It can't go further than that and require an actual drag-and-drop payload: an earlier attempt gated samples on `NSPasteboard(name: .drag)` having content, on the assumption that pasteboard reflects any active system-wide drag — it doesn't. That pasteboard is only visible to a drag's actual source/target, not arbitrary background observers, so the check always read empty and shake stopped firing at all. There's no general API for a background process to see into another app's `NSDraggingSession`; requiring *some* mouse button held is the closest reliable approximation available.
- **The shake detector is a `CGEventTap`, not `NSEvent.addGlobalMonitorForEvents`** — NSEvent monitors are only delivered while the run loop is in `.default` mode, and macOS switches to `NSEventTrackingRunLoopMode` for the duration of any active drag-and-drop session — exactly the state the app's core gesture (shake while holding a dragged file) needs to work in. `CursorShakeDetector`'s tap adds its run loop source to `.commonModes` specifically so it keeps receiving events through that mode switch; don't go back to NSEvent monitors here, they silently stop firing during a drag.
- **The hotkey is Carbon, not `NSEvent.addGlobalMonitorForEvents`** — the NSEvent approach can only observe a keypress, not consume it, so it leaked through to whatever app was focused. Unlike shake, the hotkey works regardless of whether a drag is in progress — it's a deliberate keypress, not a drag-based gesture.
- **`FloatingPanel.isMovableByWindowBackground` is `false` on purpose** — with it on, dragging a row to drag an item *out* of the shelf kept getting interpreted as "drag the window" instead. Repositioning the shelf manually goes through `WindowDragHandle` instead — attached via `.background(...)` to a small grip icon in the header, using `NSWindow.performDrag(with:)`. It's deliberately attached to a small, explicitly-sized SwiftUI view rather than given a frame of its own (e.g. `.frame(maxWidth: .infinity, ...)`) — an `NSViewRepresentable` with no intrinsic content size and an unconstrained frame throws off the hosting content's fitting-size calculation (an earlier version did this and visibly inflated the whole header).
- **`CGEvent.timestamp` is in mach absolute time units, not nanoseconds.** `CursorShakeDetector.seconds(fromMachTime:)` converts through `mach_timebase_info`; the obvious `/ 1_000_000_000.0` is only correct where the timebase is 1:1 (Intel). On Apple Silicon it's 125/3, so that division made every `dt` ~41.67× too small and defeated all three of the recognizer's time-based guards at once — the speed filter passed everything (and the Settings sensitivity slider did nothing observable), the 0.4s idle reset became ~9.6ms, and the 1.5s cooldown became ~36ms. Two earlier rounds of "fixing" the shake gating were chasing this. Don't reintroduce a bare division here.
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
