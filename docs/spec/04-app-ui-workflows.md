# 04 — Application Architecture & UI Workflow Specification

This document specifies the application shell, state management, 6-space operator workflow, visual design system, and UX/performance invariants of the native SwiftUI macOS port of OpenPakon (`Sources/PakonApp/`, `Sources/PakonCore/`, `Sources/PakonUI/`), audited directly against the legacy Rust + Vue.js stack (`rust/crates/pakon-app/`, `rust/crates/pakon-web/`, `web/src/`).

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
| **Graceful Shutdown** | `WindowEvent::CloseRequested` / `Cmd-Q` drops WebView, sends oneshot stop signal to `axum`, aborts active scan/eject, waits up to **120 s** for scanner teardown (`device_lock()`), clears temp dir, exits. | `PakonAppDelegate.applicationShouldTerminate` stops USB monitoring; if `scanner.beginTeardownWait()` returns an active semaphore, sets `stopFlag`, returns `.terminateLater`, waits up to **120 s** on `pakon.quit.teardown`, clears `$TMPDIR/pakon`, then calls `NSApp.reply(toApplicationShouldTerminate: true)`. |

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
        N2["PakonUI<br/>(6 Spaces + SpaceBar + BrutalTheme)"]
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
| `AppState` (`@MainActor`) | Root state container holding `space: AppSpace`, `settings: AppSettings`, `recentRaws`, `recentOrders`, `calCacheBytes`, `lastCompletedScanURL`, `eepromSummaries`, `metalDeviceName`, and child managers (`paths`, `settingsStore`, `scanner`, `roll`, `spaceBarState`). Runs directory listing, order inspection, EEPROM summary decoding, and startup diagnostics on background `pakon.app.work` (`.utility`) queue. |
| `SpaceBarState` (`@MainActor`) | Narrow projection synchronized via Combine `.removeDuplicates()` from `AppState`, `ScannerManager`, and `RollManager`. Exposes only low-frequency status properties (`space`, `scannerPresence`, `scannerBusy`, `rollHasMeta`, `rollHasOpenedURL`, `rollHasBoxes`, `rollBusy`, `rollExporting`) so slider drags, progress ticks, and log appends never invalidate `SpaceBarView`. |
| `ScannerManager` (`@MainActor`) | Owns `presence: ScannerPresence`, `operation: ScannerOperationKind`, `scanPhase: ScanPhase`, telemetry counters (`scanBytesWritten`, `scanRowsApprox`, `scanStripCount`, `liveDxLabel`, `calibrationStatus`), `logs` / `logLines` (capped at 400 lines), `livePreview` (`LivePreviewState` holding `CGImage?` + `seq`, driven by `LivePreviewPump`), `statusText`, `lastScanURL`, and `eepromArchives`. Serializes all hardware I/O on `pakon.usb.ops`; renders live strips off-main on `pakon.live.render`; plays optional `NSSound` cues on Feed Film / Scan Complete. |
| `RollManager` (`@MainActor`) | Owns open roll URL/mode (`isPlanarRoll`), decode & color parameters (`film`, `inferredFilm`, `format`, `engine`, `useICE`, `rawBorders`, `colourLock`, `blackPoint`, `dxFilmOverride`, `dxIsoOverride`, `rollEdgeInset`), `meta: RollMeta?`, `previewStripImage`, `boxes: [FrameBox]`, `frameEdits: [FrameEdit]`, separate Frames/Adjust undo & redo stacks, `copiedGrade`, selection state, `adjustImages` / `originalAdjustImages` caches, `showOriginal`, `icePreviewEnabled`, `showClippingOverlay`, and export state. Runs heavy imaging and `.crops`/`.edits` sidecar I/O on `pakon.roll.worker` / `pakon.roll.sidecar`. |
| `AppPaths` & `SettingsStore` | Resolves macOS standard locations: settings & firmware history in `~/Library/Application Support/Pakon/{settings.json, firmware-loads.json}`, EEPROM archives in `.../Pakon/eeprom/`, cal cache in `.../Pakon/calcache/`, logs in `~/Library/Logs/Pakon/pakon.log`, default work folder `~/pakon`, scratch cache `$TMPDIR/pakon`, and bundled resources (`profiles/`, `firmware/`) via `PAKON_ROOT` → `Bundle.main.resourceURL` → parent traversal. |
| `OrderManager` | Validates custom order names (≤ 64 chars, alphanumerics + space/`-`/`_`/`.`, no leading/trailing `.`, rejects reserved DOS names `CON`/`PRN`/`AUX`/`NUL`/`COM1-9`/`LPT1-9`), allocates 6-digit sequential folders (`000001`, `000002`, …) when blank, resolves name collisions (`name-2`, `name-3`, …), and cleans stale `frame_*` / `contact_sheet.jpg` artifacts before re-export. |
| `AppLogger` | Thread-safe logger (`com.pakon.scanner`) with levels `debug`/`info`/`warn`/`error` (overrideable by `PAKON_DEBUG=1`), 500-line in-memory ring buffer, Apple Unified Logging (`os.Logger`), optional stderr echo, and async serial `ioQueue` file writer with 10 MB log rotation (`pakon.log.1`) and fsync on `.error`. |

**Targeted Direct Observation**: Rather than forwarding every child change through `AppState`, `AppState` only publishes top-level shell state while individual spaces (`HomeView`, `ScanView`, `FramesView`, `AdjustView`, `ExportView`, `SpaceBarView`) observe `ScannerManager`, `RollManager`, or `SpaceBarState` directly.

---

## 2. The 6 Spaces & Application State Machine

### 2.1 Space Topology & Navigation State Machine

The workspace is streamlined into 6 linear-yet-random-access spaces (`AppSpace.allCases`), removing the legacy standalone `Process` interstitial so opening or finishing a roll flows directly into `Frames`:

```mermaid
stateDiagram-v2
    [*] --> Home
    Home --> Scan : "Go to Scan"
    Home --> Frames : "Open .raw / Open planar / Recent item / Drop file / ⌘O / ⇧⌘O"
    Home --> Adjust : "Resume Active Roll → Adjust"
    Home --> Export : "Resume Active Roll → Export"
    Home --> Settings : "Settings"

    Scan --> Frames : "Scan complete (auto openRawAndProcess)"
    Scan --> Scan : "Batch mode (batchScanStayInScan)"
    Frames --> Adjust : "Next: Adjust → / Return (preparePreviewer ready)"
    Adjust --> Frames : "← Frames"
    Adjust --> Export : "Export →"

    note right of Frames
        Adjust and Export tabs are gated on roll.meta != nil && !roll.boxes.isEmpty.
        Home, Scan, Frames, and Settings are always available.
    end note
```

**Space Availability & Busy Indicator Rules (`SpaceBarState` / `AppState`)**:

| Space | Tab Available When | Busy Dot Active When |
|---|---|---|
| `Home` | Always | Never |
| `Scan` | Always | `scanner.hasActiveHardwareOperation` (firmware, scanning, ejecting, calibrating, readingEeprom) |
| `Frames` | Always | `roll.isBusy` |
| `Adjust` | `roll.meta != nil && !roll.boxes.isEmpty` | `roll.isBusy` |
| `Export` | `roll.meta != nil && !roll.boxes.isEmpty` | `roll.isExporting` |
| `Settings` | Always | Never |

Global entry points active from any space:
- **Menu bar**: `Open .raw...` (`⌘O`), `Open Planar Folder...` (`⇧⌘O`), `Reveal Debug Log in Finder` (`⌥⌘L`).
- **Window drag-and-drop** (`ContentRootView`): Dropping a `.raw` file calls `app.openRawAndProcess(url)`; dropping a directory containing planar RAWs calls `app.openPlanarAndProcess(url)`. Both switch `app.space = .frames` and start `roll.runPrescan()` immediately.

---

### 2.2 Space Specifications

#### 1. `Home` (`HomeView.swift` ← legacy `HomeSpace.vue`)
- **Resume Active Roll Banner** *(conditional, shown when `roll.meta != nil`)*:
  - Highlights the currently open roll filename, film badge, DX stock pill (if known), `Planar` pill (if planar), frame count (`N frames`), and quick-jump buttons (`Frames`, `Adjust`, `Export`).
- **Primary Actions Card ("Open Roll")**:
  - `Open .raw` (primary) → native `NSOpenPanel` filtered to `.raw`, rooted at `settings.resolvedWorkDir` → `openRawAndProcess`.
  - `Open planar RAWs` → directory `NSOpenPanel` → `openPlanarAndProcess`.
- **Scanner Status Card ("Scanner Ready")**:
  - `StatusDot` (green when warm, orange when cold, gray when disconnected; pulsing when hardware op active), `presence.label`, monospace `statusText`, current `resolvedWorkDir` path, and `Go to Scan` / `Settings` shortcut buttons.
- **Recent Scans & Planar Rolls Card** *(new in native; legacy had no recents list)*:
  - Displays up to 12 most recently modified `.raw` files and planar RAW folders in `resolvedWorkDir`, enriched with sidecar badges (`C-41`/`B&W`/`Slide`/`Planar`), DX stock subtitle, and frame count, with a primary `Open` button.
- **Recent Export Orders Card** *(new in native)*:
  - Displays up to 12 most recently modified genuine export order directories in `resolvedExportDir` (filtered via `AppState.isExportOrderDirectory` / `inspectExportOrder` requiring `contact_sheet.jpg` or an export format subfolder such as `jpeg/`), showing cached `contact_sheet.jpg` thumbnails, format chips, frame counts, and a `Reveal` button (`NSWorkspace.shared.activateFileViewerSelecting`).
- **Lifecycle**: Refreshes workspace directory listings asynchronously on `.onAppear`.

#### 2. `Scan` (`ScanView.swift` ← legacy `ScanSpace.vue`, `ScanCard.vue`, `FirmwareCard.vue`)
- **Conditional Firmware Card**:
  - Shown automatically when `scanner.presence` is `.cold` (*"Scanner Bootloader Detected — Firmware Required"*) or `.warm(..., foreignFirmware: true)` (*"Foreign Firmware Detected — Reload Recommended"*).
  - Actions: `Load Bundled Firmware` (`PknLdr.hex` + `Pakon7.hex`) and `Load Custom .pakfw...` (`NSOpenPanel`). Records load timestamp, kind, source, and SHA-256 into `firmware-loads.json`.
- **Scan Settings & Controls Card**:
  - **Film Type** (`BrutalSegmentedControl`): `C-41 Color` (`.c41`), `B&W` (`.bw` / `.bwc41`), `Slide (E-6)` (`.slide`). When `B&W` is selected, an inline `Chromogenic B&W (C-41 / XP2 — enables IR dust removal)` checkbox toggles between `.bw` and `.bwc41`.
  - **Resolution Lock Badge**: Static monospace badge `MAX RES · BASE 16 (2000px)`. Base 16 is unconditionally enforced in UI, `AppSettings.effectiveBase`, `SettingsStore.loadSettings()`, and `ScannerManager.startScan`/`calibrate`.
  - **Option Checkboxes & Batch Controls**:
    - `Infrared Dust Channel (IR)` (auto-disabled for silver B&W)
    - `Strip Mode (cut film)`
    - `Force Calibration` (`recalibrate`)
    - `Skip Lamp Warmup` (`ignoreLamp`)
    - `Stay in Scan (Batch Mode)` (`settings.batchScanStayInScan`), `ROLL PREFIX` (`scanRollPrefix`), and `AUDIO CUES ON/OFF` toggle (`settings.audioCuesEnabled`).
  - **Hardware Action Bar**:
    - `Start Scan` (primary, requires `warm && !busy`): persists `lastFilm`/`lastBase=16`/`lastIce`, writes `<workDir>/[prefix-]scan-<film>-base16-<yyyyMMdd-HHmmss>.raw`, and on completion routes via `app.completeScan` (opening in `.frames` or staying in `.scan` with a batch-complete banner).
    - `Stop Scan` (danger, enabled whenever `busy`): sets `stopFlag.value = true` to finish the active scan/calibration/eject cleanly through scanner teardown.
    - `Eject Film` (requires `warm && !busy`): runs transport eject (up to 60 s limit).
    - `Calibrate` (requires `warm && !busy`): runs forced light calibration at Base 16 with selected film/IR/ignoreLamp and caches results into the EEPROM archive directory.
    - `Read EEPROM` (requires `warm && !busy`): reads all EEPROM sections over USB and archives to `eeprom/<tag>-<serial>-<stamp>/`. (Also runs automatically once on first warm connection if no decodable archive exists.)
    - Inline `statusText` readout.
- **Live Telemetry Bar**:
  - Displays active `ScanPhase` pill (`Idle`, `Lamp Warmup`, `Calibrating`, `Feed Film`, `Scanning`, `Strip Ready`, `Ejecting`), `WRITTEN` MB, `ROWS`, `STRIP` counter (in strip mode or when > 0), `liveDxLabel` pill when DX code is detected mid-scan, and `calibrationStatus` badge (`Cal cached`, `Refresh due`, `Will calibrate`, `No EEPROM`).
- **Live Strip Preview Card**:
  - Isolated `LiveStripPreviewCard` observing `LivePreviewState` directly so live preview publishes only redraw the preview card. Horizontal `ScrollView` (`280 pt` image height inside `260–300 pt` frame, black backing) showing rolling `CGImage` stream-pushed from `LiveStrip` via `LivePreviewPump` (event-driven, single-in-flight coalesced, paced up to 60 Hz / `16 ms`) and rendered off-MainActor. Uses `ScrollViewReader` to auto-scroll to `"live-tail"` whenever `livePreview.seq` advances.
- **Hardware Log Disclosure Card**:
  - Collapsible `BrutalDisclosureCard` (collapsed by default with latest log line badge) housing the scrollable `LazyVStack` (`160 pt` height, capped at 400 lines, mirrored to `AppLogger` category `"hw"`) and `Clear Log`.

#### 3. `Frames` (`FramesView.swift` ← legacy `FramesSpace.vue` + consolidated `Process` setup)
- **Direct Prescan Entry**:
  - Replaces the legacy standalone `Process` space. Opening a `.raw` or planar folder enters `.frames` immediately and runs `RollEngine.prescan` (or `PlanarFolder.assemblePlanarRoll`), reading `.film` or `flat["film"]` (falling back to `FilmClassifier.inferFilmKindFromRaw`), restoring saved `.crops` and `.edits` sidecars, and showing `BrutalProgressBar` while `roll.isBusy`.
- **Top & Secondary Toolbars**:
  - **Primary Toolbar**: Frame count (`FRAME CROPS (N)`), ribbon readout (`rows × cols ribbon px · FILM · format`), **Zoom Controls** (`−` / `50%…250%` / `+`), `Undo` / `Redo` (`undoFrames` / `redoFrames`), `Auto-Frame`, `+ Add`, `Delete`, and `Next: Adjust →` (persists sorted boxes, builds `RollPreviewer`, transitions to `.adjust`).
  - **Film & Format Live Controls** *(relocated here from legacy `Process`)*:
    - `FILM` (`C-41`, `B&W`, `B&W C-41`, `Slide` → `roll.changeFilmKind`, updates `SettingsStore` and sidecar `.film`, re-runs prescan/reframes cleanly).
    - `FORMAT` (`Full`, `Half`, `Panorama` → `roll.reframeForFormat`, updates sidecar `.format` and re-frames boxes).
    - `EDGE INSET` (`−` / `N px` / `+`, `0…40 px`, `⌥` for 5 px step → `roll.applyRollEdgeInset`).
    - `Show Leader` toggle (`local.showLeader`).
- **Horizontal Strip Workspace**:
  - Displays `previewStripImage` scaled by `zoomScale` over a base height `clamp(geo.height - 96, 220, 340)`.
  - **Leader Trim**: Automatically hides unexposed leading film before `computedStartRow = max(0, min(box.r0) - 450)` (unless `Show Leader` is checked). While dragging any box or edge, `local.frozenStartRow` freezes the trim origin so the strip coordinate frame does not jump underneath the pointer, releasing on drag end.
  - **Interactive `FrameOverlayView` (`.equatable()`)**:
    - Click to select (`roll.selectedBoxID`); `ScrollViewReader` centers newly selected box; click empty strip to add a box (`addBox(atRow:)`).
    - Drag center (`minimumDistance: 2`) to slide frame along ribbon rows (`0…meta.rows - len`), or hold `⌥` for **Ripple Drag** (`rippleMoveBox`) to shift all subsequent boxes together.
    - Drag 10 pt left/right/top/bottom edge handles (`minimumDistance: 1`) to trim horizontal (`r0`/`r1`, min 100 rows) and vertical (`c0`/`c1`) crop bounds.
    - Boxes remain sorted by `r0` via `sortBoxesPreservingEdits` so per-frame `frameEdits` follow their boxes across insertions and reorders.
    - Top-left `#N` index badge highlighted in accent yellow when selected.
- **Footer Bar & Keyboard Shortcuts**:
  - Displays selected frame index and row span (`SELECTED: #N  rows r0…r1 (len px)`), inline progress bar when busy, and key hint chips: `← / →` (Prev/Next frame), `⌥← / ⌥→` (Nudge frame), `⌫` (Delete selected frame), `↩` (Proceed to Adjust), `⌘Z / ⇧⌘Z` (Undo/Redo).
- **Sidecar Persistence**: Every add/delete/auto-frame/ripple/drag-end triggers `roll.persistBoxes()`, which sorts boxes and coalesces writes via `drainPendingBoxesPersist()` to `<raw>.json` section `.crops` (`{rows, cols, boxes}`) on `bgQueue` (skipped for planar folders).

#### 4. `Adjust` (`AdjustView.swift` ← legacy `AdjustSpace.vue`)
- **Two-Pane Layout**: Flexible left stage (`topBar` + `stageArea` + `bottomHintBar`) and fixed `320 pt` right `inspectorSidebar`.
- **Stage Top Bar**:
  - `VIEW` segmented control: `Roll` (aspect-aware `AdjustView.gridLayout` maximizing tile area for the roll's `medianAspectRatio` — giving panoramic `2.7:1` rolls fewer columns and larger tiles than `3:2` or `4×4`), `4` (2×2), `2` (2×1), `1` (single frame).
  - Page navigation (`◀`, `start…end / total`, `▶`) in paginated modes.
  - Selection counter (`X of N sel`), `All` (`⌘A`), `Undo` / `Redo` (`undoAdjust` / `redoAdjust`), `Copy Grade` / `Paste` (`copyGradeFromSelection`, `pasteGradeToSelection`).
  - Toggle tools: `Original (Space)` (`roll.showOriginal` using pre-cached `originalAdjustImages`), `Clip (J)` (`roll.showClippingOverlay`), and in `1`-up mode: `Loupe 100% (Z)`, `WB Dropper` (neutral eyedropper), and **`Preview ICE`** (`roll.icePreviewEnabled` — live Digital ICE dust-removal preview in 1-up `Adjust`).
- **Frame Grid & Multi-Selection**:
  - Each `FrameTileView` (`.equatable()`, comparing `CGImage` by pointer identity `===`) renders the frame, `#N` badge (accent fill on primary selection), red `SKIP` badge + `0.32` opacity when skipped, and `3 pt` accent selection border.
  - **Selection interactions**: `Click` (single), `⇧ Click` (range), `⌘ Click` (toggle), `⌘A` (all), `← / → / ↑ / ↓` (navigate grid).
- **Inspector Sidebar** (displays `primarySelectedFrameIndex` values; edits apply to all `selectedFrameIndices`, coalescing continuous slider drags into single undo snapshots via `beginContinuousEdit` / `commitContinuousEdit`):
  - **Histogram Card**: Live 64-bin RGB + Luma `BrutalHistogramView` with `LO %` / `HI %` clipping readouts.
  - **Adjustments (Bipolar TLX Sliders)** — `BrutalBipolarSlider` rows with `.uniform` vs `.mixed` multi-selection readout (`selectionFieldState`), `−` / `+` nudge buttons (`nudgeSelectedFrames`), and double-click reset (`resetSelectedField`):
    - `CYAN – RED` (`q/a`), `MAGENTA – GREEN` (`w/s`), `YELLOW – BLUE` (`e/d`), `DENSITY` (`r/f`), `CONTRAST` (`t/g`), `SATURATION` (`y/h`), `SHARPNESS` (`0…200`, default `67`).
    - `B&W TONE` *(when `roll.film.isGrey`)*: `None`, `Warm`, `Cold`, `Sepia`.
  - **Orientation & Frame Options**:
    - `↺ −90°` (`[`), `↻ +90°` (`]`), `Flip H` (`m`), `Flip V` (`v`), `Skip frame on export (X)`, `Reset Selected Frame(s)`.
  - **ROLL SETTINGS Card** *(distinct card with accent header & `ENTIRE ROLL` badge — Colour Engine & Black Point live here)*:
    - **Colour Engine**: `PSI 3`, `PSI 3 Premium`, `PSI 2.4`.
    - `Roll Colour Lock` (`roll.colourLock`, persisted in sidecar `.edits` + `settings.colourLock`).
    - `Anchor black point` (`roll.blackPoint`, persisted in sidecar `.edits`).
  - **Sidebar Footer**: `← Frames` and `Export →`.
- **Lifecycle**: `.onAppear` calls `roll.ensurePreviewerReady()`, rebuilding `RollPreviewer` only if `currentPreviewSignature()` (ribbon, film, engine, ICE, rawBorders, blackPoint, boxes) changed. `.onDisappear` clears `isScrubbing`, `preferBigSinglePreview`, and `showOriginal`.

#### 5. `Export` (`ExportView.swift` ← legacy `ExportSpace.vue`)
- **2-Column Above-the-Fold Layout**: Top row places `Order Output` (44% width) side-by-side with `Export Formats` so the **Contact Sheet** card sits directly visible above the fold.
- **Order Output Card**:
  - `ORDER NAME` (`BrutalTextField`): defaults to sanitized roll slug or next sequential 6-digit folder (`000001`); validated and deduplicated via `OrderManager.resolveOrderDirectory`.
  - `DESTINATION`: displays resolved output path, `Change...` (`NSOpenPanel`), and `Reset`.
  - `DX FILM STOCK` & `ISO` overrides (`roll.dxFilmOverride`, `roll.dxIsoOverride`, persisted in sidecar `.edits`).
  - `Open Folder` (`NSWorkspace.shared.activateFileViewerSelecting`) and `Export N Frame(s)` (primary, `N` = non-skipped frames; runs `RollEngine.exportFrames`, pre-decodes `contact_sheet.jpg`, refreshes workspace listings).
- **Export Formats Card**:
  - Multi-select checkboxes persisted to `settings.lastExportFormats` (defaults: `["jpeg", "contact"]`):
    - `JPEG (8-bit sRGB)` + `Quality` (`85`, `92`, `95`, `98`)
    - `TIFF (16-bit sRGB)`
    - `Raw DNG (16-bit linear)` + conditional `Raw borders (±24px)`
    - **`Digital ICE (IR dust removal)`** (`roll.useICE` — Digital ICE export toggle lives here; disabled with reason when B&W or scan has no IR channel)
    - `Contact Sheet` (`contact_sheet.jpg`)
    - Collapsible `Advanced Formats` disclosure (`NLP ProPhoto 16-bit TIFF`, `Raw Linear 16-bit TIFF`, `Pakon Planar RAW`).
- **Contact Sheet & Exported Frames Cards**:
  - Renders `contactSheetImage` (or placeholder preview) with `Reveal JPEG` shortcut, followed by per-frame rows (`Frame 01`, …) with monospace file chips for generated artifacts (`jpeg`, `tiff`, `raw`, `nlp`, `raw_tiff`, `planar`).

#### 6. `Settings` (`SettingsView.swift` ← legacy `SettingsSpace.vue`)
- **Workspace & Output Directory Card**: Shows `WORK DIRECTORY` (`Change Folder...`) and `EXPORT DIRECTORY` (`Choose…` / `Reset Default`), triggering async listing refresh when changed.
- **Workflow & Audio Cues Card**: `Audio cues (chime on Feed Film & Scan Complete)` (`settings.audioCuesEnabled`) and `Batch scan: stay in Scan after roll finishes` (`settings.batchScanStayInScan`).
- **EEPROM Archives Card**: Shows archive count and pre-decoded `EepromArchiveSummary` rows (folder name, `modelName · Serial N` in green or `Unparsed EEPROM` in muted), plus `Reveal EEPROM Folder`.
- **Calibration Cache Card**: Shows formatted total size across `calCacheDir` and `calibration-*.bin` files inside EEPROM archives, plus `Clear Cache` (danger, disabled at 0 bytes; deletes cache files without touching EEPROM section bins).
- **Firmware Load History Card**: Lists up to 50 most recent `FirmwareLoadRecord`s from `firmware-loads.json` (timestamp, `HEX`/`PAKFW` badge, source name, 12-char SHA-256 prefix).
- **Diagnostics & Live Debug Logs Card**:
  - Displays `Metal GPU` (`app.metalDeviceName`), `Resource Root`, `Log File`, and `Temp Scratch`.
  - `LOG LEVEL` segmented control (`DEBUG`, `INFO`, `WARN`, `ERROR`) persisted to `settings.logLevel` and synced to both `AppLogger` and `ScanLogger`.
  - Action buttons: `Refresh`, `Open Log`, `Reveal in Finder`, `Copy Log Path` (`NSPasteboard`), `Clear Log` (danger).
  - Live log viewer (`180 pt` height `LazyVStack`) displaying the latest 120 lines from `AppLogger.shared` ring buffer with selectable monospace text.

#### 7. Persistent Bottom `SpaceBar` (`SpaceBarView.swift` ← legacy `SpaceBar.vue`)
- Anchored permanently at the bottom of `ContentRootView` (`BrutalTheme.surface2` background with `2 pt` top ink rule); observes `SpaceBarState` directly.
- **Left**: Scanner status pill (`StatusDot` + `presence.label`, bordered chip) opening a `ScannerPopoverContent` diagnostic/Rescan USB popover on click.
- **Center**: 6 `AppSpace` tab buttons (`Home`, `Scan`, `Frames`, `Adjust`, `Export`, `Settings`). Active tab uses `BrutalTheme.accent` fill + `2 pt` hard ink shadow; unavailable tabs (`Adjust`/`Export` before prescan or with 0 boxes) are disabled with muted text and `BrutalTheme.tab` border; busy spaces display a pulsing accent `StatusDot`.
- **Right**: Conditional `ActiveRollPill` shown when `rollHasOpenedURL` is true, offering quick navigation back to the open roll.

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
3. **Automated Regression Gate**: `Tests/PakonAppTests/UIScreenshotTests.swift` renders all 8 UI states across the 6 spaces (Home, Scan Cold, Scan Live, Frames with 36-frame strip, Adjust Roll, Adjust Panoramic, Export, Settings) inside an explicit `window.appearance = NSAppearance(named: .darkAqua)` host and asserts minimum dark-ink (`darkInkRatio`, `topControlsInkRatio`) and accent (`accentRatio`) pixel ratios.

### 3.2 Responsive Preview Coalescing & Performance Invariants

- **Single-In-Flight Coalesced Preview Rendering (`RollManager`)**:
  - `previewGen` (`PreviewGenCounter`) increments on every new request; background workers check `counter.current() == gen` before rendering and before publishing to `adjustImages`.
  - Only one background render batch runs at a time (`previewRenderInFlight`). Additional edits arriving mid-render merge into `pendingPreviewRequest` (`.selected` unions dirty indices; `.all` subsumes `.selected`) and drain immediately upon completion—preventing unbounded queue buildup during fast slider scrubbing.
  - Multi-frame batches render in parallel via `DispatchQueue.concurrentPerform` wrapped in `ParallelContext.withOuterParallelism` to avoid nested thread oversubscription.
- **Scrub Resolution Adaptation (`AdjustView`)**:
  - In `1`-up view, `preferBigSinglePreview` renders `"big"` previews when idle, automatically dropping to `"small"` while `Slider.onEditingChanged` reports `isScrubbing == true`, then upgrading back to `"big"` on release.
- **Zero-Latency `Hold: Original`**:
  - After `refreshAllPreviews()` completes, `ensureOriginalPreviewsLoaded()` pre-populates `originalAdjustImages` in the background. Pressing `Hold: Original` is an O(1) dictionary lookup (`displayImage(for:)`). Only orientation changes invalidate `originalAdjustImages[i]`; color/density edits leave it intact.
- **Event-Driven Live Strip Coalescing (`LivePreviewPump` + `LivePreviewState`)**:
  - `LiveStrip` invokes its `onUpdate` callback strictly outside its lock when a new column completes (`_seq` advances and `filled >= 4`), pushing updates to `LivePreviewPump` on `pakon.live.render`.
  - `LivePreviewPump` enforces single-in-flight backpressure (acknowledged via `@MainActor` `defer`) and a trailing-edge dirty-latch paced at a `16 ms` (60 Hz) minimum frame interval—coalescing bursts without polling timers.
  - Isolated `LivePreviewState` (`@MainActor ObservableObject`) publishes updates exclusively to `LiveStripPreviewCard`, preventing full `ScanView` / `HomeView` / popover redraws.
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
- `openRaw` reads sidecar `.film` / `flat["film"]` / `.format` / `.edits` metadata and runs `FilmClassifier.inferFilmKindFromRaw` on `bgQueue`.
- `AppLogger` performs all file writes and 10 MB rotations on a dedicated serial `ioQueue`.

### 3.4 Features Intentionally Dropped from Legacy

The native macOS rewrite explicitly removes legacy web, cross-platform, and network-facing features to minimize attack surface, complexity, and maintenance burden:

| Legacy Feature | Legacy Location | Reason Dropped in Native Port |
|---|---|---|
| **Rybbit Telemetry & Crash Reporting** | `pakon-web/src/telemetry.rs`, `web/src/components/ConsentPop.vue`, `web/src/telemetry.ts`, `/api/telemetry/*` | Privacy-first local workstation: zero outbound analytics, no install IDs, no consent popups. |
| **Sparkle / WinSparkle / GitHub Auto-Updater** | `pakon-app/src/sparkle.rs`, `winsparkle.rs`, `pakon-web/src/update.rs`, `web/src/components/UpdateBar.vue` | No background GitHub API polling, no embedded updater frameworks or appcast feeds. |
| **Windows & Linux Support / Drivers** | `pakon_driver.exe`, `WebView2`, `WebKitGTK`, `rfd` Linux fallback (`BrowseModal.vue`) | Native macOS 14+ target only, using direct IOKit (`CPakonIOKit`), Metal, Accelerate, and AppKit. |
| **Base 4 & Base 8 Scan / Calibration Modes** | `ScanCard.vue` (`BASES = ['16', '8', '4']`), `POST /api/scan` | Scanning and calibration are locked to **Base 16 (2000 px max sensor resolution)** everywhere (legacy `settings.json` `lastBase` values normalize to `16` on load). Pre-existing Base 4/8 `.raw` files remain fully decodable when opened in `Frames`. |
| **Remote Browser / Web Server Serving** | `pakon-web` HTTP server, `BrowseModal.vue` (`/api/browse`, `/api/mkdir`), `app.lock`/`app.port` IPC, `mailto:` `/api/report` | Replaced by direct in-process macOS app lifecycle, native `NSOpenPanel`, Finder integration, and local `pakon.log` viewer. |
