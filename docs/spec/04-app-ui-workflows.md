# 04 — Application Architecture & UI Workflow Specification

This document specifies the application shell, state management, 7-space operator workflow, visual design system, and UX/performance invariants of the native SwiftUI macOS port of OpenPakon (`Sources/PakonApp/`, `Sources/PakonCore/`, `Sources/PakonUI/`), audited directly against the legacy Rust + Vue.js stack (`rust/crates/pakon-app/`, `rust/crates/pakon-web/`, `web/src/`).

---

## 1. Legacy Architecture vs. Native Swift Architecture

### 1.1 Architectural Comparison

| Layer | Legacy OpenPakon (Rust + Vue) | Native macOS Port (Swift 5 / SwiftUI) |
|---|---|---|
| **Process & Window Shell** | `pakon-app` (`tao` event loop + `wry` WKWebView / WebView2 / WebKitGTK + `muda` macOS menu + `rfd` dialogs). Single-instance enforced via `app.lock` file lock and `app.port` HTTP `POST /api/app/focus`. | `Pakon` executable (`Sources/PakonApp/PakonApp.swift`): native SwiftUI `App` + `NSApplicationDelegate` (`PakonAppDelegate`), `WindowGroup("Pakon")` (`minWidth: 1080`, `minHeight: 720`), native macOS menu commands (`⌘O`, `⇧⌘O`, `⌥⌘L`), and window `.onDrop(of: [.fileURL])`. |
| **Transport / IPC Boundary** | `pakon-web` (`axum` + `tokio` + `tower-http`) bound to `127.0.0.1:0` serving `web/static/` and ~27 `/api/*` REST JSON + **Server-Sent Events (SSE)** routes. Native file pickers round-trip through `POST /api/pick` → `EventLoopProxy<UserEvent::Pick>` → `rfd`. | **Zero IPC / HTTP / JSON / SSE / WebView layer.** SwiftUI views directly observe `@MainActor` `ObservableObject` stores (`AppState`, `ScannerManager`, `RollManager`, `SpaceBarState`) in-process and invoke native `NSOpenPanel`, `NSWorkspace`, and `NSPasteboard`. |
| **Frontend Runtime** | `web/src/` — Vue 3 + TypeScript + Tailwind CSS v4 SPA. Polls `GET /api/status` every 2 s; reads streaming jobs via `postSSE()`; keeps all 7 spaces mounted with `v-show`; persists UI prefs in `localStorage`. | `Sources/PakonUI/` — Pure SwiftUI views switching on `app.space` (no DOM, no JS bridge, no polling loop). Hardware presence uses event-driven `USBHotplugMonitor` (IOKit) with a 15 s low-overhead fallback timer (3 s if hotplug unavailable). |
| **Image Delivery** | Preview strips, live scan strips, and adjusted frame previews encoded to JPEG on server and fetched via HTTP (`GET /api/preview`, `GET /api/scan/live-preview?s=`, `GET /api/adjust/{n}?...`, `GET /api/frames/{n}/thumb`). | Zero-serialization in-memory `CGImage` rendering via `Image(decorative: cg, scale: 1.0)` directly from `LiveStrip`, `RollPreviewer`, and background `CGImageSource` decoders. |
| **Hardware & Imaging Coupling** | `pakon-web` coordinates `pakon-scan` (behind global `DEVICE: Mutex<()>`) and `pakon-roll` / `pakon-oem` (Unicorn x86 emulator + blocking thread pool). | `PakonCore` coordinates `PakonScan` / `PakonUSB` (`CPakonIOKit` direct IOKit) on serial `pakon.usb.ops` queue and `PakonImage` (native Metal GPU + Accelerate/SIMD, no Unicorn emulator) on `pakon.roll.worker`. |
| **Graceful Shutdown** | `WindowEvent::CloseRequested` / `Cmd-Q` drops WebView, sends oneshot stop signal to `axum`, aborts active scan/eject, waits up to **120 s** for scanner teardown (`device_lock()`), clears temp dir, exits. | `PakonAppDelegate.applicationShouldTerminate` stops USB monitoring; if `scanner.beginTeardownWait()` returns an active semaphore, sets `stopFlag`, returns `.terminateLater`, waits up to **120 s** on `pakon.quit.teardown`, clears `/tmp/pakon_web`, then calls `NSApp.reply(toApplicationShouldTerminate: true)`. |

### 1.2 Layering Diagram

```mermaid
flowchart LR
    subgraph Legacy["Legacy OpenPakon (Multi-Layer WebView)"]
        L1["pakon-app<br/>(tao + wry WKWebView + muda + rfd)"]
        L2["HTTP / JSON / SSE<br/>127.0.0.1:ephemeral"]
        L3["pakon-web<br/>(axum + tokio + ServeDir)"]
        L4["web/src/<br/>(Vue 3 + TS + Tailwind SPA)"]
        L5["pakon-scan / pakon-roll / pakon-oem"]
        L1 --> L4
        L4 <-->|"fetch / postSSE / img GET"| L2
        L2 <--> L3
        L3 --> L5
    end

    subgraph Native["Native macOS Swift Port (Single-Process In-Memory)"]
        N1["PakonApp<br/>(SwiftUI App + NSApplicationDelegate)"]
        N2["PakonUI<br/>(7 Spaces + SpaceBar + BrutalTheme)"]
        N3["PakonCore<br/>(AppState, SpaceBarState,<br/>ScannerManager, RollManager)"]
        N4["PakonScan / PakonUSB (CPakonIOKit)<br/>PakonImage (Metal + Accelerate)<br/>PakonProto / PakonSidecar"]
        N1 --> N2
        N2 <-->|"@ObservedObject / CGImage"| N3
        N3 --> N4
    end
```

### 1.3 In-Process State Architecture (`Sources/PakonCore/`)

| Component | Role & Threading Model |
|---|---|
| `AppState` (`@MainActor`) | Root state container holding `space: AppSpace`, `settings: AppSettings`, `recentRaws`, `recentOrders`, `calCacheBytes`, `eepromSummaries`, `metalDeviceName`, and child managers (`paths`, `settingsStore`, `scanner`, `roll`, `spaceBarState`). Runs directory listing, EEPROM summary decoding, and startup diagnostics on background `pakon.app.work` (`.utility`) queue. |
| `SpaceBarState` (`@MainActor`) | Narrow projection synchronized via Combine `.removeDuplicates()` from `AppState`, `ScannerManager`, and `RollManager`. Exposes only 6 low-frequency properties (`space`, `scannerPresence`, `scannerBusy`, `rollHasMeta`, `rollBusy`, `rollExporting`) so slider drags, progress ticks, and log appends never invalidate `SpaceBarView`. |
| `ScannerManager` (`@MainActor`) | Owns `presence: ScannerPresence`, `operation: ScannerOperationKind`, `logs: [String]` (capped at 400 lines), `liveFrame` (`CGImage` + `seq`), `statusText`, `lastScanURL`, and `eepromArchives`. Serializes all hardware I/O on `pakon.usb.ops`; renders live strips off-main on `pakon.live.render`. |
| `RollManager` (`@MainActor`) | Owns open roll URL/mode (`isPlanarRoll`), decode parameters (`film`, `format`, `engine`, `useICE`, `rawBorders`, `colourLock`, `blackPoint`), `meta: RollMeta?`, `previewStripImage`, `boxes: [FrameBox]`, `frameEdits: [FrameEdit]`, selection state, `adjustImages` / `originalAdjustImages` caches, `showOriginal`, and export state. Runs heavy imaging and sidecar I/O on `pakon.roll.worker`. |
| `AppPaths` & `SettingsStore` | Resolves macOS standard locations: settings & firmware history in `~/Library/Application Support/Pakon/{settings.json, firmware-loads.json}`, EEPROM archives in `.../Pakon/eeprom/`, cal cache in `.../Pakon/calcache/`, logs in `~/Library/Logs/Pakon/pakon.log`, default work folder `~/pakon`, scratch cache `/tmp/pakon_web`, and bundled resources (`profiles/`, `firmware/`) via `PAKON_ROOT` → `Bundle.main.resourceURL` → parent traversal. |
| `OrderManager` | Validates custom order names (≤ 64 chars, alphanumerics + space/`-`/`_`/`.`, no leading/trailing `.`, rejects reserved DOS names `CON`/`PRN`/`AUX`/`NUL`/`COM1-9`/`LPT1-9`), allocates 6-digit sequential folders (`000001`, `000002`, …) when blank, resolves name collisions (`name-2`, `name-3`, …), and cleans stale `frame_*` / `contact_sheet.jpg` artifacts before re-export. |
| `AppLogger` | Thread-safe logger (`com.pakon.scanner`) with levels `debug`/`info`/`warn`/`error` (overrideable by `PAKON_DEBUG=1`), 500-line in-memory ring buffer, Apple Unified Logging (`os.Logger`), optional stderr echo, and async serial `ioQueue` file writer with 10 MB log rotation (`pakon.log.1`) and fsync on `.error`. |

**Targeted Redraw Forwarding (`AppState.init`)**: Rather than broadcasting every nested change globally, `AppState` forwards `scanner.objectWillChange` only when `space` is `.scan` or `.home`, and `roll.objectWillChange` only when `space` is `.process`. High-frequency views (`FramesView`, `AdjustView`, `ExportView`, `SpaceBarView`) observe `RollManager` or `SpaceBarState` directly.

---

## 2. The 7 Spaces & Application State Machine

### 2.1 Space Topology & Navigation State Machine

The workspace is partitioned into 7 linear-yet-random-access spaces (`AppSpace.allCases`):

```mermaid
stateDiagram-v2
    [*] --> Home
    Home --> Scan : "Scan film / Go to Scan"
    Home --> Process : "Open .raw / Open planar / Recent item / Drop file / ⌘O / ⇧⌘O"
    Home --> Settings : "Settings"

    Scan --> Process : "Scan complete (auto openRawAndProcess)"
    Process --> Frames : "Process Roll complete (runPrescan ready)"
    Frames --> Adjust : "Next: Adjust / Return (preparePreviewer ready)"
    Adjust --> Frames : "← Frames"
    Adjust --> Export : "Export →"

    note right of Frames
        Frames, Adjust, Export tabs are gated on roll.meta != nil.
        Home, Scan, Process, Settings are always available.
    end note
```

**Space Availability & Busy Indicator Rules (`SpaceBarState` / `AppState`)**:

| Space | Tab Available When | Busy Dot Active When |
|---|---|---|
| `Home` | Always | Never |
| `Scan` | Always | `scanner.operation != .idle` (firmware, scanning, ejecting, calibrating, readingEeprom) |
| `Process` | Always | `roll.isBusy` |
| `Frames` | `roll.meta != nil` | `roll.isBusy` |
| `Adjust` | `roll.meta != nil` | `roll.isBusy` |
| `Export` | `roll.meta != nil` | `roll.isExporting` |
| `Settings` | Always | Never |

Global entry points active from any space:
- **Menu bar**: `Open .raw...` (`⌘O`), `Open Planar Folder...` (`⇧⌘O`), `Reveal Debug Log in Finder` (`⌥⌘L`).
- **Window drag-and-drop** (`ContentRootView`): Dropping a `.raw` file calls `app.openRawAndProcess(url)`; dropping a directory containing planar RAWs calls `app.openPlanarAndProcess(url)`. Both switch `app.space = .process`.

---

### 2.2 Space Specifications

#### 1. `Home` (`HomeView.swift` ← legacy `HomeSpace.vue`)
- **Primary Actions Card ("OpenPakon Minilab")**:
  - `Scan film` (primary) → navigates to `.scan`.
  - `Open .raw` → native `NSOpenPanel` filtered to `.raw`, rooted at `settings.resolvedWorkDir` → `openRawAndProcess`.
  - `Open planar RAWs` → directory `NSOpenPanel` → `openPlanarAndProcess`.
- **Scanner Status Card**:
  - `StatusDot` (green when warm, orange when cold, gray when disconnected; pulsing when hardware op active), `presence.label`, monospace `statusText`, current `resolvedWorkDir` path, and `Go to Scan` / `Settings` shortcut buttons.
- **Recent Scans & Planar Rolls Card** *(new in native; legacy had no recents list)*:
  - Displays up to 12 most recently modified `.raw` files and planar RAW folders in `resolvedWorkDir`, showing file size or `"Planar RAW folder"` with a primary `Open` button.
- **Recent Export Orders Card** *(new in native)*:
  - Displays up to 12 most recently modified non-planar, non-`calcache` subdirectories in `resolvedWorkDir` with a `Reveal` button (`NSWorkspace.shared.activateFileViewerSelecting`).
- **Lifecycle**: Refreshes workspace directory listings on `.onAppear`.

#### 2. `Scan` (`ScanView.swift` ← legacy `ScanSpace.vue`, `ScanCard.vue`, `FirmwareCard.vue`)
- **Conditional Firmware Card**:
  - Shown automatically when `scanner.presence` is `.cold` (*"Scanner Bootloader Detected — Firmware Required"*) or `.warm(..., foreignFirmware: true)` (*"Foreign Firmware Detected — Reload Recommended"*).
  - Actions: `Load Bundled Firmware` (`PknLdr.hex` + `Pakon7.hex`) and `Load Custom .pakfw...` (`NSOpenPanel`). Records load timestamp, kind, source, and SHA-256 into `firmware-loads.json`.
- **Scan Settings & Controls Card**:
  - **Film Type** (`BrutalSegmentedControl`): `C-41 Color` (`.c41`), `B&W Silver` (`.bw`), `B&W C-41` (`.bwc41`), `Slide (E-6)` (`.slide`). Initialized once from `settings.filmKind`.
  - **Resolution Lock Badge**: Static monospace badge `MAX RES · BASE 16 (2000px)`. Base 16 is unconditionally enforced in UI, `AppSettings.effectiveBase`, `SettingsStore.loadSettings()`, and `ScannerManager.startScan`/`calibrate`.
  - **Option Checkboxes**:
    - `Infrared Dust Channel (IR)` (initialized from `settings.lastIce`)
    - `Strip Mode (cut film)`
    - `Force Calibration` (`recalibrate`)
    - `Skip Lamp Warmup` (`ignoreLamp`)
  - **Hardware Action Bar**:
    - `Start Scan` (primary, requires `warm && !busy`): persists `lastFilm`/`lastBase=16`/`lastIce`, writes `<workDir>/scan-<film>-base16-<yyyyMMdd-HHmmss>.raw`, and on completion refreshes workspace listings and auto-opens the `.raw` in `.process`.
    - `Stop Scan` (danger, enabled whenever `busy`): sets `stopFlag.value = true` to finish the active scan/calibration/eject cleanly through scanner teardown.
    - `Eject Film` (requires `warm && !busy`): runs transport eject (up to 60 s limit).
    - `Calibrate` (requires `warm && !busy`): runs forced light calibration at Base 16 with selected film/IR/ignoreLamp and caches results into the EEPROM archive directory.
    - `Read EEPROM` (requires `warm && !busy`): reads all EEPROM sections over USB and archives to `eeprom/<tag>-<serial>-<stamp>/`. (Also runs automatically once on first warm connection if no decodable archive exists.)
    - Inline `statusText` readout.
- **Live Strip Preview Card**:
  - Horizontal `ScrollView` (height 180 pt, black backing) showing rolling `CGImage` from `LiveStrip` polled at 4 Hz (`0.25 s`) and rendered off-MainActor with `seq` guard and atomic in-flight coalescing. Uses `ScrollViewReader` to auto-scroll to `"live-tail"` whenever `liveSeq` advances.
- **Hardware Log Card**:
  - Scrollable `LazyVStack` (160 pt height) of selectable monospace lines (capped at 400 in memory, mirrored to `AppLogger` category `"hw"`) with `Clear Log`.

#### 3. `Process` (`ProcessView.swift` ← legacy `ProcessSpace.vue`)
- **Source Roll Card**:
  - Displays `roll.openedURL?.path` (or `"No roll selected"`), green status tag when film type was auto-inferred (`Detected film signature: <FILM>`) or when a planar folder is loaded (`Planar RAW folder ready`), plus `Open .raw...` and `Open planar folder...` buttons.
  - On `openRaw`, sidecar `film`/`format` keys are read on `bgQueue`; if no sidecar `film` exists, `FilmClassifier.inferFilmKindFromRaw` auto-infers the emulsion.
- **Decode & Colour Options Card**:
  - **Film**: `C-41`, `B&W`, `B&W C-41`, `Slide`.
  - **Frame Format**: `Full (24×36)`, `Half (18×24)`, `Panorama`.
  - **Colour Engine**: `PSI 3` (*"Scene balance per frame. Same as TLX with Color Correction and Scene Balance on."*), `PSI 3 Premium` (*"Contrast and range fitted to each frame."*), `PSI 2.4` (*"Better for non traditional rolls like Phoenix or expired film."*), displaying the active engine's `about` caption below.
  - **Digital ICE**: `Digital ICE infrared dust & scratch removal` checkbox.
  - *(Note: Legacy placed Format on `Frames` and Engine/ICE on `Adjust`; the native port consolidates decode & color pipeline setup on `Process` before prescan while still keying `RollManager.currentPreviewSignature()` on all parameters.)*
- **Process Roll Card**:
  - Shows `BrutalProgressBar` while `roll.isBusy` or red `lastError` on failure.
  - `Process Roll` (primary, disabled if no URL or busy): saves settings, persists sidecar `film`/`format` for `.raw`, clears `tempDir` (full), runs `RollEngine.prescan` (or `PlanarFolder.assemblePlanarRoll`), restores any saved `.crops` boxes from sidecar `<raw>.json`, decodes `previewStripImage` off-main, resets edits to match box count, and automatically transitions to `.frames`.
  - `Go to Frames →` shortcut shown whenever `roll.meta != nil`.

#### 4. `Frames` (`FramesView.swift` ← legacy `FramesSpace.vue`)
- **Top Toolbar**:
  - Frame count (`FRAME CROPS (N)`) and ribbon readout (`rows × cols ribbon px · FILM · format`).
  - **Zoom Controls**: `−` / `50%…250%` (in `25%` increments) / `+`.
  - `+ Add Frame` (appends box of format-appropriate length `Framing.geometry` at `last.r1 + 80`), `Delete Frame` (danger, removes selected box), `Auto-Frame` (runs OEM `RollEngine.autoframe`), and `Next: Adjust →` (persists boxes, builds `RollPreviewer`, transitions to `.adjust`).
- **Horizontal Strip Workspace**:
  - Displays `previewStripImage` scaled by `zoomScale` over a base height `clamp(geo.height - 96, 220, 340)`.
  - **Leader Trim**: Automatically hides unexposed leading film before `computedViewStartRow = max(0, min(box.r0) - 450)`. While dragging any box or edge, `local.frozenViewStartRow` freezes the trim origin so the strip coordinate frame does not jump underneath the pointer, releasing on drag end.
  - **Interactive `FrameOverlayView` (`.equatable()`)**:
    - Click to select (`roll.selectedBoxID`); `ScrollViewReader` centers newly selected box.
    - Drag center (`minimumDistance: 2`) to slide frame along ribbon rows (`0…meta.rows - len`).
    - Drag 10 pt left/right edge handles (`minimumDistance: 1`) to trim frame bounds (enforcing minimum frame width of 100 rows).
    - Top-left `#N` index badge highlighted in accent yellow when selected.
- **Footer Bar & Keyboard Shortcuts**:
  - Displays selected frame index and row span (`SELECTED: #N  rows r0…r1 (len px)`), inline progress bar when busy, and key hint chips: `← / →` (Prev/Next frame), `⌫` (Delete selected frame), `↩` (Proceed to Adjust).
- **Sidecar Persistence**: Every add/delete/auto-frame/drag-end triggers `roll.persistBoxes()`, which coalesces writes via `drainPendingBoxesPersist()` to `<raw>.json` section `.crops` (`{rows, cols, boxes}`) on `bgQueue` (skipped for planar folders).
- *Legacy delta note*: Legacy `FramesSpace.vue` used automatic fit-to-window height (`fitStrip`, 160–560 px) without a manual zoom control, click-on-strip box placement, `←/→` row nudging (`0.004 * pitch`), `↑/↓` prev/next, and `Enter` to add a box. Native `FramesView` replaces auto-height with explicit `50%–250%` zoom controls and maps `←/→` to Prev/Next and `↩` to Next: Adjust.

#### 5. `Adjust` (`AdjustView.swift` ← legacy `AdjustSpace.vue`)
- **Two-Pane Layout**: Flexible left stage (`topBar` + `stageArea` + `bottomHintBar`) and fixed `320 pt` right `inspectorSidebar`.
- **Stage Top Bar**:
  - `VIEW` segmented control: `Roll` (auto-fitted multi-column grid, `cols = clamp(ceil(sqrt(count * aspect)), 2, 8)`), `4` (2×2), `2` (2×1), `1` (single frame).
  - Page navigation (`◀`, `start…end / total`, `▶`) shown in paginated modes when `frameCount > perPageCount`.
  - Selection counter (`X of N selected`), `Select All` button.
  - **Instant `Hold: Original` control**: Press-and-hold (`DragGesture(minimumDistance: 0)`) toggles `roll.showOriginal` to immediately display pre-cached unadjusted `originalAdjustImages[index]` (switching label to `SHOWING ORIGINAL` in accent yellow) and reverts on release.
- **Frame Grid & Multi-Selection**:
  - Each `FrameTileView` (`.equatable()`, comparing `CGImage` by pointer identity `===`) renders the frame, `#N` badge (accent fill on primary selection), red `SKIP` badge + `0.32` opacity when skipped, and `3 pt` accent selection border.
  - **Selection interactions**:
    - `Click`: single selection + sets `primarySelectedFrameIndex`.
    - `⇧ Click`: contiguous range from `primarySelectedFrameIndex` to clicked index.
    - `⌘ Click`: toggle frame membership in `selectedFrameIndices`.
    - `⌘A`: select all frames.
    - `← / →`: step `primarySelectedFrameIndex` and auto-advance `pageStart` in paginated views.
- **Inspector Sidebar** (displays `primarySelectedFrameIndex` values; edits apply to all `selectedFrameIndices`):
  - **Colour & Density (TLX Sliders)** — each row has label, `−` stepper, signed numeric readout, `+` stepper, and snapped `Slider`:
    - `RED / CYAN`: `-500…+500`, step `25`
    - `GREEN / MAGENTA`: `-500…+500`, step `25`
    - `BLUE / YELLOW`: `-500…+500`, step `25`
    - `DENSITY` (`brightness`): `-500…+500`, step `25`
    - `CONTRAST`: `-500…+500`, step `25`
    - `SATURATION`: `-5…+5`, step `1`
  - **Sharpness & B&W Tone**:
    - `SHARPNESS`: `Off` (`0`), `Low` (`67`), `Med` (`133`), `High` (`200`).
    - `B&W TONE` *(added in native UI)*: `None` (`.none`), `Warm` (`.warm`), `Cold` (`.cold`), `Sepia` (`.sepia`).
  - **Orient & Frame Options**:
    - `↺ −90°`, `↻ +90°`, `Flip H`, `Flip V` (orientation changes invalidate `originalAdjustImages[i]` so `Hold: Original` stays oriented).
    - `Skip frame on export` checkbox *(added in native UI; mutates `skip` without re-rendering previews)*.
    - `Roll Colour Lock` checkbox *(added in native UI; persisted in `settings.colourLock`, calls `previewer.setColourLock` and refreshes all previews)*.
    - `Reset Selected Frame(s)` (danger) resets selected `FrameEdit`s to default.
  - **Sidebar Footer**: `← Frames` and `Export →`.
- **Lifecycle**: `.onAppear` calls `roll.ensurePreviewerReady()`, rebuilding `RollPreviewer` only if `currentPreviewSignature()` (ribbon, film, engine, ICE, rawBorders, blackPoint, boxes) changed. `.onDisappear` clears `isScrubbing`, `preferBigSinglePreview`, and `showOriginal`.

#### 6. `Export` (`ExportView.swift` ← legacy `ExportSpace.vue`)
- **Unified Single-Pass Export**: Unlike legacy (where `Adjust` ran `POST /api/export_frames` to temp and `Export` ran per-format `POST /api/save`), native `ExportView` configures order name, destination, formats, and export flags in one place and renders directly to the target order directory in a single pass.
- **Order Output Card**:
  - `ORDER NAME` (`BrutalTextField`): blank uses next sequential 6-digit folder (`000001`); custom names are validated and deduplicated via `OrderManager.resolveOrderDirectory`.
  - `DESTINATION`: displays `settings.resolvedExportDir.path`, `Change...` (`NSOpenPanel` with `canCreateDirectories = true`, persisted to `settings.exportDir`), and conditional `Reset` (shown when `settings.hasCustomExportDir` is true, reverting to `resolvedWorkDir`).
- **Export Formats Card**:
  - Multi-select checkboxes persisted to `settings.lastExportFormats` (defaults: `["jpeg", "contact"]`):
    - `JPEGs` — 8-bit sRGB JPEG (`frame_XX.jpg`)
    - `TIFFs` — 16-bit color-balanced TIFF
    - `Raw DNGs` — Camera-adapted 16-bit Linear DNG
    - `Contact sheet` — Roll `contact_sheet.jpg` overview
  - Additional export flags:
    - `Raw borders (±24px along roll)` (persisted to `settings.rawBorders`)
    - `Anchor black point` (`roll.blackPoint`)
- **Run Export Card**:
  - Displays `BrutalProgressBar` while `roll.isExporting` or red `lastError` on failure.
  - `Export N Frame(s)` (primary, `N` = non-skipped frames; disabled if no meta, no formats checked, `N == 0`, or exporting). Partial-clears `tempDir` (keeping `.npy` ribbons), cleans stale frames in `outDir`, runs `RollEngine.exportFrames`, pre-decodes `contact_sheet.jpg` on `bgQueue`, and refreshes workspace listings on completion.
  - `Reveal in Finder` button shown once `roll.exportedOrderDir != nil`.
- **Exported Order Summary Card** (shown when `exportedOrderDir != nil`):
  - Renders in-memory `contactSheetImage` (max height `360 pt`, ink border) and per-frame rows (`Frame 01`, …) with monospace file chips for every generated artifact (`jpeg`, `tiff`, `raw`, `nlp`, `raw_tiff`, `planar`).

#### 7. `Settings` (`SettingsView.swift` ← legacy `SettingsSpace.vue`)
- **Workspace & Output Directory Card**: Shows `settings.resolvedWorkDir.path` + `Change Folder...` (`NSOpenPanel`), triggering async listing refresh when changed.
- **EEPROM Archives Card**: Shows archive count and pre-decoded `EepromArchiveSummary` rows (folder name, `modelName · Serial N` in green or `Unparsed EEPROM` in muted), plus `Reveal EEPROM Folder`.
- **Calibration Cache Card**: Shows formatted total size across `calCacheDir` and `calibration-*.bin` files inside EEPROM archives, plus `Clear Cache` (danger, disabled at 0 bytes; deletes cache files without touching EEPROM section bins).
- **Firmware Load History Card**: Lists up to 50 most recent `FirmwareLoadRecord`s from `firmware-loads.json` (timestamp, `HEX`/`PAKFW` badge, source name, 12-char SHA-256 prefix).
- **Diagnostics & Live Debug Logs Card**:
  - Displays `Metal GPU` (`app.metalDeviceName`), `Resource Root`, `Log File`, and `Temp Scratch`.
  - `LOG LEVEL` segmented control (`DEBUG`, `INFO`, `WARN`, `ERROR`) persisted to `settings.logLevel` and synced to both `AppLogger` and `ScanLogger`.
  - Action buttons: `Refresh`, `Open Log`, `Reveal Log`, `Copy Log Path` (`NSPasteboard`), `Clear Log` (danger).
  - Live log viewer (`180 pt` height `LazyVStack`) displaying the latest 120 lines from `AppLogger.shared` ring buffer with selectable monospace text.

#### 8. Persistent Bottom `SpaceBar` (`SpaceBarView.swift` ← legacy `SpaceBar.vue`)
- Anchored permanently at the bottom of `ContentRootView` (`BrutalTheme.surface2` background with `2 pt` top ink rule); observes `SpaceBarState` directly.
- **Left**: Scanner status pill (`StatusDot` + `presence.label`, bordered white chip).
- **Center**: 7 `AppSpace` tab buttons (`Home` … `Settings`). Active tab uses `BrutalTheme.accent` fill + `2 pt` hard ink shadow; unavailable tabs (`frames`/`adjust`/`export` before prescan) are disabled with muted text and `BrutalTheme.tab` border; busy spaces display a pulsing accent `StatusDot`.
- **Right**: `Rescan USB` button invoking `app.scanner.refreshDevices(verbose: true)`.

---

## 3. Visual Design & UX Invariants

### 3.1 Forced Light Neo-Brutalist Theme & Dark Mode Host Immunity

The native UI preserves OpenPakon's high-contrast paper-and-ink Neo-Brutalist aesthetic (`Sources/PakonUI/Theme.swift`):

| Token | Hex | Role |
|---|---|---|
| `paper` | `#F4F1EA` | Window canvas background |
| `surface` | `#FFFFFF` | Card, control, and tab surfaces |
| `surface2` | `#F9F6F0` | Toolbars, space bar, log wells, list rows |
| `ink` | `#1A1918` | Primary text, `2 pt` borders, hard offset shadows (`2–3 pt`) |
| `muted` | `#57554F` | Secondary labels and captions (darkened from legacy `#666666` for legibility) |
| `accent` | `#FFB500` | Primary CTAs, active tabs/segments, checkmarks, selected frame outlines |
| `ok` | `#059669` | Warm scanner status, detected film / decodable EEPROM indicators |
| `warn` | `#EA580C` | Cold bootloader / foreign firmware alerts |
| `danger` | `#E32636` | Stop Scan, Delete Frame, Reset, Clear Cache/Log, `SKIP` badge |
| `tab` | `#9A968E` | Disabled borders and disconnected scanner dot |

**Geometry & Motion**: `borderWidth = 2`, `radius = 4`, crisp zero-blur hard shadows (`offset(x: 2..3, y: 2..3)`), press-shift feedback on buttons (`1.5 pt`), and implicit SwiftUI animations disabled across root/controls via `.transaction { $0.animation = nil }`.

**Dark Mode Host Immunity**:
Standard macOS SwiftUI controls (`Picker`, `Toggle`, default `Button`) inherit Dark Mode text/bezel colors under a `.darkAqua` host, causing white-on-white regressions against light custom backgrounds. The native port enforces immunity at three layers:
1. **App & View Appearance Lock**: `NSApp.appearance = NSAppearance(named: .aqua)` in both `PakonAppDelegate.applicationDidFinishLaunching` and `PakonApp`'s root `.onAppear`, paired with `.preferredColorScheme(.light)` on `ContentRootView` and `BrutalTextField`.
2. **Custom Brutalist Controls**: All interactive widgets (`BrutalCard`, `BrutalButton`/`BrutalButtonStyle`, `BrutalSegmentedControl`, `BrutalCheckbox`, `BrutalTextField`, `BrutalProgressBar`, `StatusDot`, `KeyHintChip`) paint explicit `BrutalTheme` colors rather than relying on system semantic colors.
3. **Automated Regression Gate**: `Tests/PakonAppTests/UIScreenshotTests.swift` renders all 8 UI states (Home, Scan Cold, Scan Warm+Live, Process, Frames with 36-frame strip, Adjust, Export, Settings) inside an explicit `window.appearance = NSAppearance(named: .darkAqua)` host and asserts minimum dark-ink (`darkInkRatio`, `topControlsInkRatio`) and accent (`accentRatio`) pixel ratios.

### 3.2 Responsive Preview Coalescing & Performance Invariants

- **Single-In-Flight Coalesced Preview Rendering (`RollManager`)**:
  - `previewGen` (`PreviewGenCounter`) increments on every new request; background workers check `counter.current() == gen` before rendering and before publishing to `adjustImages`.
  - Only one background render batch runs at a time (`previewRenderInFlight`). Additional edits arriving mid-render merge into `pendingPreviewRequest` (`.selected` unions dirty indices; `.all` subsumes `.selected`) and drain immediately upon completion—preventing unbounded queue buildup during fast slider scrubbing.
  - Multi-frame batches render in parallel via `DispatchQueue.concurrentPerform` wrapped in `ParallelContext.withOuterParallelism` to avoid nested thread oversubscription.
- **Scrub Resolution Adaptation (`AdjustView`)**:
  - In `1`-up view, `preferBigSinglePreview` renders `"big"` previews when idle, automatically dropping to `"small"` while `Slider.onEditingChanged` reports `isScrubbing == true`, then upgrading back to `"big"` on release.
- **Zero-Latency `Hold: Original`**:
  - After `refreshAllPreviews()` completes, `ensureOriginalPreviewsLoaded()` pre-populates `originalAdjustImages` in the background. Pressing `Hold: Original` is an O(1) dictionary lookup (`displayImage(for:)`). Only orientation changes invalidate `originalAdjustImages[i]`; color/density edits leave it intact.
- **Live Strip Coalescing (`ScannerManager`)**:
  - A `0.25 s` timer checks `tap.seq != lastLiveSeq` and atomic `liveRenderInFlight` before dispatching `tap.renderCGImage()` to `pakon.live.render`, skipping redundant renders if the scanner hasn't produced new rows or a render is still running.
- **View Diff Isolation**:
  - `SpaceBarState` isolates bottom-bar redraws from scanner log / roll edit churn.
  - `FrameOverlayView` and `FrameTileView` conform to `Equatable` (using `CGImage` pointer identity `===` on tiles) and are wrapped in `.equatable()`.
  - `FramesView` freezes `viewStartRow` during drag gestures so box coordinates remain stable relative to the cursor.
  - Sidecar crop writes coalesce via `persistBoxesInFlight` + `pendingBoxesPersist`.

### 3.3 Zero Disk I/O in SwiftUI `body`

All filesystem access, image decoding, and hardware probing are banned from SwiftUI `body` evaluation:
- `previewStripImage` (`FramesView`) and `contactSheetImage` (`ExportView`) are decoded to `CGImage` on `bgQueue` via `CGImageSourceCreateWithURL` rather than reading from disk in view bodies.
- `eepromSummaries` (`SettingsView`) are pre-decoded off the main thread on `workQueue` whenever `scanner.$eepromArchives` updates.
- `recentRaws`, `recentOrders`, and `calCacheBytes` are scanned on `workQueue` (`refreshWorkDirListingsAsync`) with generation-guarded diff-before-assign to prevent unnecessary publishes.
- `metalDeviceName` and startup filesystem checks execute asynchronously on `workQueue`.
- `openRaw` reads sidecar metadata and runs `FilmClassifier.inferFilmKindFromRaw` on `bgQueue`.
- `AppLogger` performs all file writes and 10 MB rotations on a dedicated serial `ioQueue`.

### 3.4 Features Intentionally Dropped from Legacy

The native macOS rewrite explicitly removes legacy web, cross-platform, and network-facing features to minimize attack surface, complexity, and maintenance burden:

| Legacy Feature | Legacy Location | Reason Dropped in Native Port |
|---|---|---|
| **Rybbit Telemetry & Crash Reporting** | `pakon-web/src/telemetry.rs`, `web/src/components/ConsentPop.vue`, `web/src/telemetry.ts`, `/api/telemetry/*` | Privacy-first local workstation: zero outbound analytics, no install IDs, no consent popups. |
| **Sparkle / WinSparkle / GitHub Auto-Updater** | `pakon-app/src/sparkle.rs`, `winsparkle.rs`, `pakon-web/src/update.rs`, `web/src/components/UpdateBar.vue` | No background GitHub API polling, no embedded updater frameworks or appcast feeds. |
| **Windows & Linux Support / Drivers** | `pakon_driver.exe`, `WebView2`, `WebKitGTK`, `rfd` Linux fallback (`BrowseModal.vue`) | Native macOS 14+ target only, using direct IOKit (`CPakonIOKit`), Metal, Accelerate, and AppKit. |
| **Base 4 & Base 8 Scan / Calibration Modes** | `ScanCard.vue` (`BASES = ['16', '8', '4']`), `POST /api/scan` | Scanning and calibration are locked to **Base 16 (2000 px max sensor resolution)** everywhere (legacy `settings.json` `lastBase` values normalize to `16` on load). Pre-existing Base 4/8 `.raw` files remain fully decodable via `Process`. |
| **Remote Browser / Web Server Serving** | `pakon-web` HTTP server, `BrowseModal.vue` (`/api/browse`, `/api/mkdir`), `app.lock`/`app.port` IPC, `mailto:` `/api/report` | Replaced by direct in-process macOS app lifecycle, native `NSOpenPanel`, Finder integration, and local `pakon.log` viewer. |
