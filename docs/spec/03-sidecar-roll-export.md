# 03 — Sidecar, Roll Orchestration & Output Specification

This document specifies the metadata sidecar format (`PakonSidecar`), roll processing lifecycle and `.npy` cache (`RollEngine`), output file encoders and metadata injection (`Output`), and order/workspace management (`AppPaths` / `OrderManager`). Where the native Swift port (`Sources/`) diverges from or extends the legacy Rust implementation (`rust/crates/`), both behaviours and parity deltas are documented explicitly.

---

## 1. Sidecar Contract (`PakonSidecar`)

- **Sources**: `rust/crates/pakon-sidecar/src/lib.rs`, `Sources/PakonSidecar/Sidecar.swift`

### 1.1 File Location & Naming
Every raw roll has at most **one** JSON sidecar stored directly beside it:
- Single scan raw: `<raw>.json` (e.g. `2026-10-11-14-30-scan.raw` → `2026-10-11-14-30-scan.raw.json`)
- Planar raw folder: `<folder>.json` beside the directory

No new metadata may be written to standalone per-section files.

### 1.2 Versioned Schema (`version: 1`)
Top-level JSON object containing an integer `"version"` (`1`) and up to six typed sections (`SidecarSection` / `Section`):

| Section Key | JSON Type | Legacy Suffix | Semantics & Payload |
|---|---|---|---|
| `film` | `string` | `.film` (trimmed word) | Film stock kind: `"c41" \| "bw" \| "bwc41" \| "slide"` |
| `format` | `string` | `.format` (trimmed word) | Framing format: `"full" \| "half" \| "pano"` |
| `flat` | `object` | `.flat.json` | Scan light-calibration record: `version`, `source`, `date`, `serial`, `mode`, `film`, `base`, `row_samples`, `ir_lane`, `eeprom_offset`, `line_px`, `px0`, `black_px`, `lines_dark`, `lines_bright`, `currents`, `duties`, `afe_gains`, `afe_offsets`, `smear`, `dark` (`[4][line_px]`), `bright` (`[4][line_px]`), optional `scan_duties` |
| `dx` | `object` | `.dx.json` | Optical DX edge-code read during scan: `{ "version": 1, "product": int, "generation": int, "codes": int, "rejected": int, "reads": int }` |
| `strips` | `object` | `.strips.json` | Strip-mode layout: `{ "version": 1, "row_samples": int, "strips": [{ "start": int, "film": int?, "end": int, "dx": [u8] }] }` |
| `crops` | `object` | `.crops.json` | Saved frame boxes and optional per-frame edits/engine (see schema delta below) |

#### `crops` Section Schema Delta (Legacy Rust vs. Native Swift)
- **Legacy Rust (`pakon-web/src/jobs.rs`)** — written at export:
  ```json
  {
    "rows": 36000,
    "centres": [1500, 3100],
    "widths": [1500, 1500],
    "edits": [{}, {"red": 25, "rotate": 90}],
    "color_engine": "psi24"
  }
  ```
  - `edits` is omitted if every frame edit object is empty `{}`.
  - `color_engine` is omitted when equal to default `"psi3"`.
  - On prescan, if `rows` mismatches the ribbon height, `strips::RowMap` remaps `centres` when the difference is due to strip-leader trimming; otherwise saved crops are ignored.
- **Native Swift (`RollManager.swift`)** — persisted asynchronously on box edits:
  ```json
  {
    "rows": 36000,
    "cols": 2000,
    "boxes": [[0, 0, 1500, 2000], [1600, 0, 3100, 2000]]
  }
  ```
  - *Parity note*: Swift currently persists 4-element `[r0, c0, r1, c1]` `boxes` and does not yet persist `edits`, `color_engine`, or remap legacy `centres`/`widths` via `RowMap`.

### 1.3 Canonical Serialization & Atomic Writes
- **Serialization lock**: All writes (`set`, `consolidate`) acquire a process-wide mutex (`Mutex<()>` in Rust, `NSLock` in Swift) so read-modify-write cycles never race.
- **Line layout**: One top-level key per line: `"version"` first, followed by known `Section` keys in enum order (`film`, `format`, `flat`, `dx`, `strips`, `crops`), followed by any unknown keys (sorted alphabetically in Swift; map order in Rust), terminated with a trailing newline.
- **Atomic replacement**: Serialized UTF-8 bytes are written to `<raw>.json.tmp` in the same directory and atomically swapped into place with POSIX `rename(2)`. On error, `.json.tmp` is unlinked best-effort.

### 1.4 Forward-Compatibility Invariant
- Missing or non-numeric `"version"` defaults to `0` (Swift explicitly rejects `CFBoolean` bridged as `NSNumber`).
- **Newer version rule**: If `fileVersion > 1`:
  - **Reads** (`get`, `getString`, `getDict`) proceed best-effort for any known section present.
  - **Writes** (`set`, `consolidate`) **must fail** with `SidecarError.newerVersion` (Rust `Err`) and **never** modify or overwrite the sidecar or remove legacy files.
- **Unknown-key preservation**: For `fileVersion <= 1`, any unrecognized top-level keys (e.g. `"note"`, future fields) are retained verbatim across rewrites.

### 1.5 Legacy Per-File Sidecar Consolidation
Older builds wrote individual files (`<raw>.film`, `<raw>.format`, `<raw>.flat.json`, `<raw>.dx.json`, `<raw>.strips.json`, `<raw>.crops.json`):
1. **Fallback reads**: `get(raw, section)` checks `<raw>.json` first; if absent (or unreadable), falls back to reading the legacy suffix file (`.film`/`.format` trimmed plain text; others parsed as JSON).
2. **Cleanup on write**: `set(raw, section, value)` removes the matching legacy file after the atomic write succeeds.
3. **Explicit consolidation**: `consolidate(raw)` scans all six legacy paths:
   - If the sidecar already has a section key, the sidecar wins and the redundant legacy file is marked for deletion.
   - If readable, a missing section is folded into `<raw>.json`.
   - Corrupt/unreadable legacy files are **left untouched on disk**.
   - Writes `<raw>.json` atomically (`version: 1`) before removing folded legacy files; returns count folded.
- *Parity note*: Rust invokes `consolidate` automatically in `api_open` and falls back from `film` → `flat["film"]` → pixel inference; Swift exposes `Sidecar.consolidate(_:)` with identical semantics, while `RollManager.openRaw` currently checks `film` → pixel inference without calling `consolidate` or checking `flat["film"]`.

---

## 2. Roll Lifecycle & `.npy` Cache (`RollEngine`)

- **Sources**: `rust/crates/pakon-roll/src/{lib.rs,strips.rs,engine.rs,engine/*.rs}`, `rust/crates/pakon-folder/src/lib.rs`, `Sources/PakonImage/{RollEngine.swift,Npy.swift,Film.swift,Strips.swift,PlanarFolder.swift}`, `Sources/PakonCore/RollManager.swift`

### 2.1 `.npy` Cache Format & Memory Mapping (`Npy`)
Prescan caches decoded ribbon data as NumPy v1.0 files (`\x93NUMPY\x01\x00`, 64-byte aligned header, C-contiguous `fortran_order: False`) in `tempDir` (`$TMPDIR/pakon` on macOS Swift; `/tmp/pakon_web` in legacy Rust):

| File | Shape | Dtype | Contents |
|---|---|---|---|
| `ribbon.npy` | `(rows, cols, 3)` | `<u2` | Flat-fielded RGB ribbon (`RAW_BLACK = 300`, open gate `~64300`) |
| `ir_ribbon.npy` | `(rows, cols)` | `<u2` | Aligned infrared plane (omitted when no IR or silver B&W in Rust) |
| `ir_noise.npy` | `(cols,)` | `<f4` | Per-column IR sensor noise factors for Digital ICE |
| `preview.jpg` | `(previewH, previewW, 3)` | JPEG q=85 | Rotated 90° CCW overview strip |

- **Atomic writes**: Written to `.<name>.<pid>.<seq>.tmp` and `rename(2)`'d into place.
- **Zero-copy mapping**:
  - Rust: `memmap2::Mmap` + `ndarray_npy::ViewNpyExt` (`view3()`, `view2()`).
  - Swift: `Data(contentsOf: url, options: .mappedIfSafe)` wrapped in `NpyArray`. Provides `readCropU16`, `readCropPlaneU16` (single `memcpy` for full-width slices, no zero-init), and `shrinkCropU16` (block-averages directly from mapped bytes into downsampled buffer without allocating a full-res crop).

### 2.2 Stage 1 — `prescan`
1. **Ribbon build**: `RibbonBuilder.build` / `ribbon::build` decodes `.raw`, deinterleaves, applies flat-field, and extracts optional IR plane.
2. **Strip mode repacking (`Strips.planForRaw`)**:
   - Active if sidecar `strips` exists with `version == 1` and matching `row_samples`.
   - Trims leading motor-start air to `LEAD_ROWS` before each strip's `film` row (`moved: RowMap` built when trimmed) and reorders strips by optical DX frame numbers (`DX.stripOrder`).
   - When `repacked` (`reordered || moved != nil`), rows are concatenated in film order. Rust streams repacked ranges directly to `ribbon.npy` via `write_rows3` and drops the owned RGB buffer before mapping back; Swift repacks in memory then writes asynchronously.
3. **IR & Silver B&W guard**:
   - Rust sets `ice_plane = None` for `FilmKind::Bw` (metallic silver absorbs IR like dust) and removes stale `ir_ribbon.npy`/`ir_noise.npy`. Swift writes IR files whenever `rib.ir != nil && rib.flat != nil` (and gates ICE at export/UI).
4. **Concurrent `.npy` caching (Swift)**: Dispatches `ribbon.npy`, `ir_ribbon.npy`, and `ir_noise.npy` writes on a background `DispatchGroup` while framing, `dmin`, and `preview.jpg` execute, then waits on the group before returning.
5. **Film base & framing**: Computes `dmin` (`BalanceEngine.dmin`) and detects frames per strip (`Strips.frameStrips`).
6. **Preview strip (`preview.jpg`)**:
   - Rotated 90° CCW (`Output.previewStrip`) and written at JPEG quality `85`.
   - *Delta*: Rust downsamples targeting `PREVIEW_H = 500` short-axis and renders through Slide / OEM SBA mean shift / Fallback paths. Swift downsamples by `step = max(rows/3000, cols/400, 1)` and uses `Fallback.invertC41` + `rpd.srgb52.u8` (Rec.709 luma for B&W; direct `toU8` for slide).
7. **DX film lookup (`ProdTable`)**:
   - Parses `oem/ansel/common/common-ProdCodeTable.dpi` (ISO Latin-1): header comments `# [ProdCode] <product> <label>` followed by 16 space-separated ISO speeds indexed by `generation` (`0..15`; `0` = unknown).
   - Formats label with Python-style title-case, applies typo fixes (`Illford` → `Ilford`, `Fujicolohr` → `Fujicolor`, `Kodakcolgold` → `Kodacolor Gold`), and appends ISO if not already a token in the name.
   - Reads `(product, generation)` from sidecar `dx` section to produce `FilmInfo` / `Film`.
8. **Return metadata (`RollMeta` / `Meta`)**: Ribbon/IR paths, dimensions, preview scale/size, `dmin`, `strips`, detected `boxes`/`centres`, `moved`, `oem` availability, `dx`, available `engines`, `baseK` (`1` for Pakon ribbon, `0` for planar folder in Swift), and `preview` URL.

### 2.3 Stage 1b — `autoframe`
- Re-runs OEM framing on the cached `ribbon.npy` without re-decoding the raw file.
- **Zero-copy mapped framing**: Swift maps `ribbon.npy` via `Npy.mapRead` and passes `NpyArray` directly into `Strips.frameStrips(mapped:strips:positive:format:)` (Rust maps via `Npy::open` → `ArrayView3`).
- Returns `AutoframeResult(boxes, length, pitch)` (Swift) / `Autoframe(centres, frame_w, pitch, format)` (Rust).

### 2.4 Stage 2a — `previewer` (`RollPreviewer` / `Previewer`)
Provides low-latency live previews for interactive Adjust edits using the same `RollRenderer` / `Renderer` pipeline as export:
- **No dust removal**: Digital ICE is **never** run during interactive previews; ICE executes only at full resolution during export.
- **Two-tier block-averaged crop cache**:
  - **`small` tier**: Precomputed in parallel across all frames via block averaging directly from mapped `ribbon.npy` (`shrinkFramesParallel` / `shrink`).
    - Swift: `smallPreviewMaxPx = 640` px.
    - Rust: `PREVIEW_PX = 1000` px.
  - **`big` tier (LRU)**: Computed lazily on demand from mapped `ribbon.npy` and retained in an 8-entry LRU cache (`capacity = 8` / `BIG_KEPT = 8`).
    - Swift: `previewMaxPx = 1000` px, keyed by frame index `Int`, storing `(ImageU16, ImageU8?, baseField: [Float]?)`. Renders direct `CGImage` (`frameCGImage`) for UI or JPEG quality `88` (`frameJpeg`), plus `original: true` raw bypass.
    - Rust: keyed by `(frame, factor)` for any requested `px` (`200..4000`), deduplicated via `InFlight` condition variables, scaling sharpening amount by `sharpness / f`, returning JPEG quality `88`. `release_kept()` evicts `big` and `fields` before export.
- **Roll Colour Lock**:
  - `rollColour` is computed once from per-frame scene-balance shifts by averaging each frame's chroma residual: `c[k] = mean_i(shift[i][k] - mean_c(shift[i]))` (guaranteed `sum(c) == 0`).
  - When `setColourLock(true)` is active, `balanceOf(i)` preserves frame `i`'s neutral density `n = (s[0] + s[1] + s[2]) / 3` and substitutes `rollColour`: `offset = [n + c[0], n + c[1], n + c[2]]`.
  - Rust increments an atomic `colour_epoch` and clears `fields` & `decisions` caches so in-flight computations from the previous lock state cannot poison the cache (`cached_epoch`).
- **PSI 2.4 EBP Decisions**:
  - Downsampled previews suppress film grain, altering EBP's automatic gamma (`GAMMA_CAP`) and noise-filter statistics.
  - **Rust**: Lazily computes each frame's unadjusted **full-resolution** RPD field (LRU `fields_kept`: 2 for `<=8 GiB`, 3 for `<15 GiB`, 4 for `>=15 GiB` RAM) and derives shifted `HqParams` via `decisions_from` keyed on `(frame, (R+B, G+B, B+B))` in a 512-entry LRU (`DECISIONS_KEPT`), matching full-res export decisions bit-for-bit.
  - **Swift**: Caches the unadjusted RPD field alongside `bigCache` entries (`1000px`) and computes `decisionsFrom` on `"big"` renders (`fullDecisions` holds optional per-frame `HqParams`).

### 2.5 Stage 2b — `exportFrames`
Executes full-resolution cropping, ICE dust removal, colour rendering, and file writing across a bounded worker pool:

1. **Format-Gated Rendering (Swift)**:
   - Computes dependency flags upfront from `req.formats`:
     - `needsRendered = !formats.isDisjoint(with: [.jpeg, .tiff, .contact])`
     - `needsU8 = formats.contains(.jpeg) || formats.contains(.contact)`
     - `needsTiff`, `needsRaw`, `needsNlp`, `needsRawTiff`, `needsPlanar`
     - `useBorderedDng = needsRaw && req.rawBorders && ribbonRows > 0`
     - `needsFullCrop = needsRendered || needsNlp || needsRawTiff || needsPlanar || (needsRaw && !useBorderedDng)`
     - `needsTurnedRaw = needsNlp || needsRawTiff || needsPlanar || (needsRaw && !useBorderedDng)`
   - Skips `RollRenderer` and scene balance entirely when exporting only raw/NLP/planar formats; skips 8-bit conversion when only `.tiff` is selected.
   - *Delta*: Legacy Rust `export_frames` renders all four outputs (`raw_dng`, `tiff`, `jpg`, `thumb`) into `work_dir` unconditionally, and `pakon-web` `api_save` later copies the selected format into the order directory.
2. **Single-Pass `rawBorders` ±24 px Expansion**:
   - When `rawBorders` is enabled and Linear DNG (`.raw`) is requested, each worker reads the expanded crop `(r0 - padL ..< r1 + padR)` along the ribbon axis and runs ICE **once** on the expanded image.
   - The full expanded+cleaned image feeds Linear DNG encoding; the inner `(r0..<r1)` slice is extracted without re-running ICE for positive JPEG/TIFF, NLP TIFF, Raw TIFF, and Planar Raw outputs.
   - *Delta*: Rust `expanded_raw_rows` clamps `padL`/`padR` to `min(24, half_gap_to_neighbour)` so borders never cross the inter-frame midpoint into adjacent frames. Swift currently clamps to `[0, ribbonRows]` (`max(0, r0 - 24)` / `min(ribbonRows, r1 + 24)`).
3. **Worker Pool Memory Budget & Nested-Parallelism Suppression**:
   - **Swift**:
     - `memBudget = useICE ? max(400 MiB, framePx * 220) : max(200 MiB, framePx * 90)`
     - `maxWorkers = max(1, min(activeProcessorCount, (physicalMemory / 2) / memBudget))`
     - Enforced via `DispatchSemaphore(value: maxWorkers)` on a concurrent `DispatchQueue("pakon.export")`.
     - **Nested-parallelism suppression**: When `min(frameCount, maxWorkers) > 1`, each frame worker executes inside `ParallelContext.withOuterParallelism` (a `pthread_key_t` thread-local flag in `Stats.swift`). Inner helpers (`parallelRowRanges`, `parallelRows`) detect this flag and run serially on the worker thread, avoiding GCD thread oversubscription across concurrent frames.
   - **Rust**:
     - Fixed budget `FRAME_RAM = [0.5 GiB (no ICE), 0.75 GiB (ICE)]`; `workers = clamp(floor(physMem / 2 / FRAME_RAM[ice]), 2, cpus)`, overridable via `PAKON_EXPORT_THREADS`.
     - Uses cached per-worker-count Rayon pools (`export_pool`) so thread-local OEM DICE instances and JIT state stay warm across exports.
4. **Planar Folder Input Mode (`PlanarFolder` / `pakon-folder`)**:
   - Recognizes Pakon single-frame planar `.raw` files by their 16-byte little-endian header `[16, width, height, 48]` and exact byte length `16 + width * height * 6` (ignoring dotfiles and `*_IR.*` files).
   - Decodes 3 sequential `u16` LE planes (14-bit flat-fielded counts, open gate `16000`) back to ribbon counts `min(4 * v14 + 300, 65535)`.
   - **Swift (`PlanarFolder.assemblePlanarRoll`)**: Decodes all planar `.raw` files in sorted filename order, stacks them vertically into `ribbon.npy` padded to `max(cols)` width, records one box `[y0, 0, y1, targetWidth]` per file, sets `baseK = 0` (already upright), `ir = false`, and generates `preview.jpg`.
   - **Rust (`pakon-folder`)**: Additionally rejects 12-bit RPD "Use Color Correction" planar saves (`max <= 4095`), supports camera RAWs (`rawler`) and 16-bit TIFFs with tilt detection (`±4°`), frame cropping, bare-light masking, and camera density `boost`, and lays planar frames `along: true` with `gap = long / 18` (~2 mm clear film) and `rotate = 90`.

---

## 3. Output Formats & Metadata (`Output`)

- **Sources**: `rust/crates/pakon-image/src/{output.rs,film.rs}`, `Sources/PakonImage/{Output.swift,Film.swift}`

All exported frame files use 1-based zero-padded names: `frame_01.<ext>`, `frame_02.<ext>`, ... inside format-specific subdirectories of the order folder.

### 3.1 Clean-Room Embedded ICC v2.1 Profiles
Both implementations synthesize deterministic ICC v2.1 profiles (big-endian, 128-byte header, 9 tags, 4-byte aligned):
- **sRGB (`srgbIccProfile`, 548 bytes)**: `desc = "sRGB IEC61966-2.1"`, `cprt = "Public Domain"`, D65 `wtpt`, D50-adapted sRGB `rXYZ`/`gXYZ`/`bXYZ`, shared 41-point `curv` TRC.
- **ProPhoto RGB / ROMM (`prophotoIccProfile`)**: `desc = "ProPhoto RGB (ROMM)"`, D50 `wtpt`, ROMM primaries, shared single-entry `curv` gamma `0x01CD` (`1.80078125`).

### 3.2 Output Formats Summary

| Format Key | Subdir / File | Bit Depth & Space | ICC Profile | EXIF / XMP / ImageDescription |
|---|---|---|---|---|
| `jpeg` | `jpeg/frame_NN.jpg` | 8-bit sRGB (RGB or Luma), q=92 | sRGB ICC (RGB only; **none** on 1-ch grey) | APP1 EXIF (`ImageDescription`, `ISOSpeedRatings`) + APP1 XMP (`dc:description`, `dc:subject`, `exif:ISOSpeedRatings`) |
| `tiff` | `tiff/frame_NN.tif` | 16-bit LE uncompressed, 1 strip, chunky; RGB (`spp=3, photo=2`) or Grey (`spp=1, photo=1`) | Tag `34675` sRGB ICC (RGB only; **none** on 1-ch grey) | Tag `270` (`ImageDescription`) + Tag `700` (XMP) |
| `raw` | `raw/frame_NN.dng` + `raw/Pakon_F135_NegativeLabPro.dcp` | 16-bit LE Linear DNG (`LinearRaw`, `photo=34892`, 3-ch) | **None** (no tag `34675`) | DNG 1.4 tags + Tag `270` + Tag `700` + bundled `.dcp` |
| `nlp` | `nlp/frame_NN.tif` | 16-bit LE RGB, ProPhoto RGB (ROMM) gamma 1.8 negative | Tag `34675` ProPhoto RGB ICC | Tag `270` + Tag `700` |
| `raw_tiff` | `raw_tiff/frame_NN.tif` | 16-bit LE RGB flat-fielded raw negative | **None** | Tag `270` + Tag `700` |
| `planar` | `planar/frame_NN.raw` | 16-byte LE header + 3 planar 14-bit u16 channels | N/A | None |
| `contact` | `contact_sheet.jpg` | 8-bit sRGB JPEG, q=90 | sRGB ICC | None |

### 3.3 Format-Specific Details

#### JPEG (`jpeg/`)
- **Encoding**:
  - Rust: `jpeg-encoder` with 4:2:0 (`F_2_2`) and custom `Rgb420` 2×2 box-averaged chroma downsampling (matching `libjpeg` `h2v2_downsample`, avoiding grain-aliasing chroma noise).
  - Swift: ImageIO `CGImageDestination` (`UTType.jpeg`, zero-copy `NSData(bytesNoCopy:)` provider), followed by `injectJpegMetadata` inserting APP1 EXIF, APP1 XMP (`http://ns.adobe.com/xap/1.0/\0`), and APP2 ICC (`ICC_PROFILE\0\x01\x01`) immediately after SOI / JFIF APP0.
- **16-bit → 8-bit conversion**: `v >> 8` for table renders (`Output.toU8`); `(v + 128) / 257` for PSI 2.4 / EBP float renders.

#### 16-bit Positive TIFF (`tiff/`)
- Little-endian baseline TIFF (`II*\0`), single strip, uncompressed (`Compression = 1`), `PlanarConfiguration = 1`.
- Untoned B&W (`FilmKind.bw` / `.bwc41` with `tone == .none`) writes 1-channel `BlackIsZero` (`SamplesPerPixel = 1`, `Photometric = 1`) without ICC tag `34675`. Toned B&W writes 3-channel RGB with sRGB ICC.

#### Camera-Adapted 16-bit Linear DNG (`raw/`)
Designed for Negative Lab Pro (NLP) and Adobe Camera Raw / Lightroom:
1. **Inter-frame `Dmin` (`measureInterframeDmin`)**:
   - Sorts frame row intervals; inspects inter-frame gaps `>= 6` rows wide, trimming 20% off each gap edge (`max(gap/5, 1)`) and 20% off left/right columns (`cols/5 ..< cols - cols/5`), sampling every 4th column where `4000 < v < 63000`.
   - Computes per-gap channel medians, then median across gaps. Falls back to prescan `dmin`; `nil`/`None` for slide film.
2. **Roll-Adaptive C-41 Red Density Normalization (`measureRollRedDensityScale`)**:
   - Runs for C-41 only (returns `1.0` for B&W/slide).
   - Samples the inner 80% of each frame on a `~64×64` grid (skipping pixels with any channel `>= 63000`), subtracts `RAW_BLACK` (`300`), and computes 2nd–98th percentile `log10` density spans per channel.
   - Filters frames with `refSpan = 0.5 * (spanG + spanB) >= 0.15` and `spanR >= 0.05`, takes roll medians `medR` and `medRef`, and returns:
     $$\text{redScale} = \operatorname{clamp}\!\left(\frac{0.95}{\text{medR} / \text{medRef}},\ 1.0,\ 2.2\right)$$
   - Leaves Kodak C-41 emulsions (`R / avg(G, B) ≈ 0.95–0.98`) untouched at `1.0` while restoring red contrast and R→G crosstalk on non-Kodak stocks with weaker 655 nm cyan-dye absorption (e.g. ORWO/Inoviscoat NC200).
3. **Camera-Space Linear Transform (`pakonCameraDngPixels`)**:
   - Subtracts `RAW_BLACK = 300`; normalizes to validated `base` (`4000 < base[c] < 64000`) with `BASE_HEADROOM = 0.95` (preserving 5% highlight headroom), else open-gate span `64000.0` with scale `1.0`.
   - **C-41**: Computes density $d_r = [\text{redScale}\cdot\log_{10}(\text{denom}_R / (p_R - 300)),\ \log_{10}(\text{denom}_G / (p_G - 300)),\ \log_{10}(\text{denom}_B / (p_B - 300))]$, multiplies by empirical 3×3 `PAKON_TO_CAMERA_DENSITY`:
     $$\begin{bmatrix} 0.5011 & 0.1671 & -0.0107 \\ 0.1666 & 0.4723 & 0.1775 \\ -0.0184 & -0.0710 & 1.0227 \end{bmatrix}$$
     and converts back to 16-bit linear transmittance $\text{round}(\text{clamp}(\text{scale}\cdot 10^{-d_c}, 0, 1)\cdot 65535)$ (Swift accelerates via a 65536-entry `rawLog10Lut` + `Accelerate` `vvexp2f`).
   - **B&W / Slide**: Linear scaling `scale * (p - 300) / denom` to `0..65535`.
4. **DNG IFD Tags** (sorted strictly ascending):
   - `254 NewSubfileType=0`, `256/257 W/H`, `258 BitsPerSample=[16,16,16]`, `259 Compression=1`, `262 Photometric=34892 (LinearRaw)`, `270 ImageDescription?`, `271 Make="Kodak"`, `272 Model="Pakon F-135+"`, `273 StripOffsets`, `274 Orientation=1`, `277 SamplesPerPixel=3`, `278 RowsPerStrip=H`, `279 StripByteCounts=6*W*H`, `284 PlanarConfig=1`, `305 Software="OpenPakon"`, `339 SampleFormat=[1,1,1]`, `700 XMP?`, `50706 DNGVersion=1.4.0.0`, `50707 DNGBackwardVersion=1.1.0.0`, `50708 UniqueCameraModel="Kodak Pakon F-135+"`, `50714 BlackLevel=[0,0,0]`, `50717 WhiteLevel=[65535,65535,65535]`, `50718 DefaultScale=[1,1]`, `50719 DefaultCropOrigin=[0,0]`, `50720 DefaultCropSize=[W,H]`, `50721/50722 ColorMatrix1/2` (SRATIONAL `/10000`: `CM_PAKON_CAM_D65` for C-41, `CM_PROPHOTO_D65` for B&W/slide), `50728 AsShotNeutral=[1,1,1]`, `50778 CalibrationIlluminant1=17 (StdA)`, `50779 CalibrationIlluminant2=21 (D65)`, `50829 ActiveArea=[0,0,H,W]`.
5. **Bundled Camera Profile (`raw/Pakon_F135_NegativeLabPro.dcp`)**:
   - Written automatically into `raw/` during Swift export (`Output.writePakonF135Dcp`; Rust `write_pakon_f135_dcp`).
   - Adobe DCP header `"II"` + `0x4352` (`"CR"`), `UniqueCameraModel = "Kodak Pakon F-135+"`, `ProfileName = "OpenPakon Pakon F-135+"`, `CM_PAKON_CAM_D65` for StdA/D65, linear identity `ProfileToneCurve` (`[0, 0, 1, 1]`), `ProfileEmbedPolicy = 0`, and a `90×30×1` `ProfileLookTable` (tags `50981`/`50982`) that applies a smoothstep saturation roll-off above `sat = 0.42` peaking in negative green/cyan (`145° ± 70°`, weight `0.22`) and magenta/red (`330° ± 55°`, weight `0.08`) to prevent warm highlight clipping after inversion.

#### NLP 16-bit TIFF (`nlp/`)
- `nlpNegative`: subtracts `RAW_BLACK = 300`; when `negmat` is present, evaluates exact float 3×10 polynomial density relative to `base` (0.95 headroom) or open gate (`64300`, scale `1.0`) and returns linear transmittance; without `negmat`, linearly scales `(p - 300) / denom`.
- Encodes with ProPhoto RGB (ROMM) transfer curve (`16 * l` for `l < 1/512`, else `l^(1/1.8)`).
- Written as uncompressed 16-bit RGB TIFF with embedded `prophotoIccProfile` (tag `34675`) and DX metadata. (Exposed as an export format in Swift; library helper in Rust.)

#### Raw 16-bit TIFF (`raw_tiff/`)
- Direct 16-bit linear flat-fielded negative (`writeTiff16Raw`), uncompressed RGB, **no ICC profile**, optional DX `ImageDescription` + XMP. (Exposed as an export format in Swift; library helper in Rust.)

#### Planar Raw (`planar/`)
- Pakon OEM planar format (`writePlanarRaw`): 16-byte LE header `[16, width, height, 48]`, followed by contiguous R, G, then B planes of 14-bit `u16` LE counts `round(clamp((v - 300) / 4, 0, 16383))` (open gate `16000`). Round-trips cleanly through `PlanarFolder.decodePlanar`.

#### Contact Sheet (`contact_sheet.jpg`)
- **Grid layout**: Up to `6` columns (`cols = min(6, count)`), `pad = 10` px, `labelH = 26` px, dark background `#161616` (`RGB(22, 22, 22)`), label text `#E2E2E2` (`RGB(226, 226, 226)`), label `"Frame NN"` (02d) under each cell.
- **Cell geometry**: Long side `480` px; aspect ratio is the **median aspect** of all frames after applying each frame's `sheetTurn` (`Orient.sheetTurn` undoes 90°/270° quarter-turns while keeping 180° turns and flips, preserving how frames lie on the negative strip). Each thumbnail is aspect-fitted and centred within its cell.
- **In-memory 480 px thumbnails (Swift)**: During `exportFrames`, `Output.contactThumbnailCGImage(fromRGB8:maxPx:480)` box-averages each rendered 8-bit frame in memory to a compact `CGImage`. `Output.writeContactSheet(url:thumbnails:)` composites the sheet directly via CoreGraphics + CoreText (`Helvetica` 15 pt) and encodes quality-90 sRGB JPEG — avoiding disk writes/re-decodes and allowing Contact Sheet export even when `.jpeg` is disabled.
- **Legacy Rust**: Decodes exported `frame_NN.jpg` files in parallel (`rayon`), Lanczos3-resizes, rotates, draws labels via `ab_glyph` (`Arial.ttf` / `DejaVuSans.ttf`, falling back to built-in 5×7 bitmap glyphs), and writes quality-90 JPEG.

---

## 4. Order Directory & Workspace Management (`OrderManager` / `AppPaths`)

- **Sources**: `Sources/PakonCore/{Paths.swift,SettingsStore.swift,RollManager.swift}`, `rust/crates/pakon-web/src/{paths.rs,orders.rs,jobs.rs}`

### 4.1 Default macOS Paths (`AppPaths`)

| Path Role | Native Swift (`AppPaths.live()`) | Legacy Rust (`pakon-web`) |
|---|---|---|
| Default work folder | `~/pakon` | `~/pakon` |
| App Support / Data dir | `~/Library/Application Support/Pakon/` | `$PAKON_DATA` else `<root>/backups/` |
| Settings file | `<appSupport>/settings.json` | `<data>/settings.json` |
| Firmware load log | `<appSupport>/firmware-loads.json` | `<data>/firmware-loads.json` |
| EEPROM archives | `<appSupport>/eeprom/` | `<data>/eeprom/` (override: `PAKON_EEPROM_DIR`) |
| Light-cal cache | `<appSupport>/calcache/` | `<data>/calcache/` |
| Application log | `~/Library/Logs/Pakon/pakon.log` | stdout / stderr |
| Temp ribbon cache | `$TMPDIR/pakon` (`FileManager.temporaryDirectory`) | `/tmp/pakon_web` (`%TEMP%\pakon_web` on Windows) |
| Resource root (`profiles/`, `firmware/`, `oem/`) | `PAKON_ROOT` → `Bundle.main.resourceURL` → ancestor walk (≤10 levels) checking `profiles/` + `firmware/` | `PAKON_ROOT` → ancestor walk from exe/CWD checking `web/static/index.html` or `web/package.json` (and `Contents/Resources`) |

- **Temp cleanup (`AppPaths.clearTempDir`)**:
  - `full: true` (at start of prescan): removes all entries in `tempDir`.
  - `full: false` (at start of export): preserves `ribbon.npy`, `ir_ribbon.npy`, `ir_noise.npy` and removes everything else.

### 4.2 Sequential 6-Digit Order Numbering (`000001`)
- Scans the destination root for existing entries whose name is **exactly 6 ASCII digits** (`000001`..`999999`), taking `max + 1` formatted `%06llu`. Non-6-digit custom names (such as long lab barcodes) are ignored so they never jump the counter.
- **Delta (Rust vs. Swift)**:
  - Rust (`orders.rs`) also persists a monotonic `"next_order"` integer in `settings.json` (`max(stored, max_dir + 1)`), consuming an ID when a scan starts even if the scan fails, and treats a custom input equal to the prefilled next ID as consuming the counter.
  - Swift (`OrderManager.nextSequentialOrderURL`) computes `maxNum + 1` purely from existing directories in the target root without storing `next_order` in `settings.json`.

### 4.3 Custom Order Name Validation (`validateCustomName` / `custom_order`)
Custom order names (e.g. lab order stickers) are trimmed and validated for cross-platform folder safety:
- Blank/whitespace-only: falls back to next sequential 6-digit order (direct `validateCustomName` throws `OrderError.invalidName`).
- Maximum length: **64 characters**.
- Allowed characters: Unicode alphanumerics plus `' '`, `'-'`, `'_'`, `'.'`. Rejects `/`, `\`, `:`, `*`, `?`, `<`, `>`, `|`, `"`, control characters, etc.
- Cannot start or end with `'.'` (blocks `.hidden`, `..`, trailing dot).
- **Windows reserved names** (case-insensitive check on the stem before the first `'.'`):
  - Rejects `CON`, `PRN`, `AUX`, `NUL`, `COM1`–`COM9`, `LPT1`–`LPT9`.
  - *Minor parity note*: Rust also rejects `COM0`/`LPT0` and trims trailing spaces before the first `'.'` (`stem.trim_end()`).

### 4.4 Existing Destination Handling
- **Swift (`OrderManager.resolveOrderDirectory`)**: Defaults to `overwriteExisting: true`, reusing `<destRoot>/<baseName>` directly (and throwing `OrderError.invalidName` if a regular file occupies that path). Callers may still pass `overwriteExisting: false` to probe `<baseName>-2`, `<baseName>-3`, ... monotonically.
- **Rust (`orders.rs`)**: Creates the folder atomically via a `create_dir` loop retrying on `AlreadyExists`.

### 4.5 Stale `frame_*` Cleanup (`cleanupStaleFrames`)
Before writing exports into an order directory (e.g. re-exporting a roll with fewer frames):
- **Swift (`OrderManager.cleanupStaleFrames(in:formats:)`)**: When `formats` is provided (default during app export), removes `frame_*` entries only inside the selected format subdirectories (`jpeg`, `tiff`, `raw`, `nlp`, `raw_tiff`, `planar`) and removes `contact_sheet.jpg` only when `.contact` is selected—preserving other previously exported formats and non-`frame_*` files (e.g. `notes.txt`, `Pakon_F135_NegativeLabPro.dcp`). Passing `formats: nil` cleans all six subdirectories and `contact_sheet.jpg`.
- **Rust (`pakon-web/src/jobs.rs::save_frames`)**: Deletes `frame_*.<ext>` only within the specific format subfolder being saved.

### 4.6 Export Destination Root Override
- **Swift (`AppSettings` + `AppState.setExportDir` + `RollManager.runExport`)**:
  - `AppSettings.exportDir: String?` allows configuring a persistent export root separate from `workDir` (`resolvedExportDir` falls back to `resolvedWorkDir` when nil/blank; `hasCustomExportDir` compares standardized URLs). Both `ExportView` and `SettingsView` mutate it via `AppState.setExportDir(_:)`, which normalizes selecting `resolvedWorkDir` back to `nil`.
  - Every export resolves uniformly to `<Export Directory>/<Order Name>` (or `<Export Directory>/<000001>` when blank) via `OrderManager.resolveOrderDirectory(..., overwriteExisting: true)`.
  - `RollManager.runExport(requestedOrderName:formats:destinationRoot:)` additionally accepts a per-export `destinationRoot` override.
- **Rust (`Settings::export_dir`)**:
  - Single `work_dir` setting: if the `.raw` file lives inside a subdirectory of `work_dir` (its scan order folder), exports save directly into that order folder; otherwise exports save into `<work_dir>/<raw_stem>`.
