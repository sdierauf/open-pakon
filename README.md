<p align="center">
  <img src="brand/logo.png" width="142" alt="Pixel-art drawing of the Pakon F-135 scanner">
</p>

<h1 align="center">OpenPakon for macOS</h1>

<p align="center">
  Native macOS software for Kodak Pakon F-135 and F-135+ film scanners.<br>
  A Swift / SwiftUI / Metal port of <a href="https://github.com/jorshhh/open-pakon"><b>Jorge Rangel's OpenPakon</b></a>.
</p>

<p align="center">
  <img src="docs/images/scan.jpg" alt="OpenPakon for macOS Scan view with live panoramic strip preview">
</p>

<details>
<summary>More screenshots (Home, Frames, Adjust, Export &amp; Settings views)</summary>

<p align="center"><strong>Home</strong> — Work folder bar, nested roll &amp; planar folder discovery with contact sheet thumbnails, and recent export orders.</p>

<p align="center">
  <img src="docs/images/home.jpg" alt="OpenPakon for macOS Home view showing the Work Folder bar, nested rolls, and recent export orders">
</p>

<p align="center"><strong>Frames</strong> — Auto-detected roll-consistent frame widths with 1-row edge refinement, horizontal-only drag handles, and Option-drag ripple shift.</p>

<p align="center">
  <img src="docs/images/frames.jpg" alt="OpenPakon for macOS Frames view showing the 35-frame Opticolor Saastal roll strip">
</p>

<p align="center"><strong>Adjust</strong> — Full native resolution Metal-accelerated previews, roll grid, per-frame colour/density controls with keyboard shortcuts, sharpening, and orientation.</p>

<p align="center">
  <img src="docs/images/adjust.jpg" alt="OpenPakon for macOS Adjust view showing the improved 35-frame Opticolor Saastal colour roll">
</p>

<p align="center"><strong>Export</strong> — JPEG, 16-bit TIFF, camera-adapted Linear DNG with sequential capture timestamps, and contact sheet output.</p>

<p align="center">
  <img src="docs/images/export.jpg" alt="OpenPakon for macOS Export view showing formats and contact sheet preview for the 35-frame Opticolor Saastal roll">
</p>

<p align="center"><strong>Settings</strong> — 6 analog &amp; classic themes, workspace/export directories, EEPROM backups, calibration cache, and live debug logs.</p>

<p align="center">
  <img src="docs/images/settings.jpg" alt="OpenPakon for macOS Settings view showing the 6-theme swatch grid and diagnostics">
</p>

</details>

## About this port

This is a native macOS port of [OpenPakon](https://github.com/jorshhh/open-pakon), originally created by **Jorge Rangel** ([@jorshhh](https://github.com/jorshhh)).

All of the hard work—reverse-engineering the USB protocol, light calibration, EEPROM layout, framing, Kodak colour science, and designing the minilab workflow—comes from Jorge and the upstream OpenPakon contributors. If you need Windows, Linux, or the original cross-platform Rust + Vue app (including Unicorn emulation of Kodak's original Windows DLLs), grab the upstream project at [github.com/jorshhh/open-pakon](https://github.com/jorshhh/open-pakon) or [openpakon.com](https://openpakon.com).

This fork drops the cross-platform webview/HTTP/Rust layering and rewrites the app directly in Swift for macOS 14+, using Apple's own frameworks (SwiftUI, IOKit, Metal, Accelerate, ImageIO) with zero third-party packages and no Windows DLLs or x86 emulation.

A few opinionated choices here:

- **Apple Silicon first.** Digital ICE, 3D LUT colour rendering, and NRA noise reduction run on Metal; **Adjust** renders full native scanner resolution previews with Metal GPU acceleration (post-NRA caching + GPU unsharp/LUT finishing), while decoding, flat-fielding, and DNG conversion use Accelerate/SIMD. Exporting a 36-frame roll with ICE takes around a second.
- **Max resolution only.** Scanning and calibration always run at Base 16 (2000 px). Older Base 4 and Base 8 `.raw` files still open and process fine.
- **Smarter auto-framing & roll discovery.** Auto-framing detects roll-consistent frame widths with 1-row edge refinement, and **Home** automatically discovers both top-level `.raw` files and depth-1 nested roll & planar folders with attached export pills and contact sheet thumbnails.
- **Native scene balance & roll-adaptive colour.** Instead of emulating Kodak's 32-bit `PakonIMAu.dll`, scene balance runs natively in Swift alongside PSI 3, PSI 3 Premium, PSI 2.4 (65³ CMM + EBP), roll-adaptive C-41 red normalization (for low-red-slope emulsions like Opticolor 200), E-6 slide, and B&W paths.
- **Linear DNGs ready for Negative Lab Pro.** Exports camera-adapted 16-bit Linear DNGs with inter-frame Dmin, roll-adaptive C-41 red normalization, optional ±24 px borders, a bundled `.dcp` profile, and sequential EXIF/XMP/filesystem capture timestamps so Lightroom and Negative Lab Pro preserve exact frame order—plus JPEGs, 16-bit TIFFs, and contact sheets.
- **6 analog & classic themes.** Built-in light and dark palettes (**Kodak**, **Fuji**, **Noritsu**, **Windows XP**, **Ilford**, and **CineStill**) with explicit color tokens immune to macOS host appearance overrides.

## Supported scanners

| Scanner | Status |
|---|---|
| **Kodak Pakon F-135+** | Tested on hardware (firmware load, EEPROM backup, calibration, Base 16 + IR scans, DX reading, tail eject). |
| **Kodak Pakon F-135** | Supported via the upstream protocol, calibration math, and EEPROM fixtures. |
| F-235, F-335 | Not supported—different hardware inside. |

## Building and running

Requires **macOS 14 (Sonoma)** or later and Xcode or Apple Command Line Tools (`swift` 6.0+).

```bash
make               # Build optimized dist/macos/Pakon.app (fast incremental -O)
make release       # Build full WMO release dist/macos/Pakon.app
make run           # Build and open Pakon.app
make install       # Build and copy to /Applications/Pakon.app
make test          # Run the test suite
make clean         # Remove build output
```

You can override the bundle version with `make VERSION=0.2.0` or the build config with `make CONFIG=release` / `CONFIG=debug`.

## Using the app

For a full visual walkthrough, theme gallery, and keyboard shortcut reference, see the **[User Guide](docs/USER_GUIDE.md)**.

OpenPakon uses a streamlined 6-space workflow (`Home → Scan → Frames → Adjust → Export → Settings`):

1. **Home (`⌘1`).** Browse top-level `.raw` scans, depth-1 nested roll subfolders, and planar RAW folders, or drag and drop / press `⌘O` to open any roll. Check **Recent Export Orders** or jump straight back into your active roll.
2. **Scan (`⌘2`).** Plug in your F-135 or F-135+ over USB and power it on. On a cold boot (`0F05:F235`), click **Load Bundled Firmware** (`PknLdr.hex` + `Pakon7.hex`)—Pakon automatically backs up your factory EEPROM to `~/Library/Application Support/Pakon/eeprom/` the first time it sees your scanner warm. Pick your film type (`C-41`, `B&W`, or `Slide`), toggle **Scratch Removal** (reads *"only for C-41 B&W"* when B&W is selected) or strip mode if needed, and click **Start Scan**.
3. **Frames (`⌘3`).** Scanning or opening a roll flows directly into **Frames** (no separate Process step). Switch film type, format (`Full`, `Half`, `Panorama`), or **Edge Inset**, click **Auto-Frame** to run roll-consistent width detection and 1-row edge refinement, drag horizontally or `⌥`-drag to ripple-shift frames, zoom with `−` / `+` / `0`, and press `↩` for Adjust. Crops save to `<raw>.json`.
4. **Adjust (`⌘4`).** Inspect full native resolution Metal-accelerated previews (with automatic Digital ICE scratch removal when IR is present) in **Roll** / **4** / **2** / **1**-Up views, multi-select frames (`Shift`-click, `⇧`+arrows, `Cmd`-click, `Cmd+A`), press **`↩`** / **`Esc`** to drill into 1-Up and back, copy/paste grades (`⌘C`/`⌘V`, or `⌥⌘V` for colour only), toggle **Original** (`Space` or `\`), apply **Auto Grade** (`⇧A` / `⌥⌘A`) with 5 lab flavors (**Pakon**, **Frontier**, **Noritsu**, **NLP**, **Carmencita**), use **Loupe 100% (`Z`)**, **Clip (`J`)**, or **WB Dropper (`I`)** in 1-Up, nudge colour/density/contrast/saturation with upper-row `+` / lower-row `−` (`a/q`, `s/w`, `d/e`, `f/r`, `g/t`, `h/y`), and set roll-wide colour engine / Colour Lock / Anchor black point.
5. **Export (`⌘5`).** Give the order a name (or leave blank for `000001`, `000002`, …), optionally export straight into a roll's subfolder, review the dry-run destination preview and contact sheet banner, pick JPEG/TIFF/Linear DNG/Scratch Removal/Contact Sheet (plus Advanced Formats), and press **`⌘↩`** to export with sequential capture timestamps.
6. **Settings (`⌘6` / `⌘,`).** Pick any of the 6 themes (**Kodak**, **Fuji**, **Noritsu**, **Windows XP**, **Ilford**, **CineStill**), change work/export folders, toggle audio cues or batch scan mode, inspect EEPROM backups, clear the calibration cache, or view live debug logs.

## Where files live

| What | Path |
|---|---|
| Default scan & work folder | `~/pakon` |
| Settings, EEPROM backups, cal cache & firmware history | `~/Library/Application Support/Pakon/` |
| Log file | `~/Library/Logs/Pakon/pakon.log` |
| Scratch ribbon cache (cleared on launch/quit) | `$TMPDIR/pakon` |

## Documentation

Start with the **[User Guide](docs/USER_GUIDE.md)** for day-to-day workflows, screenshots, themes, and keyboard shortcuts.

The component specs derived from the original Rust + Vue codebase live in [`docs/spec/`](docs/spec/README.md):

- [`01-hardware-usb-scan.md`](docs/spec/01-hardware-usb-scan.md) — protocol, EEPROM, cal cache, IOKit USB, calibration & scan loop
- [`02-imaging-pipeline.md`](docs/spec/02-imaging-pipeline.md) — decode, flat-field, framing, Metal Digital ICE, colour engines & Ansel stages
- [`03-sidecar-roll-export.md`](docs/spec/03-sidecar-roll-export.md) — `.raw.json` sidecar, `.npy` cache, Linear DNG / TIFF / JPEG / contact sheet & orders
- [`04-app-ui-workflows.md`](docs/spec/04-app-ui-workflows.md) — SwiftUI architecture and 6-space workflow

Upstream's hardware reverse-engineering docs are also right here in [`docs/`](docs/): [`PROTOCOL.md`](docs/PROTOCOL.md), [`REGISTERS.md`](docs/REGISTERS.md), [`EEPROM.md`](docs/EEPROM.md), [`SCANNER_FAMILY.md`](docs/SCANNER_FAMILY.md), [`IMAGING.md`](docs/IMAGING.md), and [`SLIDE_ICE.md`](docs/SLIDE_ICE.md).

## Credits

- **Jorge Rangel** ([`jorshhh/open-pakon`](https://github.com/jorshhh/open-pakon)) — creator of OpenPakon, who did the protocol reverse engineering, calibration and scan driver, imaging pipeline, colour science, documentation, and original Rust/Vue application this port is built from.
- **Ali Bosworth** ([`alibosworth/pakon-reference`](https://github.com/alibosworth/pakon-reference), CC BY 4.0) — public hardware reference for the F-X35 family, DX barcode layout, EEPROM layout and safety rules, and F-135+ serial 16402 captures (`resources/f135plus/`).
- **Mats Fagerberg** ([`@thetalkingdrum`](https://github.com/thetalkingdrum)) — F-135 serial 2233 EEPROM fixture, nkscan Digital ICE pointer, contrast fix, and the PSI 2.4 colour engine / EBP port.
- **Digital ICE** — ported via upstream OpenPakon from [nkscan](https://github.com/activexray/nkscan) (`src/dust.rs`, MIT OR Apache-2.0, © the nkscan authors), implementing the pipeline documented by [openICE](https://github.com/a6o/openICE) (a6o, GPL-3.0).
- **Kai Kaufman** ([`ktkaufman03/FX35`](https://github.com/ktkaufman03/FX35)) — open-source FX35 Windows driver carrying the OEM Intel HEX firmware (`firmware/README.md`) and F-135+ capture logging.
- **Kodak / Pakon** — original F-X35 software (`TLB.dll` reverse-engineered for interoperability); the plain-text data tables under `oem/ansel/` and ICC profiles under `profiles/` (© Eastman Kodak Company) are third-party files used as-is.

## License

Free and open source under the **GNU Affero General Public License, version 3 or later (`AGPL-3.0-or-later`)**, matching upstream OpenPakon. Full license text is in [`LICENSE`](LICENSE); copyright, modification, and third-party notices are in [`NOTICE`](NOTICE).

The firmware under `firmware/`, Kodak tables under `oem/`, ICC profiles under `profiles/`, and CC BY 4.0 EEPROM fixtures under `test/fixtures/eeprom/` are third-party files with their own terms and are **not** covered by the AGPL.

Reverse-engineered and unofficial—not affiliated with or endorsed by Kodak or Pakon.
