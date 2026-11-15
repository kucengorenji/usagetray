# Dropsini's history

UsageTray's notch app began as Dropsini, and before that as DropoverClone.
These are Dropsini's release notes, 2.0 to 6.0, kept as they were written; "Dropsini" in them is the app now called UsageTray.
What happened at 1.0.0 of UsageTray is in `../../../docs/merge-plan.md`.

## What's new in 6.0

**Dropsini lives in the notch now.**
The notch opens into a Tray for files and a Home tab with a full media player, and shows the cover and a visualizer while closed.
See [Using it → The notch](#the-notch).

- **Tray**: a permanent place for files, with every shelf action and an AirDrop zone.
- **Now Playing** from any app (Music, Spotify, a browser, a web app), through MediaRemote. Since macOS 15.4 only Apple-entitled binaries can read it, so it goes through `/usr/bin/perl` and the bundled, built-from-source [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) (BSD 3-Clause).
- **Every display**: a virtual notch where there is no real one. Settings → Notch picks notched displays, the main display, or all of them.
- **Gestures and haptics**: swipe down to open, up to close, left and right to skip.
- **Out of the way**: hidden for fullscreen apps and the lock screen. The menu bar icon can be hidden too.
- Under the hood: macOS 14+, Swift 6 with main-actor default isolation.

The roadmap and every decision behind it are in [`docs/roadmap/`](docs/roadmap/v1-notch.md).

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
