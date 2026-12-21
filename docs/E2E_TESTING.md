# End-to-End Scanner Testing & Live USB Recording

OpenPakon separates all hardware access behind `ScannerTransport` ([ScannerTransport.swift](../Sources/PakonCoreScanner/ScannerTransport.swift)) and `PakonLink` ([Link.swift](../Sources/PakonScan/Link.swift)), so the **real headless app stack** (`AppState` → `ScannerManager` → `RollManager`) and SwiftUI views can be driven end-to-end against:

1. A **virtual F-135+ simulator** (`VirtualScannerTransport` / `VirtualPakonLink` in `PakonTestSupport`)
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

## Test Targets & Makefile Shortcuts

The test suite is split into 8 focused targets (`PakonSidecarTests`, `PakonProtoTests`, `PakonUSBTests`, `PakonScanTests`, `PakonImageTests`, `PakonCoreTests`, `PakonUITests`, `PakonE2ETests`) backed by `PakonTestFixtures` and headless `PakonTestSupport`:

- `make test` — run all 8 targets (debug)
- `make test-unit` — fast headless unit tests (skips `PakonUITests` and `PakonE2ETests`)
- `make test-ui` — offscreen UI rendering, theme matrix, and shortcut contract tests (`PakonUITests`)
- `make test-e2e` — headless virtual-scanner end-to-end tests (`PakonE2ETests`)
- `make test-release` — full suite in release (`-O`) mode

## Running the Headless E2E Tests

```bash
make test-e2e
# or:
swift test --disable-xctest --enable-swift-testing --filter PakonE2ETests
```

`ScannerE2ETests` (`Tests/PakonE2ETests/ScannerE2ETests.swift`) is strictly headless (no SwiftUI/AppKit screenshots, no Desktop paths) and contains:

1. **`fullAppLifecycleVirtualScannerE2E`** (always runs in CI)
   - Uses the real `test/fixtures/eeprom/F135plus-16402` archive, `test/fixtures/dx/pakon_scan.hex` DX blocks, and a fast synthetic 2-frame Base-16+IR stream (`paceChunkDelayMs: 0`).
   - Records the full virtual session to `wire.jsonl` + `image.bin`, drives Cold → Firmware → Warm → Scan → Process → Export, and then **replays** the exact recorded trace strictly through `ReplayScannerTransport` to verify byte-identical output.
2. **`realRecordedScannerSessionE2E`** (opt-in via env var)
   - Looks for `PAKON_REAL_CAPTURE_DIR` pointing at a recorded capture directory with `manifest.json`.
   - When set, replays the real USB capture through the headless app stack.
   - Example:
     ```bash
     PAKON_REAL_CAPTURE_DIR="$HOME/pakon-captures/f135plus-live" \
       swift test --disable-xctest --enable-swift-testing --filter realRecordedScannerSessionE2E
     ```

## Theme Matrix & Documentation Screenshots

### All 6 Themes (`UIScreenshotTests.renderAllSixThemes`)
Lives in `Tests/PakonUITests/UIScreenshotTests.swift`. Renders both **Settings** and **Adjust** across every `AppTheme` (`Kodak`, `Fuji`, `Noritsu`, `Windows XP`, `Ilford`, `CineStill`), matching each theme's light/dark appearance and asserting palette-relative luminance/stddev contrast checks. PNG snapshots are only written when `PAKON_THEME_SNAPSHOT_DIR` is set:

```bash
PAKON_THEME_SNAPSHOT_DIR=/tmp/pakon-theme-snapshots \
  swift test --disable-xctest --enable-swift-testing --filter renderAllSixThemes
```

### Optional UI Snapshot Captures (`UIScreenshotTests`)
All snapshots are opt-in and only written to disk when the corresponding env var is set:

```bash
# Capture all 8 screen states across all 6 spaces (Dark Mode host)
PAKON_UI_SNAPSHOT_DIR=/tmp/pakon-ui-snapshots \
  swift test --disable-xctest --enable-swift-testing --filter renderAllScreensWithMockScanner

# Capture Settings & Adjust across all 6 AppThemes
PAKON_THEME_SNAPSHOT_DIR=/tmp/pakon-theme-snapshots \
  swift test --disable-xctest --enable-swift-testing --filter renderAllSixThemes
```
