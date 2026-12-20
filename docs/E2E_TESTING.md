# End-to-End Scanner Testing & Live USB Recording

OpenPakon separates all hardware access behind `ScannerTransport` ([ScannerTransport.swift](../Sources/PakonCore/ScannerTransport.swift)) and `PakonLink` ([Link.swift](../Sources/PakonScan/Link.swift)), so the **real app stack** (`AppState` → `ScannerManager` → `RollManager` → SwiftUI views) can be driven end-to-end against:

1. A **virtual F-135+ simulator** (`VirtualScannerTransport` / `VirtualPakonLink`)
2. A **recorded real USB wire session** (`ReplayScannerTransport` / `ReplayingPakonLink`)
3. A **live physical scanner with recording enabled** (`LiveUSBTransport` + `RecordingPakonLink`)

---

## Trace Format

Every recorded session lives in a directory containing three files:

- `manifest.json` — session metadata (`version`, `recordedAt`, `scannerModel`, `serial`, `coldDetected`, `firmwareLoaded`, `firmwareSource`, `notes`)
- `wire.jsonl` — newline-delimited JSON of every transport/protocol call (`open`, `close`, `firmware`, `control`, `sendCmd`, `recvCmd`, `startImageStream`, `recvImage`, `stopImageStream`), including timestamps, hex-encoded TX/RX bytes, byte offsets into `image.bin`, and any thrown `ScanError`
- `image.bin` — raw concatenated EP `0x86` image bytes referenced by `(offset, len)` from `wire.jsonl`

---

## Capturing a Real Live Session (Next Time You Have the Scanner)

Launch the app with `PAKON_RECORD_DIR` set to a directory where the trace should be written:

```bash
PAKON_RECORD_DIR="$HOME/pakon-captures/f135plus-live" \
  open -a ./dist/macos/Pakon.app
```

Or run the built executable directly to see stdout/stderr alongside `pakon.log`:

```bash
PAKON_RECORD_DIR="$HOME/pakon-captures/f135plus-live" \
  ./dist/macos/Pakon.app/Contents/MacOS/Pakon
```

Optional cap on `image.bin` size (in MB):

```bash
PAKON_RECORD_DIR="$HOME/pakon-captures/f135plus-live" \
PAKON_RECORD_MAX_IMAGE_MB=256 \
  ./dist/macos/Pakon.app/Contents/MacOS/Pakon
```

### Recommended Golden Capture Sequence

For a fast, repeatable, comprehensive end-to-end fixture, use a **2–3 frame test strip** (C-41, Base 16 + IR):

1. Start the app with the scanner powered on in **cold bootloader** mode (`0f05:f235`).
2. Load firmware from the **Scan** view (`PknLdr.hex` + `Pakon7.hex`).
3. Wait for warm re-enumeration (`0f05:f135`), automatic `openCheck`, and EEPROM archive.
4. Run a **2–3 frame scan** (with IR enabled) through end-of-roll detection, teardown, and eject.
5. Quit the app cleanly so `manifest.json`, `wire.jsonl`, and `image.bin` are flushed.

> **Tip:** Avoid saving sensitive or massive full-roll `image.bin` files into git. Keep full captures outside the repo and pass `PAKON_REAL_CAPTURE_DIR`, or trim to a 2–3 frame strip.

---

## Replaying a Capture in the Live App UI

You can launch the real macOS app against any recorded capture with no scanner attached:

```bash
PAKON_REPLAY_DIR="$HOME/pakon-captures/f135plus-live" \
  ./dist/macos/Pakon.app/Contents/MacOS/Pakon
```

---

## Running the E2E Tests & Capturing Screenshots

Run the full E2E suite (saving Dark Mode PNG screenshots of every step):

```bash
PAKON_E2E_SNAPSHOT_DIR=/tmp/pakon-e2e-snapshots \
  swift test --filter ScannerE2ETests
```

`ScannerE2ETests` includes three tests:

1. **`fullAppLifecycleVirtualScannerE2EWithScreenshots`** (always runs in CI)
   - Uses the real `test/fixtures/eeprom/F135plus-16402` archive, `test/fixtures/dx/pakon_scan.hex` DX blocks, and a synthetic 2-frame Base-16+IR stream.
   - Records the full virtual session to `wire.jsonl` + `image.bin`, drives Cold → Firmware → Warm → Scan (live strip) → Process → Frames → Adjust → Export, saves `01_scan_cold.png` through `07_export_complete.png`, and then **replays** the exact recorded trace strictly through `ReplayScannerTransport` to verify byte-identical output.
2. **`realDesktopRollE2EWithScreenshots`** (runs locally when present; skips cleanly in CI)
   - Streams a compact 2–3 frame excerpt from `/Users/sdierauf/Desktop/pakon/ektar engadine/2026-12-15-16-23-scan.raw` or `/Users/sdierauf/Desktop/pakon/opticolor saastal/2026-12-15-16-45-scan.raw` (override with `PAKON_E2E_REAL_RAW=...`) using its real `.raw.json` flat-field calibration and real EEPROM archive, saving `real_01_scan_live.png` through `real_04_export.png`.
   - Reads excerpt row bounds from sidecar `crops.centres`/`crops.widths`, falling back to **`crops.boxes`** (`[r0, c0, r1, c1]` entries) when `centres`/`widths` are absent (and a fixed row window if neither is present).
3. **`realRecordedScannerSessionE2E`** (placeholder for your next live capture)
   - Looks for `PAKON_REAL_CAPTURE_DIR` or `test/fixtures/captures/f135plus-live/manifest.json`.
   - When present, replays the real USB capture through the full app stack and saves `captured_01_initial.png` through `captured_07_export.png`.
   - Example:
     ```bash
     PAKON_REAL_CAPTURE_DIR="$HOME/pakon-captures/f135plus-live" \
     PAKON_E2E_SNAPSHOT_DIR=/tmp/pakon-captured-snapshots \
       swift test --filter realRecordedScannerSessionE2E
     ```

## Theme Matrix & Documentation Screenshots

### All 6 Themes (`UIScreenshotTests.renderAllSixThemes`)
Renders both **Settings** and **Adjust** across every `AppTheme` (`Kodak`, `Fuji`, `Noritsu`, `Windows XP`, `Ilford`, `CineStill`), matching each theme's light/dark host appearance and asserting ink-contrast ratios:

```bash
PAKON_THEME_SNAPSHOT_DIR=/tmp/pakon-theme-snapshots \
  swift test --filter renderAllSixThemes
```

### Regenerating Documentation Screenshots (`docs/images/*.jpg`)
To regenerate the README and User Guide screenshots from the current UI build:

```bash
PAKON_DOC_IMAGES_DIR=docs/images \
  swift test -c release --filter regenerateDocScreenshots
```
