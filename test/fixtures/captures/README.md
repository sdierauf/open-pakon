# Live Scanner Capture Fixtures (Placeholder)

No live USB wire capture is checked into git. To record a 2–3 frame golden session when a physical Pakon scanner is connected (leave **Strip Mode OFF** and let the strip finish automatically without clicking Stop), follow [`docs/E2E_TESTING.md`](../../../docs/E2E_TESTING.md):

```bash
# 1. Build Pakon.app from current HEAD
make release

# 2. Launch directly with PAKON_RECORD_DIR (app support state is auto-isolated for a clean capture)
PAKON_RECORD_DIR="$HOME/pakon-captures/f135plus-live" \
  ./dist/macos/Pakon.app/Contents/MacOS/Pakon
```

This writes:

```
$HOME/pakon-captures/f135plus-live/
  manifest.json
  wire.jsonl
  image.bin
```

Then run `ScannerE2ETests.realRecordedScannerSessionE2E` against that directory without committing large `image.bin` blobs:

```bash
PAKON_REAL_CAPTURE_DIR="$HOME/pakon-captures/f135plus-live" \
  swift test --disable-xctest --enable-swift-testing --filter realRecordedScannerSessionE2E
```
