# Hardware, Protocol, USB & Scan Component Specification

This specification documents the hardware protocol, EEPROM layout, calibration cache, USB transport, and calibration/scan state machine across the legacy Rust crates (`rust/crates/pakon-proto/`, `rust/crates/pakon-usb/`, `rust/crates/pakon-scan/`) and the native macOS Swift port (`Sources/CPakonIOKit/`, `Sources/PakonProto/`, `Sources/PakonUSB/`, `Sources/PakonScan/`).

---

## Component & File Responsibilities

| Layer | Legacy Rust (`rust/crates/`) | Native Swift (`Sources/`) | Responsibility |
| :--- | :--- | :--- | :--- |
| **Framing & Bus** | `pakon-proto/src/frame.rs`, `lib.rs` | `PakonProto/Frame.swift` | Wire envelope `[type][count][data]`, bus addresses, reply status codes, `LEAD_ROWS = 200` |
| **Setup & Registers** | `pakon-proto/src/setup.rs` | `PakonProto/Setup.swift` | `FrameSeq` builder, `checkSafe`, `ScanMode` table, FPGA/PIC sequences, LED ceilings, panel LEDs |
| **EEPROM Decoder** | `pakon-proto/src/eeprom.rs` | `PakonProto/EEPROM.swift` | I2C `0x52` A/B section validation (CRC-32), model/serial, per-base offsets, `NegMatrix`/`PosMatrix` |
| **Calibration Cache** | `pakon-proto/src/calcache.rs` | `PakonProto/CalCache.swift` | `PKCAL001` binary record read/write, atomic save, 60 min / 20 h expiry policy |
| **Light Cal Math** | `pakon-proto/src/lightcal.rs` | `PakonProto/LightCal.swift` | Line alignment (marker/IR), column stats, dark/duty convergence, flat gain & smear |
| **DX Barcode** | `pakon-proto/src/dx.rs` | `PakonProto/DX.swift` | PICL `0x90` 30-byte sensor block parser, parity/bitfield decode, roll voting, strip ordering |
| **Firmware & HEX** | `pakon-usb/src/hex.rs`, `fw.rs` | `PakonProto/Hex.swift`, `Firmware.swift` | Intel HEX parser, 2-stage FX2 load sequence (`PknLdr.hex` + `Pakon7.hex`), `.pakfw` parser |
| **Capture Scripts** | `pakon-proto/src/script.rs`, `pakon-scan/src/replay.rs` | `PakonProto/Script.swift` | `.pakscan` parser (`O`/`M`/`C` lines) and upfront frame/control safety validator |
| **USB Transport** | `pakon-usb/src/device.rs` (`nusb`) | `CPakonIOKit/pakon_iokit.{h,c}`, `PakonUSB/{USBTypes,USBDevice,RingStream}.swift` | IOKit enumeration, EP0 control policy, bulk cmd/image I/O, multi-URB `RingStream`, hotplug |
| **Link & Commands** | `pakon-scan/src/{link,cmd,session,eeprom_read}.rs` | `PakonScan/{Link,Command,Session,EEPROMRead}.swift` | `PakonLink` abstraction, retry/busy-poll rules, `openCheck`, `setupSession`, `TeardownGuard`, EEPROM reader |
| **Calibration & Scan** | `pakon-scan/src/{calib,scan,transport,replay}.rs` | `PakonScan/{Calib,Scan,Transport}.swift` | Lamp warmup, light calibration, driven scan loop, strip mode, tail eject, replay fallback |

---

## 1. Protocol & Framing (`PakonProto`)

### 1.1 Wire Envelope

All EP `0x01` (OUT) / EP `0x81` (IN) command traffic uses a variable-length unpadded frame with **no checksum**:

```text
Byte:   0        1        2 .. (2 + count - 1)
      +--------+--------+----------------------+
      |  type  | count  |     data[0..count]   |
      +--------+--------+----------------------+
```

- **Constants**: `pakonPacketSize = 36` (`PACKET_SIZE`), `pakonDataMax = 34` (`DATA_MAX`), wire length `= 2 + count`.
- `data[0]` is always the **bus address** (`addr`).
- In device-to-host replies (`count >= 2`), `data[1]` is the **status / flags** byte. A reply with `count < 2` decodes to `ReplyStatus.none` (never equal to `.success`).
- `Frame.parse` requires `raw.count >= 2`, `count <= 34`, and `raw.count == 2 + count`.

### 1.2 Packet Types (`byte 0`)

| Value | Enum (`Swift` / `Rust`) | Meaning |
| :--- | :--- | :--- |
| `0` | *(omitted)* | **Forbidden** — cannot be constructed via `PacketType`; rejected at send time. |
| `1` | `.read` / `Read` | Host reads `N` register bytes (`[addr, N, reg]`). |
| `2` | `.write` / `Write` | Host writes `N` register bytes (`[addr, N, reg, val...]`). |
| `3` | `.readStatus` / `ReadStatus` | 1-byte status/busy poll (`[addr]`). |
| `4` | `.command` / `Command` | No-payload command (`[addr, 0x00, cmd]`). |
| `7` | `.response` / `Response` | Device-to-host acknowledgment (`[addr, status]`). |

### 1.3 Bus Addresses (`data[0]`)

Controller addresses are never hardcoded for a session; they are discovered by probing at open time.

| Hex | Name | Role | Scanner Model | Bootloader? |
| :--- | :--- | :--- | :--- | :--- |
| `0x10` | `AD_HOST` | FX2 USB bridge / host FIFO controller | Both | No |
| `0x20` | `AD_PICL` | Low controller (LEDs, DX, TEC, temps, FIFO) | F-135 | No |
| `0x22` | `AD_BOOT_PICL` | Low PIC bootloader | F-135 | **Yes** |
| `0x24` | `AD_PICM` | Motor / Scanner controller (FPGA banks `0x82`/`0x84`, motor) | F-135 | No |
| `0x26` | `AD_BOOT_PICM` | Motor PIC bootloader | F-135 | **Yes** |
| `0x40` | `AD_PICL_PLUS` | Low controller | F-135+ | No |
| `0x42` | `AD_BOOT_PICL_PLUS` | Low PIC bootloader | F-135+ | **Yes** |
| `0x44` | `AD_PICM_PLUS` | Motor / Scanner controller | F-135+ | No |
| `0x46` | `AD_BOOT_PICM_PLUS` | Motor PIC bootloader | F-135+ | **Yes** |

### 1.4 Reply Status Codes (`data[1]`)

| Byte | `ReplyStatus` | Semantics |
| :--- | :--- | :--- |
| `0` | `.success` | Command accepted / PIC present. |
| `1` | `.notAcked` | Target did not ACK (PIC absent on probe). |
| `2` | `.invalidPacket` | Malformed packet. |
| `3` | `.badChecksum` | Internal bus checksum failure (retried up to 3×). |
| `4..6` | `.usb(4\|5\|6)` | USB bridge errors (`6` retried up to 3×). |
| `7` | `.hostAlgorithm` | Host algorithm error. |
| `8` | `.success8` | Alternate success code accepted for writes/commands. |
| `9` | `.busError` | Internal bus error (retried up to 3×). |

### 1.5 Safety Checks (`checkSafe` & Bootloader Rejection)

1. **`FrameSeq.checkSafe()` (`Seq::check_safe`)**: Run across the entire sequence **before transmitting frame 0**. Rejects any frame with `count == 0` or `BusAddress(rawValue: addr)?.isBootloader == true`.
2. **`ScanCommand.cmd()` / `runSeqDx()`**:
   - Rejects `rawType == 0` and `count == 0`.
   - Rejects any bootloader address (`0x22`, `0x26`, `0x42`, `0x46`), with **one strictly scoped exception** in `cmd()`: the 5-byte presence probe `04 03 <addr> 00 00` (`PacketType.command`, `data == [addr, 0x00, 0x00]`).
   - `runSeqDx()` forbids all bootloader addresses unconditionally.
3. **EP0 Control Request Guard**: Enforced independently in `ScriptParser.isControlSafe`, `USBPolicy.checkRequest`, and C `pakon_usb_control`:
   - Rejects reserved `bmRequestType` type bits: `((bmRequestType >> 5) & 3) == 3`.
   - Rejects vendor request **`0xA2`** (`ty == 2 && request == 0xA2`), which writes to the I2C EEPROM.
4. **TEC Registers**: `LOW 0xD0 = 0x00`, `0xD1 = 0x01`, `0x87 = [0x00, 0x00]` are written verbatim in `init` and never swept.

### 1.6 Firmware Loading (Intel HEX 2-Stage & `.pakfw`)

The cold EZ-USB FX2 (`0x0F05:0xF235`) requires a 2-stage download (`FirmwareBuilder.build` / `fw::build`):

- **Intel HEX Parser (`Hex.swift` / `hex.rs`)**: Supports record types `0x00` (Data), `0x01` (EOF — stops parsing; missing EOF is an error), `0x02` (Extended Segment Address, `<< 4`), and `0x04` (Extended Linear Address, `<< 16`). Enforces 8-bit two's-complement checksum `(sum + ck) & 0xFF == 0` and rejects trailing non-whitespace characters.
- **FX2 Record Constraints**: Every record across both images must satisfy `data.count <= 16` and `addr <= 0xFFFF`. Stage-1 (`PknLdr.hex`) must contain **only** internal RAM records (`addr < 0x2000`).
- **Download Sequence** (one EP0 control transfer per record, in file order; `cpucs(b)` writes `[b]` via `0x40 / 0xA0` to both `0x7F92` EZ-USB and `0xE600` FX2):
  1. Hold 8051 in reset: `cpucs(1)`, `cpucs(1)`.
  2. Upload `PknLdr.hex` to internal RAM via `0x40 / 0xA0` (`wValue = addr`).
  3. Release 8051: `cpucs(0)`.
  4. Select boot EEPROM personality: `0x40 / 0xA4`, `wValue = 0x00A1`, `wIndex = 0`, `wLength = 0`.
  5. Read 8-byte personality (`personalityAt`): `0xC0 / 0xA9`, `wValue = 0`, `wIndex = 0`, `wLength = 8`.
     - **Personality Verification**: Must begin with `[0xC0, 0x05, 0x0F, 0x35, 0xF2, 0x07, 0xAA]` (`F235_AA07`, C0 boot record for `0F05:F235` rev `0xAA07`). Any mismatch aborts **before** sending `Pakon7.hex`.
  6. Upload `Pakon7.hex` external RAM records (`addr >= 0x2000`) via `0x40 / 0xA3` (serviced by `PknLdr.hex`).
  7. Hold 8051 in reset: `cpucs(1)`.
  8. Upload `Pakon7.hex` internal RAM records (`addr < 0x2000`) via `0x40 / 0xA0`.
  9. Final reset & launch: `cpucs(1)`, `cpucs(0)`. Late USB errors on the last two transfers (`i + 2 >= xfers.count`) are expected as the FX2 disconnects and re-enumerates as `0x0F05:0xF135` (waited up to `5.0 s`).
- **`.pakfw` Format**: `#`-commented text lines of hex fields `bmRequestType bRequest wValue wIndex wLength [dataHex]` (OUT payload only when `bmRequestType & 0x80 == 0`). Verified byte-identical to `build(PknLdr.hex, Pakon7.hex)` (1,104 transfers for `f135.pakfw`). Every transfer is checked against `USBPolicy.checkRequest` prior to opening the device.

### 1.7 `.pakscan` Script Parser (`Script.swift` / `script.rs`)

Parses captured scan scripts line-by-line (blank lines and `#` comments skipped):

| Prefix | Syntax | Variant | Notes |
| :--- | :--- | :--- | :--- |
| `O` | `O <hex> [trailing]` | `.out([UInt8])` | EP `0x01` frame; lenient hex prefix stops at first non-hex byte pair. |
| `M` | `M <decimal_len>` | `.image(Int)` | Read `<decimal_len>` bytes from EP `0x86` (clamped to `65536` in replay). |
| `C` | `C <bm> <rq> <wv> <wi> <wl> [data]` | `.control(String)` | EP0 control transfer (hex fields). |

`checkScript` validates the entire script before execution: every `O` line must pass `isFrameSafe` (valid frame, `type != 0`, `count > 0`, bootloader allowed only for `04 03 <addr> 00 00`) and every `C` line must parse and pass `isControlSafe` (no reserved type `3`, no vendor `0xA2`).

---

## 2. EEPROM & Calibration Cache

### 2.1 I2C `0x52` EEPROM Read Protocol & Section Layout

The unit EEPROM at I2C `0x52` is read strictly read-only over **fixed extents** (never trusting length fields stored in the chip):

- For each chunk (8-byte header first, then `<= 32` bytes per read):
  1. Select: `0x40 / 0xA4`, `wValue = 0x00A5`, `wIndex = 0x1234`, `wLength = 0`.
  2. Read: `0xC0 / 0xA9`, `wValue = sectionOffset + bytesRead`, `wIndex = 0x1234`, `wLength = chunkLen`.
- Reading halts immediately on the first transfer error or length mismatch, preserving partial bytes.

| Copy ID | Chip Offset | Fixed Size | Archive Filename |
| :--- | :--- | :--- | :--- |
| `sectionA_primary` | `0x000` | `398` B | `eeprom_0x52_sectionA_primary.bin` |
| `sectionA_backup` | `0x400` | `398` B | `eeprom_0x52_sectionA_backup.bin` |
| `sectionB_primary` | `0x800` | `36` B | `eeprom_0x52_sectionB_primary.bin` |
| `sectionB_backup` | `0xA00` | `36` B | `eeprom_0x52_sectionB_backup.bin` |

**Validation & Copy Selection**:
- Each copy begins with `{ u32 LE length; u32 LE crc32 }`. Valid iff `data.count == fixedSize`, `length == fixedSize`, and `crc32 == CRC32_IEEE(data[8..])` (polynomial `0xEDB88320`, init/final XOR `0xFFFFFFFF`, matching zlib).
- For each section (A and B), **primary** is selected if valid, else **backup** if valid. Warnings are recorded if a copy is invalid or if both valid copies differ.
- `decodable == true` iff both Section A and Section B have a valid copy, `scannerType` is known, and all 60 matrix floats are finite.

#### Section A Layout (`398` bytes, all little-endian)

| Offset | Size | Type | Field |
| :--- | :--- | :--- | :--- |
| `0x00` | 4 | `u32` | Section length (`398`) |
| `0x04` | 4 | `u32` | CRC-32 over `0x08..0x18D` |
| `0x08` | 4 | `u32` | `hardwareVersion` |
| `0x0C` | 4 | `u32` | `scannerType`: **`1350`** → `"F-135"`, **`1351`** → `"F-135+"` |
| `0x10` | 4 | `u32` | `serial` |
| `0x14` | 6 | `3 × u16` | **Base 4**: `offset` (`0x14`), `motorSpeed` (`0x16`), `motorSpeedIr` (`0x18`) |
| `0x1A` | 6 | `3 × u16` | **Base 8**: `offset` (`0x1A`), `motorSpeed` (`0x1C`), `motorSpeedIr` (`0x1E`) |
| `0x20` | 6 | `3 × u16` | **Base 16**: `offset` (`0x20`), `motorSpeed` (`0x22`), `motorSpeedIr` (`0x24`) |
| `0x26` | 120 | `3 × 10 f32` | `negMatrix` (row-major `3×10` IEEE-754 floats, `0x26..0x9D`) |
| `0x9E` | 120 | `3 × 10 f32` | `posMatrix` (row-major `3×10` IEEE-754 floats, `0x9E..0x115`) |

#### Section B Layout (`36` bytes, all little-endian)

| Offset | Size | Type | Field |
| :--- | :--- | :--- | :--- |
| `0x00` | 4 | `u32` | Section length (`36`) |
| `0x04` | 4 | `u32` | CRC-32 over `0x08..0x23` |
| `0x08` (8) | 8 | `4 × u16` | **Base 4** `MotorAdjust`: `normal`, `drag`, `ir`, `dragIr` |
| `0x10` (16) | 8 | `4 × u16` | **Base 8** `MotorAdjust`: `normal`, `drag`, `ir`, `dragIr` |
| `0x18` (24) | 8 | `4 × u16` | **Base 16** `MotorAdjust`: `normal`, `drag`, `ir`, `dragIr` |
| `0x20` (32) | 4 | `u32` | `sectionBUnknown` |

### 2.2 Binary Calibration Cache (`CalCache`)

Byte-for-byte compatible with the legacy C and Rust drivers, stored alongside the EEPROM archive.

- **Key / Filename Rules (`CalCache.path`)**:
  - `calibration-<film><basePart><noir>.bin`
  - `<film>`: `c41` (`0`), `bw` (`1`), `slide` (`2`), `bwc41` (`3`)
  - `<basePart>`: `""` for Base 16, `"-base8"` for Base 8, `"-base4"` for Base 4
  - `<noir>`: `""` when IR is on, `"-noir"` when IR is off
- **Expiry Policy (`CalCache.needed`)**:
  - **`full`**: `when <= 0 || whenFull <= 0 || when > now || whenFull > now || (now - whenFull) > 72000` (20 h) or `force == true`.
  - **`refresh`**: `(now - when) > 3600` (60 min) — skips LED current search, starts from saved AFE/LED values.
  - **`reuse`**: within 60 min — applies saved AFE + LED settings directly without probe or table capture.
- **Binary Record Format** (`120` byte header + `16 * 4 * linePx` bytes, little-endian):

| Offset | Size | Type | Field |
| :--- | :--- | :--- | :--- |
| `0` | 8 | ASCII | Magic `"PKCAL001"` |
| `8` | 4 | `u32` | Byte-order mark `0x01020304` |
| `12` | 12 | `3 × i32` | `serial`, `offset`, `film` (`FilmKind.rawValue`) |
| `24` | 16 | `2 × i64` | `when`, `whenFull` (Unix timestamps, seconds) |
| `40` | 24 | `3 × (i32, i32)` | Interleaved `(gain[c], off[c])` for `c = R, G, B` |
| `64` | 32 | `4 × (i32, i32)` | Interleaved `(cur[c], duty[c])` for `c = R, G, B, IR` |
| `96` | 24 | `3 × i64` | `linePx`, `linesDark`, `linesBright` |
| `120` | `8 × 4 × linePx` | `f64[]` | `dark[ch * linePx + px]` (4 channels: R, G, B, IR) |
| `120 + 32*linePx` | `8 × 4 × linePx` | `f64[]` | `bright[ch * linePx + px]` |

- **Load Validation**: Verifies magic, BOM, `0 < linePx <= 16384`, non-negative line counts, exact match of `(serial, offset, film)`, and `linePx` match (caller passes `linePx == 0` for Base 8 so the saved measured width is accepted).
- **Atomicity**: Writes to `<path>.tmp`, calls `fsync`/`synchronize`, then `rename` over `<path>` (removing `.tmp` on error).

---

## 3. USB Transport (`CPakonIOKit` / `PakonUSB`)

### 3.1 USB Identities & Endpoints

| Parameter | Value | Notes |
| :--- | :--- | :--- |
| Vendor ID (`VID`) | `0x0F05` | Pakon |
| Cold Product ID (`COLD_PID`) | **`0xF235`** | EZ-USB FX2 bootstrap (rev `0xAA07`). *(Verified in both Rust `device.rs` and Swift `USBTypes.swift`; not `0xF134`.)* |
| Warm Product ID (`WARM_PID`) | **`0xF135`** | Operational after `Pakon7.hex` load. Warm wins over cold in `find()`. |
| Configuration / Interface | Config `1`, Interface `0`, Alt `0` | Cold open (`claimInterface: false`) tolerates unconfigured FX2; EP0 still works. |
| EP `0x00` (Control) | Bidirectional | FX2 firmware download (`0xA0`/`0xA3`/`0xA4`/`0xA9`), EEPROM read (`0xA4`/`0xA9`). Refuses `ty == 3` and vendor `0xA2`. |
| EP `0x01` (`epCmdOut`) | Bulk OUT | Command frames (`1000 ms` default). On stall, clears halt (`ClearPipeStallBothEnds`). |
| EP `0x81` (`epCmdIn`) | Bulk IN | Command replies (up to `36` B, aligned to endpoint MPS). On stall, clears halt. |
| EP `0x86` (`epImageIn`) | Bulk IN | High-speed 16-bit LE image stream (`5000 ms` read timeout). |

### 3.2 Chunk Alignment

Every bulk IN transfer length is rounded up to a non-zero multiple of endpoint `maxPacketSize` (`USBPolicy.alignChunkSize`):

$$\text{aligned} = \max\left(\left\lceil\frac{\text{chunkSize}}{\max(\text{mps}, 1)}\right\rceil, 1\right) \times \max(\text{mps}, 1)$$

- Standard scan/calibration chunk size: **`20480` bytes (20 KiB)** = `40 × 512`-byte USB 2.0 HS bulk packets.

### 3.3 Async Multi-URB `RingStream` Invariants

To prevent FX2 image FIFO overflows between host reads, `RingStream` keeps `depth = 8` (`DEFAULT_RING_DEPTH`) concurrent IN URBs queued in the host controller (`ReadPipeAsyncTO` on a dedicated `pthread`/`CFRunLoop` via `CreateInterfaceAsyncEventSource` in `pakon_iokit.c`).

1. **Slot Lifecycle**:
   - `depth` heap-allocated buffers of `alignedChunk` bytes, guarded by `NSCondition` + `slotBusy: [Bool]` + `pendingCount`.
   - A slot transitions `free → busy` when submitted; it stays `busy` while queued in IOKit, sitting in the completion FIFO, or held in `leftover` (guaranteeing DMA buffers are never overwritten while unread bytes remain).
   - Once all bytes of a completion are copied out (and no `pendingErr` is attached), `releaseSlot(idx)` marks it free and `submitSlot(idx)` immediately re-arms it.
2. **Warm Pipeline on Timeout**:
   - Waiting past `deadline` throws `USBError.timeout` **without** aborting pending URBs, keeping the USB pipeline primed for the next `read()`.
   - Zero-length packets (`status == nil && actual == 0`) immediately resubmit and continue waiting.
   - Partial data received alongside timeout or cancel (`actual > 0`) is delivered to the caller rather than dropped.
3. **Deferred Stall Invariant**:
   - On `.stall`: calls `drainPending()` (`AbortPipe` + wait up to `DRAIN_TIMEOUT = 2000 ms` until `pendingCount == 0`) and `clearHalt()` (`ClearPipeStallBothEnds`).
   - If the stalling URB carried valid partial bytes (`actual > 0`), those bytes are delivered first and `Leftover(..., pendingErr: .stall)` is armed (without resubmitting the slot) so `.stall` is thrown on the **next** `read()` call after all valid bytes have been drained.
   - If `actual == 0`, `.stall` is thrown immediately.
4. **Teardown Safety**: `stop()` / `deinit` drops `leftover`, runs `drainPending()` (`AbortPipe` + 2 s drain), stops the `CFRunLoop` via `pakon_usb_async_stop` and joins the async thread **before** deallocating slot buffers.

### 3.4 Hotplug Monitor (`CPakonIOKit` / `USBHotplugMonitor`)

- `pakon_usb_monitor_start` spawns a dedicated `pthread` with a `CFRunLoop` and `IONotificationPortCreate(kIOMainPortDefault)`.
- Registers both `kIOMatchedNotification` and `kIOTerminatedNotification` matching `kIOUSBDeviceClassName` with `kUSBVendorID = 0x0F05`, drains initial iterators to arm notifications, and fires the Swift `@Sendable` callback on attach/detach.
- `ScannerManager` drops its fallback polling timer from `3 s` to `15 s` while `hotplug.isActive == true`, and defers device rescans whenever a hardware operation is active.

---

## 4. Calibration & Scan State Machine (`PakonScan`)

### 4.1 Command Reply & Retry Rules (`Command.swift` / `cmd.rs`)

- **Busy Poll (`ReadStatus`, `03 01 <a>`)**: Polls up to **`44` tries** with linearly growing sleep `1 ms, 2 ms, ..., 44 ms` until `(flags & 0x01) == 0`. Fails immediately if `(flags & 0x20) != 0` or `(addr != 0x10 && (flags & 0x04) != 0)`.
- **Write / Command**: Up to **`3` tries**; expects `Response (07)` echoing `addr`. Status `0` or `8` succeeds; `3` (badChecksum), `6` (usb6), `9` (busError) retry; any other status fails immediately.
- **Read**: Up to **`3` tries**; expects `Read (01)` echoing `addr`. Fails on error flags (`0x20`, or `0x04` on non-host); succeeds when `(flags & 0x11) == 0`.

### 4.2 `openCheck` & `setupSession`

- **`openCheck`**:
  1. Sends `HostReset` (`04 03 10 00 85`) and `HostSetMode` (`02 04 10 01 8F 00`), expecting `07 02 10 00` (timeouts are normal after the first open since power-on/firmware load).
  2. Probes `PICM_PLUS (0x44)`, `BOOT_PICM_PLUS (0x46)`, and `PICM (0x24)` via `04 03 <addr> 00 00`.
  3. Fails if `0x46` answers (firmware-update state) or if `0x44`/`0x24` are not mutually exclusive (`Present`/`Absent`).
- **`setupSession`**:
  1. Requires `eeprom.decodable` and `base ∈ {4, 8, 16}`.
  2. Calls `bridgeOpen`, then probes **both** `BOOT_PICM_PLUS (0x46)` and `BOOT_PICM (0x26)` (aborts if either is present).
  3. Probes `0x44` / `0x24` to identify F-135 (`low=0x20, scn=0x24, initLedPeriod=0x0997`) or F-135+ (`low=0x40, scn=0x44, initLedPeriod=0x03D6`), and verifies `eeprom.scannerType` matches the live hardware model.
  4. Computes `ScanMode` (`pixelStart = dualTap ? 3 : 6`, `pixelEnd = eepromOffset + (dualTap ? 1000 : 2000)`, `dualTap = (base == 4)`, `low89 = (base == 8 ? 1 : 0)`):

| Model | Base | Visible px | IR Off `(trigger, integration)` | IR On `(trigger, integration)` | Dynamic `ledPeriod` |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **F-135** | 16 | 2000 | `(24, 0x0FF0)` | `(0x0010, 0x0C1A)` | `integration * 6 / 10` |
| **F-135** | 8 | 1500 | `(38, 0x0D9D)` | `(28, 0x0913)` | `integration * 6 / 10` |
| **F-135** | 4 | 1000 | `(85, 0x0913)` | `(64, 0x060D)` | `integration * 6 / 10` |
| **F-135+** | 16 | 2000 | `(0x003C, 0x0FFD)` | `(0x0031, 0x09C2)` | `integration * 6 / 25` |
| **F-135+** | 8 | 1500 | `(0x0075, 0x0AFD)` | `(0x004D, 0x0850)` | `integration * 6 / 25` |
| **F-135+** | 4 | 1000 | `(0x0107, 0x0753)` | `(0x00C5, 0x04E2)` | `integration * 6 / 25` |

  5. Builds and sends `init` + differential `configure` sequence (timeout `max(timeoutMs, 2000)`):
     - `init`: controller init (`SCN 0x97=1`, `LOW/SCN 0x03=1`, `0x07` 12-byte reads), `ResetFifos` (`HOST 0x84=0x02` + `LOW cmd 0x8A`), temp bands (`LOW 0x8F/0x8C/0x8B/0x8D`), TEC (`0xD0=0`, `0xD1=1`, `0x87=00 00`), zero LEDs + init period, CCD FPGA bank `0x82` (`reg6=0x0FFD, reg0=0x0060, regB=0, reg4=0x003E, reg5=0x080E, reg1..3=0, regA=0x0400`), AFE bank `0x84` (`reg0=0x0078, reg1=0x0080`), motor stop (`SCN 0xA2`), panel `0x0014 → 0x0017`.
     - `configure`: `ResetFifos`, `LOW 0x91` (`[trigLo, trigHi, 0x01]`), differential writes to CCD `reg0` (`0x100` IR, `0x002` dual-tap), `reg6` (`<= 0x0FFD`), `reg4`, `reg5`, `LOW 0x89`, `ResetFifos`. Leaves acquire **off**.

### 4.3 `TeardownGuard` Invariant

Armed immediately after `setupSession` in `scanCodeWithTap` (and `MotorStopGuard` in `Transport`). Executes `Setup.teardown`:
1. Clear acquire bit: `CCD bank 0x82 reg 0 = reg0 & ~1` *(mandatory: `0xA2` will not stop the motor while acquire is set)*.
2. LEDs off: `LOW 0x80 = 0x00`.
3. `ResetFifos` (`HOST 0x84 = 0x02`, `LOW cmd 0x8A`).
4. DX stop: `LOW cmd 0x92`.
5. Wait **`20 ms`**.
6. Motor stop: `SCN cmd 0xA2`.

`finish()` disarms and runs teardown explicitly on normal completion; `deinit` (`Drop` in Rust) guarantees teardown executes on any error, user stop, or panic so motor and LEDs never remain energized.

### 4.4 Lamp Warmup & Fault Flags

- **Flags** (`LOW 0x83` or LOW event status): `0x02` = `LAMP_STABLE`, `0x20` = `LAMP_WARNING`, `0x40` = `LAMP_FAULT`.
- **Temperatures** (`LOW 0x88`, 4 bytes): two signed `i16 LE / 16.0` °C values `(lamp, board)`.
- **Wait Loop (`waitLampWithStop`)**: Limit `300 s`; services events every `200 ms` (4 × `50 ms` stop-polling sleeps) and polls flags + temps every `1000 ms`. Returns when `LAMP_STABLE` appears in either LOW event status or `0x83` flags.
- **`ignoreFault` Override (operator opt-in only)**:
  - Ignores `LAMP_FAULT` or timeout **only while `lamp < 42.0 °C`** (`LAMP_IGNORE_MAX`; setpoint 40 °C + 2 °C band). A lamp `>= 42.0 °C` always fails with `ScanError.lamp`.
  - Completes early once **`10`** consecutive 1-second readings stay within **`0.25 °C`** (`LAMP_STEADY_SPAN`).

### 4.5 Light Calibration Convergence (`Calib` / `LightCal`)

Runs on open gate with motor stopped; sets panel to `PANEL_CALIBRATING (0x00D4)` and restores `PANEL_IDLE (0x0017)` via `defer`.

- **Probe Reads**: `ResetFifos` re-arm, then stream `40 × 20480` B chunks (~51 lines) serving events after every read. Skip `4` lines (`PROBE_SKIP_LINES`) past detected line origin.
  - Line alignment prefers the bit-0 line marker (`>= 60%` of lines hit at phase `o`), falling back (when IR is on) to black-to-lit block contrast (`>= 3000.0` counts over up to 64 lines).
  - Geometry: Base 16/4 `linePx = reg5 - reg4`; Base 8 (`low89 == 1`) measures `linePx` by maximizing column variance across `[win*5/8, win+8]` (IR on) or line-marker spacing `/ 3` (IR off). Sets `px0 = linePx - scanPx`, `blackPx = (20 * scanPx + 1000) / 2000`.
- **LED Current Ceilings (`Setup.ledCeiling`)**:

| Model | IR Off `(R, G, B, IR)` | IR On `(R, G, B, IR)` |
| :--- | :--- | :--- |
| **F-135** | `(6, 8, 8, 0)` | `(8, 8, 8, 8)` |
| **F-135+** | `(4, 20, 20, 0)` | `(8, 24, 24, 8)` |

- **Per-Film Nominal Base Densities `[R, G, B, IR]`**:

| Film (`FilmKind`) | `R` | `G` | `B` | `IR` |
| :--- | :--- | :--- | :--- | :--- |
| `c41` (`0`) | `0.144` | `0.40` | `0.715` | `0.0` |
| `bw` (`1`) | `0.0` | `0.03` | `0.0` | `0.08` |
| `slide` (`2`) | `0.12` | `0.12` | `0.12` | `0.08` |
| `bwc41` (`3`) | `0.10` | `0.25` | `0.25` | `0.08` |

- **Four Calibration Phases**:
  1. **Dark Offsets** (`<= 16` iterations, `300 ms` AFE settle): Initial `gain = [13, 13, 13]` (`0..0x3E`), `off = [10, 10, 10]` (`-255..255`, sign-magnitude bit `0x100`) or prior cache values. With IR on, only IR LED runs (`enable = 0x02`, current `1`, duty `(period - 2)/2`) for alignment; with IR off, `enable = 0x00`. Converges each RGB black mean to **`300.0 ± 32.0`**:
     - Proportional step: `off + Int32((mean - 300.0) * 2.0 * (-3.0 / 224.0))` (at least `±1` while outside tolerance).
     - Clipped-low escape (`mean <= 1.0`): adds `8 << min(run, 5)` (`8, 16, 32, 64, 128, 256`).
  2. **LED Current Search** *(full cal only; skipped on refresh)*: Open-gate duty cap `dutyCap(period, d) = round((period - 2) / 10^d)`. Steps currents from `1` upward until channel peak exceeds `[64000, 64000, 65500, 40000]` or hits board ceiling, then initializes `duty = round(cap * (cur - 1) / cur)` (or `cap / 2` if `cur <= 1`).
  3. **Duty Refine** (`<= 32` iterations; requires **`2`** consecutive settled passes, `100 ms` / `200 ms` settle):
     - Targets: RGB `63968.0` (exact `63936..64000`), IR `39968.0` (exact `39936..40000`).
     - Settled when `peak <= 65000` (`NEAR_MAX`) AND (`peakOk`, OR within `±2.5%` `REFINE_TOL`, OR `|dutyNext - duty| <= 1 && dutyNext < period - 2`).
     - Clipped (`peak >= 65500`) halves duty; otherwise scales proportionally `round(duty * target / peak)` clamped to `1...(period - 2)`.
     - If duty saturates at `period - 2`: increments current (up to ceiling), else increments AFE gain (R/G/B up to `0x3E`), else fails (`insufficient light`).
     - Wire register packing: `LOW 0x81` currents = `[B, IR, R, 0, G]`; `LOW 0x82` duties = 6 × `u16 LE` `[duty_B, duty_IR, duty_R, 0, duty_G, period]`.
  4. **Fixed-Pattern Tables**: Captures dark (`darkEn`, `200 ms` settle) then bright (`litEn`, `200 ms` settle) via up to `8` probe reads each until **`>= 128` aligned lines** (`TABLE_LINES = 128`) are accumulated, producing channel-major per-pixel averages `dark[4 * linePx]` and `bright[4 * linePx]`.
- **Scan Duty Scaling**: Before scanning, open-gate duties are scaled by film base density: `scanDuty[c] = min(round(openDuty[c] * 10^density[c]), period - 2)`.

#### Flat-Field JSON Schema (Sidecar `flat` section)

```json
{
  "version": 1,
  "source": "pakon_replay light-cal",
  "date": "YYYY-MM-DDTHH:MM:SSZ",
  "serial": 3054,
  "mode": "base16-ir",
  "film": "c41",
  "base": 16,
  "row_samples": 8000,
  "ir_lane": true,
  "eeprom_offset": 154,
  "line_px": 2148,
  "px0": 148,
  "black_px": 20,
  "lines_dark": 128,
  "lines_bright": 128,
  "currents": [2, 3, 3, 2],
  "duties": [896, 708, 278, 1353],
  "scan_duties": [1248, 1778, 1442, 1353],
  "afe_gains": [13, 13, 13],
  "afe_offsets": [10, 11, 12],
  "smear": [0, 0, 0],
  "dark": [[...], [...], [...], [...]],
  "bright": [[...], [...], [...], [...]]
}
```
- `scan_duties` is omitted for standalone light-cal runs.
- `smear[c] = floor(65536 * (blackBright - blackDark) / (activeBright - activeDark))` if in `1...699`, else `0`.
- `dark` and `bright` are `4 × line_px` arrays rounded to `0.1`.

### 4.6 Driven Scan Loop, DX Decoding, Strip Mode & Tail Eject

1. **`scanStart`**: Acquire off → `ResetFifos` → `CCD reg 4 = eepromOffset` (removes optical black pixels from scan rows) → `LOW 0x80` (`0x03` IR on / `0x01` IR off) + `LOW 0x82` (`scanDuty`) → `SCN 0xA5 = motorSpeed` (`eepromSpeed * clamp(adjust, 900..1100) / 1000`, clamped `400..9500` on F-135 or `1000..32766` on F-135+) → `SCN cmd 0xA0` (forward) → acquire on → `LOW 0x91` (DX start). Panel set to `PANEL_WAIT_FILM (0x0295)`.
2. **Lead Trim (`LeadBuffer` / `Lead`)**: Buffers pre-film (and inter-strip) open gate up to **`200` rows** (`pakonLeadRows * rowBytes`), trimming excess only in whole-row multiples when buffer exceeds `2 * cap` so row alignment never drifts.
3. **Chunk Classification**:
   - **Open-gate white**: `> 55000` on `>= 45%` of `u16` samples (code-built scan); `> 40000` on `>= 60%` (replay).
   - **Film detected**: `!isWhite` AND (`> 8000` on `>= 10%` of samples, OR **`16`** consecutive non-white chunks `SUSTAINED_NON_WHITE` to catch dark/dense leaders/strips). Switches panel to `PANEL_SCANNING (0x0215)`.
4. **Event & Overflow Servicing**:
   - Executed after **every** EP `0x86` read (or timeout); never issues `0x8A` re-arm during a live scan (would wedge the bus).
   - Polls `HOST` (`03 01 10`). Increments `overflows` if `hostFlags & 0x02 != 0` (`HOST_FLAG_OVERFLOW`).
   - If `hostFlags & 0x80 != 0` (`HOST_FLAG_EVENT`): reads `0x02` on `LOW` then `SCN`. For each controller with reply flags bit `0x80` set, sends ack `02 05 <addr> 02 06 00 <status>` + busy poll; on `LOW`, also reads `0x90` (30-byte DX block) and, if `status & 0x5B != 0`, reads `0x84` (2 B) and `0x88` (4 B temps).
5. **DX Barcode Decoding (`DX.swift` / `dx.rs`)**:
   - `LOW 0x90` payload (30 B): `position: u16 BE` (`[0..1]`), `count <= 5` (`[2]`), 5-byte entries (`ty = b0 & 0x0F`, `hi = b0 >> 4`, `flag = b1`, `b = [b2, b3, b4]`).
   - Types: `0` none, `3` decoded barcode, `5` code position (`u16 BE`), `7`/`8` edge A/B.
   - Type `3` decode: even parity across `b2`, `b3`, `b4 & 0x1F`; `frameRaw = ((b3 & 0x01) << 6) | (b2 >> 2)` (half-frames: `62 → X`, `63 → 00`); `product = ((b4 & 0x1F) << 2) | (b3 >> 6)` (`0..127`); `generation = (b3 >> 1) & 0x0F` (`0..15`); `valid = parityOk && (b3 & 0x20) == 0 && (b2 & 0x02) == 0`.
   - Roll voting aggregates up to `8` film candidates and `512` valid frame codes; winning `(product, generation)` is persisted to the sidecar `dx` section.
6. **Strip Mode (`StripMode`)**:
   - Up to **`15` strips** (`MAX_STRIPS`), max **`300 s`** wait between strips (`STRIP_WAIT`).
   - Frame pitch: `3206` (Base 16), `2405` (Base 8), `1603` (Base 4); warns if a strip exceeds `6 * pitch + pitch / 4`.
   - On **`24`** consecutive trailing open-gate chunks (`TRAIL_WHITE`), closes `StripRec(start, film, end, dx)`, resends `LOW 0x91` (DX start), sets panel to `PANEL_NEXT_STRIP (0x0295)`, and re-enters `holding` (buffering transient dark chunks in `pendingDark` until film is confirmed). Persists sidecar `strips` section.
7. **Roll Termination**: `24` trailing white chunks (non-strip), `2` empty 5 s windows after film (`MAX_EMPTY`), `120 s` feed timeout (`FEED_WAIT`) or `24` empty windows (`LOAD_WAIT`) before film, `maxBytes` cap (default `4096 MiB`), USB disconnect, or user stop.
8. **Post-Scan Tail Eject (`Transport.ejectTail`)**:
   - Runs after `TeardownGuard.finish()` if `filmSeen && !stop`.
   - Sets panel to `PANEL_EJECTING (0x0217)`; drives motor at `advanceSpeed` (`9500` / `0x251C` on F-135; Base 4 `motorSpeed` on F-135+, with `acquire` enabled on F-135+).
   - Runs at least **`1.2 s`**, up to **`6.0 s`**, polling `LOW 0x93` optical sensors every `100 ms` (entry `v[0..1]`, exit `v[2..3]`, clear `>= 170`). Stops on `5` consecutive all-clear polls (`stripOut`), `15` flat exit-covered polls (`|Δv[2..3]| <= 4`, `stalled`), stop, or timeout.
   - Stops motor via `SCN 0xA2` (F-135) or full `teardown` (F-135+, since acquire is on), then restores `PANEL_IDLE (0x0017)`.

#### Panel LED States (`SCN` FPGA Bank `0x82`, Register `0x09`)

| Constant | Word | Visual State |
| :--- | :--- | :--- |
| `PANEL_IDLE` | `0x0017` | Middle green solid, right off |
| `PANEL_CALIBRATING` | `0x00D4` | Right orange blinking |
| `PANEL_FEED` | `0x0015` | Middle & right green solid (legacy) |
| `PANEL_WAIT_FILM` / `PANEL_NEXT_STRIP` | `0x0295` | Middle & right green blinking (`0x0015 \| 0x0280`) |
| `PANEL_SCANNING` | `0x0215` | Middle green blinking, right green solid (`0x0015 \| 0x0200`) |
| `PANEL_EJECTING` | `0x0217` | Middle green blinking, right off (`0x0017 \| 0x0200`) |

---

## 5. macOS Swift Port Deltas vs Legacy Rust

1. **Native IOKit (`CPakonIOKit` + `PakonUSB`) Replacing `nusb`**:
   - Eliminates `nusb` / Rust runtime dependency in favor of direct `IOUSBDeviceInterface650` and `IOUSBInterfaceInterface650` C bindings.
   - Dedicated `CFRunLoop` `pthread`s drive both `ReadPipeAsyncTO` (for `RingStream`) and `IONotificationPortCreate` hotplug attach/detach callbacks (`USBHotplugMonitor`).
   - `RingStream` targets an `AsyncBulkPipe` protocol, enabling deterministic mock-pipe unit tests without hardware.
   - `pakon_usb_open` tolerates `SetConfiguration(1)` failure on cold unconfigured FX2 boots (`claim_interface == false`) while keeping EP0 operational.
2. **Module Re-Organization**:
   - `Hex.swift`, `Firmware.swift`, and `.pakscan` safety/control validators (`Script.swift`) were consolidated into pure `PakonProto` (in Rust they were split across `pakon-usb` and `pakon-scan/src/replay.rs`).
3. **Base-16 (2000 px) Max-Resolution Scan Lock in App UI**:
   - `AppSettings.effectiveBase` returns `16`, `SettingsStore.loadSettings()` coerces `lastBase = 16`, and `ScanView` displays a locked `MAX RES · BASE 16 (2000px)` badge while passing `base: 16` to `startScan` and `calibrate`.
   - Lower layers (`PakonProto`, `PakonScan`, `CalCache`, `PakonImage`) retain full Base 4 / Base 8 / Base 16 protocol, EEPROM, calibration-cache, and decode compatibility for existing scans and tests.
4. **Async Double-Buffered 1 MiB Scan Writer (`Scanner.AsyncChunkWriter`)**:
   - Replaces Rust's synchronous `std::io::BufWriter::with_capacity(1 << 20)` with two alternating `1 MiB` buffers (`activeBuffer`/`spareBuffer`) flushed asynchronously on `DispatchQueue(label: "pakon.scan.writer", qos: .utility)` with `DispatchSemaphore(value: 1)` backpressure, preventing disk writes from stalling the EP `0x86` USB loop. `flush()` drains pending writes and calls `FileHandle.synchronize()`.
5. **`200 ms` `bridgeOpen` Timeout Cap**:
   - `ScanCommand.bridgeOpen` clamps `t = min(timeoutMs, 200)` (Rust passed the caller's full `timeout`, typically `1000 ms`), avoiding a 2-second stall on every warm re-open after the initial power-on handshake when the FX2 intentionally drops replies to `HostReset` / `HostSetMode`.
6. **Hot-Loop & Firmware Loading Refinements**:
   - `Scanner.classifyChunk` fuses `isWhite` and `hasFilm` into a single aligned `UInt16` pass over each 20 KiB chunk (vs two separate passes in Rust), and `Calib.probeRead` uses little-endian `memcpy` into `[UInt16]`.
   - `USBDevice.waitForWarm` polls every `50 ms` (vs `200 ms` in Rust); `runFirmwareSequence` pre-checks all transfers with `USBPolicy.checkRequest` before opening the cold device and breaks cleanly on the first late disconnect error (`i + 2 >= xfers.count`).
   - `Calib.flatDict` / `Scanner.stripsDict` / `dxDict` serialize sidecar sections directly as Swift dictionaries rather than formatting JSON strings and re-parsing them (keeping `flatJSON` / `stripsJSON` / `dxJSON` for parity/testing).
