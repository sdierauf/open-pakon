# Imaging Pipeline & Color Science Specification

This document specifies the complete pixel-processing pipeline from raw `0x86` USB scan streams to rendered 16-bit/8-bit outputs across the legacy Rust implementation (`rust/crates/pakon-image/`, `rust/crates/pakon-oem/`, `rust/crates/pakon-roll/`) and the native macOS Swift port (`Sources/PakonImage/`).

---

## End-to-End Stage Ordering

```mermaid
flowchart LR
    A["Raw 0x86 Stream (u16 LE)"] --> B["Layout + Bit-0 Marker / Slip Resync"]
    B --> C["Trilinear Registration + Flat Field + IR Plane"]
    C --> D["Cut-Strip Repack (optional) & Ribbon (.npy)"]
    D --> E["Framing (FN_iFramePictures)"]
    E --> F["Per-Frame Crop + Digital ICE (if IR)"]
    F --> G{"Film / Engine"}
    G -->|"C-41 / B&W (PSI 3 / 3P)"| H["Density LUT -> 3x10 NegMatrix -> NRA -> SCP -> Balance -> Falloff -> AutoTone -> Adjustments -> rpd.pf 52^3"]
    G -->|"C-41 (PSI 2.4)"| I["Density LUT -> 3x10 NegMatrix -> SCP + Balance + Offsets -> CMM 65^3 Tetra -> EBP -> sRGB Contrast -> 33^3 Lab"]
    G -->|"Slide (E-6)"| J["Flare Sub -> Exact Density -> 3x10 PosMatrix -> ColRevLut1.pf -> 12-bit Adj -> romm.pf 52^3"]
    G -->|"No EEPROM Fallback"| K["raw/Dmin -> Density LUT -> sRGB Encode (TIFF) / rpd.pf + Auto-Levels + Shoulder (JPEG)"]
```

---

## 1. Raw Stream Decode & Ribbon Construction

**Reference files:** `pakon-image/src/{decode,flat,ribbon,ice}.rs` · `Sources/PakonImage/{Decode,Flat,Ribbon,ICE}.swift`

### 1.1 Row Layouts & 6000-Word Disambiguation

The scanner's `0x86` bulk stream consists of unsigned 16-bit little-endian samples. Each scan line contains `width` interleaved `(R, G, B)` triplets optionally followed by a contiguous block of `width` IR samples:

```text
[R0 G0 B0 R1 G1 B1 ... R(w-1) G(w-1) B(w-1)] [IR0 IR1 ... IR(w-1)]
```

Thus `row_samples = 3 * width` (IR off) or `4 * width` (IR on), with square pixels across a ~23.7–24 mm sensor height:

| Base | IR | `row_samples` | `width` (px) | Nominal DPI (`round_ties_even(w / (24/25.4))`) |
|---|---:|---:|---:|---:|
| Base 16 | on | 8000 | 2000 | 2117 |
| Base 16 | off | 6000 | 2000 | 2117 |
| Base 8 | on | 6000 | 1500 | 1587 |
| Base 8 | off | 4500 | 1500 | 1587 |
| Base 4 | on | 4000 | 1000 | 1058 |
| Base 4 | off | 3000 | 1000 | 1058 |

Layout resolution priority:
1. **Explicit override:** `RibbonOptions.layout` (`PAKON_LINEWIDTH`, `PAKON_IR_LANE`).
2. **Sidecar metadata (authoritative for 6000-word ambiguity):** `<raw>.json` → `flat.row_samples` and `flat.ir_lane` (defaults `ir_lane = true` if omitted).
3. **Autocorrelation (`detect_row_layout` / `Decode.detectRowLayout`):**
   - Extract central window of length $W = \min(\lfloor N/2 \rfloor, 2{,}000{,}000)$ samples (requires $W \ge 200{,}000$), subtract window mean.
   - Compute normalized Pearson autocorrelation at candidate lags $L \in \{3000, 4000, 4500, 6000, 8000\}$ with $4L \le W$.
   - Require $\max_L \rho(L) \ge 0.6$. Choose the **smallest** lag with $\rho(L) \ge \max - 0.02$ (prevents harmonics like $2\times$ stride from winning).
   - **6000-word collision rule (`prefer_4ch_ir_on_6000_word_collision`):** Sample up to 64 rows across the central half $[R/4, 3R/4)$ (or all rows if $R < 8$). Find global bit-0 marker ($\ge 60\%$) and per-row 9-row local marker $[r-4, r+4]$ ($\ge 60\%$, else global marker, else 0). Rotate each sampled row by marker $m$ and accumulate mean absolute 1-word and 3-word differences over the RGB prefix `[0..4500)` (`m_adj1`, `m_mod1`) and the tail `[4500..6000)` (`m_adj2`, `m_mod2`). With $r_1 = m_{\text{adj}1} / \max(m_{\text{mod}1}, 1)$ and $r_2 = m_{\text{adj}2} / \max(m_{\text{mod}2}, 1)$, classify as 1500 px RGB+IR iff:
     $$m_{\text{adj}1} > 1.15\, m_{\text{mod}1} \;\land\; m_{\text{adj}1} > 20.0 \;\land\; m_{\text{adj}2} \le 1.05\, m_{\text{mod}2} \;\land\; r_1 > 1.2\, r_2$$
     Otherwise classify as 2000 px RGB (no IR).

### 1.2 Bit-0 Line Marker Alignment & USB Byte-Slip Recovery

The hardware sets bit 0 (`word & 1 == 1`) exclusively on word 0 (`R0`) of every scan line.

- **Initial marker detection (`marker_column`):** First checks up to 500 leading rows, falling back to 3 blocks (`start`, `middle`, `end`) of 1000 rows (`sample_rows = 3000`). Accepts column $c_m$ with maximal bit-0 hits iff $\text{hits}[c_m] / \text{rows} \ge 0.6$.
- **Per-row offset tracking & slip recovery (`build_row_offsets`):** Walks the raw byte stream with `row_bytes = 2 * row_samples`, starting at byte offset `cursor = ((initial_marker_col % row_bytes) * 2) % row_bytes`:
  1. If `raw[cursor] & 1 != 0`: accept `cursor`, advance by `row_bytes`.
  2. **Isolated bit-0 glitch test:** Check downstream rows $k \in \{1, 2, 3\}$ at `cursor + k * row_bytes`. A downstream row counts as locked if its marker bit is set and it is not a false high-byte lane (`> 12` of the next 16 words having bit 0 set). If $\ge \min(2, \text{avail})$ downstream rows lock, record a glitch and keep `cursor`.
  3. **Slip resynchronization:** Search byte offsets `cursor ± d` for even $d \in [2, \text{row\_bytes})$ first, then odd $d \in [1, \text{row\_bytes})$ (ensuring strict monotonicity `cand > prev_offset`). A candidate locks if `confirm = clamp(remaining_rows, 2, 4)` consecutive rows at stride `row_bytes` have bit 0 set. Prefer candidates passing low-byte sanity ($\le 4$ of the next 16 words have bit 0 set), falling back to unchecked marker lock.
  - When `resyncs == 0`, decoding uses fixed-stride word indexing `src[(3*px + c + marker) % row_samples]`; when `resyncs > 0`, it reads directly from byte offsets `offsets[r] + 2*(3*px + c)`.

### 1.3 Trilinear CCD Registration

Green and blue CCD lines physically trail red along the film transport axis. A feature at red row $y$ appears in channel $c$ at raw row $y - \text{lead}_c$:

| Base | Width (px) | Scale $s = w / 2000$ | Fixed `g` lead | Fixed `b` lead | Plausible `g` range | Plausible `b` range |
|---|---:|---:|---:|---:|---|---|
| Base 16 | 2000 | 1.00 | $-8$ | $-16$ | $[-13, -3]$ | $[-22, -9]$ |
| Base 8 | 1500 | 0.75 | $-6$ | $-12$ | $[-9.75, -2.25]$ | $[-16.5, -6.75]$ |
| Base 4 | 1000 | 0.50 | $-4$ | $-8$ | $[-6.5, -1.5]$ | $[-11, -4.5]$ |

- **Fixed fallback (`trilinear_leads`):** $g = \operatorname{round\_ties\_even}(-8s)$, $b = \operatorname{round\_ties\_even}(-16s)$.
- **Log-gradient cross-correlation (`measure_leads` / `vlead`):**
  - Central band: rows $[\lfloor 0.35 N \rfloor, \lfloor 0.65 N \rfloor)$, every 3rd column (`cols = 0, 3, 6, ...`).
  - Vertical log gradient: $G_c(i, k) = \ln(v_c(i+1, 3k) + 50) - \ln(v_c(i, 3k) + 50)$.
  - Search lags $dy \in [-\text{rng}, +\text{rng}]$ with $\text{rng} = \min(40, \lfloor \text{gRows}/4 \rfloor)$, maximizing zero-mean normalized cross-correlation between $G_c[\text{rng} .. \text{rng}+\text{len}]$ and $G_R[\text{rng}+dy .. \text{rng}+dy+\text{len}]$.
  - **Validation (`validated_leads`):** Accept measured $(g, b)$ iff $-13s \le g \le -3s$ and $-22s \le b \le -9s$; otherwise revert to fixed leads.
- **Registration crop (`register`):** Let $g_{\max} = \max(0, g, b)$, $g_{\min} = \min(0, g, b)$, output height $L = \max(0, N - (g_{\max} - g_{\min}))$. Output row $i$, channel $c$ samples raw row $(g_{\max} - \text{lead}_c) + i$. Since $g, b \le 0$, $g_{\max} = 0$, so red maps 1:1 to ribbon row $i$ (and IR aligns to red at offset `(0, 0)`).

### 1.4 Flat-Field Correction

**Constants:** `RAW_BLACK = 300.0`, open-gate target `64000.0`, OEM 16.16 fixed-point max gain `0x3FFFF / 65536.0` ($\approx 3.999985$).

From `FlatJson` (`line_px`, `px0 = EEPROM_Offset - 6`, `black_px`, per-channel `dark`, `bright`, optional `film`, `duties`, `scan_duties`), requiring `line_px - px0 == width`:

$$\text{drift}_c = \begin{cases} 0 & \text{if } \text{black\_px} = 0 \\ \overline{\text{bright}_c[0..\text{black\_px}]} - \overline{\text{dark}_c[0..\text{black\_px}]} & \text{otherwise} \end{cases}$$

$$\text{slide\_scale}_c = \begin{cases} \text{duties}_c / \text{scan\_duties}_c & \text{if } \text{film} = \text{"slide"} \land \text{duties}_c, \text{scan\_duties}_c > 0 \\ 1.0 & \text{otherwise} \end{cases}$$

$$\text{den}_{x,c} = (\text{bright}_c[\text{px0} + x] - \text{dark}_c[\text{px0} + x]) - \text{drift}_c$$

$$\text{gain}_{x,c} = \begin{cases} \min\!\left(\dfrac{64000.0}{\max(\text{den}_{x,c}, 10^{-9})},\; \dfrac{\text{0x3FFFF}}{65536.0}\right) \cdot \text{slide\_scale}_c & \text{den}_{x,c} > 0 \\ 0 & \text{den}_{x,c} \le 0 \end{cases}$$

$$\text{out}(y, x, c) = \left\lfloor \operatorname{clamp}\!\big(300.0 + (\text{raw}(y, x, c) - \text{dark}_c[\text{px0} + x]) \cdot \text{gain}_{x,c},\; 0,\; 65535\big) + 0.5 \right\rfloor$$

- Open gate normalizes to `64300` so `(v - 300) / 4 = 16000` in the 14-bit OEM domain.
- Non-slide film types intentionally omit duty scaling so the scan LED duty ($\text{cal\_duty} \times 10^{D_{\text{base}}}$) optically neutralizes nominal film-base density (C-41: R 0.144, G 0.40, B 0.715, IR 0; B&W C-41: 0.10, 0.25, 0.25, 0.08; silver B&W: 0, 0.03, 0, 0.08; slide: 0.12, 0.12, 0.12, 0.08).
- **Swift optimization:** Precomputes `bias = 300.5 - dark * gain` and fuses trilinear RGB registration + SIMD4 FMA flat-field + U16 IR extraction into a single streaming pass (`Decode.registerFused` / `registerOffsetsFused`).

### 1.5 IR Plane Extraction & `irNoiseFactor`

When `ir_lane == true` and `flat.bright[3]` exists (note: `flat.dark[3]` is **not** subtracted because Pakon keeps the IR LED lit during dark-table capture; `RAW_BLACK = 300` is used instead):

- **IR flat-field gain** (ribbon build uses `metering = 0.9`, $M = 65535.0$):
  $$b_x = \text{bright}_3[\text{px0} + x] - 300.0, \qquad g_x^{\text{ir}} = \begin{cases} \dfrac{\text{metering} \cdot 65535.0}{\max(b_x, 1.0)} \cdot r_{\text{duty}} & b_x > 0 \\ 0 & b_x \le 0 \end{cases}$$
  where $r_{\text{duty}} = \text{duties}_3 / \text{scan\_duties}_3$ when present and positive, else $1.0$.
- **IR sample extraction:** From word `(3 * width + x + marker) % row_samples` (or byte offset `offsets[y] + 2*(3*width + x)`):
  $$\text{ir}(y, x) = \operatorname{clamp}\big((\text{raw\_ir}(y, x) - 300.0) \cdot g_x^{\text{ir}},\; 0,\; 65535\big)$$
  Cached as `ir_ribbon.npy` after rounding `floor(v + 0.5)` to `u16`.
- **Column noise factor (`ir_noise_factor` / `ICE.irNoiseFactor`):** Compensates for gate shading at the start of each scan line (where open-gate IR drops to ~26%):
  $$p_{90} = P_{90}(b), \qquad \text{rel}_x = \begin{cases} \max(b_x / p_{90},\; 10^{-3}) & p_{90} > 0 \\ 1.0 & p_{90} \le 0 \end{cases}, \qquad \text{irNoiseFactor}[x] = \max\!\left(\frac{0.9}{\text{rel}_x},\; 1.0\right)$$

---

## 2. Framing & Strips

**Reference files:** `pakon-image/src/framing.rs`, `pakon-roll/src/strips.rs` · `Sources/PakonImage/{Framing,Strips}.swift`, `Sources/PakonProto/DX.swift`

### 2.1 OEM Picture Grid Geometry (`FN_iFramePictures`)

Base table from `TLB.dll` (`FUN_10011a60`):

| Base | Sensor Width (px) | Block (lines) | Full Picture (lines) | Full Pitch (lines) | Half Picture / Pitch | Pano (XPan) Picture / Pitch |
|---|---:|---:|---:|---:|---:|---:|
| Base 16 | 2000 | 8 | 3000 | 3206 | 1500 / 1603 | 5530 / 5736 |
| Base 8 | 1500 | 6 | 2250 | 2405 | 1125 / 1202 | 4148 / 4303 |
| Base 4 | 1000 | 4 | 1500 | 1603 | 750 / 802 | 2765 / 2868 |

- Unknown widths select the nearest entry by `|w_table - width|` (first on tie).
- Format scaling fractions `(k_len, k_pitch)` applied with `round_ties_even`: `full = (1.0, 1.0)`, `half = (0.5, 0.5)`, `pano = (5530/3000, 5736/3206)`. Every full frame spans 375 blocks with ~400-block pitch.

### 2.2 Profile, Threshold, Sweep & Placement Algorithm

1. **Block profile (`FUN_10006870`):** For block $i \in [0, \lfloor \text{rows}/\text{block} \rfloor)$, take row `i * block`, compute $m = \operatorname{clamp}(\text{mean}_{x,c}(\text{row}) / 257.0, 0, 255)$ truncated to integer. Output $m$ if `positive` (slides), else $255 - m$ (negatives). Gaps read low, image frames read high.
2. **Histogram threshold (`FUN_10005d20` mode 0):**
   - Build 256-bin histogram $h[0..255]$ of profile; set $\text{floor} = \lfloor N / 150 \rfloor$.
   - Walk $i = 0 \dots 251$ (`0xFA + 1`) tracking peak `(peak, pk)`; break once `pk > floor` and `h[i] < floor(3*pk/5)`.
   - Walk `lo` down from `peak` while `lo > 0 && h[lo] >= pk / 20`.
   - Walk `hi` up from `peak` to `min(peak + 50, 255)` while `h[hi] >= pk / 10`.
   - If `4 * (peak - lo) < (hi - peak)`: walk $t$ up from `peak` while `t < 255 && h[t] >= pk / 2`, return $t$.
   - Else: return `hi + (hi - peak) / 2`.
3. **Threshold sweep (`FN_iFramePicturesSub`):** Let `lo_len = plen * 95 / 100`, `hi_len = plen * 115 / 100` (in blocks), and `good(t)` = count of contiguous runs of `prof[i] > t` with `lo_len < len < hi_len`. Starting at $t_0$, sweep `step = +2` then `step = -2` within `[1, 255]`, stopping each direction as soon as `good(t) < best_n`; update `(best_n, best_t)` strictly on `good(t) > best_n`.
4. **Placement (`FN_iFramingFindPictures`):** Binary mask `ones[i] = prof[i] > best_t`. Insert starts into map keyed by slot `floor(2 * start / pitch)` (first-placed wins):
   - **`LookForNicePictures`:** For each run `(s, l)` of `ones`:
     - If `lo_len < l < hi_len`: place `s + floor((l - plen) / 3)`.
     - Else if `lo_len + pitch < l < hi_len + pitch` (lost gap): place `s + floor((l - pitch - plen) / 3)` and `s + pitch`.
   - **Blind fallback (`FramingBlindlyPlacePictures`):** If no pictures placed, return `floor((pitch - plen)/2) + k * pitch` for $k \in [0, \max(0, \lfloor (N - 4)/\text{pitch} \rfloor))$.
   - **`LookInBetweenEnds`:** Between adjacent sorted starts $(a, b)$ with $\text{span} = b - a$, let $k = \lfloor \text{span}/\text{pitch} \rfloor$; if $\text{span} - k \cdot \text{pitch} < \lfloor \text{pitch}/4 \rfloor$, decrement $k$. Place $a + \lfloor j \cdot \text{span} / (k + 1) \rfloor$ for $j = 1 \dots k$.
   - **`LookAtEnd` / `LookAtBeginning`:** Using prefix sums of `ones` and `gap = max(pitch - plen, 1)`, slide a `plen`-wide window across `start + k` for $k \in [0, \text{gap})$, maximizing `(ones_in_window, -|k - floor(gap/2)|)` and requiring `ones_in_window >= floor(plen / 2)`. Step forward from `last + plen + floor(gap/2)` (accepting `q > last`) and backward from `first - pitch - floor(gap/2)` (accepting `q < first`).
5. **Ribbon row conversion:** Multiply sorted unique block starts by `block`, clamp to `[0, max(0, rows - length)]`, crop `[start, start + length) × [0, width)`.

### 2.3 Cut-Strip Repacking & `RowMap`

When a raw contains multiple cut strips, the sidecar's `strips` section (`version == 1`, `row_samples` matching layout) stores `strips: [{ start, film?, end, dx[] }]`:

1. **Leader trimming:** Each strip's start is advanced to $\min(\max(\text{start},\; \max(0, \text{film} - \text{LEAD\_ROWS})), \text{end})$ where `LEAD_ROWS = 200` (`pakonLeadRows`). Empty strips are dropped.
2. **DX film-order sorting (`DX.stripOrder`):** Each raw DX frame byte maps to `frameKey`: frame number `62 → -2`, `63 → -1`, else `frame`, encoded as `2 * f + half_frame_bit`. Each strip's sort key is the lower median of its `dx` codes (inheriting the previous strip's key if empty, or `Int32.min` if first). Stable sort by `(key, original_index)` produces `order` and `reordered`.
3. **Repacking:** If `reordered || trimmed` (`plan.repacked == true`), RGB and IR ribbons are contiguously repacked in `order` over `plan.ranges`, emitting `StripInfo(start, end, fed: i + 1)`.
4. **`RowMap`:** Built whenever `trimmed == true` to migrate boxes saved on an older untrimmed ribbon. Each segment records `(old: Range<Int>, newAt, newLen, dropped)`. For a legacy row $r$, find first segment with $r < \text{old.upperBound}$ (or last segment):
   $$\text{map}(r) = \text{newAt} + \min\!\Big(\max\!\big(0,\; \max(0, r - \text{old.lowerBound}) - \text{dropped}\big),\; \max(0, \text{newLen} - 1)\Big)$$
5. **Per-strip framing (`frameStrips`):** Runs `frameGrid` independently on each strip's row range `[st.start, st.end)` (skipping strips shorter than `length`) and shifts starts by `st.start`, preventing open-gate gaps between strips from being framed.

---

## 3. Digital ICE (Dust & Scratch Removal)

**Reference files:** `pakon-image/src/ice.rs`, `pakon-oem/src/dice.rs` · `Sources/PakonImage/{ICE,MetalEngine}.swift`

Dust removal operates on registered, flat-fielded linear 16-bit crops (`raw - 300` clamped to `[0, 65535]`) and their aligned IR plane **before** rotation and color rendering. Silver B&W (no IR lane) is excluded; E-6 slides are supported (OEM DICE passes `negative = false`).

### 3.1 Density Domain & Linear Regression Calibration

- **Log2 density domain** ($M = 65535.0$):
  $$D(v) = \frac{M}{16}\log_2(v + 1), \qquad D^{-1}(d) = \operatorname{clamp}\!\left(2^{16 d / M} - 1,\; 0,\; M\right)$$
- **Calibration (`calibrate`):** Area-average red and IR by $4\times 4$ blocks (`reduce4`). Clear-film threshold $\tau = 8847.23$.
  - Over all pixels with $\text{IR} > \tau$, weight $w_i = \text{IR}_i^2$:
    $$r_{\text{ref}} = \frac{\sum w_i D(R_i)}{\sum w_i}, \qquad \text{ir}_{\text{raw}} = \frac{\sum w_i D(\text{IR}_i)}{\sum w_i}$$
  - Partition reduced planes into $8\times 8$ tiles. For every tile whose 64 pixels all satisfy $\text{IR} > \tau$, compute tile means $(t_r, t_i)$ of $(D_R, D_{\text{IR}})$ and raw IR tile sum $t_{\text{raw}}$. For each $4\times 4$ quadrant $(dy_0, dx_0) \in \{0, 4\}^2$:
    $$q_r = \bar{D}_R^{(4\times 4)} - t_r, \quad q_i = \bar{D}_{\text{IR}}^{(4\times 4)} - t_i, \quad s = \frac{q_i}{q_r}$$
    Accumulate weighted least-squares slope over finite $|s| \le 0.2$ (`SLOPE_LIMIT`) with weight $w_q = q_r^2 \cdot t_{\text{raw}}^2$:
    $$c = \frac{\sum s\, w_q}{\sum w_q}, \qquad \text{ir}_{\text{ref}} = \frac{\text{ir}_{\text{raw}} - c\, r_{\text{ref}}}{1 - c}$$
    (If no clear pixels exist, return input unchanged.)

### 3.2 IR Density Gating, `irTailFactor`, Confidence & Mask Dilation

- **Anchors & constants:** $\operatorname{anchor}(f) = \lfloor M \cdot f \rfloor$, `PAKON_METERING = 0.985`, `B_ANCHOR = 0.98`, `PHI_ANCHOR = 0.065`, `THETA = 1.0`, `RAMP = -960.42`, `W_FLOOR = 0.02`, `MIN3_DPI = 550`, `CONTRAST_DPI = 1600`.
  $$\text{met} = D(\operatorname{anchor}(\text{metering})), \quad b = D(\operatorname{anchor}(0.98)), \quad \text{margin} = (M - b) + (M - \text{met})$$
  $$\theta = 1.0 + \text{met} - M, \quad \text{rampBias} = \text{ir}_{\text{ref}} + b - M, \quad \text{rampS} = \frac{1}{-960.42}, \quad \phi = D(\operatorname{anchor}(0.065))$$
- **IR density gate:**
  $$g(y, x) = \frac{D(\text{IR}(y, x)) - c \cdot D(R(y, x))}{1 - c} - \theta$$
- **`irTailFactor` (per-column dark-tail margin, requires $H \ge 50, W \ge 60$):**
  1. Global median scale: $\text{scale} = \max(\operatorname{median}(\text{IR}), 1.0)$ (Swift uses an exact 65,536-bin histogram median on `PlaneU16`).
  2. For each column $x$ and interior rows $y \in [3, H - 3)$, compute 5-row vertical median $m_5(y, x) = \operatorname{median}(\text{IR}[y-2 \dots y+2, x])$ and normalized residual $\delta(y, x) = (\text{IR}(y, x) - m_5(y, x)) / \text{scale}$.
  3. Column tail $t_x = \max(-P_{0.5}(\delta(\cdot, x)), 10^{-6})$; central reference $\text{ref} = P_{75}(t[\lfloor W/4 \rfloor .. \lfloor 3W/4 \rfloor])$.
  4. 15-column edge-clamped median smoothing: $\text{tail}_x = \operatorname{clamp}(\operatorname{median}(t[x-7 \dots x+7]) / \text{ref},\; 1.0,\; 4.0)$.
  5. Combined column factor $k_x = \max(\text{irNoiseFactor}[x], \text{tail}_x)$ widens the gate threshold by $\text{colExtra}_x = (\operatorname{clamp}(k_x, 1, 4) - 1) \cdot \text{margin}$.
- **Confidence dilation (`confidence`):**
  - When $\text{DPI} > 550$ (true for all Pakon bases), apply separable $3\times 3$ minimum filter (edge-clamped) to $g$ yielding $m(y, x)$, else $m = g$.
  - $w(y, x) = \operatorname{clamp}\big(1.0 + (\text{rampBias} - (m(y, x) + \text{colExtra}_x)) \cdot \text{rampS},\; 0.02,\; 1.0\big)$.
- **Defect mask & dark-border exclusion (`decide`):**
  - $\text{dark}(y, x) = (g(y, x) < \phi)$.
  - `rowDark` = 9-pixel horizontal logical AND (`and3Cols(k=1)` then `and3Cols(k=3)`); `colDark` = 9-pixel vertical logical AND (`and3Rows(k=1)` then `and3Rows(k=3)`).
  - Exclude any pixel where `rowDark(y ± 4, x)` or `colDark(y, x ± 4)` is true (prevents rebuilding along sprocket/frame borders or opaque regions):
    $$\text{mask}(y, x) = \neg\big(\text{rowDark}_{y-4} \lor \text{rowDark}_{y+4} \lor \text{colDark}_{x-4} \lor \text{colDark}_{x+4}\big) \land (w(y, x) < 1.0)$$

### 3.3 3-Level Octagon / Tent Pyramid Rebuild & Highlight Protection

Let $w g = w \cdot g$ and $w d_c = w \cdot D(I_c)$ for $c \in \{R, G, B\}$.

- **Pyramid filters $S_l$:**
  - **Level 0 ($9\times 9$ octagon, 69 taps, scale $1/69$):** Row spans `(dy, dx_lo..dx_hi)`: `(-4,-2..2), (-3,-3..3), (-2..2,-4..4), (3,-3..3), (4,-2..2)`. Columns replicate edge; rows past edge contribute 0.
  - **Level 1 ($5\times 5$ octagon, 21 taps, scale $1/21$):** Row spans `(-2,-1..1), (-1..1,-2..2), (2,-1..1)`. Same boundary rules.
  - **Level 2 ($3\times 3$ binomial tent, scale $1/16$):** Separable `[1, 2, 1] × [1, 2, 1] / 16`; cells past any edge contribute 0.
  - **Level 3:** Full-resolution unblurred $(w, g, D_c)$.
- **Normalized levels ($l \in \{0, 1, 2\}$):** $C_l = S_l(w)$, $P_l = S_l(wg) / C_l$, $L_{l,c} = S_l(wd_c) / C_l$ (0 where $C_l = 0$).
- **Gate band differences & 4-neighbor cross min/max:**
  - $B_l = P_l - P_{l-1}$ for $l \in \{1, 2, 3\}$.
  - When $\text{DPI} > 1600$ (`crossBeta = true`, i.e., Base 16 at 2117 DPI): for each band $l$, compute $(\text{lo}_l, \text{hi}_l)$ as the min and max of $B_l$ over the pixel and its 4 cardinal neighbors `(0, ±1), (±1, 0)`; else $\text{lo}_l = \text{hi}_l = B_l$.
- **Per-pixel channel reconstruction** (`GAMMA = 1.1`, `DETAIL_GAIN = 1.25`, LS-5000 soft-threshold table $A[c][l-1] = (a_{\text{hi}}, a_{\text{lo}})$):

| Channel $c$ | Band $l=1$ `(a_hi, a_lo)` | Band $l=2$ `(a_hi, a_lo)` | Band $l=3$ `(a_hi, a_lo)` | Dither $\alpha_c$ |
|---|---|---|---|---:|
| R (0) | `(1.210, 1.090)` | `(1.170, 1.080)` | `(1.040, 0.960)` | `0.015` |
| G (1) | `(1.230, 1.130)` | `(1.140, 1.050)` | `(0.930, 0.840)` | `0.015` |
| B (2) | `(1.130, 1.040)` | `(1.080, 1.020)` | `(0.970, 0.890)` | `0.025` |

  - Band confidences: $\text{conf} = [\min(2 C_1, 1.0),\; C_2,\; C_3^2]$.
  - Initialize $a = L_{0,c} + 1.1 \cdot (\text{ir}_{\text{ref}} - P_0)$.
  - For $l = 1, 2, 3$: let $\text{detail} = (L_{l,c} - L_{l-1,c}) \cdot 1.25$; swap $(a_{\text{lo}}, a_{\text{hi}})$ if $\text{hi}_l < 0$; $\text{lo}_T = a_{\text{lo}} \cdot \text{lo}_l$, $\text{hi}_T = a_{\text{hi}} \cdot \text{hi}_l$; soft-threshold residual $r = \text{detail} - \text{lo}_T$ if $\text{detail} < \text{lo}_T$, $\text{detail} - \text{hi}_T$ if $\text{detail} > \text{hi}_T$, else $0$; accumulate $a \mathrel{+}= r \cdot \text{conf}_{l-1}$.
  - **Deterministic grain dither:** Within $\eta = (D(\lfloor 0.01 M \rfloor), D(\lfloor 0.99 M \rfloor))$, add $d = \frac{4}{(\eta_{\text{hi}}-\eta_{\text{lo}})^2}(a-\eta_{\text{lo}})(\eta_{\text{hi}}-a) \cdot (u - 0.5) \cdot \alpha_c \cdot a$ (if $a + d \in (\eta_{\text{lo}}, \eta_{\text{hi}})$), where $u \in [0, 1)$ is Stafford's Mix13 hash of `(pixel_index << 2) | c` (`0xBF58476D1CE4E5B9`, `0x94D049BB133111EB`).
  - **Normal-mode & highlight protection:** Discard pixel if any channel has $\text{rebuilt}_c \le 0$. Otherwise enforce upward-only rebuild:
    $$d_{\text{final},c} = \max(\text{rebuilt}_c, D(I_c)), \qquad v_{\text{final},c} = \max\!\big(D^{-1}(d_{\text{final},c}),\; I_c\big)$$
    Dust/scratches only block light (lower transmission), so clamping upward ensures highlights and clean pixels are never darkened. In `cleanFrame`, `raw - 300` is clamped $\ge 0$ and output writes `floor(v + 300.5)`.

### 3.4 Metal GPU-Resident Implementation & CPU Parity

In Swift (`MetalEngine.runICEPipeline`), calibration (`reduce4` + `ICE.calibrate`) runs on CPU while the full-resolution pipeline executes in **one `MTLCommandBuffer` and one `MTLComputeCommandEncoder`** across 7 MSL compute kernels using GPU-private (`storageModePrivate`) pooled scratch (`IceScratch`, max 2 cached instances, concurrency gated by `DispatchSemaphore(value: 2)`):

1. `iceDensityGateU16Kernel` / `F32` (1D, TG $\le 256$): writes `float4(g, dR, dG, dB)` → `lvPL3`.
2. `iceConfidenceAndWeightKernel` (2D, $16\times 16$): fused $3\times 3$ min + `colExtra` + weight → `wBuf`, `wPackBuf`.
3. `iceDecideMaskKernel` (2D, $16\times 16$): 9-wide row/col dark checks at $\pm 4$ → `maskBuf`.
4. `iceLevel0Kernel` (2D, $16\times 16$, $24\times 24$ shared tile `tW[576], t4[576]`): 69-tap octagon → `lvPL0`.
5. `iceLevel1Kernel` (2D, $16\times 16$, $20\times 20$ shared tile `tW[400], t4[400]`): 21-tap octagon → `c1Buf`, `lvPL1`.
6. `iceLevel2TentKernel` (2D, $16\times 16$, $18\times 18$ shared tile `tW[324], t4[324]`): $3\times 3$ tent → `c2Buf`, `lvPL2`.
7. `iceRebuildU16Kernel` / `F32` (2D, $16\times 16$): evaluates bands and 4-neighbor cross min/max **only on masked pixels**, updating `rgbBuf` in place + `doneBuf`.

**CPU vs Metal parity bounds** (verified in `Tests/PakonImageTests/ImageTests.swift`):
- **ICE:** Identical rebuilt pixel mask (`gMask == cMask`); max channel difference `< 5.0` counts out of `65535` (float32 GPU accumulation vs CPU float64 octagon prefix sums & rebuild accumulator).
- **OEM Render (`renderOemKernel`):** Max channel difference `<= 4` counts out of `65535`.

*(Legacy Rust `pakon-oem/src/dice.rs` alternatively ran `oem/DMLDICELib.dll` under 32-bit x86 Unicorn on 14-bit planes `(raw - 300)/4` with `DMLDICEBegin(0x65, ...)` / `DMLDICEProcess(..., black=300, negative=(film != slide))`, copying back only modified pixels as `v * 4 + 300`.)*

---

## 4. Color Engines & Adjustments

**Reference files:** `pakon-image/src/{colour,nra,ast,citras,pfd,psi24,ebp,slide,adjust,fallback,balance}.rs`, `pakon-oem/src/{sba,kcdfs,cna,dra,contrast,flesh}.rs` · `Sources/PakonImage/{Colour,AnselStages,Balance,PSI24,EBP,Slide,ICC,Fallback,RollEngine}.swift`

### 4.1 Common Front-End: Density LUT, 3×10 Matrices & 52³ RPD Tables

1. **ColNeg Density LUT (`c41_lut`):** 16,384 `f32` entries (computed in `f64`, 3500 codes per density decade):
   $$\text{LUT}[0] = 16383.0, \qquad \text{LUT}[i] = \operatorname{clamp}\!\left(3500 \cdot \log_{10}\!\left(\frac{16383}{i}\right),\; 0,\; 16383\right) \quad (i = 1 \dots 16383)$$
   Input indexing for negatives: $x = \lfloor \operatorname{clamp}((\text{raw}_{16} - 300) / 4,\; 1,\; 16383) \rfloor$.
2. **3×10 Density Polynomial (`NegMatrix` / `PosMatrix` from EEPROM section A `0x026` / `0x09e`):**
   $$\text{out}_c = \operatorname{clamp}\!\big(m_0 R + m_1 G + m_2 B + m_3 R^2 + m_4 G^2 + m_5 B^2 + m_6 RG + m_7 BR + m_8 GB + m_9,\; 0,\; 4095\big)$$
   (Note exact cross-term order: `RG`, `BR`, `GB`.) Output is **12-bit RPD** in $[0, 4095]$.
   - Default `PosMatrix` (when no EEPROM): $0.25 \cdot I$ (`m[c][c] = 0.25`, all other terms `0`).
   - PSI 2.4 fallback generic `NegMatrix` (`psi24_neg_matrix_default`, derived from `_ClientColNegMat.txt / 4` + F-135 baseline intercepts `[164, 435, 645]`):
     - R: `[1.11882/4, -0.10130/4, -0.01161/4, 0..0, 164.0]`
     - G: `[-0.20096/4, 1.10082/4, 0.11698/4, 0..0, 435.0]`
     - B: `[-0.11657/4, 0.04834/4, 1.08274/4, 0..0, 645.0]`
3. **52³ 3D Output Tables:** Pre-sampled LittleCMS 8-bit perceptual transforms on uniform nodes $0, 5, 10, \dots, 255$ (`52 × 52 × 52 × 3` bytes = 421,824 B, loaded as `u8 / 255.0`), evaluated **trilinearly** at `rpd / 4095.0`:
   - `rpd.srgb52.u8` (`rpd.pf` → sRGB): PSI 3, PSI 3 Premium, B&W, Fallback JPEG.
   - `rpd_24.srgb52.u8` (`rpd_24.pf` → sRGB): PSI 2.4 B&W / RPD table reference.
   - `romm.srgb52.u8` (`romm.pf` → sRGB): E-6 Slide output.

---

### 4.2 PSI 3 & PSI 3 Premium

**Exact RPD Stage Order (`render_oem_scp`):**
1. Raw 16-bit → Density LUT → 3×10 `NegMatrix` → 12-bit RPD (`rpd_base`).
2. **NRA** (on integer-rounded 12-bit RPD, before balance/SCP).
3. **SCP LUT** (3 × 4096 linear-interpolated 12-bit table, clamped `[0, 4095]`).
4. **Scene Balance** (`rpd * gain + offset`, clamped `[0, 4095]`).
5. **Lens Falloff** (`min(rpd + falloff[r], max)`).
6. **AutoTone** *(PSI 3 Premium only)*: PFD (high aggressiveness, default) or Citras (if PFD off) or AST (low aggressiveness) or Point LUT (if Citras off).
7. **User Adjustments:** Contrast (pivot 1550) → RGB + Brightness offsets → Zone Adjustments (Stage 1: `lights`/`darks` broad highlight/shadow density with positive smoothstep RPD 1350–2250 clamped `+480`, two-stage negative RA-4 highlight shoulder RPD 1300–3350 clamped `-800`, and shadow smoothstep RPD 850–1750 clamped `±480`; Stage 2: `whites`/`blacks` non-overlapping endpoint white-point RPD 1600–2300 / 1600–3300 and black-point RPD 0–1400 curves leaving pivot 1550 untouched; Stage 3: highlight/shadow split color balance with highlight rolloff and shadow toe protection) → Unsharp mask.
8. *(B&W only)* Average `(R+G+B)/3` across channels.
9. `rpd.pf` 52³ trilinear LUT (with optional saturation/tone delta) → 16-bit sRGB `round(v * 65535)`.

#### NRA (40-Tap Star Bilateral Noise Reduction)
- **Default:** Disabled by default (`RollEnv.useNra = false`) to preserve fine shadow grain and architectural detail; explicit `useNra: true` callers remain supported. See [SHARPNESS_AND_LOCAL_CONTRAST.md](../SHARPNESS_AND_LOCAL_CONTRAST.md).
- **Data table:** `oem/ansel/noiseTable/negative35-0100.tbl` (4096 rows × 3 bands, σ per 12-bit RPD code).
- **Shadow falloff (`FUN_10255c20`):** Below per-band knee `[700, 1000, 1300]` (R/G/B), decrement σ per code value by IEEE-754 float slopes `[0x3D1E54EA (0.038655), 0x3D17689D (0.036965), 0x3D2BB08D (0.041916)]`, clamped at 0. Quantize `sigma[b][i] = round_ties_even(scale * tbl[b][i])` (`scale = 1.0`).
- **Kernel (`WINDOW = 11`, edge-replicated border):** For center pixel $c$, look up $s = \sigma[b][c]$. If $s = 0$, leave unchanged. Otherwise inspect the 40 non-center taps on the 4 lines through the center (row, column, main diagonal, anti-diagonal, distance $d \in 1 \dots 5$). Include every tap $v$ satisfying strict $|v - c| < s$ (`c - s < v < c + s`). Output uses the OEM MMX reciprocal mean with count $n \in [0, 40]$ of accepted neighbors:
  $$\text{recip}[n] = \left\lfloor \frac{2^{30}}{n + 1} \right\rfloor + 1, \qquad \text{out} = \left\lfloor \frac{\text{sum} \cdot 4 \cdot \text{recip}[n]}{2^{32}} \right\rfloor$$
- **Swift GPU acceleration:** Dispatches `nraStarKernel` ($16\times 16$ TG, $26\times 26$ shared tile) when `w * h >= 500_000`.

#### Lens Falloff
- **Data file:** `oem/ansel/falloff/falloff-srcType-SUC-NEGATIVE_35-NO.dpi` (`scale = 1250`, `max = 4095`, `stops = 0.70`).
- **Radial LUT (`ImaLensFalloffOp`, `FUN_102de380`):** For picture dimensions $(w, h)$ with center $(c_x, c_y) = (\lfloor w/2 \rfloor, \lfloor h/2 \rfloor)$ and $\text{diag} = \sqrt{w^2 + h^2}$:
  $$\theta = \arccos\!\left(0.5^{\text{stops}/4}\right), \qquad f = \max\!\left(1.0,\; \operatorname{trunc}\!\left(\frac{\text{diag}}{2 \tan\theta}\right)\right)$$
  $$\text{offset}[i] = \operatorname{trunc}\!\left(\text{scale} \cdot \log_{10}\!\left(1 + \frac{i^2}{f^2}\right)\right), \qquad i = 0 \dots \lfloor \sqrt{c_x^2 + c_y^2} \rfloor$$
  Added equally to R, G, B and capped at `max` (`4095`). At 3000×2000: $f = 3440$, corner lift = `131` RPD (0.7 stops).

#### Scene Balance: Legacy Unicorn Ansel vs Native Swift

- **Legacy Rust (`pakon-oem` Unicorn 32-bit x86 emulation of `oem/PakonIMAu.dll`):**
  1. **SBA + FOS + SCP (`sba.rs`):** Decodes `pcode-dls_1.7` (`SbaDecodePcode`) and `sfsTable35` (`Makesfs`), selects `.dpi` via `sba.map` + DX code (`sba-CN-default.dpi` default). Each frame is area-averaged to 192×128 landscape RPD → `createAlgData` (24×36 grid) → `Sba()` pass 1 → roll-wide `SbaCalcFosResults` (3×3 closed-form eigen solve in opponent axes $N=(R+G+B)/\sqrt{3}$, $GM=(2G-R-B)/\sqrt{6}$, $ILL=(B-R)/\sqrt{2}$; requires $\ge \text{mff} = 4$ frames, else single-frame mode 0). `SbaBuildSCPLuts` builds 3×4096 zero-pivot SCP LUTs (`SCPLut-...dpi`: `proportionalCorrection = 0.7`, `slopeDeltaThreshold = 0.30`). Images & scene `dmin` (99.9th percentile of clear leader, central 3/4) pass through SCP LUTs → second pass `Sba()` + `Preference()` → per-frame RGB shifts.
  2. **Flesh (`flesh.rs`):** Runs `AnsFleshCapabilityImpl::analyze` (V1 1D LST probability tables `condProbTbl-{l,s,t}.tbl`, region threshold 0.05, `fleshCountThresh = 0.625%`, `fleshNeutralAim = 2740`, `frontLitBeta = backLitBeta = 0.69`), adding a single neutral exposure shift to R, G, B.
  3. **Premium AutoTone LUT (`cna.rs` → `dra.rs` → `contrast.rs`):**
     - `CNA`: Histogram + Laplacian edge histogram of neutral, smoothed tone scale pinned at 1550 (`ansel-cna-default-default.dpi`), plus ELMO dark-saturated pixel test (`elmoCriticalPercent = 5%` caps aggressiveness at 1).
     - `DRA`: Compresses range outside `paperMin..paperMax = 1200..2000` about 1550 (`ansel-dra-default-default.dpi`, normal lighting `.ttc` identity), composed as `dra[cna[i]]`.
     - `ContrastAdjust`: Constrains 20-code window slopes (`csNSamples = 5`, `csLowerIndex = 51`, `csUpperIndex = 3999`, pivot 1550) to `contrast-CNEnhanced.dpi` min/max limits.
     - `ToneHelper`: `AllOnTree1` root split on luma $\sigma \ge 1.0 \implies \text{aggr} = 2$ (high), else $1$ (low).
- **Native Swift (`BalanceEngine.nativeSceneBalance`):** Pure-Swift replacement with zero x86 emulation:
  1. **Sampling:** Inset 5% on each border (`h/20`, `w/20`), subsample ~64×96 RPD pixels per frame, keeping pixels with $\max(R,G,B) < 4000$.
  2. **Zero-pivot IRLS FOS SCP LUTs:** Across all roll samples ($\ge 64$), discard darkest 20% by mean luminance ($> P_{20}$). Initialize $k_c = \bar{m} / \max(m_c, 100)$ from channel medians. Run **3 IRLS iterations**: compute $n = (k_0 R + k_1 G + k_2 B)/3$, opponent chroma $c_1 = (k_0 R - k_2 B)/\sqrt{2}$, $c_2 = (2 k_1 G - k_0 R - k_2 B)/\sqrt{6}$, weight $w = 1 / (1 + (c_1^2 + c_2^2) / 150^2)$, regress $\text{raw}_c = \sum w I_c n / \sum w I_c^2$, normalize by geometric mean $\text{gm} = (\text{raw}_0 \text{raw}_1 \text{raw}_2)^{1/3}$. Apply proportional correction `0.85` and clamp:
     $$\text{scpGain}_c = \operatorname{clamp}\big(1 + 0.85(k_c - 1),\; 0.72,\; 1.38\big), \qquad \text{scpLut}_c[i] = \operatorname{clamp}(\lfloor i \cdot \text{scpGain}_c + 0.5 \rfloor, 0, 4095)$$
  3. **Highlight-safe, chroma-weighted per-frame SBA:** Map frame samples by `scpGain`, compute luminance percentiles $P_{10}, P_{50}, P_{90}, P_{95}$:
     - Exposure shift: $\Delta_{\text{exp}} = 0.50 \cdot (1565.0 - P_{50})$; if $P_{95} + \Delta_{\text{exp}} > 2090.0$, cap at $2090.0 - P_{95}$; clamp $\Delta_{\text{exp}} \in [-260, +300]$.
     - Color shift: Over pixels with $n > 750 \land \max(R,G,B) < 3600$, weight by $w = 1 / (1 + (c_1^2 + c_2^2)/135^2)$. If $\sum w > 10$, compute weighted means $(m_R, m_G, m_B)$ and mean $\bar{m}$:
       $$\Delta_c = \operatorname{clamp}\big(0.28 (\bar{m} - m_c),\; -110,\; +110\big), \quad \text{then subtract } \overline{\Delta} \text{ (zero-mean)}$$
     - Final frame shift: `shift[c] = expShift + colShift[c]`. Supports optional roll-wide `colourLock` (replaces frame chroma shift with roll-mean chroma shift while keeping per-frame exposure).
  4. **Premium adaptive tone curve:** $\text{span} = \max(P_{90} - P_{10}, 200)$. If $\text{span} < 900$ (`lowContrast`): linear boost `1.12` about `1550`, `aggr = 1` (routes to AST); else gentle `0.96` about `1550`, `aggr = 2` (routes to PFD/Citras).
- **Fallback roll balance (`roll_balance`):** Used when SBA is disabled. Keeps film-base RPD (`dmin`: 12 bands × 1500 rows, 99.5th percentile `< 63000`, median across bands) fixed and moves roll picture median (excluding darkest 20% and $\ge 4000$) halfway (`OEM_BALANCE = 0.5`) toward neutral:
  $$\text{gain}_c = \frac{\text{med}_c + 0.5(\overline{\text{med}} - \text{med}_c) - \text{base}_c}{\max(\text{med}_c - \text{base}_c,\; 100)}, \qquad \text{offset}_c = \text{base}_c (1 - \text{gain}_c)$$

#### Premium Tone Stages (Identical in Rust & Swift)
- **AST (`ast.rs` / `AnselStages.swift`, low aggressiveness):** Computes LUT slope over `±10` entries (`slopeDelta = 10`, clamped `[-8, 8]`, quantized by `slopeFactor = 500`). Maps slope $x$ with `nominalSlope = 1.0`, `low = high = 0.5`: $g(x) = x / (0.5(1-x) + x)$ if $x \ge 1$ else $0.5(x - 1) + 1$, stored in Q14 (`round(g * 16384)`). Per pixel: $n = ((R+G+B)\cdot\text{0x5555} + \text{0x8000}) \gg 16$; $c' = \max(0,\; \text{lut}[n] + ((g[n](c - n) + \text{0x2000}) \gg 14))$.
- **Citras (`citras.rs` / `AnselStages.swift`, fallback when PFD off):**
  1. Neutral $N = (R+G+B+1)/3$; MIRROR-pad to $8\times 8$ blocks and block-average (round half away from 0).
  2. Separable 49-tap normalized Gaussian ($\sigma = 8.25$ blocks, radius $\lfloor 3\sigma \rfloor = 24$, MIRROR boundary) → pedestal $P$.
  3. Avoidance table over squared forward gradient $g = (P - P_{\text{right}})^2 + (P - P_{\text{below}})^2 \le 4095$: `high = trunc(8057.2168125 / σ²) = 118`, `low = max(0, trunc(0.1273 * high - 18)) = 0`, raised-cosine transition from `100` to `minAvoidance = 70` (last row/col = `70`).
  4. Integer centered linear upsampling ($\times 8$, extrapolated half-block ends) of $P$ and `avoid`.
  5. $\text{idx} = \operatorname{clamp}(N - (\text{avoid}\cdot(N - P) + 50)/100, 0, 4095)$; add `lut[idx] - idx` to R, G, B.
- **PFD (`pfd.rs` / `AnselStages.swift`, high aggressiveness, bit-exact with DLL):**
  - Default `pfd-CN-35-default.dpi`: `n_levels = 8` (capped when halved `min_dim < 5`), `pedestal_sigma = 0.9` (5-tap reflected Gaussian), `gradient_thresholds = [82, 82, 74, 65, 57, 49, 49]`, `residual_threshold_factor = 0.8`, `control_signal_threshold = 60`, `control_signal_gain = 1.4`, `n_base_filter_passes = 1`.
  - Color split: $n = ((R+G+B)\cdot\text{0x5555} + \text{0x8000}) \gg 16$, $C_1 = (2G - R - B)/4$, $C_2 = (R - B)/2$ (rounded away from 0).
  - Pyramid: 2×2 block reduce to $\lceil n/2 \rceil + 1$ with offset pairs; detail = level minus 9-3-3-1 bilinear expand `((s + 8) >> 4)`.
  - Reconstruction (coarse to fine): 3×3 mirrored box gradient $g = g_x^2 + g_y^2$ compared against $(6t)^2$ → control signal $c \in [0, 128]$ (128 = flat if $g \le \text{lim}$, 0 = edge if $g \ge 4\text{lim}$, 301-entry `RAMP` table between; coarser flat signal above 77 raises $t$ by `trunc((c - 77) * 1.4)`). Base levels (6–7 at 8 levels) blend toward Gaussian blur by $c/128$; finer levels scale detail by $(128 - c) \gg 7$ with thresholds $\times 0.8$.
  - Pedestal clamped to `[0, 4095]`; texture $= n - \text{pedestal}$; new neutral $n' = \text{lut}[\text{pedestal}] + \text{texture}$; inverse transform $R, B = n' - \frac{2}{3} C_1 \pm C_2$, $G = n' + \frac{4}{3} C_1$ (Q16 `0x15554`), clamped `[0, 4095]`.

---

### 4.3 PSI 2.4

**Pipeline:**
`raw 16-bit → Density LUT + 3×10 NegMatrix → Smoothed SCP LUT (9-tap moving avg clamped ±0.5) + Balance Shift + RGB/Brightness Offsets → 65³ Kodak CMM Tetrahedral LUT → EBP (Gain & Offset → Auto Gamma → Noise Filter → Black Print) → Anchored sRGB Contrast Curve → 33³ sRGB Lab Sat/Tone Table → 16-bit sRGB`

#### 65³ Kodak CMM Tetrahedral LUT (`psi24.rs` / `PSI24.swift`)
- Pre-sampled `kodakcms.dll` `SpCombineXforms(rpd.pf, srgb.pf)` on $65^3$ R-major grid (nodes `round(i * 4095 / 64)`):
  - `cmm65_u8.u8` (823,875 B, `SpEvaluate` type 1 u8): exact 8-bit path & HQ decision path.
  - `cmm65.u16` (1,647,750 B, `SpEvaluate` type 5 u16): HQ continuous float planes.
- **Tetrahedral interpolation** (6 tetrahedra along main diagonal) at `rpd / 4095.0`.
- **0-Clip cliff blending:** Where any channel $< 0.5$ and any tetrahedron corner lies on or 6-axis-adjacent to a zero-clipped node, blend smoothly into linear-light tetrahedral interpolation (`cmmLin` / `cmm8Lin`, where zero-clipped nodes extrapolate linearly below 0 via `min(mean(2*v1 - v2), 0)`), then re-encode `lin_to_srgb(max(l, 0))`. Eliminates seams across the R=0 sky gamut cliff.

#### EBP Stages (`ebp.rs` / `EBP.swift`)

Exact 8-bit path stores planes as `level << 4` (`u16`); HQ path computes all decisions on the exact 8-bit copy (`hq_params` / `hq_params_fast`), then runs continuous float stages on `[0, 255]` planes (`hq_apply`, with `MetalEngine.applyEbpGainGamma` available on macOS) with an **analytic truncation loss model** (`loss_model = true`, zero fitted constants) reproducing integer floor/truncation bias:

1. **Gain & Offset (`ImaEBPGainAndOffsetOp`):**
   - Per-channel 256-bin histogram after separable `[1, 4, 6, 4, 1] >> 4` blur.
   - `nb = round(0.0010 * N)` (0.10% black), `nw = round(0.0015 * N)` (0.15% white) → per-channel `[lo, hi]`.
   - White harmonization: `avg = sum(hi) / 3`. If `hi[R] <= avg`: `hi[c] = (hi[c] + avg) / 2`; else (`bVar2 = true`): `hi[c] = ((hi[c] + hi[R]) / 2 + 255) / 2`. Black: if `((lo[R] + lo[B]) >> 1) < lo[G]`, clamp `lo[G]` down to it.
   - Range $r_c = \text{hi}_c - \text{lo}_c$; if $\min(r) < 128$, widen all ranges to $\min((r_c \cdot 128 + \lfloor r_{\min}/2 \rfloor) / r_{\min},\; 255)$ (caps stretch near $2\times$). Stage-1 gain $s_c = 255 / r_c$, offset $\text{lo}_c$.
   - Stage-1 unblurred luma histogram (bin `(3 + 2*(R+G+B))/6`): find `lo2` from bin 3 up and `hi2` from bin 252 down where centered 3-bin sum reaches `cnt2 = round(N * 0.06 * 0.03)` (`cnt2 / 2` for `hi2` under `bVar2`).
   - If `(lo2 <= 5 && hi2 >= 250) || hi2 < lo2 + 63.75`: stage 1 only ($k_1 = 1$). Else piecewise knee: $t_l = \lfloor 2\cdot\text{lo2}/3 \rfloor$ if $\text{lo2} > 5$ else $\text{lo2}$; $t_h = (\text{hi2}\cdot 3 + 255) \gg 2$ if `bVar2` else $(\text{hi2} + 255)/2$; $k_1 = (t_h - t_l)/(\text{hi2} - \text{lo2})$, $k_2 = (255 - t_h)/(255 - \text{hi2})$.
   - Effective gain passed to Gamma: $p = k_1 \cdot \frac{3 \cdot 255}{\sum r_c}$.
2. **Auto Gamma (`ImaEBPGammaOp`, `GAMMA_CAP = 2.0`):**
   - Q7 blurred luma: $b_5 = \text{blur}_{[1,4,6,4,1]\gg 4}(\text{luma}_8 \ll 7)$; bin `(b5 + 64) >> 7`.
   - Drop the 2 outermost non-empty bins at each end → trimmed `mean` and `median`. If remaining span $\le 63.75$ bins, $g = 1.0$.
   - Thresholds: $t_{\text{lo}} = \lceil 39.06 \times 2.56 \rceil = 100$, $t_{\text{hi}} = \lceil 48.82 \times 2.56 \rceil = 125$.
   - Dark ($g_2$, for $\text{mean} < t_{\text{hi}}$): $g_2 = \ln\!\big(\frac{(3\,\text{med} + t_{\text{hi}})\,\text{mean}}{(3\,\text{med} + \text{mean})\cdot 255}\big) / \ln(\text{mean}/255)$.
   - Bright ($g_1$, for $\text{mean} \ge t_{\text{lo}}$): $b_{35} = \text{blur}_{[1,2,1]\gg 2}(b_5)$, $\sigma = \sqrt{\sum (b_{35} - b_5)^2 / (N - 1)}$, edge threshold $\text{thr} = \lfloor 0.75\sigma + 0.5 \rfloor$; $e = \overline{(b_5+64)\gg 7}_{\text{edges}} / 255$; $g_1 = \ln((0.4882 + e)/2) / \ln(e)$.
   - Linearly blend $g_2 \to g_1$ on $[t_{\text{lo}}, t_{\text{hi}}]$, clamp to $[0.7, \min(2.0, \text{cap})]$.
   - Per pixel: $L = (R+G+B+1)/3$, $L' = 255 (L/255)^g$, $\text{slope} = (L / (255 p))^{g-1} p^g g$, chroma gain $g_k = ((0.5(\text{slope} - 1) + 1) / p)$, $c' = L' + \text{trunc}((c - L) g_k)$ (HQ loss model pulls chroma toward 0 by $0.5\operatorname{clamp}(\text{ch}, -1, 1)$).
3. **Noise Filter (`ImaEBPNoiseFilterOp`):**
   - Interior $3\times 3$ Laplacian $d = 8c - \sum_{8\text{-nb}}$ of $R - B$: $\text{nv} = \sum ((d^2 + 32) \gg 6) / (64 N_{\text{int}} - 64)$.
   - $Y = (R+G+B)/3$; if $\text{nv} > 0.25$, pre-blur $Y$ with `[1 1 1; 1 8 1; 1 1 1] >> 4`.
   - High-pass `hp3 = Y - lp3(Y)` (`[1,3,1]/5` H, `[1,2,2]/5` V matching DLL row-buffer overwrite) and `hp5 = Y - lp5(Y)` (`[1,4,6,4,1] >> 4`). Soft coring $X = \min(\lfloor 20\,\text{nv}+0.5 \rfloor, 10)$, $A = \min(0.4 + 2\,\text{nv}, 1.5)$, $B = \min(0.2 + 2\,\text{nv}, 1.0)$.
   - Chroma $C_1 = (2G - R - B)/4$, $C_2 = (B - R)/2$ from unblurred RGB → $3\times 3$ blur → separable smoothing by $m = \lfloor 10\,\text{nv}+0.5 \rfloor$: $m \le 2$ `[1,3,1]/5`, $m=3$ binom-3 `>>2`, $m \in \{4,5\}$ binom-5 `>>4`, $m \ge 6$ binom-9 `>>8`.
   - Rebuild: $R = Y' - (4 c_1 + 3)/6 - c_2$, $G = Y' + (8 c_1 + 3)/6$, $B = Y' - (4 c_1 + 3)/6 + c_2$.
4. **Black Print (`ImaEBPBlackPrintOp`):**
   - Global mean $M$ over all $3WH$ samples; $LT = \operatorname{clamp}(\lfloor 0.5 M + 0.5 \rfloor, 1, 50)$, $CT = \operatorname{clamp}(\lfloor 0.25 M + 0.5 \rfloor, 1, 20)$, $\text{ratio} = 0.4$.
   - $3\times 3$ rounded blur `[1 1 1; 1 8 1; 1 1 1] + 8 >> 4` → luma $l = \text{mean}(\text{blur})$. Weight $w = \operatorname{clamp}(\text{round}((LT - l)/(0.4\,LT)), 0, 1)$; skip if $w = 0$.
   - Chroma energy $e = \sum_c |l - \text{raw}_c|$, $q = \operatorname{clamp}(\text{round}((CT - e)/(0.4\,CT)), 0, 1)$.
   - Output blends raw, grey $l$, and blurred RGB: $\text{out}_c = (1 - w)\,\text{raw}_c + w\big(q\, l + (1 - q)\,\text{blur}_c\big)$.

#### PSI 2.4 Contrast, Saturation/Tone & Preview vs Full-Res Decision Inset
- **Contrast (post-EBP, anchored S-curve):** Applied after EBP so G&O does not absorb it. Pivot $p = 118.0$ (sRGB of RPD 1550), exponent $k = \max(1 + c/1000, 0.05)$:
  $$f(v) = \begin{cases} p (v/p)^k & v \le p \\ 255 - (255 - p)((255 - v)/(255 - p))^k & v > p \end{cases}$$
- **Saturation / Tone (post-EBP):** Evaluated via a 33³ tetrahedral sRGB→Lab→Abstract→sRGB correction table (`ICC.srgbAdjustTable`).
- **Preview vs full-res & `measureInset`:**
  - *Legacy Rust:* Keeps 2–4 full-resolution RPD fields in RAM and caches up to 512 `(frame, offsets)` decisions via `hq_params_fast` (skips Noise Filter when estimating `bp_mean`; within `< 2` levels on dark frames).
  - *Swift:* `RollPreviewer` keeps 640 px `smallParts` and an 8-entry LRU `bigCache` (1000 px) with cached unshifted RPD field (`hqDecisionsShifted`). At full-resolution export, when `measureInset > 0` (`insetPx = min(round(n * clamp(inset, 0, 0.45)), (n-1)/2)`), EBP decisions (`hqParams`) are measured on the inset sub-crop `[dy..h-dy, dx..w-dx]` and applied to the full frame so dark/bright film borders do not skew G&O, Gamma, or Black Print.

---

### 4.4 Slide (E-6) Path

**Reference files:** `pakon-image/src/slide.rs` · `Sources/PakonImage/Slide.swift`

1. **Stray-light flare measurement (per roll):**
   - `find_slide_gaps`: Take central 3/4 columns (`[cols/8, cols - cols/8)`), every 5th column; compute row 95th percentile of `(R+G+B)/3 - 300`; let $p_1$ be the 1st percentile across all rows. Gap runs = contiguous rows `< 3.0 * max(p1, 1.0)` of length $\ge 80$ rows.
   - `measure_slide_flare`: Sample every 4th column of central 3/4 across gap rows; per channel:
     $$\text{flare}_c = 0.5 \cdot \max\!\Big(\min\!\big(\operatorname{median}(\text{gap}_c) - 300,\; 64000 \cdot 10^{-2.0}\big) - 64000 \cdot 10^{-3.5},\; 0\Big)$$
     Subtract `flare[c]` from raw samples before density (D 3.5 floor $\approx 20.24$, D 2.0 cap $= 640$).
2. **Exact floating-point density:** Avoids shadow banding of the 14-bit table at D 3+:
   $$D_{\text{exact}}(v) = 3500 \cdot \log_{10}\!\left(\frac{16383}{\operatorname{clamp}((v - 300)/4,\; 0.25,\; 16383)}\right)$$
   *(Swift uses a 65,536-entry precomputed LUT `densityExactU16Lut`, linearly interpolated for `v - flare >= 400` and exact `log10` below 400.)*
3. **3×10 `PosMatrix`** (default $0.25 \cdot I$) → 12-bit CMY in $[0, 4095]$, normalized to $[0, 1]$.
4. **`ColRevLut1.pf` device link:** ICC `mft2` (`A2B0`) 3→3 transform (511-entry input curves, 31³ trilinear CLUT, identity output curves) → 12-bit ROMM RGB.
5. **Per-picture 12-bit adjustments** (`adjust_12bit`: contrast about 1550, RGB+brightness offsets, unsharp mask) applied in 12-bit ROMM space.
6. **`romm.pf` 52³ trilinear table** (with optional saturation/tone delta evaluated via `romm.pf` matrix/TRC tags) → 16-bit sRGB. No scene balance is run.

---

### 4.5 B&W (`bw`, `bwc41`), TLX Adjustments & No-EEPROM Fallback

#### B&W Rendering
- Both silver B&W (`bw`, IR off) and chromogenic B&W (`bwc41`, IR on) run the negative RPD path (`NegMatrix`, balance, adjustments), then average `(R + G + B) / 3` into all three channels **before** `rpd.pf` lookup.
- Without a B&W tone effect, output is converted to 1-channel 16-bit grey via Rec. 709 luma: $Y = \operatorname{clamp}(\lfloor 0.2126 R + 0.7152 G + 0.0722 B + 0.5 \rfloor, 0, 65535)$.
- With a B&W tone (`warm` → `warm_bw_ld0_1_4-5.pf`, `cold` → `cold_bw.pf`, `sepia` → `sepia_ld0_9_22.pf`), the 3-channel RGB result is retained.

#### TLX Click Arithmetic & Abstract Lab Profiles
Inputs are clamped to `[-1000, +1000]` (saturation `[-5, +5]`). One TLX click = `25` for R/G/B, brightness, contrast; sharpening presets = `0 / 67 / 133 / 200` (0–3 clicks).

| Control | Formula (12-bit RPD / ROMM domain) | Notes |
|---|---|---|
| Contrast | `clamp((x - 1550) * (1000 + contrast / 2) / 1000 + 1550, 0, 4095)` | Pivot `CONTRAST_PIVOT = 1550.0` (0x60E); 1 click = 1.25% slope |
| R/G/B + Brightness | `clamp(x + (channel + brightness) * 4096 / 4000, 0, 4095)` | 1 click = 25.6 RPD (~0.025 D) |
| Unsharp Mask / Film Sharpness | Post-LUT `FilmSharpness.apply` (default `67` = `0.67`); legacy 3×3 RPD USM retained on low-level `Colour`/`Slide` APIs | Damped, contrast-masked linear-luminance Richardson-Lucy deconvolution + edge-masked 3×3 Oklab dye-cloud chroma sharpening (skipped on B&W / toned monochrome); CPU + Metal GPU parity (`≤ 4` LSB). See [SHARPNESS_AND_LOCAL_CONTRAST.md](../SHARPNESS_AND_LOCAL_CONTRAST.md) |
| Saturation (`-5…+5`) | Perceptual Lab Vibrance + RA-4 dye density (`ICC.applyLabColorPunch`) | Smooth chroma-weighted boost with neutral gate, ~50° skin-tone protection, and Helmholtz–Kohlrausch `L*` darkening; linear desaturation for `< 0` |
| Local Contrast (`0…100`) | Post-LUT `LocalLaplacian.apply` (default `20` = `0.20` → strength `0.24`); legacy `CLAHE` retained | Halo-free Fast Local Laplacian (Aubry et al. 2014) in Oklab `L` (`sigmaR = 0.13`, `numLevels = 12`, `fineLevelWeight = 0.55`, scale-invariant pyramid depth) with gamut-safe projection; CPU + Metal GPU parity (`≤ 4` LSB). See [SHARPNESS_AND_LOCAL_CONTRAST.md](../SHARPNESS_AND_LOCAL_CONTRAST.md) |
| B&W Tone | `warm_bw_ld0_1_4-5.pf`, `cold_bw.pf`, `sepia_ld0_9_22.pf` | Chained after saturation in Lab |

Saturation and tone chains are applied as **delta corrections** (`base + (lab_to_srgb(chain(lab)) - lab_to_srgb(lab))`, D50 Bradford matrix) onto the 52³ input table (PSI 3 / Slide) or 33³ sRGB table (PSI 2.4), guaranteeing bit-exact identity when `saturation == 0 && tone == none`.

#### No-EEPROM Fallback (`fallback.rs` / `Fallback.swift`)
Used for non-slide PSI 3 rolls when no EEPROM archive is available:
- **16-bit TIFF (`invert_c41`):** Per channel, divide by roll `dmin` (`measure_dmin`: 12 bands × 1500 rows, 99.5th pct `< 63000`):
  $$\text{in}_{14} = \lfloor \operatorname{clamp}(\text{raw} / \text{dmin}_c \cdot 16383,\; 0,\; 16383) \rfloor, \qquad \text{out}_{16} = \operatorname{clamp}\big(\operatorname{srgb\_encode}(\text{LUT}[\text{in}_{14}] / 16383) \cdot 16383 \cdot 4,\; 0,\; 65535\big)$$
  B&W converts via Rec. 709 `to_grey`.
- **8-bit JPEG look (`render_jpeg`):** Passes `pos >> 8` through `rpd.pf` 52³ table, quantizes to 8-bit, then per channel applies auto-levels between `0.5%` and `99.7%` percentiles (`span = max(hi - lo, 1e-3)`), midtone lift $x^{1/1.5}$, and exponential soft shoulder above `knee = 0.85`:
  $$x' = \begin{cases} x & x \le 0.85 \\ 0.85 + 0.15\left(1 - e^{-(x - 0.85)/0.15}\right) & x > 0.85 \end{cases}$$

---

## 5. macOS Swift Port Deltas vs Legacy Rust

The native macOS Swift rewrite (`Sources/PakonImage/`) preserves the core mathematical definitions and file formats while removing all x86 Windows emulation dependencies and optimizing for Apple Silicon.

| Area | Legacy Rust (`pakon-image` + `pakon-oem`) | Native macOS Swift (`Sources/PakonImage/`) |
|---|---|---|
| **Windows DLLs & x86 Emulation** | Links GPL-2.0 Unicorn (`pakon-oem`) to execute 32-bit x86 `oem/DMLDICELib.dll`, `oem/PakonIMAu.dll`, and `oem/psi24/PakonIMAu.dll` (+ `oem/psi24/KCDFS/*`) | **Removed completely.** Pure Swift + Metal/Accelerate; zero 32-bit DLLs, zero Unicorn/GPL dependency |
| **Scene Balance (SBA / FOS / SCP / Premium Tone)** | Unicorn Ansel SBA + FOS + SCP + Flesh + CNA + DRA + ContrastAdjust (PSI 3/3P) and Unicorn KCDFS (PSI 2.4) | Pure-Swift `BalanceEngine.nativeSceneBalance` (zero-pivot IRLS chroma-weighted FOS SCP + highlight-safe chroma-weighted SBA + span-adaptive Premium tone curve); shared across PSI 3, 3P, and 2.4 |
| **Digital ICE** | Unicorn `DMLDICELib.dll` primary; CPU Rayon native port (`ice.rs`) fallback | Native ICE accelerated via **7-kernel single-command-buffer Metal pipeline** (`MetalEngine.cleanICEU16` / `cleanICE`) with GPU-private pooled scratch; CPU fallback (`ICE.cleanCPU`) |
| **Decode & Flat Field** | Separate Rayon passes for register, flat field, and IR plane | Accelerate `vDSP`/`vForce` (`vvlogf`, `vDSP_dotpr`, `vDSP_svesq`, `vDSP_vfltu16`) for layout/leads; **single-pass fused SIMD4 FMA** register + flat-field + U16 IR extraction (`Decode.registerFused`) |
| **Color & Filter Acceleration** | CPU Rayon (`colour.rs`, `nra.rs`, `ebp.rs`) | Metal compute kernels for `renderOemScp` (`w*h >= 1M`), `Nra` 26×26 tiled star filter (`w*h >= 500k`), `ebpGainGamma`, and `applyFlatField`; `SIMD4<Float>` padded 3D LUTs (`Table3D.data4`); cache-tiled 32×32 D4 rotation/flip |
| **PSI 2.4 Previews & Borders** | Caches 2–4 full-res RPD fields + 512-entry `(frame, offsets)` decision LRU | `RollPreviewer` caches 640 px small crops + 8-entry 1000 px `bigCache` RPD fields; export adds `measureInset` sub-crop EBP decision measurement |
| **Slide Flare Wiring** | Prescan/export measures and passes `flare` to `render_slide` | `Slide.findSlideGaps` / `measureSlideFlare` ported bit-for-bit; `RollRenderer.flare` currently initialized to `nil` (available for wiring) |
| **Export Formats** | 16-bit TIFF, 8-bit JPEG (libjpeg-matched `jpeg-encoder`), raw negative TIFF, contact sheet | Adds Linear DNG (with bundled `Pakon_F135_NegativeLabPro.dcp`, interframe Dmin, C-41 red density scaling, ±24 px optional raw borders), NLP 16-bit TIFF, and OEM planar `.raw` via CoreGraphics/ImageIO |

### Retained Asset Footprint (Swift Port)

Only plain-text tables, ICC profiles, and pre-sampled binary LUT grids are retained:

- **3 plain-text Kodak Ansel data tables** under `oem/ansel/`:
  1. `oem/ansel/noiseTable/negative35-0100.tbl` (NRA noise table)
  2. `oem/ansel/falloff/falloff-srcType-SUC-NEGATIVE_35-NO.dpi` (lens falloff parameters)
  3. `oem/ansel/common/common-ProdCodeTable.dpi` (DX product/generation → film name & ISO lookup)
- **ICC profiles** under `profiles/`:
  - Input / link profiles: `rpd.pf`, `rpd_24.pf`, `romm.pf`, `ColRevLut1.pf`
  - Abstract saturation profiles (10): `satminus{03,06,09,12,15}.pf`, `satplus{03,06,09,12,15}.pf`
  - Abstract B&W tone profiles (3): `warm_bw_ld0_1_4-5.pf`, `cold_bw.pf`, `sepia_ld0_9_22.pf`
  - DNG camera profile: `Kodak Pakon F-135+ - OpenPakon.dcp`
- **5 bundled binary LUT grids** under `Sources/PakonImage/Resources/`:
  - `rpd.srgb52.u8`, `rpd_24.srgb52.u8`, `romm.srgb52.u8` (52³ u8, 421,824 B each)
  - `cmm65_u8.u8` (65³ u8, 823,875 B) and `cmm65.u16` (65³ u16 LE, 1,647,750 B)
