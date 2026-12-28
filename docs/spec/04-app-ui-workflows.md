# 04 — Application Architecture & UI Workflow Specification

This document specifies the application shell, state management, 6-space operator workflow, visual design system, and UX/performance invariants of the native SwiftUI macOS port of OpenPakon (`Sources/PakonApp/`, `Sources/PakonCore/`, `Sources/PakonUI/`), audited directly against the legacy Rust + Vue.js stack (`rust/crates/pakon-app/`, `rust/crates/pakon-web/`, `web/src/`).

---

## 1. Legacy Architecture vs. Native Swift Architecture

### 1.1 Architectural Comparison

| Layer | Legacy OpenPakon (Rust + Vue) | Native macOS Port (Swift 5 / SwiftUI) |
|---|---|---|
| **Process & Window Shell** | `pakon-app` (`tao` event loop + `wry` WKWebView / WebView2 / WebKitGTK + `muda` macOS menu + `rfd` dialogs). Single-instance enforced via `app.lock` file lock and `app.port` HTTP `POST /api/app/focus`. | `Pakon` executable (`Sources/PakonApp/PakonApp.swift`): native SwiftUI `App` + `NSApplicationDelegate` (`PakonAppDelegate`), `Window("Pakon", id: "main")` (`minWidth: 1080`, `minHeight: 720`), native macOS menu commands (`⌘O`, `⇧⌘O`, `⌥⌘L`, `⌘,`, `⌘1`–`⌘6`, `⌘R`, `⌘Z`/`⇧⌘Z`, `⌘C`/`⌘V`/`⌥⌘V`, `View → Theme`), and window `.onDrop(of: [.fileURL])`. |
| **Transport / IPC Boundary** | `pakon-web` (`axum` + `tokio` + `tower-http`) bound to `127.0.0.1:0` serving `web/static/` and ~27 `/api/*` REST JSON + **Server-Sent Events (SSE)** routes. Native file pickers round-trip through `POST /api/pick` → `EventLoopProxy<UserEvent::Pick>` → `rfd`. | **Zero IPC / HTTP / JSON / SSE / WebView layer.** SwiftUI views directly observe `@MainActor` `ObservableObject` stores (`AppState`, `ScannerManager`, `RollManager`, `SpaceBarState`) in-process and invoke native `NSOpenPanel`, `NSWorkspace`, and `NSPasteboard`. |
| **Frontend Runtime** | `web/src/` — Vue 3 + TypeScript + Tailwind CSS v4 SPA. Polls `GET /api/status` every 2 s; reads streaming jobs via `postSSE()`; keeps all 7 spaces mounted with `v-show`; persists UI prefs in `localStorage`. | `Sources/PakonUI/` — Pure SwiftUI views switching on `app.space` (no DOM, no JS bridge, no polling loop). Hardware presence uses event-driven `USBHotplugMonitor` (IOKit) with a 15 s low-overhead fallback timer (3 s if hotplug unavailable). |
| **Image Delivery** | Preview strips, live scan strips, and adjusted frame previews encoded to JPEG on server and fetched via HTTP (`GET /api/preview`, `GET /api/scan/live-preview?s=`, `GET /api/adjust/{n}?...`, `GET /api/frames/{n}/thumb`). | Zero-serialization in-memory `CGImage` rendering via `Image(decorative: cg, scale: 1.0)` directly from `LiveStrip`, `RollPreviewer`, and background `CGImageSource` decoders. |
| **Hardware & Imaging Coupling** | `pakon-web` coordinates `pakon-scan` (behind global `DEVICE: Mutex<()>`) and `pakon-roll` / `pakon-oem` (Unicorn x86 emulator + blocking thread pool). | `PakonCore` coordinates `PakonScan` / `PakonUSB` (`CPakonIOKit` direct IOKit) on serial `pakon.usb.ops` queue and `PakonImage` (native Metal GPU + Accelerate/SIMD, no Unicorn emulator) on serial `rollJobQueue` (`pakon.roll.jobs`) and concurrent `previewQueue` (`pakon.roll.preview`). |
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
| `AppState` (`@MainActor`) | Root state container holding `space: AppSpace`, `settings: AppSettings`, `activeTheme: AppTheme`, `workDirExists`, `recentRaws`, `recentOrders`, `calCacheBytes`, `lastCompletedScanURL`, `eepromSummaries`, `metalDeviceName`, and child managers (`paths`, `settingsStore`, `scanner`, `roll`, `spaceBarState`). Runs depth-1 directory discovery (deduping `rollContainerDirs`), order inspection, EEPROM summary decoding, and startup diagnostics on background `pakon.app.work` (`.utility`) queue. |
| `SpaceBarState` (`@MainActor`) | Narrow projection synchronized via Combine `.removeDuplicates()` from `AppState`, `ScannerManager`, and `RollManager`. Exposes only low-frequency status properties (`space`, `scannerPresence`, `scannerBusy`, `rollHasMeta`, `rollHasOpenedURL`, `rollHasBoxes`, `rollBusy`, `rollExporting`) so slider drags, progress ticks, and log appends never invalidate `SpaceBarView`. |
| `ScannerManager` (`@MainActor`) | Owns `presence: ScannerPresence`, `operation: ScannerOperationKind`, `calibrationStatus`, `telemetry: ScanTelemetryState` (isolated `ObservableObject` holding `scanPhase`, `scanBytesWritten`, `scanRowsApprox`, `scanStripCount`, `liveDxLabel`), `logLines` (capped at 400 lines, drained via batched `PendingLogBuffer` at 100 ms intervals), `livePreview` (`LivePreviewState` holding `CGImage?` + `seq`, driven by `LivePreviewPump`), `statusText`, `lastScanURL`, and `eepromArchives`. Serializes all hardware I/O on `pakon.usb.ops`; renders live strips off-main on `pakon.live.render`; plays optional `NSSound` cues on Feed Film / Scan Complete. |
| `RollManager` (`@MainActor`) | Owns open roll URL/mode (`isPlanarRoll`, `rollContainerFolder`), decode & color parameters (`film`, `inferredFilm`, `format`, `engine`, `useICE`, `rawBorders`, `colourLock`, `blackPoint`, `dxFilmOverride`, `dxIsoOverride`, `rollEdgeInset`), `meta: RollMeta?`, `previewStripImage`, `boxes: [FrameBox]`, `frameEdits: [FrameEdit]`, separate Frames/Adjust undo & redo stacks, `copiedGrade`, selection state, `adjustImages` / `originalAdjustImages` caches, `showOriginal`, `icePreviewEnabled`, `showClippingOverlay`, and export state. Runs prescan/export jobs on serial `rollJobQueue` (`pakon.roll.jobs`), preview/loupe/visual renders on concurrent `previewQueue` (`pakon.roll.preview`), and `.crops`/`.edits` sidecar I/O on `sidecarQueue`. |
| `AppPaths` & `SettingsStore` | Resolves macOS standard locations: settings & firmware history in `~/Library/Application Support/Pakon/{settings.json, firmware-loads.json}`, EEPROM archives in `.../Pakon/eeprom/`, cal cache in `.../Pakon/calcache/`, logs in `~/Library/Logs/Pakon/pakon.log`, default work folder `~/pakon`, scratch cache `$TMPDIR/pakon`, and bundled resources (`profiles/`, `firmware/`) via `PAKON_ROOT` → `Bundle.main.resourceURL` → parent traversal. |
| `OrderManager` | Validates custom order names (≤ 64 chars, alphanumerics + space/`-`/`_`/`.`, no leading/trailing `.`, rejects reserved DOS names `CON`/`PRN`/`AUX`/`NUL`/`COM1-9`/`LPT1-9`), allocates 6-digit sequential folders (`000001`, `000002`, …) when blank, reuses existing order folders directly on overwrite (`overwriteExisting: true`, with optional `-2`/`-3` suffix mode), inspects existing exported formats, and cleans stale `frame_*` / `contact_sheet.jpg` artifacts scoped to the selected export formats. |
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
- **Menu bar (`PakonCommands`)**: `Settings...` (`⌘,`), `Open Roll or Folder...` (`⌘O`), `Open Planar Folder...` (`⇧⌘O`), `Close Roll` (`⇧⌘W`), `Reveal Debug Log in Finder` (`⌥⌘L`), **`View` menu** (`Home` `⌘1`, `Scan` `⌘2`, `Frames` `⌘3`, `Adjust` `⌘4`, `Export` `⌘5`, `Settings` `⌘6`, **`Theme`** submenu across all 6 `AppTheme` cases, `Refresh Work Folder` `⌘R` on Home), `Undo` / `Redo` (`⌘Z` / `⇧⌘Z`), **`Roll` menu** (`Auto Grade` `⇧⌘A`, `Ring-Around…` `⇧⌘R`, `Lab Director` `⌘L`, `Auto-Orient Selected` `⌥⌘O`, `Copy Grade` `⇧⌘C`, `Paste Grade` `⇧⌘V`, `Paste Color Only` `⌥⇧⌘V`, `Reset Selected Frame(s)` `⇧⌘⌫`), and **`Help` menu** (`Keyboard Shortcuts…` `⌘/`, also toggled via `?`).
- **Window drag-and-drop** (`ContentRootView`): Dropping a `.raw` file, roll subfolder, or planar RAW directory invokes `app.openRollOrFolder(url)` (prompting via `NSOpenPanel` when a folder contains multiple `.raw` files), switches `app.space = .frames`, and starts `roll.runPrescan()` immediately.

---

### 2.2 Space Specifications

#### 1. `Home` (`HomeView.swift` ← legacy `HomeSpace.vue`)
- **Work Folder Bar**: Displays `settings.resolvedWorkDir.path` with `Change Folder…`, `Reveal`, and `Refresh` (`⌘R`). Shows a warning banner (`WORK FOLDER UNAVAILABLE`) when `!app.workDirExists`.
- **Resume Active Roll Banner** *(conditional, shown when `roll.meta != nil || roll.isBusy` or roll error)*:
  - Highlights the currently open roll display name, film badge, DX stock pill (if known), `Planar` pill (if planar), frame count (`N frames`), progress bar when busy, and quick-jump buttons (`Frames`, `Adjust`, `Export`).
- **Primary Actions Card ("Open Roll")**:
  - `Open Roll…` (primary) → shared `OpenRollPanel.openRollOrFolder(app:)` accepting either a `.raw` file or a roll/planar folder (matching `⌘O` and drag-and-drop).
  - `Open planar RAWs` → directory `NSOpenPanel` → `openPlanarAndProcess`.
- **Scanner Status Card ("Scanner Ready")**:
  - `StatusDot` (green when warm, orange when cold, gray when disconnected; pulsing when hardware op active), `presence.label`, monospace `statusText`, and `Go to Scan` / `Settings` shortcut buttons.
- **Recent Scans & Planar Rolls Card** *(new in native; legacy had no recents list)*:
  - Discovers top-level `.raw` files plus **depth-1 nested roll subfolders and planar RAW folders** in `resolvedWorkDir` (with planar precedence, noise skipping, and `rollContainerDirs` deduplication so a roll's nested export folder does not also appear separately as an orphan order). Shows up to 12 items by default with a `Show all (N)` toggle, enriched with film/planar badges, frame count, attached export format pills, exported frame count, contact sheet thumbnail, `Open`, and `Reveal` (selecting the roll container folder).
- **Recent Export Orders Card** *(new in native)*:
  - Displays up to 12 most recently modified standalone export order directories in `resolvedExportDir` (filtered via `AppState.isExportOrderDirectory` / `inspectExportOrder` requiring `contact_sheet.jpg` or an export format subfolder such as `jpeg/`, excluding nested `rollContainerDirs`), showing cached `contact_sheet.jpg` thumbnails, format chips, frame counts, and a `Reveal` button (`NSWorkspace.shared.activateFileViewerSelecting`).
- **Lifecycle**: Refreshes workspace directory listings asynchronously on `.onAppear`.

#### 2. `Scan` (`ScanView.swift` ← legacy `ScanSpace.vue`, `ScanCard.vue`, `FirmwareCard.vue`)
- **Conditional Firmware Card**:
  - Shown automatically when `scanner.presence` is `.cold` (*"Scanner Bootloader Detected — Firmware Required"*) or `.warm(..., foreignFirmware: true)` (*"Foreign Firmware Detected — Reload Recommended"*).
  - Actions: `Load Bundled Firmware` (`PknLdr.hex` + `Pakon7.hex`) and `Load Custom .pakfw...` (`NSOpenPanel`). Records load timestamp, kind, source, and SHA-256 into `firmware-loads.json`.
- **Scan Settings & Controls Card**:
  - **Film Type** (`BrutalSegmentedControl`): `C-41` (`.c41`), `B&W` (`.bw` / `.bwc41`), `Slide` (`.slide`).
  - **Resolution Lock Badge**: Static monospace badge `MAX RES · BASE 16 (2000px)`. Base 16 is unconditionally enforced in UI, `AppSettings.effectiveBase`, `SettingsStore.loadSettings()`, and `ScannerManager.startScan`/`calibrate`.
  - **Option Checkboxes & Batch Controls**:
    - `Scratch Removal` (changes label to `Scratch Removal (only for C-41 B&W)` when `B&W` is selected, toggling `.bw` ↔ `.bwc41`)
    - `Strip Mode (cut film)`
    - `Force Calibration` (`recalibrate`)
    - `Skip Lamp Warmup` (`ignoreLamp`)
    - `Stay in Scan (Batch Mode)` (`settings.batchScanStayInScan`), `ROLL # / NAME` (`scanRollName`, blank for sequential 6-digit roll folders `000001`, `000002`, … or custom folder name with `-2`/`-3` collision suffixing and auto-reset after completion), and `AUDIO CUES ON/OFF` toggle (`settings.audioCuesEnabled`).
  - **Hardware Action Bar**:
    - `Start Scan` (primary, requires `warm && !busy` and valid roll name): persists `lastFilm`/`lastBase=16`/`lastIce`, atomically allocates `<workDir>/<rollFolder>/`, writes `<workDir>/<rollFolder>/scan-<film>-base16-<yyyyMMdd-HHmmss>.raw`, and on completion resets custom `scanRollName` and routes via `app.completeScan` (opening in `.frames` or staying in `.scan` with a batch-complete banner).
    - `Stop Scan` (danger, enabled whenever `busy`): sets `stopFlag.value = true` to finish the active scan/calibration/eject cleanly through scanner teardown.
    - `Eject Film` (requires `warm && !busy`): runs transport eject (up to 60 s limit).
    - `Calibrate` (requires `warm && !busy`): runs forced light calibration at Base 16 with selected film/IR/ignoreLamp and caches results into the EEPROM archive directory.
    - `Read EEPROM` (requires `warm && !busy`): reads all EEPROM sections over USB and archives to `eeprom/<tag>-<serial>-<stamp>/`. (Also runs automatically once on first warm connection if no decodable archive exists.)
    - Inline `statusText` readout.
- **Live Telemetry Bar (`ScanTelemetryBar`)**:
  - Observes isolated `ScanTelemetryState` (`scanner.telemetry`) so high-frequency scan counter updates never redraw unrelated `ScanView` controls. Displays active `ScanPhase` pill (`Idle`, `Lamp Warmup`, `Calibrating`, `Feed Film`, `Scanning`, `Strip Ready`, `Ejecting`), `WRITTEN` MB, `ROWS`, `STRIP` counter (in strip mode or when > 0), `liveDxLabel` pill when DX code is detected mid-scan, and `calibrationStatus` badge (`Cal cached`, `Refresh due`, `Will calibrate`, `No EEPROM`).
- **Live Strip Preview Card**:
  - Isolated `LiveStripPreviewCard` observing `LivePreviewState` directly so live preview publishes only redraw the preview card. Horizontal `ScrollView` (`280 pt` image height inside `260–300 pt` frame, black backing) showing rolling `CGImage` stream-pushed from `LiveStrip` via `LivePreviewPump` (event-driven, single-in-flight coalesced, paced up to 60 Hz / `16 ms`) and rendered off-MainActor. Uses `ScrollViewReader` to auto-scroll to `"live-tail"` whenever `livePreview.seq` advances.
- **Hardware Log Disclosure Card**:
  - Collapsible `BrutalDisclosureCard` (collapsed by default with latest log line badge) housing the scrollable `LazyVStack` (`160 pt` height, capped at 400 lines, drained in 100 ms batches via `PendingLogBuffer` and mirrored to `AppLogger` category `"hw"`) and `Clear Log`.

#### 3. `Frames` (`FramesView.swift` ← legacy `FramesSpace.vue` + consolidated `Process` setup)
- **Direct Prescan Entry & Roll-Consistent Auto-Framing**:
  - Replaces the legacy standalone `Process` space. Opening a `.raw` or planar folder enters `.frames` immediately and runs `RollEngine.prescan` (or `PlanarFolder.assemblePlanarRoll`), reading `.film` or `flat["film"]` (falling back to `FilmClassifier.inferFilmKindFromRaw`), restoring saved `.crops` and `.edits` sidecars, and showing `BrutalProgressBar` while `roll.isBusy`. Auto-framing detects roll-consistent frame widths with 1-row edge refinement (saved `.crops` are preserved on reopen; clicking `Auto-Frame` re-runs the updated detector).
- **Top & Secondary Toolbars**:
  - **Primary Toolbar**: Frame count (`FRAME CROPS (N)`), ribbon readout (`rows × cols ribbon px · FILM · format`), **Zoom Controls** (`−` / `50%…250%` / `+`), `Undo` / `Redo` (`undoFrames` / `redoFrames`), `Auto-Frame`, `+ Add`, `Delete`, and `Next: Adjust →` (persists sorted boxes, builds `RollPreviewer`, transitions to `.adjust`).
  - **Film & Format Live Controls** *(relocated here from legacy `Process`)*:
    - `FILM` (`C-41`, `B&W`, `Slide` → `roll.changeFilmKind`, updates `SettingsStore` and sidecar `.film`, re-runs prescan/reframes cleanly; legacy `.bwc41` sidecars display under `B&W`).
    - `FORMAT` (`Full`, `Half`, `Panorama` → `roll.reframeForFormat`, updates sidecar `.format` and re-frames boxes).
    - `EDGE INSET` (`−` / `N px` / `+`, `0…40 px`, `⌥` for 5 px step → `roll.applyRollEdgeInset`).
    - `Show Leader` toggle (`local.showLeader`).
- **Horizontal Strip Workspace**:
  - Displays `previewStripImage` scaled by `zoomScale` over a base height `clamp(geo.height - 96, 220, 340)`.
  - **Leader Trim**: Automatically hides unexposed leading film before `computedStartRow = max(0, min(box.r0) - 450)` (unless `Show Leader` is checked). While dragging any box or edge, `local.frozenStartRow` freezes the trim origin so the strip coordinate frame does not jump underneath the pointer, releasing on drag end.
  - **Interactive `FrameOverlayView` (`.equatable()`)**:
    - Click to select (`roll.selectedBoxID`); `ScrollViewReader` centers newly selected box; click empty strip to add a box (`addBox(atRow:)`).
    - Drag center (`minimumDistance: 2`) to slide frame along ribbon rows (`0…meta.rows - len`), or hold `⌥` for **Ripple Drag** (`rippleMoveBox`) to shift all subsequent boxes together (shows `⌥ RIPPLE` badge).
    - Horizontal-only crop grabbers: drag 10 pt left/right edge handles (`minimumDistance: 1`) to trim `r0`/`r1` (min 100 rows). Vertical edge grabbers were removed; vertical cropping is controlled uniformly across the roll via `EDGE INSET`.
    - Boxes remain sorted by `r0` via `sortBoxesPreservingEdits` so per-frame `frameEdits` follow their boxes across insertions and reorders.
    - Top-left `#N` index badge highlighted in accent color when selected.
- **Footer Bar & Keyboard Shortcuts**:
  - Displays selected frame index, row span, and column span (`SELECTED: #N  rows r0…r1 (len px)  cols c0…c1 (w px)`), plus key hint chips: `← / →` (Prev/Next), `⇧← / ⇧→` (`10px`), `, / .` (Nudge; add `⌥` for 1 px), `⌥-Drag` (Ripple), `N` (Add), `L` (Show Leader), `⌫` (Delete), `↩` (Adjust), `?` (Shortcuts). Keyboard zoom also supports `=`/`+`, `-`, and `0` (with or without `⌘`).
- **Sidecar Persistence**: Every add/delete/auto-frame/ripple/drag-end triggers `roll.persistBoxes()`, which sorts boxes and coalesces writes via `drainPendingBoxesPersist()` to `<raw>.json` section `.crops` (`{rows, cols, boxes}`) on `sidecarQueue` (skipped for planar folders).

#### 4. `Adjust` (`AdjustView.swift` ← legacy `AdjustSpace.vue`)
- **Two-Pane Layout**: Flexible left stage (`topBar` + `stageArea` + `bottomHintBar`) and fixed `320 pt` right `inspectorSidebar`.
- **Stage Top Bar**:
  - `VIEW` segmented control: `1-Up` (single frame) and `Roll` (aspect-aware `AdjustView.gridLayout` maximizing tile area for the roll's `medianAspectRatio` — giving panoramic `2.7:1` rolls fewer columns and larger tiles than `3:2` or `4×4`).
  - Frame navigation (`◀`, `index / total`, `▶`) in `1-Up` mode.
  - Selection counter (`X of N sel`), `All` (`⌘A`), `Undo` / `Redo` (`undoAdjust` / `redoAdjust`), `Copy` / `Paste` (`copyGradeFromSelection`, `pasteGradeToSelection`).
  - Toggle tools: `Original (\)` (`roll.showOriginal`, toggled by `\`), `Before Lab (⇧\)` (when Lab Director comparison exists), Quick Look `Space` toggle between `1`-Up and `Roll`, and in `1`-up mode: `Clip (J)` (`roll.showClippingOverlay`), `Loupe 100% (Z)` (displays the already-rendered full native resolution preview instantly when Original is off), `WB Dropper (I)` (neutral eyedropper), and `Region WB (B)`. Digital ICE scratch removal (`roll.effectivePreviewICE`) is applied automatically in previews whenever available and cached at post-NRA stage. Both **Frames** and **Adjust** frame backdrops use a dark neutral gray (`#2E2E2E` / `#212121`).
  - **Context-Aware `bottomHintBar`**: Shows non-wrapping `KeyHintChip`s tailored to `1`-Up (`←→ Nav`, `Space Roll`, `Esc Cancel/Roll`, `\ Orig`, `Tab Zone`, `⇧⌘A Auto`, `⇧⌘R Ring`, `⌘L Lab`, `J Clip`, `Z 100%`, `I WB`, `B Region WB`, `X Skip`, `? Keys`) vs Roll view (`←→↑↓ Nav`, `⇧←→ Range`, `Space 1-Up`, `\ Orig`, `Tab Zone`, `⇧⌘A Auto`, `⇧⌘R Ring`, `⌘L Lab`, `X Skip`, `? Keys`).
  - **Auto Grade & Settings Lab Profile**: Header **Auto** button (`⇧⌘A`), **Ring-Around** (`⇧⌘R`), **Lab Director** (`⌘L`), and **Auto-Orient** (`⌥⌘O`) driven from `AppShortcuts`. Uses `AutoGrade.understandScene` (achromatic bright cloud/snow detection, backlit silhouette, low-key shadow, flat hazy, standard), sky-protected 3-zone neutral cast estimation, roll-pooled highlight crossover correction, and clean warm biases to solve global RGB, density, lights, darks, whites, blacks, highlight/shadow RGB, contrast, and saturation.
  - **Unified Keyboard Handling**: `AdjustView` uses an `NSEvent` local key monitor (bypassing SwiftUI focus-loss issues while respecting `NSTextView`, modals, and sheets) with `AppShortcuts` as single source of truth; `PakonCommands` owns `⌘` menu shortcuts including Undo/Redo (`⌘Z` / `⇧⌘Z`) and Reset (`⇧⌘⌫`).
- **Frame Grid & Multi-Selection**:
  - Each `FrameTileView` (`.equatable()`, comparing `CGImage` by pointer identity `===`) renders the frame, `#N` badge (accent fill on primary selection), red `SKIP` badge + `0.32` opacity when skipped, and `3 pt` accent selection border.
  - **Selection interactions**: `Click` (single), `⇧ Click` / `⇧`+arrows in grid views (range via `selectFrameRange(anchor:active:)`), `⌘ Click` (toggle), `⌘A` (all), `← / → / ↑ / ↓` (navigate grid), `↩` / double-click (open `1`-Up).
- **Inspector Sidebar** (displays `primarySelectedFrameIndex` values; edits apply to all `selectedFrameIndices`, coalescing continuous slider drags into single undo snapshots via `beginContinuousEdit` / `commitContinuousEdit`):
  - **Histogram Card**: Live 64-bin RGB + Luma `BrutalHistogramView` with `LO %` / `HI %` clipping readouts.
  - **Adjustments (Bipolar TLX Sliders)** — `BrutalBipolarSlider` rows with `.uniform` vs `.mixed` multi-selection readout (`selectionFieldState`), `−` / `+` nudge buttons (`nudgeSelectedFrames`), and double-click reset (`resetSelectedField`), visually split into two sections:
    - **Color Balance Sub-Panel (`COLOR BALANCE (Tab)`)**: Framed `surface2` box containing the `Global | Highlights | Shadows` zone switcher (`ColorBalanceZone`, cycled via `Tab` / `⇧Tab`, `5×5` active-offset dot, Reset button via `resetSelectedColorZone`, active zone pill when non-Global) and the 3 RGB sliders (`CYAN – RED` `a/q`, `MAGENTA – GREEN` `s/w`, `YELLOW – BLUE` `d/e`, with keyboard shortcuts routed to the active zone).
    - **Tone & Detail (`TONE & DETAIL`)**: `DENSITY` (`f/r`), `LIGHTS`, `DARKS`, `WHITES`, `BLACKS`, `CONTRAST` (`g/t`), `LOCAL CONTRAST` (`0…100`), `SATURATION` (`h/y`), `SHARPNESS` (`0…200`, default `67`). On the left-hand lab grading pad, upper row (`Q W E R T Y`) increases (`+`, slider right) and lower row (`A S D F G H`) decreases (`−`, slider left), with `⇧` for coarse steps (`±50` / `±2`) and `⌥` for fine steps (`±5` / `±1`).
    - `B&W TONE` *(when `roll.film.isGrey`)*: `None`, `Warm`, `Cold`, `Sepia`.
  - **Orientation & Frame Options**:
    - `↺ −90°` (`[`), `↻ +90°` (`]`), `Flip H` (`m`), `Flip V` (`v`), `Skip frame on export (X)`, `Reset Selected Frame(s)`.
  - **ROLL SETTINGS Card** *(distinct card with accent header & `ENTIRE ROLL` badge — Colour Engine & Black Point live here)*:
    - **Colour Engine**: `PSI 3`, `PSI 3 Premium`, `PSI 2.4`.
    - `Roll Colour Lock` (`roll.colourLock`, persisted in sidecar `.edits` + `settings.colourLock`).
    - `Anchor black point` (`roll.blackPoint`, persisted in sidecar `.edits`).
  - **Sidebar Footer**: `← Frames` and `Export →`.
- **Lifecycle**: `.onAppear` calls `roll.ensurePreviewerReady()`, rebuilding `RollPreviewer` only if `currentPreviewSignature()` (ribbon, film, engine, ICE, rawBorders, blackPoint, boxes) changed. `.onDisappear` clears `isScrubbing`, keeps `preferBigSinglePreview = true`, exits Loupe/Eyedropper modes, and clears `showOriginal`.

#### 5. `Export` (`ExportView.swift` ← legacy `ExportSpace.vue`)
- **2-Column Above-the-Fold Layout**: Top row places `Order Output` (44% width) side-by-side with `Export Formats` so the **Contact Sheet** card sits directly visible above the fold.
  - **Order Output Card**:
  - `ORDER NAME` (`BrutalTextField`): defaults to sanitized roll slug (or roll subfolder name when nested in the work folder) or next sequential 6-digit folder (`000001`); resolved uniformly to `<Export Directory>/<Order Name>` via `OrderManager.resolveOrderDirectory(..., overwriteExisting: true)`.
  - `DESTINATION`: dry-run preview of `<Export Directory>/<Order Name>` with `Reveal`, `Folder...`, and `Reset` (shared with `Settings → Export Directory` via `AppState.setExportDir(_:)`). Displays an inline warning when selected formats will overwrite existing exports in that folder, or an informational notice when new formats will be added alongside existing ones.
  - `DX FILM STOCK` & `ISO` overrides (`roll.dxFilmOverride`, `roll.dxIsoOverride`, persisted in sidecar `.edits`).
  - `Open Folder` (`NSWorkspace.shared.activateFileViewerSelecting`) and `Export N Frames` (`⌘↩`, primary, `N` = non-skipped frames; runs `RollEngine.exportFrames` with sequential EXIF/XMP/filesystem capture timestamps preserving frame order, pre-decodes `contact_sheet.jpg`, refreshes workspace listings).
- **Export Formats Card**:
  - Multi-select checkboxes persisted to `settings.lastExportFormats` (defaults: `["jpeg", "contact"]`):
    - `JPEG (8-bit sRGB)` + `Quality` (`85`, `92`, `95`, `98`)
    - `TIFF (16-bit sRGB)`
    - `Raw DNG (16-bit linear)` + conditional `Raw borders (±24px)`
    - **`Scratch Removal`** (`roll.useICE` — changes label to **`Scratch Removal (only for C-41 B&W)`** when `B&W` is selected; disabled only when scan has no IR channel)
    - `Contact Sheet` (`contact_sheet.jpg`)
    - Collapsible `Advanced Formats` disclosure (`NLP ProPhoto 16-bit TIFF`, `Raw Linear 16-bit TIFF`, `Pakon Planar RAW`).
- **Contact Sheet & Exported Frames Cards**:
  - Renders `contactSheetImage` inside a dark neutral gray (`#212121`) well (or placeholder preview) with `Reveal JPEG` shortcut, followed by per-frame rows (`Frame 01`, …) with monospace file chips for generated artifacts (`jpeg`, `tiff`, `raw`, `nlp`, `raw_tiff`, `planar`).

#### 6. `Settings` (`SettingsView.swift` ← legacy `SettingsSpace.vue`)
- **Appearance & Theme Card**: 3×2 swatch grid for all 6 `AppTheme` palettes (`Kodak`, `Fuji`, `Noritsu`, `Windows XP`, `Ilford`, `CineStill`), persisted in `settings.theme` and mirrored in `View → Theme`.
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

### 3.1 Multi-Theme Neo-Brutalist Design System & Host Appearance Immunity

The native UI preserves OpenPakon's high-contrast Neo-Brutalist aesthetic (`Sources/PakonUI/Theme.swift`) across **6 selectable `AppTheme` palettes** (3 light, 3 dark), persisted in `AppSettings.theme` and switchable in `Settings` or `View → Theme`:

| `AppTheme` | Label | Subtitle | Mode |
|---|---|---|---|
| `.kodak` *(default)* | Kodak | Warm proof paper | Light |
| `.fuji` | Fuji | Frontier lab green | Light |
| `.noritsu` | Noritsu | QSS dark console | Dark |
| `.windowsXP` | Windows XP | Luna PSI classic | Light |
| `.ilford` | Ilford | HP5+ silver darkroom | Dark |
| `.cinestill` | CineStill | 800T halation night | Dark |

Default **Kodak** palette tokens:

| Token | Hex | Role |
|---|---|---|
| `paper` | `#F4F1EA` | Window canvas background |
| `surface` | `#FFFFFF` | Card, control, and tab surfaces |
| `surface2` | `#F9F6F0` | Toolbars, space bar, log wells, list rows |
| `ink` | `#1A1918` | Primary text, `2 pt` borders, hard offset shadows (`2–3 pt`) |
| `muted` | `#57554F` | Secondary labels and captions (darkened from legacy `#666666` for legibility) |
| `accent` | `#FFB500` | Primary CTAs, active tabs/segments, checkmarks, selected frame outlines |
| `accentInk` | `#1A1918` | Foreground text/icons painted on `accent` fills |
| `ok` | `#059669` | Warm scanner status, detected film / decodable EEPROM indicators |
| `warn` | `#EA580C` | Cold bootloader / foreign firmware alerts |
| `danger` | `#E32636` | Stop Scan, Delete Frame, Reset, Clear Cache/Log, `SKIP` badge |
| `dangerInk` | `#FFFFFF` | Foreground text/icons painted on `danger` fills |
| `tab` | `#9A968E` | Disabled borders and disconnected scanner dot |

**Geometry & Motion**: `borderWidth = 2`, `radius = 4`, crisp zero-blur hard shadows (`offset(x: 2..3, y: 2..3)`), press-shift feedback on buttons (`1.5 pt`), and implicit SwiftUI animations disabled across root/controls via `.transaction { $0.animation = nil }`.

**Host Appearance Immunity**:
Standard macOS SwiftUI controls (`Picker`, `Toggle`, default `Button`) inherit system Dark/Light text and bezel colors, causing unreadable regressions against custom themed backgrounds. The native port enforces immunity at three layers:
1. **App & View Appearance Sync**: `NSApp.appearance` syncs to `app.activeTheme.isDark ? .darkAqua : .aqua` in `PakonApp` (defaulting to `.aqua` at launch in `PakonAppDelegate.applicationDidFinishLaunching`), paired with `.preferredColorScheme` on `ContentRootView` and `BrutalTextField`.
2. **Custom Brutalist Controls**: All interactive widgets (`BrutalCard`, `BrutalButton`/`BrutalButtonStyle`, `BrutalSegmentedControl`, `BrutalCheckbox`, `BrutalTextField`, `BrutalProgressBar`, `StatusDot`, `KeyHintChip`) paint explicit `BrutalTheme` palette tokens (`ink`, `accentInk`, `dangerInk`, `border`, `shadow`) rather than system semantic colors.
3. **Automated Regression Gate**: `Tests/PakonUITests/UIScreenshotTests.swift` renders all 8 UI states across the 6 spaces inside an explicit `.darkAqua` host (`renderAllScreensWithMockScanner`) and renders both `Settings` and `Adjust` across all 6 `AppTheme` palettes (`renderAllSixThemes`), asserting palette-relative `meanLuminance` and `luminanceStdDev` contrast bounds for every light and dark theme (PNGs are written only when `PAKON_UI_SNAPSHOT_DIR` or `PAKON_THEME_SNAPSHOT_DIR` is set).

### 3.2 Responsive Preview Coalescing & Performance Invariants

- **Split Queues & Single-In-Flight Coalesced Preview Rendering (`RollManager`)**:
  - Prescan/export run on serial `rollJobQueue` (`pakon.roll.jobs`), while interactive frame previews, histogram/clipping visuals, loupe renders, and WB eyedropper sampling run off-MainActor on concurrent `previewQueue` (`pakon.roll.preview`).
  - `previewGen` (`PreviewGenCounter`) increments on every new request; background workers check `counter.current() == gen` before rendering and before publishing to `adjustImages`.
  - Visible tiles are prioritized, and multi-frame batches render in parallel via `DispatchQueue.concurrentPerform` wrapped in `ParallelContext.withOuterParallelism` to avoid nested thread oversubscription.
- **Full Native Resolution Previews with Metal Post-NRA Fast Path (`RollPreviewer` + `Colour`)**:
  - `loadBigPart` reads full native scanner crop resolution directly (`rib.readCropU16`, no downscaling) instead of capping at an intermediate preview size.
  - For OEM / PSI 3 / B&W rolls (non-PSI 2.4, non-slide, ICE preview off), `postNraCache` caches the post-NRA base buffer per crop, and `Colour.renderFromPostNraBase` delegates unsharp/contrast/offset/LUT finishing to `MetalEngine.shared.finishRpdUnsharpLut` for images ≥ 500,000 pixels.
- **Zero-Latency `Original` Toggle (`Space` / `\`)**:
  - After `refreshAllPreviews()` completes, `ensureOriginalPreviewsLoaded()` pre-populates `originalAdjustImages` in the background. Toggling `Original` (`Space` or `\`) is an O(1) dictionary lookup (`displayImage(for:)`). Only orientation changes invalidate `originalAdjustImages[i]`; color/density edits leave it intact.
- **Event-Driven Live Strip Coalescing (`LivePreviewPump` + `LivePreviewState` + `ScanTelemetryState`)**:
  - `LiveStrip` invokes its `onUpdate` callback strictly outside its lock when a new column completes (`_seq` advances and `filled >= 4`), pushing updates to `LivePreviewPump` on `pakon.live.render`.
  - `LivePreviewPump` enforces single-in-flight backpressure (acknowledged via `@MainActor` `defer`) and a trailing-edge dirty-latch paced at a `16 ms` (60 Hz) minimum frame interval—coalescing bursts without polling timers.
  - Isolated `LivePreviewState` (`@MainActor ObservableObject`) publishes updates exclusively to `LiveStripPreviewCard`, `ScanTelemetryState` isolates scan phase/byte/row/strip/DX updates to `ScanTelemetryBar`, and `PendingLogBuffer` batches hardware log publishes at 100 ms intervals.
- **View Diff Isolation**:
  - `SpaceBarState` isolates bottom-bar redraws from scanner log / roll edit churn.
  - `FrameOverlayView` and `FrameTileView` conform to `Equatable` (using `CGImage` pointer identity `===` on tiles) and are wrapped in `.equatable()`.
  - `FramesView` freezes `viewStartRow` during drag gestures so box coordinates remain stable relative to the cursor.
  - Sidecar crop writes coalesce via `persistBoxesInFlight` + `pendingBoxesPersist`.

### 3.3 Zero Disk I/O in SwiftUI `body`

All filesystem access, image decoding, and hardware probing are banned from SwiftUI `body` evaluation:
- `previewStripImage` (`FramesView`) and `contactSheetImage` (`ExportView`) are decoded to `CGImage` off the main thread on `rollJobQueue` via `CGImageSourceCreateWithURL` rather than reading from disk in view bodies.
- `eepromSummaries` (`SettingsView`) are pre-decoded off the main thread on `workQueue` whenever `scanner.$eepromArchives` updates.
- `recentRaws`, `recentOrders`, and `calCacheBytes` are scanned on `workQueue` (`refreshWorkDirListingsAsync`) with generation-guarded diff-before-assign to prevent unnecessary publishes.
- `metalDeviceName` and startup filesystem checks execute asynchronously on `workQueue`.
- `openRaw` reads sidecar `.film` / `flat["film"]` / `.format` / `.edits` metadata and runs `FilmClassifier.inferFilmKindFromRaw` on `rollJobQueue`.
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
