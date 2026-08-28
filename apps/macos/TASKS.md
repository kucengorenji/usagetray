# Tasks — Dropover Clone

Definition of done per task: build succeeds (`xcodebuild` once T0.3 lands, `build.sh` before that) + tests green (once test target exists) + surgical diff + one commit per task on `feature/foundation`.

## Fase 0 — Infrastruktur
- [x] T0.1 — git init, .gitignore, branch feature/foundation, baseline commit
- [x] T0.2 — install xcodegen (or fallback) — xcodegen 2.46.0 via brew
- [x] T0.3 — project.yml + generate .xcodeproj (app target + test target)
- [x] T0.4 — remove stray SPM files (Package.swift, Sources/, Tests/dropover-cloneTests, .swiftpm)
- [x] T0.5 — build.sh -> xcodebuild wrapper + entitlements + ad-hoc codesign with stable identity
- [x] T0.6 — print() -> os.Logger; app icon placeholder

## Fase 1 — Blocker & Korektnes
- [x] T1.1 — ShelfStore: ObservableObject (fixes B1, M12)
- [x] T1.2 — Accessibility permission gate (fixes B3)
- [x] T1.3 — Hotkey via Carbon RegisterEventHotKey (fixes M4)
- [x] T1.4 — Shake detector: leftMouseDragged, X+Y, cooldown (fixes B2, M10)
- [x] T1.5 — FloatingPanel: styleMask, orderFrontRegardless, correct screen, dynamic size (fixes M5-M8)
- [x] T1.6 — Thread-safety: zip async, completions on main (fixes M1, M3)
- [x] T1.7 — ZIP: flatten paths, proper destination (fixes M2)
- [x] T1.8 — Handle UTType.url in drop handler (fixes M9)
- [x] T1.9 — Dead code cleanup + dedup + image UTType detection (fixes N1-N4, N6)
- [x] T1.10 — Semantic colors, Esc-to-close, click-outside dismiss, context menu (fixes N5, N7)

## Fase 2 — Parity Fitur
- [x] T2.1 — Codable ShelfItem + staging dir copy + persistence across restarts
- [x] T2.2 — Multi-shelf (ShelfManager)
- [x] T2.3 — Real Quick Look via QLPreviewPanel
- [x] T2.4 — Drag-out via file-backed NSItemProvider + multi-select
- [x] T2.5 — Context menu: Reveal in Finder, Rename, Copy, Move to Folder, AirDrop/Share
- [x] T2.6 — Launch at Login (SMAppService) + real Settings pane

## Fase 3 — Kualitas
- [x] T3.1 — Unit tests: ShelfStore, shake logic, zip path flattening, item type classification
- [x] T3.2 — SwiftLint + SwiftFormat config
- [x] T3.3 — README.md

## Fase 4 — Parity & Polish
- [x] T4.1 — shake timing: CGEvent.timestamp is mach units, not ns (fixes the speed filter, idle reset and cooldown all being defeated on Apple Silicon)
- [x] T4.2 — drop-to-shelf end to end: dismiss on mouse-up not mouse-down, shelf placed beside the cursor, multi-drop keeps drag order, Share… anchors to the shelf's own panel
- [x] T4.3 — permissions: one alert per launch, "Later" remembered, silent poll, Settings → Permissions, self-signed certificate so grants survive rebuilds
- [x] T4.4 — drop to the menu bar icon and to the notch (Dropover Tips #1 and #2), each opening a new shelf; toggles in Settings → Shelf Activation
- [x] T4.5 — UI: collapsed card + expanded grid/list detail view, actions behind the ⌄ menu, ⌥-click to empty (Tip #13), ⇧-drag to keep the shelf open (Tip #10)
- [x] T4.6 — README parity table vs Dropover, updated architecture/design notes, this list
