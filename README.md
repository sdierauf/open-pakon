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
<summary>More screenshots (Adjust &amp; Export views)</summary>

<p align="center"><strong>Adjust</strong> — Roll grid, per-frame colour/density controls with keyboard shortcuts, sharpening, and orientation.</p>

<p align="center">
  <img src="docs/images/adjust.jpg" alt="OpenPakon for macOS Adjust view showing a 21-frame panoramic 35mm colour roll">
</p>

<p align="center"><strong>Export</strong> — JPEG, 16-bit TIFF, camera-adapted Linear DNG, and contact sheet output.</p>

<p align="center">
  <img src="docs/images/export.jpg" alt="OpenPakon for macOS Export view showing formats and contact sheet preview">
</p>

</details>

## About this port

This is a native macOS port of [OpenPakon](https://github.com/jorshhh/open-pakon), originally created by **Jorge Rangel** ([@jorshhh](https://github.com/jorshhh)).

All of the hard work—reverse-engineering the USB protocol, light calibration, EEPROM layout, framing, Kodak colour science, and designing the minilab workflow—comes from Jorge and the upstream OpenPakon contributors. If you need Windows, Linux, or the original cross-platform Rust + Vue app (including Unicorn emulation of Kodak's original Windows DLLs), grab the upstream project at [github.com/jorshhh/open-pakon](https://github.com/jorshhh/open-pakon) or [openpakon.com](https://openpakon.com).

This fork drops the cross-platform webview/HTTP/Rust layering and rewrites the app directly in Swift for macOS 14+, using Apple's own frameworks (SwiftUI, IOKit, Metal, Accelerate, ImageIO) with zero third-party packages and no Windows DLLs or x86 emulation.

A few opinionated choices here:

- **Apple Silicon first.** Digital ICE, 3D LUT colour rendering, and NRA noise reduction run on Metal; decoding, flat-fielding, and DNG conversion use Accelerate/SIMD. Exporting a 36-frame roll with ICE takes around a second.
- **Max resolution only.** Scanning and calibration always run at Base 16 (2000 px). Older Base 4 and Base 8 `.raw` files still open and process fine.
- **Native scene balance.** Instead of emulating Kodak's 32-bit `PakonIMAu.dll`, scene balance runs natively in Swift alongside PSI 3, PSI 3 Premium, PSI 2.4 (65³ CMM + EBP), E-6 slide, and B&W paths.
- **Linear DNGs ready for Negative Lab Pro.** Exports camera-adapted 16-bit Linear DNGs with inter-frame Dmin, roll-adaptive C-41 red normalization, optional ±24 px borders, and a bundled `.dcp` profile—plus JPEGs, 16-bit TIFFs, and contact sheets to whatever export folder you choose.

## Supported scanners

| Scanner | Status |
|---|---|
| **Kodak Pakon F-135+** | Tested on hardware (firmware load, EEPROM backup, calibration, Base 16 + IR scans, DX reading, tail eject). |
| **Kodak Pakon F-135** | Supported via the upstream protocol, calibration math, and EEPROM fixtures. |
| F-235, F-335 | Not supported—different hardware inside. |

## Building and running

Requires **macOS 14 (Sonoma)** or later and Xcode or Apple Command Line Tools (`swift` 6.0+).

```bash
make               # Build dist/macos/Pakon.app
make run           # Build and open Pakon.app
make install       # Build and copy to /Applications/Pakon.app
make test          # Run the test suite
make clean         # Remove build output
```

You can override the bundle version with `make VERSION=0.2.0`.

## Using the app

1. **Connect and load firmware.** Plug in your F-135 or F-135+ over USB and power it on. On a cold boot (`0F05:F235`), open **Scan** and click **Load Bundled Firmware** (`PknLdr.hex` + `Pakon7.hex`). The first time Pakon sees your scanner warm, it backs up your factory EEPROM to `~/Library/Application Support/Pakon/eeprom/`—keep a copy of that folder somewhere safe.
2. **Scan.** Pick your film type (`C-41`, `B&W` with optional Chromogenic C-41 / XP2 mode, or `Slide`), toggle IR dust removal or strip mode if needed, and click **Start Scan**. Let it finish calibrating before feeding the film.
3. **Process and frame.** Once scanned (or after opening/dropping any `.raw` file or planar folder), pick your frame format, colour engine, and ICE setting in **Process**, then verify or tweak the crop boxes in **Frames**. Boxes are saved alongside the `.raw` in `<raw>.json`.
4. **Adjust.** View the whole roll or 4/2/1-up, select one or multiple frames (`Shift`-click, `Cmd`-click, `Cmd+A`), adjust colour/density/contrast/saturation/sharpness/orientation, or press **Hold: Original** for an instant before/after.
5. **Export.** Give the order a name (or leave it blank for `000001`, `000002`, …), change the destination folder if you want it outside `~/pakon`, pick your formats, and export.

## Where files live

| What | Path |
|---|---|
| Default scan & work folder | `~/pakon` |
| Settings, EEPROM backups, cal cache & firmware history | `~/Library/Application Support/Pakon/` |
| Log file | `~/Library/Logs/Pakon/pakon.log` |
| Scratch ribbon cache (cleared on launch/quit) | `$TMPDIR/pakon` |

## Documentation

The component specs derived from the original Rust + Vue codebase live in [`docs/spec/`](docs/spec/README.md):

- [`01-hardware-usb-scan.md`](docs/spec/01-hardware-usb-scan.md) — protocol, EEPROM, cal cache, IOKit USB, calibration & scan loop
- [`02-imaging-pipeline.md`](docs/spec/02-imaging-pipeline.md) — decode, flat-field, framing, Metal Digital ICE, colour engines & Ansel stages
- [`03-sidecar-roll-export.md`](docs/spec/03-sidecar-roll-export.md) — `.raw.json` sidecar, `.npy` cache, Linear DNG / TIFF / JPEG / contact sheet & orders
- [`04-app-ui-workflows.md`](docs/spec/04-app-ui-workflows.md) — SwiftUI architecture and 7-space workflow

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
