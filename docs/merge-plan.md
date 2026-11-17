# Merge plan: Dropsini into UsageTray

UsageTray and Dropsini become one macOS app: Dropsini's notch shell with a Usage tab on top of `usagetray-core`.
This file is the reference every merge PR points at.
The Windows notch app and the terminal app stay as they are.

## Product

- The merged macOS app is **UsageTray 1.0.0**, bundle ID `dev.kucengorenji.usagetray`.
- It is the Dropsini notch shell (Tray, Now Playing, the optional shake shelf) plus a Usage tab.
- The Windows notch app (Rust, Direct2D) and the TUI are unchanged.
- Every part uses the one `usagetray-core` and one workspace version.
- Dropsini 6.0 is recorded in the changelog as where the app came from.

## Architecture

- A new crate, `crates/ffi`, wraps `Core` with UniFFI and is built into an XCFramework for Swift.
- Its surface: `new`, `refresh`, `set_settings`, `start_instance`, `usage_report`, an `on_state(StateDto)` callback on every state change, and a `notify(title, body)` callback.
- `usagetray-core` itself stays pure Rust with no UniFFI, so Windows and the TUI are not affected.
- In the merged app, notifications go through `UNUserNotificationCenter` in Swift, not `osascript`, so they show as UsageTray with its own icon.
  The 80% / 95% and "limit has reset" rules stay in core.
- The `usagetray` repo is the home; Dropsini lives in `apps/macos/` with its git history.

## Behaviour

- Tabs: **Home · Music · Usage · Tray** (Music is new, see "UI direction").
  The notch always opens on Home; a file dragged to the notch still switches to Tray, and a `notch/<tab>` link opens its tab.
- The Usage tab holds limits only.
  Token usage and cost live in a separate report window, and UsageTray's settings become one pane in Settings.
- The closed notch shows a provider logo and the percentage left only when a limit is at or below 20%, or exhausted.
  While music plays, media wins, unless a limit is exhausted.
  Otherwise the closed notch shows nothing.
  Updates arrive through core's state callback, never through polling in Swift ("no timers while closed").
- Refresh only on the schedule (5 minutes to 3 hours) or the Refresh button.
  Opening the notch or the Usage tab shows cached data; a spinner marks each account while it refreshes.
- One menu bar icon with one merged menu; the old popover goes away.
- The shake shelf (shake / ⌥Space) stays as an optional mode.

## UI direction

This section replaces Dropsini's D6 ("pure black body, glass only on the shelf and Settings"), D10 (tab bar top-left) and D19 (fixed 640×190 pt).
The reference is NotchNook's current look: three screenshots of the Nook, Music and Calendar views, with a "Liquid Glass / Classic" switch.
The features are the ones above; the reference sets only how they look and move.

### Material

- **Liquid Glass** (default): the open panel is dark translucent glass that blurs what is behind it, with a thin light rim and a large continuous corner radius (about 28 pt).
  It hangs from the notch with the same concave top flare as today.
  On macOS 26 and later it uses SwiftUI's `glassEffect`; on macOS 14–25 an `NSVisualEffectView` (behind-window blending, dark material) with a dark tint and a hairline stroke.
- **Classic**: today's pure black body.
  Settings → Notch → Appearance picks between the two, applied live.
- The **closed** notch stays pure black in both, so it keeps blending into the hardware.
- Inside the panel, content sits on cards: rounded rectangles (about 16 pt) one step lighter than the glass, no borders.
- Text is white at 100% / 60% / 35% for primary, secondary and tertiary; numbers use monospaced digits.
- Accent colour comes from content: the album art for media, and the level for usage (green when plenty is left, amber when it is getting low, red at or below 20%).

### Tab switcher

- In the open panel's top band, level with the hardware notch, which is otherwise empty.
  The tabs sit left of the notch and the gear right of it, each hugging the notch so they stay put as the panel resizes.
  A simulated notch on an external display gets the same layout as the hardware one, so nothing wanders off to the corners there.
  (The first version floated them in a glass pill under the panel; a later one put them in a row under the band, which left too much empty space above the content.)
- Icons only, every tab the same width, the active one in a filled capsule: switching tabs moves only the highlight, never the row.
  The highlight is one capsule under the row, placed by the tab's index, so it glides straight from the previous tab; a `matchedGeometryEffect` one flew in from the far right whenever the panel's window grew for a wider tab.
  The gear, which opens Settings, sits right next to the notch, and the active tab's name just right of the gear.
- Switching tabs springs the panel to the new tab's size; each tab has its own size instead of one fixed size, never narrower than the tab bar needs.
  The old tab's content slides out sideways and the new one's in, the way the tabs went, with no blur (blurring a whole tab every frame made switching lag).
  Both halves read the direction as the slide runs: a view going away keeps the transition it last rendered with, so a stored direction sent the old tab out the way the previous switch went.
  The open notch's content sits outside the shape's frame, laid out at the panel's width, which doesn't change from tab to tab, and is only masked to the body: inside the body's frame, whose origin moves as the body widens, the outgoing and incoming tab and the tab's name rode that origin and swept sideways by half the change in width, the way the panel grew, not the way the tabs went.
- Stepping stops at the first and last tab instead of running on round to the other end, which sent the highlight back against the hand.
- Shift-scrolling over the open notch steps through the tabs: a wheel click is one tab, trackpad scrolling one tab per short stretch, and never two tabs closer together than a switch takes (`NotchTabScroll`).
- Two fingers sideways over the open notch switch tabs too, left for the next: anywhere over Home, Music and Usage, and over a full Tray only in the top band, since there the gesture scrolls the files.
  Swiping sideways over the player no longer skips tracks: one gesture meaning two things in one panel made switching tabs unpredictable, and the player's buttons skip.
  One tab per gesture, by the fingers' net movement (`NotchTabSwipe`).
  The axis waits for a few points of movement and has to be clearly sideways, so a scroll down that starts with a pixel of sideways jitter never switches tabs, and fingers settling back as they lift never step the other way.

- The closed notch's wings never cover a menu bar icon.
  macOS puts the icons as close to the notch as they fit, so each time the wings come out the icons are measured (each app's `AXExtrasMenuBar`, with the Accessibility permission the shake gesture already has; the menu bar draws every icon in one window, so there is nothing to measure without it).
  The right wing narrows to stop short of the first icon, and with no room for one at all both wings go left of the camera.

### Home

One card of rings, one per account, nothing else: what is playing has the Music tab, and a drag onto the notch opens the Tray on its own.

- Each account has two rings round the provider's logo: inside, what is left of its 5-hour limit (its tightest limit when it has none); outside, thinner, its tightest weekly limit.
  An account with only one of them has one ring.
- Colour is the only signal on a ring: green with plenty left, yellow when it is getting low, red when it is nearly or fully used up. No pace mark; that is the Usage tab's.
- A red weekly ring turns the 5-hour ring and its number red too: what is left of five hours can't be used past what is left of the week.
- Under it, the account's short name (`AccountNames`): an email's name part, or the profile it is signed in from when two accounts of one provider share an email (`~/.codex-frisseblikken` is "frisseblikken").
- A weekly limit at or below 5% puts the notch's warning sign on the ring: an orange triangle while some is left, a red octagon once it is gone.
- The closed notch shows that warning only until the notch is opened: then it goes back to whatever else it has (media, the Tray) or to plain.
  It warns again when something new comes up: another account, or a limit going from nearly to fully used up.
- Rings keep their place: by provider (Codex, Claude, Grok, Antigravity, Cursor), then by name.
- Clicking the card opens Usage.

### Music

The reference's Music view: a compact panel with the artwork and app badge, title and artist, the visualizer on the right, the scrubber, and below it the transport row.
Only controls the source supports are shown (shuffle and output device only where MediaRemote reports them).
This is the existing Home player moved to its own tab; nothing about the media sources changes.

### Usage

Every account and every limit is visible at once: no selection and no scrolling.
(This replaced the first, Calendar-style layout of an account list beside the selected account's limits.)

- One card per account, with a coloured stripe in the provider's colour, the account name, its plan, and a green **Start** pill for a stopped instance.
- Every limit in the card on three lines, as the Windows app shows it: name, the countdown to its reset (↻ 4h 38m) and what is left; the bar with the window-progress marker; then how much is used, the reset's clock time and the pace.
- Core's extras (credits, the billing period) under the limits.
- Resets an account holds apart from its windows' own — Codex's banked resets, Claude's full and Fable resets — are a badge in the card's header, ↻ and how many, one per kind, as in the Windows app.
  Hovering shows each reset: whether it can be used now and when it expires, with the time left.
  The details are drawn inside the notch's panel, not as a popover: a popover is a window of its own, and the panel, above ordinary windows, covers it.
  Spent and expired resets drop out on their own; Claude's grants come from the same status read the Windows app uses (`claude_resets`), and no badge shows when it can't be read.
- A provider's cards stay together in one column, in the same order as Home's rings; the groups are packed into as few columns as keep the tab short, up to four, and the notch opens to exactly that size (`UsageLayout`).
- Header: when the last refresh ran and when the next is due, plus Refresh.

### Tray

File tiles as the reference shows files on the desktop: a large icon with a two-line name under it, on the glass.
Everything else about the Tray (selection, Quick Look, drag out, AirDrop) is unchanged.

### Elsewhere

- The report window and Settings use the same glass material and cards.
- When the Calendar module arrives (Dropsini `v2.md`), it follows the reference's Calendar view directly: agenda on the left, month grid on the right.

## Build

- `./install.sh --app` is the single entry point: cargo builds the XCFramework, then xcodegen and xcodebuild, then the app is signed with the local certificate and copied to `/Applications`.
  `create-signing-cert.sh` moves too and is renamed for UsageTray.
- `apps/macos/build.sh` stays for development.
- Prerequisites grow to Xcode, XcodeGen and Rust.
- Dropsini's data is migrated once.
  Accessibility and Input Monitoring have to be granted once more, for the new bundle ID.

## Stages

One PR per stage.
Each stage builds and can be used on its own, and the old Rust macOS app stays as a fallback until stage 6.

1. **Import**: Dropsini into `apps/macos/` with its git history, plus the Platforms table in `README.md`.
   The app is still called Dropsini and behaves exactly as before.
2. **FFI**: `crates/ffi` with UniFFI, the XCFramework build script, and a small Swift test that drives `Core` in demo mode.
3. **Usage tab**: the Usage tab, the closed-notch quota warning, the merged status item, notifications through Swift, and the Liquid Glass / Classic material with the new tab switcher.
4. **Settings and report**: the Usage pane in Settings and the token and cost report window.
5. **Rename**: bundle ID `dev.kucengorenji.usagetray`, the Dropsini data migration, the new `install.sh --app`, version 1.0.0.
6. **Clean-up**: delete `crates/macos`, update the docs, archive the `dropsini` repo.

## Before `crates/macos` is deleted

- Every macOS row that is ✅ for the old app in the README's Platforms table is ✅ for the merged app.
- The merged app has been used every day for several days without going back to the old one.
- It has been tested by hand (there is no automated end-to-end test).
