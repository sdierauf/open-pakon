//! In-memory rolling live preview strip during a scan.
//!
//! Accepts arbitrary raw 0x86 byte chunks, locks the per-line bit-0 marker
//! over the first 16 rows, extracts downsampled pixels (`LIVE_TARGET_H`),
//! co-registers R/G/B with `decode::trilinear_leads`, applies per-column
//! flat-fielding on the sampled pixels only, and keeps the newest
//! `LIVE_MAX_COLS` columns in a ring buffer for fast snapshot JPEG rendering.

use std::collections::VecDeque;
use std::sync::OnceLock;

use ndarray::{Array3, Axis};

use crate::colour::{self, Matrix, Table};
use crate::{balance, decode, output, stats, RAW_BLACK};

/// Target vertical height (in pixels) of the horizontal live preview strip.
pub const LIVE_TARGET_H: usize = 200;

/// Maximum number of columns retained in the rolling ring buffer (~9 full 35mm frames
/// at `LIVE_TARGET_H = 200`, wide enough to fill ultrawide monitors edge-to-edge).
pub const LIVE_MAX_COLS: usize = 2800;

/// Minimum bytes buffered before attempting layout auto-detection.
const AUTO_DETECT_MIN_BYTES: usize = 400 * 1024;

/// Configuration for [`LiveStrip`].
#[derive(Debug, Clone, Default)]
pub struct LiveConfig {
    pub row_samples: usize,
    pub ir_lane: bool,
    pub is_negative: bool,
    pub grey: bool,
    pub flat_dark: Vec<[f32; 3]>,
    pub flat_gain: Vec<[f32; 3]>,
    pub neg_matrix: Option<Matrix>,
}

fn cached_c41_lut() -> &'static [f32] {
    static LUT: OnceLock<Vec<f32>> = OnceLock::new();
    LUT.get_or_init(colour::c41_lut)
}

fn cached_rpd_table() -> &'static Table {
    static RPD: OnceLock<Table> = OnceLock::new();
    RPD.get_or_init(|| Table::from_u8(52, crate::RPD_TABLE_U8).expect("embedded rpd.srgb52.u8"))
}

/// Rolling in-memory strip preview built incrementally from 0x86 byte chunks.
pub struct LiveStrip {
    cfg: LiveConfig,
    auto_detect: bool,
    next_detect_bytes: usize,
    width: usize,
    ds: usize,
    h: usize,
    pending: Vec<u8>,
    marker_locked: bool,
    marker: usize,
    lag: [usize; 3],
    max_lag: usize,
    row_history: VecDeque<Vec<u16>>,
    spare_row: Option<Vec<u16>>,
    reg_row_idx: usize,
    ring: Vec<u16>,
    head: usize,
    filled: usize,
    seq: u64,
}

/// Fast two-point RPD balance tailored for live rolling scan previews:
/// pins film base (`dmin`) near the black border of `rpd.pf` (~450 RPD) and
/// balances scene-pixel medians 85% toward neutral inside `rpd.pf`'s midtone
/// window (`1500..=1950` RPD), so both normal C-41 and non-DX / shifted-base
/// colour negatives look natural without waiting for full-roll OEM SBA.
fn live_rpd_balance(rgb: ndarray::ArrayView3<u16>, m: &Matrix, lut: &[f32]) -> colour::Balance {
    let none = colour::Balance { gain: [1.0; 3], offset: [0.0; 3] };
    let p = colour::rpd_image(rgb, m, lut);
    let cols = rgb.len_of(Axis(0));
    let d = balance::measure_dmin(rgb, 99.5, 63000.0, 12.min(cols).max(1), (cols / 6).max(16)).map(|v| v as u16 as f32);
    let base = colour::rpd(d, m, lut, false);
    let base_mean = stats::mean3(base);

    let px: Vec<[f32; 3]> = p.lanes(Axis(2)).into_iter().map(|l| [l[0], l[1], l[2]]).collect();
    let lum: Vec<f32> = px.iter().map(|&v| stats::mean3(v)).collect();
    let cut = stats::percentile(&mut lum.clone(), 25.0).max(base_mean + 80.0);
    let keep: Vec<&[f32; 3]> = px
        .iter()
        .zip(&lum)
        .filter(|(v, &l)| l > cut && v[0].max(v[1]).max(v[2]) < 4000.0)
        .map(|(v, _)| v)
        .collect();
    if keep.len() < 64 {
        return none;
    }

    let med: [f32; 3] = std::array::from_fn(|c| stats::median(&mut keep.iter().map(|v| v[c]).collect::<Vec<_>>()));
    let mm = stats::mean3(med);
    let target_mm = mm.clamp(1500.0, 1950.0);
    const BASE_TARGET: f32 = 450.0;
    const HUE_STRENGTH: f32 = 0.85;

    let mut gain = [1.0; 3];
    let mut offset = [0.0; 3];
    for c in 0..3 {
        let target = target_mm + (1.0 - HUE_STRENGTH) * (med[c] - mm);
        let span = (med[c] - base[c]).max(150.0);
        gain[c] = ((target - BASE_TARGET) / span).clamp(0.4, 2.5);
        offset[c] = target - gain[c] * med[c];
    }
    colour::Balance { gain, offset }
}

impl LiveStrip {
    /// Create a [`LiveStrip`] with a known row layout and optional flat-field tables.
    pub fn new(cfg: LiveConfig) -> Self {
        let mut s = Self {
            cfg,
            auto_detect: false,
            next_detect_bytes: AUTO_DETECT_MIN_BYTES,
            width: 0,
            ds: 1,
            h: 0,
            pending: Vec::new(),
            marker_locked: false,
            marker: 0,
            lag: [0; 3],
            max_lag: 0,
            row_history: VecDeque::new(),
            spare_row: None,
            reg_row_idx: 0,
            ring: Vec::new(),
            head: 0,
            filled: 0,
            seq: 0,
        };
        if s.cfg.row_samples > 0 {
            s.init_geometry();
        }
        s
    }

    /// Create a [`LiveStrip`] that resolves its row layout via
    /// [`decode::detect_row_layout`] once enough replay bytes are buffered.
    pub fn auto(is_negative: bool, grey: bool) -> Self {
        let mut s = Self::new(LiveConfig { is_negative, grey, ..Default::default() });
        s.auto_detect = true;
        s
    }

    fn init_geometry(&mut self) {
        let blocks = if self.cfg.ir_lane { 4 } else { 3 };
        let width = self.cfg.row_samples / blocks;
        if width == 0 {
            return;
        }
        let ds = ((width as f64 / LIVE_TARGET_H as f64).round_ties_even() as usize).max(1);
        let h = (width / ds).max(1);
        let leads = decode::trilinear_leads(width);
        let all = [0, leads.g, leads.b];
        let gm = *all.iter().max().unwrap();
        let glo = *all.iter().min().unwrap();
        let max_lag = (gm - glo) as usize;
        let lag = [(gm - 0) as usize, (gm - leads.g) as usize, (gm - leads.b) as usize];

        self.width = width;
        self.ds = ds;
        self.h = h;
        self.lag = lag;
        self.max_lag = max_lag;
        self.row_history = VecDeque::with_capacity(max_lag + 1);
        self.ring = vec![0u16; LIVE_MAX_COLS * h * 3];
        self.head = 0;
        self.filled = 0;
        self.reg_row_idx = 0;
        self.marker_locked = false;
        self.marker = 0;
    }

    pub fn is_negative(&self) -> bool {
        self.cfg.is_negative
    }

    pub fn grey(&self) -> bool {
        self.cfg.grey
    }

    pub fn neg_matrix(&self) -> Option<Matrix> {
        self.cfg.neg_matrix
    }

    pub fn set_neg_matrix(&mut self, mat: Option<Matrix>) {
        self.cfg.neg_matrix = mat;
    }

    pub fn seq(&self) -> u64 {
        self.seq
    }

    /// Push a chunk of raw little-endian 0x86 bytes and return the current sequence number.
    pub fn push_bytes(&mut self, bytes: &[u8]) -> u64 {
        if bytes.is_empty() {
            return self.seq;
        }
        self.pending.extend_from_slice(bytes);

        if self.auto_detect {
            if self.pending.len() < self.next_detect_bytes {
                return self.seq;
            }
            let samples: Vec<u16> = self.pending.chunks_exact(2).map(|b| u16::from_le_bytes([b[0], b[1]])).collect();
            if let Some(layout) = decode::detect_row_layout(&samples) {
                self.cfg.row_samples = layout.row_samples;
                self.cfg.ir_lane = layout.ir_lane;
                self.auto_detect = false;
                self.init_geometry();
            } else {
                // `detect_row_layout` needs >= 400_000 u16 samples (800_000 bytes).
                // Retry periodically if the stream is still too short or uniform.
                self.next_detect_bytes = (self.pending.len() + 200_000).max(800_000);
                const MAX_AUTO_PENDING: usize = 32 * 1024 * 1024;
                if self.pending.len() > MAX_AUTO_PENDING {
                    let drop_bytes = self.pending.len() - MAX_AUTO_PENDING / 2;
                    let drop_aligned = drop_bytes - (drop_bytes % 2);
                    self.pending.drain(..drop_aligned);
                    self.next_detect_bytes = self.pending.len() + 200_000;
                }
                return self.seq;
            }
        }

        self.process_pending();
        self.seq
    }

    fn process_pending(&mut self) {
        if self.cfg.row_samples == 0 || self.width == 0 || self.h == 0 {
            return;
        }
        let row_bytes = self.cfg.row_samples * 2;
        if !self.marker_locked {
            if self.pending.len() < 16 * row_bytes {
                return;
            }
            let mut hits = vec![0u32; self.cfg.row_samples];
            for r in 0..16 {
                let row_off = r * row_bytes;
                for (col, hit) in hits.iter_mut().enumerate() {
                    let off = row_off + 2 * col;
                    let w = u16::from_le_bytes([self.pending[off], self.pending[off + 1]]);
                    *hit += (w & 1) as u32;
                }
            }
            let mut argmax = 0;
            for (i, &h) in hits.iter().enumerate() {
                if h > hits[argmax] {
                    argmax = i;
                }
            }
            self.marker = if hits[argmax] >= 10 { argmax } else { 0 };
            self.marker_locked = true;
        }

        let n_rows = self.pending.len() / row_bytes;
        if n_rows == 0 {
            return;
        }
        let has_flat = self.cfg.flat_dark.len() == self.width && self.cfg.flat_gain.len() == self.width;
        let stride_px = self.h * 3;
        let lw = self.cfg.row_samples;

        for r in 0..n_rows {
            let row_off = r * row_bytes;
            let mut sampled = self.spare_row.take().unwrap_or_else(|| vec![0u16; stride_px]);
            if sampled.len() != stride_px {
                sampled.resize(stride_px, 0);
            }
            for px_y in 0..self.h {
                let px = px_y * self.ds;
                let base_word = 3 * px + self.marker;
                for c in 0..3 {
                    let word_idx = (base_word + c) % lw;
                    let off = row_off + 2 * word_idx;
                    let raw = u16::from_le_bytes([self.pending[off], self.pending[off + 1]]);
                    sampled[px_y * 3 + c] = if has_flat {
                        let x = (raw as f32 - self.cfg.flat_dark[px][c]) * self.cfg.flat_gain[px][c] + RAW_BLACK;
                        (x.clamp(0.0, 65535.0) + 0.5) as u16
                    } else {
                        raw
                    };
                }
            }
            self.row_history.push_back(sampled);

            if self.row_history.len() == self.max_lag + 1 {
                if self.reg_row_idx % self.ds == 0 {
                    let slot_off = self.head * stride_px;
                    for px_y in 0..self.h {
                        for c in 0..3 {
                            let v = self.row_history[self.lag[c]][px_y * 3 + c];
                            self.ring[slot_off + px_y * 3 + c] = v;
                        }
                    }
                    self.head = (self.head + 1) % LIVE_MAX_COLS;
                    if self.filled < LIVE_MAX_COLS {
                        self.filled += 1;
                    }
                    self.seq += 1;
                }
                self.reg_row_idx += 1;
                self.spare_row = self.row_history.pop_front();
            }
        }

        self.pending.drain(..n_rows * row_bytes);
    }

    /// Return `(n_cols, h, rgb_u16)` in native strip orientation (`Axis(0)` = roll length,
    /// `Axis(1)` = cross-film width, newest columns at the end), or `None` when empty.
    pub fn snapshot_strip_u16(&self) -> Option<(usize, usize, Vec<u16>)> {
        if self.filled == 0 || self.h == 0 {
            return None;
        }
        let h = self.h;
        let n_cols = self.filled;
        let stride_px = h * 3;
        let start = if self.filled < LIVE_MAX_COLS { 0 } else { self.head };
        let mut out = Vec::with_capacity(n_cols * stride_px);
        let first_len = (LIVE_MAX_COLS - start).min(n_cols);
        out.extend_from_slice(&self.ring[start * stride_px..(start + first_len) * stride_px]);
        let rem = n_cols - first_len;
        if rem > 0 {
            out.extend_from_slice(&self.ring[..rem * stride_px]);
        }
        Some((n_cols, h, out))
    }

    /// Return `(h, n_cols, rgb_u16)` in horizontal `rot90(k=1)` display orientation
    /// (`y = h - 1 - px_y`, newest columns on the right), or `None` when empty.
    pub fn snapshot_u16(&self) -> Option<(usize, usize, Vec<u16>)> {
        if self.filled == 0 || self.h == 0 {
            return None;
        }
        let h = self.h;
        let n_cols = self.filled;
        let stride_px = h * 3;
        let start = if self.filled < LIVE_MAX_COLS { 0 } else { self.head };
        let mut out = vec![0u16; h * n_cols * 3];

        for x in 0..n_cols {
            let slot = (start + x) % LIVE_MAX_COLS;
            let col = &self.ring[slot * stride_px..(slot + 1) * stride_px];
            for y in 0..h {
                let px_y = h - 1 - y;
                let dst = (y * n_cols + x) * 3;
                out[dst..dst + 3].copy_from_slice(&col[px_y * 3..px_y * 3 + 3]);
            }
        }
        Some((h, n_cols, out))
    }

    /// Render a native-orientation strip snapshot `(cols, h, rgb_u16)` to a horizontal
    /// quality-78 JPEG using the OEM `NegMatrix` + RPD roll-balance + `rpd.pf` pipeline.
    pub fn render_strip_jpeg(
        cols: usize,
        h: usize,
        strip_u16: Vec<u16>,
        is_negative: bool,
        grey: bool,
        neg_matrix: Option<Matrix>,
    ) -> Result<Vec<u8>, String> {
        if cols < 2 || h < 1 {
            return Err(format!("live snapshot requires cols >= 2 and h >= 1, got {cols}x{h}"));
        }
        if strip_u16.len() != cols * h * 3 {
            return Err(format!("live snapshot length mismatch: got {}, want {}", strip_u16.len(), cols * h * 3));
        }

        let rgb = Array3::from_shape_vec((cols, h, 3), strip_u16).map_err(|e| e.to_string())?;
        let u8_strip = if is_negative {
            let mat = neg_matrix.unwrap_or_else(colour::psi24_neg_matrix_default);
            let lut = cached_c41_lut();
            let rpd = cached_rpd_table();
            let bal = live_rpd_balance(rgb.view(), &mat, lut);
            let pos16 = colour::render_oem(rgb.view(), &mat, lut, rpd, Some(&bal), None, grey);
            if grey {
                let g = colour::to_grey(pos16.view());
                output::to_u8(&output::Picture16::Grey(g.view()))
            } else {
                output::to_u8(&output::Picture16::Rgb(pos16.view()))
            }
        } else {
            let mut out = Array3::<u8>::zeros((cols, h, 3));
            let inv_gamma = 1.0f32 / 2.2f32;
            for c in 0..3 {
                let ch = rgb.index_axis(Axis(2), c);
                let mut v: Vec<f32> = ch.iter().map(|&p| p as f32).collect();
                let lo = stats::percentile(&mut v, 0.5);
                let hi = stats::percentile(&mut v, 99.7);
                let span = (hi - lo).max(1e-3);
                for x in 0..cols {
                    for y in 0..h {
                        let mut n = ((rgb[(x, y, c)] as f32 - lo) / span).clamp(0.0, 1.0);
                        if n > 0.0 {
                            n = n.powf(inv_gamma);
                        }
                        out[(x, y, c)] = (n * 255.0).round().clamp(0.0, 255.0) as u8;
                    }
                }
            }
            if grey {
                let mut luma = Array3::<u8>::zeros((cols, h, 1));
                for x in 0..cols {
                    for y in 0..h {
                        let yv = out[(x, y, 0)] as f32 * 0.2126 + out[(x, y, 1)] as f32 * 0.7152 + out[(x, y, 2)] as f32 * 0.0722;
                        luma[(x, y, 0)] = yv.round().clamp(0.0, 255.0) as u8;
                    }
                }
                luma
            } else {
                out
            }
        };

        let rot = output::preview_strip(u8_strip.view());
        output::jpeg_bytes(rot.view(), 78, None)
    }

    /// Render a horizontal snapshot `(h, cols, rgb_u16)` to a quality-78 JPEG.
    pub fn render_snapshot_jpeg(h: usize, cols: usize, rgb_u16: Vec<u16>, is_negative: bool, grey: bool) -> Result<Vec<u8>, String> {
        if cols < 2 || h < 1 {
            return Err(format!("live snapshot requires cols >= 2 and h >= 1, got {cols}x{h}"));
        }
        if rgb_u16.len() != h * cols * 3 {
            return Err(format!("live snapshot length mismatch: got {}, want {}", rgb_u16.len(), h * cols * 3));
        }
        // Unrotate `(h, cols, 3)` back to native `(cols, h, 3)` strip orientation so
        // `balance::dmin` / `render_strip_jpeg` slices along the roll length.
        let mut strip_u16 = vec![0u16; cols * h * 3];
        for x in 0..cols {
            for y in 0..h {
                let px_y = h - 1 - y;
                let src = (y * cols + x) * 3;
                let dst = (x * h + px_y) * 3;
                strip_u16[dst..dst + 3].copy_from_slice(&rgb_u16[src..src + 3]);
            }
        }
        Self::render_strip_jpeg(cols, h, strip_u16, is_negative, grey, None)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Build `n_rows` synthetic 8000-sample Base 16 + IR rows.
    /// Bit 0 is set only at word `marker_col` and cleared everywhere else.
    fn synth_rows_base16_ir(n_rows: usize, marker_col: usize, pixel_fn: impl Fn(usize, usize, usize) -> u16) -> Vec<u8> {
        let row_samples = 8000;
        let width = 2000;
        let mut bytes = Vec::with_capacity(n_rows * row_samples * 2);
        for r in 0..n_rows {
            let mut row = vec![0u16; row_samples];
            for px in 0..width {
                for c in 0..3 {
                    let w = pixel_fn(r, px, c) & !1;
                    row[(3 * px + c + marker_col) % row_samples] = w;
                }
                row[(3 * width + px + marker_col) % row_samples] = 30000 & !1;
            }
            row[marker_col] |= 1;
            for w in row {
                bytes.extend_from_slice(&w.to_le_bytes());
            }
        }
        bytes
    }

    #[test]
    fn live_strip_chunk_splits_marker_trilinear_flat_field_and_ring_wrap() {
        let width = 2000;
        let mut flat_dark = vec![[0.0f32; 3]; width];
        let mut flat_gain = vec![[1.0f32; 3]; width];
        // Distinct flat-field gain at sampled px_y = 5 (px = 50)
        flat_dark[50] = [300.0, 300.0, 300.0];
        flat_gain[50] = [2.0, 1.5, 1.25];

        let mut strip = LiveStrip::new(LiveConfig {
            row_samples: 8000,
            ir_lane: true,
            is_negative: true,
            grey: false,
            flat_dark,
            flat_gain,
            neg_matrix: None,
        });
        assert_eq!(strip.ds, 10);
        assert_eq!(strip.h, 200);

        // Construct 40 rows:
        // Encode raw row `r` into each channel's value (with trilinear -8/-16,
        // registered row `reg_r` reads R at `reg_r`, G at `reg_r + 8`, B at `reg_r + 16`).
        // Make R at row `reg_r` = 1000 + reg_r * 2, G at row `reg_r + 8` = 2000 + reg_r * 2, B at row `reg_r + 16` = 3000 + reg_r * 2.
        let bytes = synth_rows_base16_ir(40, 1, |r, px, c| {
            let base = match c {
                0 => 1000 + r * 2,
                1 => 2000 + r.saturating_sub(8) * 2,
                _ => 3000 + r.saturating_sub(16) * 2,
            };
            (base + (px / 10) * 4) as u16
        });

        // Push in 20480-byte chunks (does not divide 16000-byte rows!)
        let mut last_seq = 0;
        for chunk in bytes.chunks(20480) {
            last_seq = strip.push_bytes(chunk);
        }
        assert_eq!(strip.marker, 1);
        // 40 rows with max_lag=16 -> 24 registered rows (0..24); ds=10 emits reg_rows 0, 10, 20 -> 3 cols
        assert_eq!(last_seq, 3);
        let (h, cols, data) = strip.snapshot_u16().unwrap();
        assert_eq!((h, cols), (200, 3));

        // Verify rot90(k=1) orientation: y = h - 1 - px_y, and trilinear alignment + flat-field at px_y = 5 (px = 50)
        let px_y = 5usize;
        let y = h - 1 - px_y;
        // Column x=1 corresponds to registered row 10:
        // R from raw row 10 (= 1020 + 5*4 = 1040), G from raw row 18 (= 2020 + 20 = 2040), B from raw row 26 (= 3020 + 20 = 3040)
        let idx = (y * cols + 1) * 3;
        let r_expected = ((1040.0f32 - 300.0) * 2.0 + RAW_BLACK + 0.5) as u16;
        let g_expected = ((2040.0f32 - 300.0) * 1.5 + RAW_BLACK + 0.5) as u16;
        let b_expected = ((3040.0f32 - 300.0) * 1.25 + RAW_BLACK + 0.5) as u16;
        assert_eq!([data[idx], data[idx + 1], data[idx + 2]], [r_expected, g_expected, b_expected]);

        // Verify JPEG rendering for Negative C41, Grey, and Positive Slide
        let jpeg_neg = LiveStrip::render_snapshot_jpeg(h, cols, data.clone(), true, false).unwrap();
        assert_eq!(&jpeg_neg[..3], &[0xFF, 0xD8, 0xFF]);
        let dec_neg = image::load_from_memory(&jpeg_neg).unwrap();
        assert_eq!((dec_neg.width(), dec_neg.height()), (cols as u32, h as u32));

        let jpeg_grey = LiveStrip::render_snapshot_jpeg(h, cols, data.clone(), true, true).unwrap();
        assert_eq!(&jpeg_grey[..3], &[0xFF, 0xD8, 0xFF]);
        let dec_grey = image::load_from_memory(&jpeg_grey).unwrap();
        assert_eq!((dec_grey.width(), dec_grey.height()), (cols as u32, h as u32));

        let jpeg_pos = LiveStrip::render_snapshot_jpeg(h, cols, data, false, false).unwrap();
        assert_eq!(&jpeg_pos[..3], &[0xFF, 0xD8, 0xFF]);
        let dec_pos = image::load_from_memory(&jpeg_pos).unwrap();
        assert_eq!((dec_pos.width(), dec_pos.height()), (cols as u32, h as u32));
    }

    #[test]
    fn live_strip_ring_wraps_past_max_cols() {
        // Use synthetic 3000-sample Base 4 rows (ds=5, max_lag=8) past LIVE_MAX_COLS cleanly & fast.
        let row_samples = 3000;
        let width = 1000;
        let extra = 5usize;
        let target_cols = LIVE_MAX_COLS + extra;
        // With ds=5 and max_lag=8, pushing `target_cols * 5 + 8` rows emits `target_cols` columns.
        let n_rows = target_cols * 5 + 8;
        let mut strip = LiveStrip::new(LiveConfig {
            row_samples,
            ir_lane: false,
            is_negative: true,
            grey: false,
            flat_dark: Vec::new(),
            flat_gain: Vec::new(),
            neg_matrix: None,
        });

        let mut raw_row = vec![0u16; row_samples];
        let mut chunk_buf = Vec::with_capacity(row_samples * 2);
        let mut batch = Vec::with_capacity(20480 * 4);
        for r in 0..n_rows {
            let val = ((r % 20000) as u16) << 1;
            raw_row.fill(val);
            raw_row[1] |= 1;
            chunk_buf.clear();
            for &w in &raw_row {
                chunk_buf.extend_from_slice(&w.to_le_bytes());
            }
            batch.extend_from_slice(&chunk_buf);
            if batch.len() >= 20480 {
                for c in batch.chunks(20480) {
                    if c.len() == 20480 {
                        strip.push_bytes(c);
                    }
                }
                let rem = batch.len() % 20480;
                let keep = batch.split_off(batch.len() - rem);
                batch = keep;
            }
        }
        if !batch.is_empty() {
            strip.push_bytes(&batch);
        }

        assert_eq!(strip.seq(), target_cols as u64);
        let (h, cols, data) = strip.snapshot_u16().unwrap();
        assert_eq!((h, cols), (200, LIVE_MAX_COLS));
        assert_eq!(width / strip.ds, h);

        let y = h - 1 - 10;
        let oldest_r = data[(y * cols) * 3];
        let newest_r = data[(y * cols + cols - 1) * 3];
        assert_eq!(oldest_r, ((extra * 5) as u16) << 1);
        assert_eq!(newest_r, (((target_cols - 1) * 5) as u16) << 1);
    }

    #[test]
    fn live_strip_negative_renders_neutral_without_cyan_cast() {
        // Synthetic C-41 strip: clear rebate near 55000 + neutral mid-gray scene near 14000.
        let (cols, h) = (80usize, 40usize);
        let mut strip_u16 = vec![0u16; cols * h * 3];
        for x in 0..cols {
            let v: [u16; 3] = if x < 12 || x >= cols - 12 {
                [55000, 55000, 55000]
            } else {
                // Typical flat-fielded C-41 midtone negative
                [14000, 14000, 14000]
            };
            for y in 0..h {
                let off = (x * h + y) * 3;
                strip_u16[off..off + 3].copy_from_slice(&v);
            }
        }
        let jpeg = LiveStrip::render_strip_jpeg(cols, h, strip_u16, true, false, None).unwrap();
        let img = image::load_from_memory(&jpeg).unwrap().to_rgb8();
        let mid = img.get_pixel((cols / 2) as u32, (h / 2) as u32).0;
        // Must not have a cyan cast (red crushed far below green/blue)
        assert!(mid[0] > 70, "red channel too dark (cyan cast?): {:?}", mid);
        assert!((mid[0] as i32 - mid[1] as i32).abs() < 25, "R vs G imbalance: {:?}", mid);
        assert!((mid[0] as i32 - mid[2] as i32).abs() < 25, "R vs B imbalance: {:?}", mid);
    }

    #[test]
    fn live_strip_auto_detects_layout_after_400kb_and_rejects_tiny_snapshots() {
        assert!(LiveStrip::render_snapshot_jpeg(200, 1, vec![0; 600], true, false).is_err());
        assert!(LiveStrip::render_snapshot_jpeg(0, 2, vec![], true, false).is_err());

        let mut strip = LiveStrip::auto(false, false);
        let bytes = synth_rows_base16_ir(60, 0, |r, px, c| {
            // Periodic row pattern with strong autocorrelation at 8000 samples
            ((px * 29 + c * 97 + (r % 7) * 3) as u16).wrapping_mul(2)
        });
        // 60 * 16000 = 960_000 bytes (> 800_000 bytes needed by detect_row_layout)
        for chunk in bytes.chunks(20480) {
            strip.push_bytes(chunk);
        }
        assert!(strip.seq() > 0);
        let (h, cols, data) = strip.snapshot_u16().unwrap();
        assert_eq!(h, 200);
        assert!(cols >= 2);
        let jpeg = LiveStrip::render_snapshot_jpeg(h, cols, data, false, false).unwrap();
        assert_eq!(&jpeg[..3], &[0xFF, 0xD8, 0xFF]);
    }
}
