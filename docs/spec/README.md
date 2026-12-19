# Component Specifications

These specifications document every component of OpenPakon's native macOS Swift port (`Sources/`), derived directly from Jorge Rangel's original Rust + Vue.js implementation (`jorshhh/open-pakon`) prior to removing the legacy cross-platform code from this repository.

## Specifications

1. **[01 — Hardware, Protocol, USB & Scan](01-hardware-usb-scan.md)**
   Wire framing, bus addresses, bootloader & EP0 safety invariants, 2-stage EZ-USB FX2 firmware loading, I2C `0x52` EEPROM decoding, `PKCAL001` calibration cache compatibility, native IOKit multi-URB `RingStream` transport, light calibration convergence, DX barcode decoding, strip mode, and tail eject.
2. **[02 — Imaging Pipeline & Color Science](02-imaging-pipeline.md)**
   Raw `0x86` stream decoding, 6000-word disambiguation, bit-0 marker & byte-slip recovery, trilinear CCD registration, flat-field & IR extraction, OEM `FN_iFramePictures` framing, Metal GPU-resident Digital ICE, color engines (`PSI 3`, `PSI 3 Premium`, `PSI 2.4` + EBP, E-6 Slide ROMM, B&W, Fallback), NRA/Falloff/AST/Citras/PFD stages, native FOS/SBA scene balance, and TLX click adjustments.
3. **[03 — Sidecar, Roll Orchestration & Output](03-sidecar-roll-export.md)**
   Versioned `<raw>.json` sidecar schema & legacy consolidation, `.npy` memory-mapped ribbon cache, prescan / autoframe / previewer / format-gated export lifecycle, JPEG / 16-bit TIFF / camera-adapted Linear DNG (+ bundled DCP & roll-adaptive C-41 Red density normalization) / NLP TIFF / Planar Raw / Contact Sheet encoders, and workspace / order directory management.
4. **[04 — Application Architecture & UI Workflows](04-app-ui-workflows.md)**
   Native SwiftUI single-process architecture vs. legacy `tao`/`wry`/`axum`/Vue.js layering, the 7-space operator state machine (`Home`, `Scan`, `Process`, `Frames`, `Adjust`, `Export`, `Settings`) + persistent `SpaceBar`, forced-light Neo-Brutalist theme & Dark Mode immunity, preview coalescing, and features intentionally omitted from this macOS-native port.

## Hardware Reverse-Engineering Reference Docs

The upstream hardware research documents remain alongside these specs in [`docs/`](../):
- [`PROTOCOL.md`](../PROTOCOL.md) — USB wire protocol and calibration sequences
- [`REGISTERS.md`](../REGISTERS.md) — PIC and FPGA register map
- [`EEPROM.md`](../EEPROM.md) — Per-unit calibration EEPROM layout
- [`SCANNER_FAMILY.md`](../SCANNER_FAMILY.md) — F-135 vs. F-135+ hardware differences
- [`IMAGING.md`](../IMAGING.md) — Deep-dive notes on the OEM Kodak/Pakon imaging pipeline
- [`SLIDE_ICE.md`](../SLIDE_ICE.md) — Digital ICE behaviour on E-6 slide film
