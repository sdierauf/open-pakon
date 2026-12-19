# Live Scanner Capture Fixtures (Placeholder)

This directory is the default location for a real recorded Pakon USB wire session used by `ScannerE2ETests.realRecordedScannerSessionE2E`:

```
test/fixtures/captures/f135plus-live/
  manifest.json
  wire.jsonl
  image.bin
```

No live USB wire capture is checked in yet. The next time a physical scanner is connected, follow [`docs/E2E_TESTING.md`](../../../docs/E2E_TESTING.md) to record a 2–3 frame golden session using:

```bash
PAKON_RECORD_DIR="$HOME/pakon-captures/f135plus-live" \
  ./dist/macos/Pakon.app/Contents/MacOS/Pakon
```

Then run the test directly against that folder without committing large `image.bin` blobs:

```bash
PAKON_REAL_CAPTURE_DIR="$HOME/pakon-captures/f135plus-live" \
PAKON_E2E_SNAPSHOT_DIR=/tmp/pakon-captured-snapshots \
  swift test --filter realRecordedScannerSessionE2E
```
