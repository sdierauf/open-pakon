# OpenPakon for macOS — User Guide

OpenPakon is a native macOS 14+ workstation for **Kodak Pakon F-135** and **F-135+** film scanners. It talks directly to your scanner over USB via IOKit, processes 16-bit scans on Apple Silicon using Metal and Accelerate, and guides you through a fast 6-space workflow: **Home → Scan → Frames → Adjust → Export → Settings**.

---

## 1. Getting Started

### Requirements
- **macOS 14 (Sonoma)** or later (Apple Silicon recommended for Metal GPU acceleration).
- **Xcode** or Apple Command Line Tools (`swift` 6.0+) when building from source.
- A **Kodak Pakon F-135** or **F-135+** USB film scanner (F-235 and F-335 are not supported).

### Build & Launch
From the repository root:

```bash
make            # Build optimized dist/macos/Pakon.app (fast incremental -O)
make release    # Build full WMO release dist/macos/Pakon.app
make run        # Build and open Pakon.app
make install    # Build and copy to /Applications/Pakon.app
make test       # Run the Swift test suite
```

You can also override the version string with `make VERSION=0.2.0` or the build config with `make CONFIG=release` / `CONFIG=debug`.

### Work Folder & Roll Organization
By default, OpenPakon stores scans and looks for rolls in `~/pakon` (changeable anytime from **Home** or **Settings**).

Both layouts are supported automatically:
- **Flat scans:** `~/pakon/scan-c41-base16-20261220-120000.raw` (with its `.raw.json` sidecar beside it).
- **Per-roll subfolders (depth-1):** `~/pakon/opticolor-saastal/2026-12-15-16-45-scan.raw`, optionally keeping that roll's contact sheet and exported format folders (`jpeg/`, `raw/`, `tiff/`, etc.) inside the same roll folder.

### Connecting Your Scanner & Firmware
1. Plug your F-135 or F-135+ into USB and power it on.
2. On a **cold boot** (`0F05:F235`), open **Scan** and click **Load Bundled Firmware** (`PknLdr.hex` + `Pakon7.hex`). You can also load a custom `.pakfw` bundle if needed.
3. Wait for the scanner to re-enumerate warm (`0F05:F135`). The status dot turns green in **Home**, **Scan**, and the bottom **SpaceBar**.
4. **EEPROM backup:** The first time OpenPakon sees a warm scanner without an existing decodable backup, it automatically reads and archives your factory EEPROM to `~/Library/Application Support/Pakon/eeprom/`. Keep a safe copy of that folder somewhere backed up.

---

## 2. Home

![OpenPakon Home view showing the Work Folder bar, Resume Active Roll banner, Recent Scans, and Recent Export Orders](images/home.jpg)

**Home** (`⌘1`) is your roll browser and launchpad:

- **Work Folder bar:** Shows the active work directory with **Change Folder…**, **Reveal** (in Finder), and **Refresh** (`⌘R`). If the folder is unavailable (for example, an unmounted external drive), a warning banner lets you pick another folder or refresh once mounted.
- **Automatic nested roll discovery:** OpenPakon scans both top-level `.raw` files and **depth-1 subfolders** (nested `.raw` roll folders and planar RAW folders). Each row displays its film badge, frame count, DX stock subtitle, size, and relative date—plus attached export format pills, exported frame counts, and contact sheet thumbnails when exports already live in that roll's folder. Click **Show all (N)** when you have more than 12 rolls, **Open** to load a roll into **Frames**, or **Reveal** to select its container folder in Finder.
- **Open Roll card:** Click **Open Roll…** to pick either a `.raw` file or a roll subfolder (matching `⌘O`), or **Open planar RAWs** for a planar RAW folder.
- **Smart open & drag-and-drop:**
  - Press **`⌘O`** (**Open Roll or Folder…**) or drag and drop a `.raw` file, a roll subfolder, or a planar RAW folder anywhere onto the window. If a folder holds multiple `.raw` files, OpenPakon prompts you to choose one.
  - Press **`⇧⌘O`** (**Open Planar Folder…**) to open a planar RAW folder directly.
- **Resume Active Roll banner:** Whenever a roll is loaded (or busy prescanning), a banner at the top shows its name, film badge, DX stock, `Planar` badge (if applicable), and frame count, with one-click jumps to **Frames**, **Adjust**, and **Export**.
- **Recent Export Orders:** Lists exported order folders in your export directory with contact sheet thumbnails, format summaries, frame counts, and **Reveal** buttons.

---

## 3. Scan

![OpenPakon Scan view with live panoramic strip preview](images/scan.jpg)

Open **Scan** (`⌘2`) to load firmware, calibrate, scan film, and eject strips.

### Firmware Card (Conditional)
Shown automatically when the scanner is in cold bootloader mode (*"Scanner Bootloader Detected — Firmware Required"*) or running unrecognized firmware (*"Foreign Firmware Detected — Reload Recommended"*). Click **Load Bundled Firmware** or **Load Custom .pakfw...**.

### Film & Scan Options
- **Film Type:** Choose **C-41**, **B&W**, or **Slide**.
- **Max Resolution Lock (`MAX RES · BASE 16 (2000px)`):** Scanning and calibration always run at **Base 16**, the scanner's maximum sensor resolution. (Older Base 4 and Base 8 `.raw` files still open and process normally.)
- **Scratch Removal:** Captures the infrared channel for Digital ICE dust and scratch removal. When **B&W** is selected, the control reads **Scratch Removal (only for C-41 B&W)**—turn it on only for chromogenic C-41 B&W stocks (such as Ilford XP2) and leave it off for traditional silver B&W, since metallic silver absorbs infrared light.
- **Strip Mode (cut film):** Enables scanning shorter cut film strips.
- **Force Calibration:** Runs a fresh light calibration instead of reusing cached calibration data.
- **Skip Lamp Warmup:** Skips waiting for lamp warmup when scanning back-to-back rolls with an already-warm scanner.

### Batch Controls & Roll Naming
- **Stay in Scan (Batch Mode):** Keeps you in **Scan** after each roll finishes instead of jumping to **Frames**, displaying a *Scan Complete* banner with **Reveal in Finder** and **Open in Frames →**.
- **ROLL # / NAME:** Names the roll folder inside your Work Folder. Leave blank to auto-number sequentially (`000001`, `000002`, …), enter a roll number (e.g., `000042`), or type a custom name (e.g., `portra-tokyo`). Existing folder names automatically bump to `-2`, `-3`, … so scans never overwrite an earlier roll, and custom names reset back to auto-numbering once the scan completes.
- **NEXT FILE preview:** Displays the exact destination path (`<workDir>/<rollFolder>/scan-<film>-base16-<timestamp>.raw`) and warns with `FOLDER MISSING` if the work folder is unavailable.
- **AUDIO CUES ON / OFF:** Plays optional macOS chimes on **Feed Film** and **Scan Complete**.

### Hardware Actions
- **Start Scan** / **Stop Scan:** Starts or safely stops the current operation (waiting for clean scanner teardown).
- **Eject Film:** Runs transport tail eject.
- **Calibrate:** Performs a Base 16 light calibration with the selected film/IR settings and saves it alongside your EEPROM archive.
- **Read EEPROM:** Manually re-reads all EEPROM sections and saves a timestamped archive.

### Telemetry, Live Preview & Hardware Log
- **Telemetry bar:** Isolated from the rest of the view so high-frequency updates never stall controls. Shows the scan phase pill (`Idle`, `Lamp Warmup`, `Calibrating`, `Feed Film`, `Scanning`, `Strip Ready`, `Ejecting`), `WRITTEN` MB, approximate `ROWS`, `STRIP` counter (in strip mode), detected DX barcode stock label, and calibration cache badge (`Cal cached`, `Refresh due`, `Will calibrate`, or `No EEPROM`).
- **Live Strip Preview:** Event-driven, stream-pushed rolling preview (coalesced up to **~60 Hz / 16 ms** with single-in-flight backpressure) that auto-scrolls smoothly to the latest captured rows.
- **Hardware Log:** Collapsible drawer (collapsed by default with the latest log line previewed in its header) housing selectable monospace hardware messages and **Clear Log**.

---

## 4. Frames

![OpenPakon Frames view showing an auto-framed 35-frame roll strip](images/frames.jpg)

Opening a roll or finishing a scan enters **Frames** (`⌘3`) directly—there is no separate `Process` screen. OpenPakon prescans the strip, infers or restores the film type, and auto-detects frame crops.

### Auto-Framing & Edge Refinement
- OpenPakon automatically detects **roll-consistent frame widths** across the strip and refines frame edges to 1-row precision.
- **Older rolls with saved crops:** Existing `.crops` entries inside `<raw>.json` are preserved when you reopen a roll so manual adjustments are never overwritten. To benefit from the improved roll-consistent auto-framer and edge refinement on an older roll, click **Auto-Frame** once.

### Toolbar Controls
- **Primary row:** Frame count (`FRAME CROPS (N)`), roll badge, ribbon dimensions (`rows × cols ribbon px · FILM · format`), **Zoom** (`−` / `50%…250%` / `+`; keyboard `−` / `+` / `=` / `0`, optional `⌘`), **Undo** / **Redo**, **Auto-Frame**, **+ Add**, **Delete**, and **Next: Adjust →** (`↩`).
- **Film & Format row:**
  - **FILM:** `C-41`, `B&W`, `Slide` (updates the sidecar and re-runs prescan cleanly).
  - **FORMAT:** `Full`, `Half`, `Panorama` (updates the sidecar and reframes crops).
  - **EDGE INSET:** `−` / `N px` / `+` (`0…40 px`; hold `⌥` when clicking for `5 px` steps) to trim film edges uniformly across the entire roll.
  - **Show Leader:** Toggles display of the unexposed leading film strip (hidden by default so Frame #1 starts near the left edge). While dragging, the strip origin stays frozen so frames never jump underneath your cursor.

### Editing Crop Boxes (Horizontal-Only)
Vertical cropping is controlled uniformly by **Edge Inset**, keeping frame heights clean and consistent across the roll.
- **Insert a frame:** Click empty space on the strip.
- **Select a frame:** Click a frame box (or use `←` / `→`).
- **Move a frame:** Drag the box body left or right.
- **Ripple Shift (`⌥`-drag):** Hold **Option** while dragging a frame to shift that frame **and every subsequent frame** together. An **`⌥ RIPPLE`** badge appears while active.
- **Trim left/right edges:** Drag the 10 pt left or right handles (`r0` / `r1`, minimum width 100 rows).
- **Nudge from keyboard:** `⇧←` / `⇧→` or `,` / `.` move ±10 rows; add `⌥` for ±1 row.

Every edit persists automatically to the `.crops` section of `<raw>.json` (skipped for planar folders).

---

## 5. Adjust

![OpenPakon Adjust view showing a full 35-frame roll with color controls and histogram](images/adjust.jpg)

**Adjust** (`⌘4`) renders **full native scanner resolution previews** with **Metal GPU acceleration** (post-NRA base caching + Metal unsharp/LUT finishing for images ≥ 500k pixels) so fine grain, focus, and subtle color shifts match export closely.

### Views & Selection
- **View modes:** Switch between **Roll** (`0`) and **1**-Up (`1`) using the top bar or number keys, or press **`Space`** to Quick Look toggle **1**-Up ↔ **Roll**. The **Roll** grid is aspect-aware—panoramic rolls automatically choose fewer columns so wide frames stay large and legible.
- **Multi-frame selection:** Click a frame, **`⇧`-Click** a range, **`⌘`-Click** to toggle, **`⌘A`** to select all, or press **`Space`** / **`↩` (Return)** / double-click any frame to jump into **1**-Up. Navigate with `←` / `→` / `↑` / `↓`, or hold **`⇧`** with arrow keys in grid views to extend/contract a contiguous range.
- **Copy / Paste Grade:** Click **Copy** / **Paste** (or **`⇧⌘C`** / **`⇧⌘V`**). To copy only colour/density/tone/contrast/saturation/sharpness adjustments without overwriting orientation, use **Roll → Paste Color Only (`⌥⇧⌘V`)**.
- **Badges:** Edited frames display an **EDITED** dot badge; skipped frames dim and display a red **SKIP** badge.

### Stage Inspection Tools
- **Before / After (`\` and `⇧\`):** Press **`\`** anytime to toggle the **Original** unadjusted scan (matching Lightroom), and press **`⇧\`** to toggle **Before / After Lab Director** when a Lab Director edit is active.
- **1-Up tools:**
  - **Clip (`J`):** Highlights clipped shadows (blue) and blown-out highlights (red) in **1**-Up view.
  - **Loupe 100% (`Z`):** Inspect native 1:1 pixels (click and drag to pan).
  - **WB Dropper (`I`):** Click any neutral gray/white area in the image to auto-balance colour casts (samples a 5×5 point across selected frames).
  - **Region WB (`B`):** Click a neutral object or surface to segment the whole region and auto-balance colour casts on the active frame.
- **Neutral Dark Gray Stage:** Both **Frames** and **Adjust** surround your film with a dark neutral gray backdrop (`#2E2E2E` / `#212121`) for accurate perceptual colour and exposure grading across all themes.
- **Always-on Scratch Removal Previews:** Digital ICE dust & scratch removal runs automatically in **Adjust** previews whenever the scan has an IR channel and **Scratch Removal** is enabled (cached at post-NRA stage so slider drags stay responsive).

### Right Inspector Sidebar
- **Histogram:** Live 64-bin RGB + luminance histogram with `LO %` and `HI %` clipping percentages for the active frame.
- **Adjustments (Bipolar Sliders):** Shows uniform values or `Mixed` across multi-frame selections, with `−` / `+` nudge buttons (`⌥`-click for fine step) and double-click reset on each row or slider. The **Left-Hand Lab Grading Pad** puts the 6 primary sliders on two contiguous rows where **upper (`Q W E R T Y`) increases (`+`)**, **lower (`A S D F G H`) decreases (`−`)**, **`⇧` (Shift)** steps coarse (`±5.0` / `±2`), **`⌥` (Option)** steps fine (`±0.5` / `±1`), and **`Tab` / `⇧Tab`** cycles the active Color Balance zone:
  - **Auto (`⇧⌘A`):** Click **Auto** in the **Auto Grade** card (or press `⇧⌘A`) to grade selected frames; use **`⇧⌘R`** for **Ring-Around** proofs, **`⌘L`** for **Lab Director**, and **`⌥⌘O`** for **Auto-Orient**.
  - **Color Balance (`Global` | `Highlights` | `Shadows`, `Tab` / `⇧Tab`):** Framed visually above **Tone & Detail** so it is clear that the zone tabs scope only the 3 RGB sliders inside it. A small indicator dot marks zones with active offsets. Keyboard shortcuts `a/q`, `s/w`, `d/e` adjust whichever color zone is currently active:
    - **CYAN – RED** (`a` / `q`)
    - **MAGENTA – GREEN** (`s` / `w`)
    - **YELLOW – BLUE** (`d` / `e`)
  - **Tone & Detail:**
    - **DENSITY** (`f` / `r`)
    - **LIGHTS** (independent highlight density)
    - **DARKS** (independent shadow density)
    - **WHITES** (white point endpoint)
    - **BLACKS** (black point floor)
    - **CONTRAST** (`g` / `t`)
    - **LOCAL CONTRAST** (CLAHE `0…100`)
    - **SATURATION** (`h` / `y`)
    - **SHARPNESS** (`0…100`)
    - **B&W TONE** *(B&W rolls only)*: `None`, `Warm`, `Cold`, `Sepia`
- **Orientation & Frame Options:** `↺ −90°` (`[`), `↻ +90°` (`]`), `Flip H` (`m`), `Flip V` (`v`), **Skip frame on export (`X`)**, and **Reset Selected Frame(s) (`⇧⌘⌫`)**.
- **Roll Settings (`ENTIRE ROLL`):**
  - **Colour Engine:** Switch between **PSI 3**, **PSI 3 Premium**, and **PSI 2.4** (65³ CMM + EBP).
  - **Roll Colour Lock:** Locks scene balance across the entire roll for consistent lighting series (e.g., studio or overcast sequences).
  - **Anchor black point:** Anchors black point across the roll.
  - **Roll-adaptive C-41 red normalization:** Automatically scales the C-41 negative matrix red density for low-red-slope emulsions (such as **Opticolor 200**), preventing heavy red/cyan shifts without manual intervention.

---

## 6. Export

![OpenPakon Export view showing order output, format toggles, and contact sheet preview](images/export.jpg)

**Export** (`⌘5`) puts **Order Output**, **Export Formats**, and the **Contact Sheet** preview all above the fold.

### Order Output
- **Order Name:** Enter a custom folder name, or leave blank for sequential 6-digit folders (`000001`, `000002`, …). When a roll resides in its own subfolder inside your work folder, Order Name defaults to that subfolder name so exports stay right beside your scan.
- **Destination preview (dry-run):** Always resolves to `<Export Directory>/<Order Name>`, with **Reveal**, **Folder...** (shared with **Settings → Export Directory**), and **Reset** buttons. Re-exporting to an existing folder is allowed directly—OpenPakon shows an inline notice listing which selected formats will be overwritten (and only replaces those formats, preserving other existing formats and unrelated files).
- **DX Film Stock & ISO overrides:** Override or supply film name and ISO metadata embedded into exported files and the contact sheet header (saved to the sidecar).
- **Open Folder** / **Export N Frames (`⌘↩`):** Exports all non-skipped frames (with a cancelable progress bar), updates the dark-framed contact sheet preview, and refreshes **Home** listings.

### Export Formats
Selections persist across launches:
- **JPEG (8-bit sRGB):** Quality presets **`85`**, **`92`**, **`95`**, **`98`**.
- **TIFF (16-bit sRGB):** Full 16-bit sRGB output.
- **Raw DNG (16-bit linear):** Camera-adapted 16-bit Linear DNGs ready for **Negative Lab Pro** (includes the bundled `.dcp` profile and optional **Raw borders (±24px)**).
- **Sequential capture timestamps:** Exports embed sequential EXIF/XMP `DateTimeOriginal` metadata and matching filesystem `creationDate` / `modificationDate` timestamps so Lightroom, Negative Lab Pro, and Photos preserve exact roll frame order automatically.
- **Scratch Removal:** Runs full-resolution Metal Digital ICE on export (disabled only when the scan has no IR channel). When **B&W** is selected, it reads **Scratch Removal (only for C-41 B&W)**.
- **Contact Sheet:** Generates `contact_sheet.jpg` with a header banner summarizing the order/roll, film stock/ISO, and frame count.
- **Advanced Formats** *(collapsible)*:
  - **NLP ProPhoto 16-bit TIFF**
  - **Raw Linear 16-bit TIFF**
  - **Pakon Planar RAW**

### Contact Sheet & Exported Files
Once exported, the **Contact Sheet** card previews `contact_sheet.jpg` with a **Reveal JPEG** button. Below it, **Exported Files** lists every exported frame with clickable monospace file chips that reveal the exact output file in Finder.

---

## 7. Settings & Themes

![OpenPakon Settings view with the 6-theme swatch grid, directories, EEPROM archives, and diagnostics](images/settings.jpg)

Open **Settings** (`⌘6` or `⌘,`) to customize the workstation:

### Appearance & Theme (6 Themes)
Switch themes from the **3×2 swatch grid** in **Settings** or anytime via **View → Theme** in the menu bar. Every theme paints explicit palette tokens with full contrast immunity regardless of your macOS appearance setting:

| Theme | Style | Description |
|---|---|---|
| **Kodak** *(default)* | Light | Warm proof paper |
| **Fuji** | Light | Frontier lab green |
| **Noritsu** | Dark | QSS dark console |
| **Windows XP** | Light | Luna PSI classic |
| **Ilford** | Dark | HP5+ silver darkroom |
| **CineStill** | Dark | 800T halation night |

### Other Settings Sections
- **Workspace & Output Directory:** Configure **Work Directory** (`Change Folder...`) and optional custom **Export Directory** (`Choose…` / `Reset Default`).
- **Workflow & Audio Cues:** Toggle **Audio cues (chime on Feed Film & Scan Complete)** and **Batch scan: stay in Scan after roll finishes**.
- **EEPROM Archives:** Shows decoded scanner model and serial for each backup, plus **Reveal EEPROM Folder**.
- **Calibration Cache:** Shows total size across `calcache` and archive calibration binaries, with **Clear Cache** (never touches your EEPROM section backups).
- **Firmware Load History:** Lists the 50 most recent `HEX` / `PAKFW` loads with timestamps, source names, and SHA-256 prefixes.
- **Diagnostics & Live Debug Logs:** Shows active **Metal GPU**, Resource Root, Log File, and Temp Scratch paths; **LOG LEVEL** segmented control (`DEBUG`, `INFO`, `WARN`, `ERROR`); **Refresh**, **Open Log**, **Reveal in Finder**, **Copy Log Path**, and **Clear Log**; plus a live selectable tail of the latest 120 log lines.

---

## 8. Keyboard Shortcuts Reference

Press **`?`** or **`⌘/`** anytime in OpenPakon to open the interactive **Keyboard Shortcuts** cheat sheet.

### Global / Menu Bar
| Shortcut | Action |
|---|---|
| `⌘O` | Open Roll or Folder… |
| `⇧⌘O` | Open Planar Folder… |
| `⇧⌘W` | Close Active Roll |
| `⌥⌘L` | Reveal Debug Log in Finder |
| `⌘,` | Settings… |
| `⌘/` or `?` | Keyboard Shortcuts Cheat Sheet |
| `⌘1` – `⌘6` | Switch to Home / Scan / Frames / Adjust / Export / Settings (when available) |
| `⌘R` | Refresh Work Folder (when on Home) |
| `⌘Z` / `⇧⌘Z` | Undo / Redo (Frames & Adjust; passes through when editing text) |
| `⇧⌘C` / `⇧⌘V` | Copy Grade / Paste Grade (Adjust; keeps `⌘C`/`⌘V` native in text fields) |
| `⌥⇧⌘V` | Paste Color Only (Adjust; **Roll → Paste Color Only**) |

### Frames
| Shortcut | Action |
|---|---|
| `←` / `→` | Select previous / next frame |
| `⇧←` / `⇧→` | Nudge selected frame ±10 rows |
| `⇧⌥←` / `⇧⌥→` | Nudge selected frame ±1 row |
| `,` / `.` | Nudge selected frame ±10 rows (add `⌥` for ±1 row) |
| `⌥`-Drag | Ripple shift (moves selected frame and all subsequent frames) |
| `=` / `+`, `-`, `0` *(or with `⌘`)* | Zoom strip in / out / reset to 100% |
| `N` | Add a new frame crop box |
| `L` | Toggle Show Leader |
| `⌫` / Forward Delete | Delete selected frame |
| `↩` / Enter | Save crops and proceed to Adjust |
| `⌘Z` / `⇧⌘Z` | Undo / Redo crop changes |

### Adjust
| Shortcut | Action |
|---|---|
| `Space` | Quick Look toggle between 1-Up and Roll view |
| `1` / `0` | Switch directly to 1-Up / Roll |
| `↩` / Double-Click | Open selected frame in 1-Up view (from Roll) |
| `Esc` | Cancel active tool → close Lab Director → return to Roll view |
| `←` / `→` / `↑` / `↓` | Navigate frames |
| `⇧←` / `⇧→` / `⇧↑` / `⇧↓` | Extend/contract contiguous range selection (grid views) |
| Click / `⇧`-Click / `⌘`-Click / `⌘A` | Select single / range / toggle / all frames |
| `\` | Toggle Original before/after (unadjusted scan) |
| `⇧\` | Toggle Before / After Lab Director (when available) |
| `⇧⌘A` | Auto-grade selected frame(s) (**Roll → Auto Grade**) |
| `⇧⌘R` | Open Ring-Around contact proofs (**Roll → Ring-Around…**) |
| `⌘L` | Show / hide Lab Director (**Roll → Lab Director**) |
| `⌥⌘O` | Auto-orient selected frame(s) (**Roll → Auto-Orient Selected**) |
| `⇧⌘⌫` | Reset selected frame(s) to defaults (**Roll → Reset Selected Frame(s)**) |
| `Tab` / `⇧Tab` | Cycle Color Balance zone (`Global` ↔ `Highlights` ↔ `Shadows`) |
| `J` | Toggle clipping overlay (1-Up) |
| `Z` | Toggle 100% Loupe (1-Up) |
| `I` | Toggle WB Dropper (1-Up) |
| `B` | Toggle Region WB (1-Up) |
| `X` | Toggle Skip frame on export |
| `A` / `Q` | Cyan – Red for active Color Balance zone (`a` − / `q` +; `⇧` coarse, `⌥` fine) |
| `S` / `W` | Magenta – Green for active Color Balance zone (`s` − / `w` +; `⇧` coarse, `⌥` fine) |
| `D` / `E` | Yellow – Blue for active Color Balance zone (`d` − / `e` +; `⇧` coarse, `⌥` fine) |
| `F` / `R` | Density (`f` − / `r` +; `⇧` coarse, `⌥` fine) |
| `G` / `T` | Contrast (`g` − / `t` +; `⇧` coarse, `⌥` fine) |
| `H` / `Y` | Saturation (`h` −1 / `y` +1; `⇧` ±2, `⌥` ±1) |
| `[` / `]` | Rotate −90° / +90° |
| `M` / `V` | Flip Horizontal / Flip Vertical |

### Export & Ring-Around
| Shortcut | Action |
|---|---|
| `⌘↩` | Start exporting selected formats (Export space) |
| `1` – `9` | Apply Ring-Around proof 1–9 (Ring-Around sheet) |
| `←` / `→` / `↑` / `↓` | Move focus in Ring-Around sheet |
| `↩` / `⇧↩` | Apply focused proof / Apply to entire selection (Ring-Around sheet) |
| `Esc` | Close active sheet |

---

## 9. Where Files Live & Troubleshooting

### Paths Reference
| What | Path |
|---|---|
| Default scan & work folder | `~/pakon` |
| Per-roll sidecar (film, format, crops, edits, flat cal) | `<roll>.raw.json` beside the `.raw` file |
| Settings & firmware history | `~/Library/Application Support/Pakon/settings.json`, `firmware-loads.json` |
| Factory EEPROM backups | `~/Library/Application Support/Pakon/eeprom/` |
| Calibration cache | `~/Library/Application Support/Pakon/calcache/` |
| Debug log (rotated at 10 MB) | `~/Library/Logs/Pakon/pakon.log` |
| Scratch ribbon cache (cleared on launch/quit) | `$TMPDIR/pakon` |

### Negative Lab Pro Import Tips
- Export **Raw DNG (16-bit linear)**, optionally with **Raw borders (±24px)** so NLP sees the film border for cleaner conversions.
- Leave sequential capture timestamps as written—Lightroom sorts imported frames in exact roll order when sorting by **Capture Time**.
- Use the **DX Film Stock** and **ISO** fields in **Export** to record film stock metadata when scanning bulk-loaded or non-DX cassettes.
- Install/select the bundled Pakon `.dcp` profile in Lightroom if desired, and keep **Order Name** set to your roll's subfolder name to store scans, sidecars, contact sheets, and DNGs together.

### Re-Running Auto-Frame on Older Rolls
When you reopen a roll that already has a `.crops` section in `<raw>.json`, OpenPakon restores those saved crop boxes verbatim so your manual work is safe. Click **Auto-Frame** once in **Frames** to apply the improved roll-consistent frame width detection and 1-row edge refinement.

### Cold Boot, Calibration & Logs
- **Scanner stuck in bootloader (`0F05:F235`) or foreign firmware:** Open **Scan** and click **Load Bundled Firmware**. Wait a few seconds for USB re-enumeration.
- **Calibration feels stale or lighting drifted:** Check **Force Calibration** in **Scan**, run **Calibrate**, or clear cached calibration bins in **Settings → Calibration Cache** (this keeps your EEPROM backups intact).
- **Need deeper hardware/imaging diagnostics:** Set **LOG LEVEL** to `DEBUG` in **Settings** (or launch with `PAKON_DEBUG=1`), then press **`⌥⌘L`** to reveal `pakon.log` in Finder.
- **Legacy Base 4 / Base 8 `.raw` files:** Scanning is locked to Base 16, but existing Base 4 and Base 8 scans open, frame, adjust, and export normally.
