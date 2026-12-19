<p align="center">
  <img src="brand/logo.png" width="142" alt="Pixel-art drawing of the Pakon F-135 scanner">
</p>

<h1 align="center">OpenPakon (macOS Native Swift Port)</h1>

<p align="center">
  <b>Native macOS Swift, SwiftUI, IOKit &amp; Metal software for Kodak Pakon F-135 and F-135+ film scanners.</b><br>
  A native Apple-frameworks port of <a href="https://github.com/jorshhh/open-pakon"><b>Jorge Rangel's OpenPakon</b></a>.<br>
  macOS 14+ · Zero third-party dependencies · No Windows XP PC or virtual machine needed.
</p>

![Pakon's Frames page: a colour roll laid out as a strip, with a box around each picture](docs/images/frames.jpg)

## Upstream Credit & Provenance

This repository is a **native macOS Swift port** derived directly from **[OpenPakon](https://github.com/jorshhh/open-pakon)** by **Jorge Rangel** ([`@jorshhh`](https://github.com/jorshhh)).

All of the foundational hardware reverse engineering, USB wire protocol, calibration algorithms, EEPROM layout, framing, color science, Kodak/Pakon research (`docs/PROTOCOL.md`, `docs/IMAGING.md`, `docs/REGISTERS.md`, `docs/EEPROM.md`, `docs/SCANNER_FAMILY.md`, `docs/SLIDE_ICE.md`), and the original 7-space minilab workflow belong to Jorge Rangel and the upstream OpenPakon contributors.

If you are looking for cross-platform **Windows, Linux, or universal macOS** builds (or the original Rust + Vue.js application with Unicorn OEM DLL emulation), please visit the upstream project at **[github.com/jorshhh/open-pakon](https://github.com/jorshhh/open-pakon)** / **[openpakon.com](https://openpakon.com)**.

## What's Different in This macOS Port

- **100% Native Apple Stack:** Rewritten in Swift (`Package.swift`) linking exclusively against Apple system frameworks (`SwiftUI`, `AppKit`, `IOKit`, `Metal`, `Accelerate`, `CoreGraphics`, `ImageIO`, `ColorSync`, `CryptoKit`) — no Rust, no Node/Vue, no WebView/HTTP server layer, no libusb, no Python, no 32-bit Windows DLLs, and no Unicorn x86 emulator.
- **Direct IOKit USB & Hotplug (`CPakonIOKit` / `PakonUSB`):** Multi-URB asynchronous `ReadPipeAsyncTO` ring stream, IOKit vendor-filtered hotplug notifications, and async double-buffered scan disk writes.
- **Apple Silicon Metal & Accelerate Pipeline (`PakonImage`):**
  - Single-command-buffer GPU-resident Digital ICE (`cleanICEU16`) with pooled `.storageModePrivate` buffers and 2D tiled blurs.
  - Metal-accelerated OEM 3D-LUT color rendering (`renderOemScp`) and 2D tiled 40-tap NRA star bilateral filter.
  - Fused SIMD4 register + flat-field + IR decoding, Accelerate `vDSP`/`vForce` lead registration and DNG/NLP transforms, cache-tiled D4 orientation, and format-gated export concurrency.
  - Pure-Swift native FOS/SBA scene balance (zero-pivot IRLS grey-axis SCP + highlight-safe chroma-weighted per-frame shifts) alongside `PSI 3`, `PSI 3 Premium`, `PSI 2.4` (65³ CMM + EBP), E-6 Slide (`ColRevLut1.pf` → `romm.pf`), and B&W paths.
- **Camera-Adapted 16-bit Linear DNGs:** Includes inter-frame `Dmin`, roll-adaptive C-41 Red density normalization, optional `±24 px` raw borders along the roll, and a bundled Negative Lab Pro camera profile (`Pakon_F135_NegativeLabPro.dcp`).
- **Focused macOS Operator Workflow:**
  - Locked to **Base 16 (2000 px max sensor resolution)** for scanning and calibration (older Base 4 / Base 8 `.raw` files remain fully decodable).
  - Configurable **Export destination root** directly on the Export screen (separate from the RAW scan workspace).
  - Strictly offline/local workstation: **no telemetry, no analytics, and no auto-updater**.

## Supported Scanners

| Scanner | Status |
|---|---|
| **Kodak Pakon F-135+** | Supported and tested on hardware (firmware loading, EEPROM archival, light calibration, Base 16 + IR scanning, DX decoding, tail eject). |
| **Kodak Pakon F-135** | Supported (protocol, calibration, and fixtures ported directly from upstream OpenPakon). |
| F-235, F-335 | Not supported (different hardware architecture). |

## Requirements

- **macOS 14 (Sonoma) or later** (Apple Silicon recommended for Metal acceleration)
- Xcode or Apple Command Line Tools (`swift` 6.0+)

## Building, Testing & Packaging

### Run the Test Suite

> Note: On machines with Command Line Tools only (without full Xcode / `XCTest.framework`), pass `--disable-xctest --enable-swift-testing`.

```bash
swift test --disable-xctest --enable-swift-testing
```

For release-mode tests:

```bash
swift test -c release --disable-xctest --enable-swift-testing
```

### Build the Standalone `Pakon.app` Bundle

```bash
bash packaging/macos/build-swift.sh 0.1.0
```

This compiles the release executable, builds `AppIcon.icns` using built-in macOS `sips`/`iconutil`, bundles the SwiftPM resources, firmware HEX files, ICC profiles, Kodak data tables, `LICENSE`, and `NOTICE`, signs the bundle (using `Developer ID Application` if available, or ad-hoc locally), and verifies that only Apple system libraries are linked.

Output: `dist/macos/Pakon.app`

## Workflow Overview

1. **Connect & Load Firmware (`Scan`):** Plug in the F-135 / F-135+ via USB and switch it on. If detected in cold bootloader mode (`0F05:F235`), click **Load Bundled Firmware** (`PknLdr.hex` + `Pakon7.hex`). On first warm connection (`0F05:F135`), Pakon automatically archives your scanner's factory EEPROM to `~/Library/Application Support/Pakon/eeprom/` — keep a backup of that folder.
2. **Scan (`Scan`):** Select film type (`C-41 Color`, `B&W Silver`, `B&W C-41`, `Slide (E-6)`) and options (`IR`, `Strip Mode`, `Force Calibration`, `Skip Lamp Warmup`), then click **Start Scan**. Scans always run at **Base 16 (2000 px)**.
3. **Decode & Prescan (`Process`):** Open any `.raw` roll or Pakon planar folder (or drop it on the window), choose format (`Full`, `Half`, `Panorama`), color engine (`PSI 3`, `PSI 3 Premium`, `PSI 2.4`), and Digital ICE, then click **Process Roll**.
4. **Verify Frames (`Frames`):** Review auto-framed boxes along the horizontal strip, drag or resize individual crops, add/delete frames, or run **Auto-Frame**. Edits persist to `<raw>.json`.
5. **Adjust (`Adjust`):** Inspect the full roll or 4/2/1-up views, multi-select frames (`Click`, `Shift+Click`, `Cmd+Click`, `Cmd+A`), tweak TLX color/density/contrast/saturation/sharpness/B&W tone, orient/flip, toggle **Roll Colour Lock**, or press **Hold: Original** for instant A/B comparison.
6. **Export (`Export`):** Pick an order name (or leave blank for sequential `000001`), optionally change the export **Destination** folder, select formats (**JPEGs**, **16-bit TIFFs**, **Raw DNGs**, **Contact sheet**) and options (**Raw borders ±24 px**, **Anchor black point**), and export.

## Where Pakon Keeps Files

| Purpose | Path |
|---|---|
| Default scans & workspace folder | `~/pakon` |
| Settings, firmware load history, EEPROM archives & cal cache | `~/Library/Application Support/Pakon/` |
| Debug & hardware log | `~/Library/Logs/Pakon/pakon.log` |
| Temporary ribbon cache (cleared on startup) | `/tmp/pakon_web` |

## Documentation & Architecture Specs

- **Component Specifications ([`docs/spec/`](docs/spec/README.md)):** Derived from the original Rust + Vue.js OpenPakon implementation and updated with native macOS Swift deltas:
  - [`01-hardware-usb-scan.md`](docs/spec/01-hardware-usb-scan.md) — Protocol, EEPROM, CalCache, IOKit USB, calibration & scan state machine
  - [`02-imaging-pipeline.md`](docs/spec/02-imaging-pipeline.md) — Decode, flat-field, framing, Metal Digital ICE, color engines & Ansel stages
  - [`03-sidecar-roll-export.md`](docs/spec/03-sidecar-roll-export.md) — Sidecar `.raw.json`, `.npy` cache, Linear DNG/TIFF/JPEG/contact sheet & orders
  - [`04-app-ui-workflows.md`](docs/spec/04-app-ui-workflows.md) — SwiftUI architecture, 7-space workflows & UI invariants
- **Upstream Reverse-Engineering Docs ([`docs/`](docs/)):** [`PROTOCOL.md`](docs/PROTOCOL.md), [`REGISTERS.md`](docs/REGISTERS.md), [`EEPROM.md`](docs/EEPROM.md), [`SCANNER_FAMILY.md`](docs/SCANNER_FAMILY.md), [`IMAGING.md`](docs/IMAGING.md), [`SLIDE_ICE.md`](docs/SLIDE_ICE.md).

## Credits

This port stands directly on the work of the original OpenPakon author and community:

- **Jorge Rangel ([`jorshhh/open-pakon`](https://github.com/jorshhh/open-pakon)):** Creator and original author of OpenPakon — protocol reverse engineering, calibration & scan driver, imaging pipeline, color science, documentation, and original Rust/Vue application.
- **Ali Bosworth ([`alibosworth/pakon-reference`](https://github.com/alibosworth/pakon-reference), CC BY 4.0):** Public hardware reference for the F-X35 family, DX barcode layout, EEPROM layout/safety rules, and F-135+ serial 16402 captures (`resources/f135plus/`).
- **Mats Fagerberg ([`@thetalkingdrum`](https://github.com/thetalkingdrum)):** Base F-135 EEPROM dump fixture (serial 2233), nkscan Digital ICE pointer, contrast fix, and PSI 2.4 color engine / EBP port.
- **Digital ICE:** Derived from upstream OpenPakon's port of [nkscan](https://github.com/activexray/nkscan) (`src/dust.rs`, MIT OR Apache-2.0, © the nkscan authors), implementing the pipeline documented by [openICE](https://github.com/a6o/openICE) (a6o, GPL-3.0).
- **Kai Kaufman ([`ktkaufman03/FX35`](https://github.com/ktkaufman03/FX35)):** Open-source FX35 Windows driver carrying the OEM Intel HEX firmware (`firmware/README.md`) and F-135+ capture logging.
- **Stefan Dierauf:** Native macOS Swift/SwiftUI/IOKit/Metal port (`Sources/`, `Tests/`, `packaging/macos/build-swift.sh`) and independent `libpakon` reference.
- **Kodak / Pakon:** Original F-X35 software (`TLB.dll` reverse-engineered for interoperability); the plain-text data tables in `oem/ansel/` and ICC color profiles in `profiles/` (© Eastman Kodak Company) are third-party files used as-is.

## License

Free and open source under the **GNU Affero General Public License, version 3 or later (`AGPL-3.0-or-later`)**, in full compliance with upstream OpenPakon.

- Full license text: [`LICENSE`](LICENSE)
- Copyright notices, modification notice, and third-party terms: [`NOTICE`](NOTICE)

The scanner firmware under `firmware/`, the Kodak parameter tables under `oem/`, the Kodak ICC profiles under `profiles/`, and the CC BY 4.0 EEPROM fixtures under `test/fixtures/eeprom/` are third-party files governed by their own terms and are **not** covered by the AGPL; see [`firmware/README.md`](firmware/README.md), [`oem/README.md`](oem/README.md), [`profiles/README.md`](profiles/README.md), and [`test/fixtures/eeprom/README.md`](test/fixtures/eeprom/README.md).

## Disclaimer

Reverse-engineered and unofficial. Not affiliated with or endorsed by Kodak or Pakon.
