# End-to-End Scanner Testing & Live USB Recording

OpenPakon separates all hardware access behind `ScannerTransport` ([ScannerTransport.swift](../Sources/PakonCoreScanner/ScannerTransport.swift)) and `PakonLink` ([Link.swift](../Sources/PakonScan/Link.swift)), so the **real headless app stack** (`AppState` → `ScannerManager` → `RollManager`) and SwiftUI views can be driven end-to-end against:

1. A **virtual F-135+ simulator** (`VirtualScannerTransport` / `VirtualPakonLink` in `PakonTestSupport`)
2. A **recorded real USB wire session** (`ReplayScannerTransport` / `ReplayingPakonLink`)
3. A **live physical scanner with recording enabled** (`LiveUSBTransport` + `RecordingPakonLink`)

---

## Trace Format

Every recorded session lives in a directory containing three files:

- `manifest.json` — session metadata (`version`, `recordedAt`, `scannerModel`, `serial`, `coldDetected`, `firmwareLoaded`, `firmwareSource`, `eepromArchived`, `imageTruncated`, ordered `actions` with scan settings and expected `.raw` byte count + SHA-256, `notes`)
- `wire.jsonl` — newline-delimited JSON of every transport/protocol call (`open`, `close`, `firmware` [synthetic marker on load success], `control`, `sendCmd`, `recvCmd`, `startImageStream`, `recvImage`, `stopImageStream`), including timestamps, hex-encoded TX/RX bytes, byte offsets into `image.bin`, and any thrown `ScanError`
- `image.bin` — raw concatenated EP `0x86` image bytes referenced by `(offset, len)` from `wire.jsonl`

> **Note:** Starting a new recording into an existing `PAKON_RECORD_DIR` cleanly truncates `wire.jsonl` and `image.bin` before writing, so retries never concatenate stale wire events.

---

## Capturing a Real Live Session

First, make sure `dist/macos/Pakon.app` is built from current `HEAD`:

```bash
make release
# (or `make debug` for faster local iteration)
```

Then launch the built executable **directly** (do **not** use `PAKON_RECORD_DIR=... open -a ...`, because macOS LaunchServices drops shell-prefixed environment variables; if you want `open`, pass `open -n --env PAKON_RECORD_DIR=... -a ./dist/macos/Pakon.app`):

```bash
PAKON_RECORD_DIR="$HOME/pakon-captures/f135plus-live" \
  ./dist/macos/Pakon.app/Contents/MacOS/Pakon
```

Verify the red **`Recording USB trace → ...`** banner appears at the top of the **Scan** view before loading firmware or feeding film.

### Clean State Isolation (Automatic)

When `PAKON_RECORD_DIR` is set, `AppPaths.live()` automatically isolates `appSupportDir` (EEPROM archive, calibration cache, settings) to a clean temporary directory while still saving your scanned `.raw` into `~/pakon` (override with `PAKON_WORK_DIR`). That guarantees your golden capture records the full 4-section EEPROM read and full calibration even if your Mac already has an archive in `~/Library/Application Support/Pakon/`.

- Override the app-support location explicitly with `PAKON_APP_SUPPORT_DIR=/path/to/dir`.
- Opt into using your live `~/Library/Application Support/Pakon` during recording with `PAKON_RECORD_USE_LIVE_STATE=1` (note: captures recorded against pre-existing EEPROM/CalCache won't replay in a clean temp dir).

### Wire-Inspection-Only Size Cap

If you only want a wire trace for debugging (not replay), you can cap `image.bin` (in MB):

```bash
PAKON_RECORD_DIR="$HOME/pakon-captures/f135plus-debug" \
PAKON_RECORD_MAX_IMAGE_MB=64 \
  ./dist/macos/Pakon.app/Contents/MacOS/Pakon
```

> **Warning:** Truncated traces set `imageTruncated: true` in `manifest.json` and **cannot** be replayed. Do **not** set `PAKON_RECORD_MAX_IMAGE_MB` when capturing a golden E2E fixture.

### Recommended Golden Capture Sequence

For a fast, repeatable, comprehensive end-to-end fixture, use a **2–3 frame test strip** (C-41, Base 16 + IR):

1. Power on the scanner in **cold bootloader** mode (`0f05:f235`) and launch with `PAKON_RECORD_DIR` set.
2. Confirm the **`Recording USB trace`** banner is visible in the **Scan** view.
3. Load firmware from the **Scan** view (`PknLdr.hex` + `Pakon7.hex`).
4. Wait for warm re-enumeration (`0f05:f135`), automatic `openCheck`, and 4-section EEPROM archive.
5. Leave **Strip Mode (cut film) OFF** (a single 2–3 frame strip finishes automatically via 24 trailing open-gate chunks in standard roll mode; Strip Mode requires clicking Stop or a 300 s timeout, which is not replayable by `realRecordedScannerSessionE2E`).
6. Run the **2–3 frame scan** (with IR enabled) through lamp warmup, full calibration, end-of-roll detection, teardown, and eject — **do not click Stop**.
7. Quit the app cleanly (`⌘Q`) so `applicationShouldTerminate` flushes `manifest.json`, `wire.jsonl`, and `image.bin`.

> **Tip:** Avoid committing large full-roll `image.bin` files into git. Keep captures outside the repo and pass `PAKON_REAL_CAPTURE_DIR`, or use a 2–3 frame strip.

---

## Replaying a Capture in the Live App UI

You can launch the real macOS app against any recorded capture with no scanner attached (`AppPaths.live()` automatically isolates app support & work dir so replay starts cleanly):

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

`ScannerE2ETests` (`Tests/PakonE2ETests/ScannerE2ETests.swift`) is strictly headless (no SwiftUI/AppKit screenshots, no Desktop paths) and covers:

1. **`fullAppLifecycleVirtualScannerE2E`** (always runs by default)
   - Uses `test/fixtures/eeprom/F135plus-16402`, `test/fixtures/dx/pakon_scan.hex` DX blocks, and a synthetic 2-frame Base-16+IR stream.
   - Records Cold → Firmware → Warm → EEPROM → Scan to `wire.jsonl` + `image.bin`, verifies manifest metadata (model, serial, expected raw byte count & SHA-256) and DX sidecar, **replays** strictly through `ReplayScannerTransport` asserting byte-identical output and full trace exhaustion, then runs Prescan → Autoframe → Preview → Auto Grade + Adjust → Sidecar close/reload round-trip → JPEG + Contact Sheet export.
2. **`realRecordedScannerSessionE2E`** (opt-in via `PAKON_REAL_CAPTURE_DIR`)
   - Replays the entire recorded cold/firmware/warm/EEPROM lifecycle and every recorded action (`readEeprom`, `calibrate`, `scan`, `eject`) in `manifest.json` with strict wire matching, verifies exact raw byte count & SHA-256 and full trace exhaustion, and drives prescan → preview → adjust → JPEG + contact sheet export.
   - Example:
     ```bash
     PAKON_REAL_CAPTURE_DIR="$HOME/pakon-captures/f135plus-live" \
       swift test --disable-xctest --enable-swift-testing --filter realRecordedScannerSessionE2E
     ```
3. **Deterministic timing & transport contracts**: `lampWarmupAndEjectTailRecordReplayDeterminism`, `replayTransportAndPathsIsolationContracts`.
4. **EEPROM & multi-scanner safety**: `partialAndTruncatedEepromReadsDoNotArchive` (manual + `autoCheck`), `multiScannerSwapSelectsArchivePerSerial`, `warmScannerWithUnknownSerialRefusesFallbackArchive`.
5. **Wave 1 hardware fault-injection suite**: `midScanUnplugTransitionsToDisconnected`, `stripWaitDeadUsbAbortsFast`, `partialTeardownFailureStopsMotorAndSkipsEjectTail`, `ejectFilmMidEjectUnplugFailsImmediately`, `stopActiveOperationInvokesStopImageStream`, `runawayScanStopsAtMaxBytesCap`.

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
# Capture screen states across all 6 spaces + minimum window size (Dark Mode host)
PAKON_UI_SNAPSHOT_DIR=/tmp/pakon-ui-snapshots \
  swift test --disable-xctest --enable-swift-testing --filter renderAllScreensWithMockScanner

# Capture Settings & Adjust across all 6 AppThemes
PAKON_THEME_SNAPSHOT_DIR=/tmp/pakon-theme-snapshots \
  swift test --disable-xctest --enable-swift-testing --filter renderAllSixThemes
```
