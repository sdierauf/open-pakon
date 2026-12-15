//! Raw stream to the registered RGB ribbon (port of `tools/pakon_image.py`:
//! `detect_row_layout`, `marker_align`, `measure_leads`, `validated_leads`,
//! `register_zones` for the single-zone case `web/decode.py` uses).
//!
//! The 0x86 stream is 16-bit little-endian samples, one scan line per
//! `row_samples`: `width` R,G,B triplets, then `width` IR samples when the
//! row has an IR lane. The scanner sets bit 0 of one fixed word on every
//! line; rotating that word to column 0 fixes the triplet phase wherever the
//! capture started. The sensor is trilinear, so green and blue lead red by a
//! few lines; the ribbon is co-registered on red.

use ndarray::{s, Array2, Array3, ArrayView2, Axis};
use rayon::prelude::*;

/// Every row layout seen on real hardware: stride in samples → whether the
/// row ends in an IR block.
pub const KNOWN_ROW_LAYOUTS: [(usize, bool); 5] = [
    (3000, false), // F-135+ Base 4, no IR (1000 px)
    (4000, true),  // F-135+ Base 4 with IR
    (4500, false), // F-135+ Base 8, no IR (1500 px)
    (6000, false), // F-135+ Base 16, no IR (2000 px)
    (8000, true),  // F-135 (2000 px RGB + IR), F-135+ Base 16 with IR
];

/// A row layout: samples per row and whether it carries an IR lane.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Layout {
    pub row_samples: usize,
    pub ir_lane: bool,
}

impl Layout {
    /// Visible pixels per line.
    pub fn width(&self) -> usize {
        if self.ir_lane { self.row_samples / 4 } else { self.row_samples / 3 }
    }
}

/// Measure a raw stream's row stride by autocorrelation against the known
/// layouts. Among candidates within 0.02 of the best score the smallest wins
/// (multiples of the true stride score as high). `None` when the stream is
/// too short or nothing scores 0.6.
pub fn detect_row_layout(raw: &[u16]) -> Option<Layout> {
    let total = raw.len();
    let window_len = (total / 2).min(2_000_000);
    if window_len < 200_000 {
        return None;
    }
    let start = (total - window_len) / 2;
    let w = &raw[start..start + window_len];
    let mean = w.iter().map(|&v| v as f64).sum::<f64>() / window_len as f64;
    let win: Vec<f64> = w.iter().map(|&v| v as f64 - mean).collect();

    let scores: Vec<(usize, f64)> = KNOWN_ROW_LAYOUTS
        .par_iter()
        .filter(|(lag, _)| lag * 4 <= window_len)
        .filter_map(|&(lag, _)| {
            let (head, tail) = (&win[..window_len - lag], &win[lag..]);
            let (mut hh, mut tt, mut ht) = (0.0, 0.0, 0.0);
            for (h, t) in head.iter().zip(tail) {
                hh += h * h;
                tt += t * t;
                ht += h * t;
            }
            let den = hh.sqrt() * tt.sqrt();
            (den != 0.0).then(|| (lag, ht / den))
        })
        .collect();
    let best = scores.iter().map(|s| s.1).fold(f64::NEG_INFINITY, f64::max);
    if scores.is_empty() || best < 0.6 {
        return None;
    }
    // KNOWN_ROW_LAYOUTS is sorted by stride: the first close to best wins.
    scores.iter().find(|s| s.1 >= best - 0.02).map(|&(lag, _)| Layout {
        row_samples: lag,
        ir_lane: if lag == 6000 {
            prefer_4ch_ir_on_6000_word_collision(raw)
        } else {
            KNOWN_ROW_LAYOUTS.iter().find(|l| l.0 == lag).unwrap().1
        },
    })
}

/// Disambiguate a 6000-word stride between 2000 px RGB (3 channels × 2000) and
/// 1500 px RGB+IR (4 channels × 1500). In 3-channel RGB, `[4500..6000)` stays
/// interleaved R,G,B triplets (high 1-word diff relative to 3-word diff); in
/// 4-channel RGB+IR, `[4500..6000)` is the contiguous IR lane (smooth 1-word
/// diff relative to 3-word diff).
pub fn prefer_4ch_ir_on_6000_word_collision(raw: &[u16]) -> bool {
    const ROW: usize = 6000;
    let total_rows = raw.len() / ROW;
    if total_rows == 0 {
        return false;
    }
    let (start, end) = if total_rows < 8 { (0, total_rows) } else { (total_rows / 4, 3 * total_rows / 4) };
    let span = end - start;
    if span == 0 {
        return false;
    }
    let n_sample = span.min(64);
    let sampled: Vec<usize> = (0..n_sample).map(|i| start + (i * span) / n_sample).collect();

    let mut global_hits = vec![0usize; ROW];
    for &r in &sampled {
        let row = &raw[r * ROW..(r + 1) * ROW];
        for (h, &v) in global_hits.iter_mut().zip(row) {
            *h += (v & 1) as usize;
        }
    }
    let (mut g_col, mut g_max) = (0usize, 0usize);
    for (i, &h) in global_hits.iter().enumerate() {
        if h > g_max {
            g_max = h;
            g_col = i;
        }
    }
    let global_marker = (g_max as f64 / sampled.len() as f64 >= 0.6).then_some(g_col);

    let mut local_hits = vec![0u16; ROW];
    let (mut adj1, mut mod1, mut adj2, mut mod2) = (0u64, 0u64, 0u64, 0u64);
    let (mut n_adj1, mut n_mod1, mut n_adj2, mut n_mod2) = (0usize, 0usize, 0usize, 0usize);

    for &r in &sampled {
        let w0 = r.saturating_sub(4);
        let w1 = (r + 5).min(total_rows);
        let w_len = w1 - w0;
        local_hits.fill(0);
        for wr in w0..w1 {
            let row = &raw[wr * ROW..(wr + 1) * ROW];
            for (h, &v) in local_hits.iter_mut().zip(row) {
                *h += v & 1;
            }
        }
        let (mut cm, mut best) = (0usize, 0u16);
        for (i, &h) in local_hits.iter().enumerate() {
            if h > best {
                best = h;
                cm = i;
            }
        }
        let m = if best as f64 / w_len as f64 >= 0.6 { cm } else { global_marker.unwrap_or(0) };

        let row = &raw[r * ROW..(r + 1) * ROW];
        let at = |i: usize| -> i32 { row[(i + m) % ROW] as i32 };
        for i in 0..4499 {
            adj1 += (at(i + 1) - at(i)).unsigned_abs() as u64;
        }
        for i in 0..4497 {
            mod1 += (at(i + 3) - at(i)).unsigned_abs() as u64;
        }
        for i in 4500..5999 {
            adj2 += (at(i + 1) - at(i)).unsigned_abs() as u64;
        }
        for i in 4500..5997 {
            mod2 += (at(i + 3) - at(i)).unsigned_abs() as u64;
        }
        n_adj1 += 4499;
        n_mod1 += 4497;
        n_adj2 += 1499;
        n_mod2 += 1497;
    }

    let m_adj1 = adj1 as f64 / n_adj1 as f64;
    let m_mod1 = mod1 as f64 / n_mod1 as f64;
    let m_adj2 = adj2 as f64 / n_adj2 as f64;
    let m_mod2 = mod2 as f64 / n_mod2 as f64;
    let r1 = m_adj1 / m_mod1.max(1.0);
    let r2 = m_adj2 / m_mod2.max(1.0);
    m_adj1 > m_mod1 * 1.15 && m_adj1 > 20.0 && m_adj2 <= m_mod2 * 1.05 && r1 > r2 * 1.2
}

/// The column of the per-line marker bit: the word whose bit 0 is set on at
/// least `min_frac` of the sampled rows (three blocks of `sample_rows / 3`:
/// start, middle, end). `None` when no column is reliably set.
pub fn marker_column(img: ArrayView2<u16>, min_frac: f64, sample_rows: usize) -> Option<usize> {
    let (n, lw) = img.dim();
    if n == 0 || lw == 0 {
        return None;
    }
    let k = (sample_rows / 3).max(1);
    let blocks: Vec<(usize, usize)> =
        if n <= 3 * k { vec![(0, n)] } else { vec![(0, k), ((n - k) / 2, k), (n - k, k)] };
    let mut hits = vec![0u32; lw];
    let mut rows = 0usize;
    for (s0, len) in blocks {
        for row in img.slice(s![s0..s0 + len, ..]).outer_iter() {
            for (h, v) in hits.iter_mut().zip(row) {
                *h += (v & 1) as u32;
            }
            rows += 1;
        }
    }
    let mut cm = 0;
    for (i, &h) in hits.iter().enumerate() {
        if h > hits[cm] {
            cm = i;
        }
    }
    (rows > 0 && hits[cm] as f64 / rows as f64 >= min_frac).then_some(cm)
}

/// The three visible channels of marker-aligned rows: `chan[c][(row, px)] =
/// row[(3 px + c + marker) % row_samples]` (numpy's roll then the stride-3
/// slices).
pub fn deinterleave(img: ArrayView2<u16>, width: usize, marker: usize) -> [Array2<u16>; 3] {
    let (n, lw) = img.dim();
    std::array::from_fn(|c| {
        let mut out = Array2::<u16>::zeros((n, width));
        out.axis_iter_mut(Axis(0)).into_par_iter().zip(img.axis_iter(Axis(0))).for_each(|(mut o, r)| {
            for (px, v) in o.iter_mut().enumerate() {
                *v = r[(3 * px + c + marker) % lw];
            }
        });
        out
    })
}

/// The central band `_vlead` measures on: rows [0.35 n, 0.65 n).
pub fn lead_band(n: usize) -> (usize, usize) {
    ((n as f64 * 0.35) as usize, (n as f64 * 0.65) as usize)
}

/// Vertical lead of channel `ch` over `refc` in scan lines: the dy that
/// maximises the correlation of their vertical log gradients (every 3rd
/// column), measured on all the rows given (callers pass [`lead_band`]). A
/// feature at ref row y appears in `ch` at row y - dy.
pub fn vlead(ch: ArrayView2<u16>, refc: ArrayView2<u16>, rng: usize) -> i32 {
    let (a, b) = (0, ch.nrows());
    let cols: Vec<usize> = (0..ch.ncols()).step_by(3).collect();
    let grad = |m: ArrayView2<u16>| -> Array2<f32> {
        let lg = |v: u16| (v as f32 + 50.0).ln();
        let rows = b.saturating_sub(a).saturating_sub(1);
        let mut g = Array2::<f32>::zeros((rows, cols.len()));
        for i in 0..rows {
            for (k, &c) in cols.iter().enumerate() {
                g[(i, k)] = lg(m[(a + i + 1, c)]) - lg(m[(a + i, c)]);
            }
        }
        g
    };
    let (ga, gr) = (grad(ch), grad(refc));
    let rows = ga.nrows();
    let rng = rng.min(rows / 4);
    if rows <= 2 * rng {
        return 0;
    }
    let len = rows - 2 * rng;
    let base = ga.slice(s![rng..rng + len, ..]);
    let bmean = base.iter().map(|&v| v as f64).sum::<f64>() / base.len() as f64;
    let bnorm = base.iter().map(|&v| (v as f64 - bmean).powi(2)).sum::<f64>().sqrt();

    let score = |dy: i32| -> Option<f64> {
        let r0 = (rng as i32 + dy) as usize;
        let cmp = gr.slice(s![r0..r0 + len, ..]);
        let cmean = cmp.iter().map(|&v| v as f64).sum::<f64>() / cmp.len() as f64;
        let (mut dot, mut cc) = (0.0, 0.0);
        for (x, y) in base.iter().zip(cmp.iter()) {
            let (x, y) = (*x as f64 - bmean, *y as f64 - cmean);
            dot += x * y;
            cc += y * y;
        }
        let d = bnorm * cc.sqrt();
        (d != 0.0).then(|| dot / d)
    };
    let r = rng as i32;
    let scores: Vec<(i32, Option<f64>)> = (-r..=r).into_par_iter().map(|dy| (dy, score(dy))).collect();
    let mut best = (0, -2.0);
    for (dy, c) in scores {
        if let Some(c) = c {
            if c > best.1 {
                best = (dy, c);
            }
        }
    }
    best.0
}

/// Trilinear leads of G and B relative to R, in scan lines (R is 0).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Leads {
    pub g: i32,
    pub b: i32,
}

impl Leads {
    fn of(&self, c: usize) -> i32 {
        [0, self.g, self.b][c]
    }
}

/// Measure the G/B leads of marker-aligned rows (full width, 40-line
/// search), deinterleaving only the central band.
pub fn measure_leads(img: ArrayView2<u16>, width: usize, marker: usize) -> Leads {
    let (a, b) = lead_band(img.nrows());
    let ch = deinterleave(img.slice(s![a..b, ..]), width, marker);
    let (g, b) = rayon::join(|| vlead(ch[1].view(), ch[0].view(), 40), || vlead(ch[2].view(), ch[0].view(), 40));
    Leads { g, b }
}

/// The fixed trilinear spacing for a line `width`: -8 / -16 at Base 16
/// (2000 px), scaled with the width.
pub fn trilinear_leads(width: usize) -> Leads {
    let s = width as f64 / 2000.0;
    // Python's round(): half to even.
    let r = |v: f64| (v * s).round_ties_even() as i32;
    Leads { g: r(-8.0), b: r(-16.0) }
}

/// Accept measured leads only if physically plausible for the width, else
/// the fixed spacing. Returns (leads, measured_ok).
pub fn validated_leads(m: Leads, width: usize) -> (Leads, bool) {
    let s = width as f64 / 2000.0;
    let (g, b) = (m.g as f64, m.b as f64);
    if -13.0 * s <= g && g <= -3.0 * s && -22.0 * s <= b && b <= -9.0 * s {
        (m, true)
    } else {
        (trilinear_leads(width), false)
    }
}

/// Deinterleave and co-register marker-aligned rows on red in one pass:
/// (rows, width, 3), cropped to the rows every channel covers
/// (`register_zones` with one zone).
pub fn register(img: ArrayView2<u16>, width: usize, marker: usize, leads: Leads) -> Array3<u16> {
    let all = [0, leads.g, leads.b];
    let (gm, glo) = (*all.iter().max().unwrap(), *all.iter().min().unwrap());
    let (n, lw) = img.dim();
    let l = (n as i32 - (gm - glo)).max(0) as usize;
    let mut out = Array3::<u16>::zeros((l, width, 3));
    out.axis_iter_mut(Axis(0)).into_par_iter().enumerate().for_each(|(i, mut row)| {
        for c in 0..3 {
            let src = img.row((gm - leads.of(c)) as usize + i);
            for px in 0..width {
                row[(px, c)] = src[(3 * px + c + marker) % lw];
            }
        }
    });
    out
}

/// Result of per-row bit-0 marker tracking across a raw byte stream.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RowOffsets {
    pub offsets: Vec<usize>,
    pub resyncs: usize,
    pub glitches: usize,
}

#[inline]
fn has_marker(bytes: &[u8], off: usize) -> bool {
    (bytes[off] & 1) != 0
}

#[inline]
fn read_u16_le(raw_bytes: &[u8], byte_off: usize) -> u16 {
    byte_off
        .checked_add(2)
        .and_then(|end| raw_bytes.get(byte_off..end))
        .map_or(0, |b| u16::from_le_bytes([b[0], b[1]]))
}

/// Walk a raw 0x86 byte stream row-by-row, verifying the bit-0 marker word at
/// the start of each scan line and resynchronising across USB byte slips.
pub fn build_row_offsets(raw_bytes: &[u8], row_bytes: usize, initial_marker_col: usize) -> RowOffsets {
    if row_bytes < 2 || raw_bytes.len() < row_bytes {
        return RowOffsets { offsets: Vec::new(), resyncs: 0, glitches: 0 };
    }
    let mut offsets = Vec::with_capacity(raw_bytes.len() / row_bytes);
    let mut resyncs = 0usize;
    let mut glitches = 0usize;
    let mut cursor = ((initial_marker_col % row_bytes) * 2) % row_bytes;

    while cursor + row_bytes <= raw_bytes.len() {
        if has_marker(raw_bytes, cursor) {
            offsets.push(cursor);
            cursor += row_bytes;
            continue;
        }

        // Isolated glitch: bit 0 dropped on this row, but downstream rows stay locked.
        let mut downstream_avail = 0usize;
        let mut downstream_hits = 0usize;
        for k in 1..=3 {
            if let Some(off) = cursor.checked_add(k * row_bytes) {
                if off.checked_add(row_bytes).is_some_and(|e| e <= raw_bytes.len()) {
                    downstream_avail += 1;
                    let saturated_high = (1..=16)
                        .filter(|&j| off + 2 * j < raw_bytes.len() && has_marker(raw_bytes, off + 2 * j))
                        .count()
                        > 12;
                    if has_marker(raw_bytes, off) && !saturated_high {
                        downstream_hits += 1;
                    }
                }
            }
        }
        let needed = if downstream_avail == 1 { 1 } else { 2 };
        if downstream_avail > 0 && downstream_hits >= needed {
            glitches += 1;
            offsets.push(cursor);
            cursor += row_bytes;
            continue;
        }

        let remaining = (raw_bytes.len() - cursor) / row_bytes;
        if remaining < 2 {
            offsets.push(cursor);
            cursor += row_bytes;
            continue;
        }
        let confirm = remaining.clamp(2, 4);
        let prev = offsets.last().copied();

        let markers_ok = |cand: usize| -> bool {
            cand.checked_add(confirm * row_bytes).is_some_and(|e| e <= raw_bytes.len())
                && (0..confirm).all(|k| has_marker(raw_bytes, cand + k * row_bytes))
        };
        let low_byte_sane = |cand: usize| -> bool {
            (1..=16)
                .filter(|&j| cand + 2 * j < raw_bytes.len() && has_marker(raw_bytes, cand + 2 * j))
                .count()
                <= 4
        };
        let find_slip = |check_sanity: bool| -> Option<usize> {
            for d in (2..row_bytes).step_by(2).chain((1..row_bytes).step_by(2)) {
                for cand in [cursor.checked_add(d), cursor.checked_sub(d)].into_iter().flatten() {
                    if prev.is_some_and(|p| cand <= p) {
                        continue;
                    }
                    if markers_ok(cand) && (!check_sanity || low_byte_sane(cand)) {
                        return Some(cand);
                    }
                }
            }
            None
        };

        if let Some(cand) = find_slip(true).or_else(|| find_slip(false)) {
            resyncs += 1;
            offsets.push(cand);
            cursor = cand + row_bytes;
        } else {
            offsets.push(cursor);
            cursor += row_bytes;
        }
    }

    RowOffsets { offsets, resyncs, glitches }
}

/// Deinterleave the three visible channels from byte offsets produced by
/// [`build_row_offsets`].
pub fn deinterleave_offsets(raw_bytes: &[u8], offsets: &[usize], width: usize) -> [Array2<u16>; 3] {
    let n = offsets.len();
    std::array::from_fn(|c| {
        let mut out = Array2::<u16>::zeros((n, width));
        out.axis_iter_mut(Axis(0)).into_par_iter().enumerate().for_each(|(r, mut o)| {
            let base = offsets[r];
            for (px, v) in o.iter_mut().enumerate() {
                *v = read_u16_le(raw_bytes, base + 2 * (3 * px + c));
            }
        });
        out
    })
}

/// Measure G/B leads from byte offsets produced by [`build_row_offsets`].
pub fn measure_leads_offsets(raw_bytes: &[u8], offsets: &[usize], width: usize) -> Leads {
    let (a, b) = lead_band(offsets.len());
    let ch = deinterleave_offsets(raw_bytes, &offsets[a..b], width);
    let (g, b) = rayon::join(|| vlead(ch[1].view(), ch[0].view(), 40), || vlead(ch[2].view(), ch[0].view(), 40));
    Leads { g, b }
}

/// Deinterleave and co-register rows on red from byte offsets produced by
/// [`build_row_offsets`].
pub fn register_offsets(raw_bytes: &[u8], offsets: &[usize], width: usize, leads: Leads) -> Array3<u16> {
    let all = [0, leads.g, leads.b];
    let (gm, glo) = (*all.iter().max().unwrap(), *all.iter().min().unwrap());
    let n = offsets.len();
    let l = (n as i32 - (gm - glo)).max(0) as usize;
    let mut out = Array3::<u16>::zeros((l, width, 3));
    out.axis_iter_mut(Axis(0)).into_par_iter().enumerate().for_each(|(i, mut row)| {
        for c in 0..3 {
            let base = offsets[(gm - leads.of(c)) as usize + i];
            for px in 0..width {
                row[(px, c)] = read_u16_le(raw_bytes, base + 2 * (3 * px + c));
            }
        }
    });
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flat::FlatJson;
    use crate::{ice, RAW_BLACK};

    #[test]
    fn marker_column_empty_or_zero_width() {
        assert_eq!(marker_column(Array2::<u16>::zeros((0, 0)).view(), 0.6, 3000), None);
        assert_eq!(marker_column(Array2::<u16>::zeros((0, 100)).view(), 0.6, 3000), None);
        assert_eq!(marker_column(Array2::<u16>::zeros((10, 0)).view(), 0.6, 3000), None);
    }

    fn make_6000_stream(rows: usize, marker: usize, is_4ch: bool, flat_ir: bool) -> Vec<u16> {
        let mut raw = vec![0u16; rows * 6000];
        for r in 0..rows {
            let row_offset = (r % 17) as i32 * 40;
            for i in 0..6000 {
                let mut val: u16 = if !is_4ch {
                    // 2000 px RGB: R, G, B triplets across all 6000 words with a non-periodic ramp.
                    let px = i / 3;
                    let c = i % 3;
                    let base = match c {
                        0 => 28000,
                        1 => 18000,
                        _ => 8000,
                    };
                    (base + row_offset + (px as i32 * 5)).clamp(0, 65534) as u16
                } else if i < 4500 {
                    // 1500 px RGB+IR: first 4500 words are RGB triplets with a non-periodic ramp.
                    let px = i / 3;
                    let c = i % 3;
                    let base = match c {
                        0 => 28000,
                        1 => 18000,
                        _ => 8000,
                    };
                    (base + row_offset + (px as i32 * 6)).clamp(0, 65534) as u16
                } else if flat_ir {
                    24000
                } else {
                    // Smooth contiguous IR lane across 1500 pixels.
                    let px = i - 4500;
                    (22000 + row_offset / 2 + (px as i32 * 4)).clamp(0, 65534) as u16
                };
                val &= !1;
                if i == 0 {
                    val |= 1;
                }
                let dst = (i + marker) % 6000;
                raw[r * 6000 + dst] = val;
            }
        }
        raw
    }

    #[test]
    fn prefer_4ch_ir_6000_collision() {
        for m in [0usize, 137usize] {
            let rgb_2000 = make_6000_stream(20, m, false, false);
            assert!(
                !prefer_4ch_ir_on_6000_word_collision(&rgb_2000),
                "2000px RGB must not look like 4ch IR (m={m})"
            );

            let ir_1500 = make_6000_stream(20, m, true, false);
            assert!(
                prefer_4ch_ir_on_6000_word_collision(&ir_1500),
                "1500px RGB+IR must be detected as 4ch IR (m={m})"
            );

            let flat_ir = make_6000_stream(20, m, true, true);
            assert!(
                prefer_4ch_ir_on_6000_word_collision(&flat_ir),
                "1500px RGB with flat IR must be detected as 4ch IR (m={m})"
            );

            let zeros = vec![0u16; 20 * 6000];
            assert!(!prefer_4ch_ir_on_6000_word_collision(&zeros), "all-zero must return false");

            // Integration with detect_row_layout (needs >= 400_000 samples for window_len >= 200_000).
            let long_rgb = make_6000_stream(80, m, false, false);
            assert_eq!(
                detect_row_layout(&long_rgb),
                Some(Layout { row_samples: 6000, ir_lane: false }),
                "detect_row_layout 2000px RGB (m={m})"
            );

            let long_ir = make_6000_stream(80, m, true, false);
            assert_eq!(
                detect_row_layout(&long_ir),
                Some(Layout { row_samples: 6000, ir_lane: true }),
                "detect_row_layout 1500px RGB+IR (m={m})"
            );
        }
    }

    fn push_words(buf: &mut Vec<u8>, words: &[u16]) {
        for &w in words {
            buf.extend_from_slice(&w.to_le_bytes());
        }
    }

    fn make_open_gate_row(words_per_row: usize, marker_col: usize, set_marker: bool) -> Vec<u16> {
        let mut row = vec![0xFB2Cu16; words_per_row];
        if set_marker {
            row[marker_col] = 0xFB2D;
        }
        row
    }

    #[test]
    fn build_row_offsets_recovers_slips() {
        let words = 32usize;
        let row_bytes = words * 2;

        // 1. Isolated glitch: 10 rows, row 4 drops its marker bit while downstream rows stay locked.
        {
            let mut raw = Vec::new();
            for r in 0..10 {
                push_words(&mut raw, &make_open_gate_row(words, 0, r != 4));
            }
            let ro = build_row_offsets(&raw, row_bytes, 0);
            assert_eq!(ro.resyncs, 0);
            assert_eq!(ro.glitches, 1);
            assert_eq!(ro.offsets, (0..10).map(|r| r * row_bytes).collect::<Vec<_>>());
        }

        // 2. -2 and +4 byte slips.
        {
            let mut raw = Vec::new();
            let mut expected = Vec::new();
            for _ in 0..5 {
                expected.push(raw.len());
                push_words(&mut raw, &make_open_gate_row(words, 0, true));
            }
            // Drop 2 bytes from end of row 4 (-2 byte slip).
            raw.truncate(raw.len() - 2);
            for _ in 0..6 {
                expected.push(raw.len());
                push_words(&mut raw, &make_open_gate_row(words, 0, true));
            }
            // Insert 4 zero bytes before row 11 (+4 byte slip).
            raw.extend_from_slice(&[0x2C; 4]);
            for _ in 0..6 {
                expected.push(raw.len());
                push_words(&mut raw, &make_open_gate_row(words, 0, true));
            }
            let ro = build_row_offsets(&raw, row_bytes, 0);
            assert_eq!(ro.resyncs, 2);
            assert_eq!(ro.glitches, 0);
            assert_eq!(ro.offsets, expected);
        }

        // 3. +1 and -3 odd-byte slips on 0xFB2C open-gate data (tests low-byte lane sanity).
        {
            let mut raw = Vec::new();
            let mut expected = Vec::new();
            for _ in 0..5 {
                expected.push(raw.len());
                push_words(&mut raw, &make_open_gate_row(words, 0, true));
            }
            // Insert 1 low-byte 0x2C (+1 byte slip).
            raw.push(0x2C);
            for _ in 0..6 {
                expected.push(raw.len());
                push_words(&mut raw, &make_open_gate_row(words, 0, true));
            }
            // Drop 3 bytes from end of previous row (-3 byte slip); word 1 uses 0xFA2C
            // so `cursor` lands on 0xFA (bit 0 == 0) while `cursor - 2` is 0xFB (high-byte trap).
            raw.truncate(raw.len() - 3);
            for _ in 0..6 {
                expected.push(raw.len());
                let mut row = make_open_gate_row(words, 0, true);
                row[1] = 0xFA2C;
                push_words(&mut raw, &row);
            }
            let ro = build_row_offsets(&raw, row_bytes, 0);
            assert_eq!(ro.resyncs, 2, "must recover both odd-byte slips without false high-byte lock");
            assert_eq!(ro.glitches, 0);
            assert_eq!(ro.offsets, expected);
        }

        // 4. Corrupt gap preserves strict monotonicity.
        {
            let mut raw = Vec::new();
            for _ in 0..4 {
                push_words(&mut raw, &make_open_gate_row(words, 0, true));
            }
            // Corrupt region of 6 rows with all-zero bytes, followed by valid rows shifted by +6 bytes.
            raw.extend(std::iter::repeat_n(0u8, 6 * row_bytes + 6));
            for _ in 0..6 {
                push_words(&mut raw, &make_open_gate_row(words, 0, true));
            }
            let ro = build_row_offsets(&raw, row_bytes, 0);
            assert!(ro.offsets.windows(2).all(|w| w[1] > w[0]), "offsets must be strictly monotonic");
        }

        // 5. register_offsets and ir_plane_offsets accuracy across slipped stream.
        {
            let width = 16usize;
            let row_samples = 4 * width; // 64 words
            let rb = row_samples * 2; // 128 bytes
            let marker_col = 5usize;
            let total_rows = 18usize;
            let leads = Leads { g: -1, b: -2 };

            let r_val = |y: usize, px: usize| -> u16 { ((2000 + y * 100 + px * 10) as u16) & !1 };
            let g_val = |y: usize, px: usize| -> u16 { ((4000 + y * 100 + px * 10) as u16) & !1 };
            let b_val = |y: usize, px: usize| -> u16 { ((6000 + y * 100 + px * 10) as u16) & !1 };
            let ir_val = |y: usize, px: usize| -> u16 { ((10000 + y * 50 + px * 20) as u16) & !1 };

            let mut raw = vec![0u8; marker_col * 2];
            let mut expected_offsets = Vec::new();
            for y in 0..total_rows {
                if y == 6 {
                    raw.extend_from_slice(&[0x2C; 4]); // +4 byte slip
                } else if y == 12 {
                    raw.truncate(raw.len() - 2); // -2 byte slip
                }
                expected_offsets.push(raw.len());
                let mut row = vec![0u16; row_samples];
                for px in 0..width {
                    row[3 * px] = r_val(y, px);
                    row[3 * px + 1] = g_val(y, px);
                    row[3 * px + 2] = b_val(y, px);
                    row[3 * width + px] = ir_val(y, px);
                }
                row[0] |= 1; // Marker bit on word 0 of the aligned scan line.
                push_words(&mut raw, &row);
            }
            // Trailing bytes so the last row has a complete row_bytes after marker_col.
            raw.extend(std::iter::repeat_n(0u8, rb));

            let ro = build_row_offsets(&raw, rb, marker_col);
            assert_eq!(ro.resyncs, 2);
            assert_eq!(&ro.offsets[..total_rows], &expected_offsets[..]);

            let rgb = register_offsets(&raw, &ro.offsets[..total_rows], width, leads);
            assert_eq!(rgb.dim(), (total_rows - 2, width, 3));
            // gm = 0, glo = -2 -> R reads row i, G reads row i+1, B reads row i+2.
            for i in 0..rgb.len_of(Axis(0)) {
                for px in 0..width {
                    let want_r = r_val(i, px) | u16::from(px == 0);
                    let want_g = g_val(i + 1, px);
                    let want_b = b_val(i + 2, px);
                    assert_eq!(rgb[(i, px, 0)], want_r, "R mismatch at ({i}, {px})");
                    assert_eq!(rgb[(i, px, 1)], want_g, "G mismatch at ({i}, {px})");
                    assert_eq!(rgb[(i, px, 2)], want_b, "B mismatch at ({i}, {px})");
                }
            }

            let flat = FlatJson {
                line_px: width,
                px0: 0,
                black_px: 0,
                dark: vec![vec![RAW_BLACK as f64; width]; 3],
                bright: vec![vec![32300.0; width]; 4],
                film: None,
                duties: None,
                scan_duties: None,
                row_samples: Some(row_samples),
                ir_lane: Some(true),
            };
            let ir_rows = rgb.len_of(Axis(0));
            let ir = ice::ir_plane_offsets(&raw, &ro.offsets[..total_rows], width, &flat, ir_rows, 0.9).unwrap();
            assert_eq!(ir.dim(), (ir_rows, width));
            let gain = (0.9 * ice::M) as f32 / (32300.0 - RAW_BLACK);
            for i in 0..ir.nrows() {
                for px in 0..width {
                    // Row 11 was truncated by 2 bytes at its tail to inject the -2 byte slip.
                    if i == 11 && px == width - 1 {
                        continue;
                    }
                    let want = ((ir_val(i, px) as f32 - RAW_BLACK) * gain).clamp(0.0, 65535.0);
                    assert!((ir[(i, px)] - want).abs() < 1e-2, "IR mismatch at ({i}, {px}): got {}, want {want}", ir[(i, px)]);
                }
            }
        }
    }
}
