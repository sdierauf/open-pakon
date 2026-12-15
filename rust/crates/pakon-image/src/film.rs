//! The film a DX code names, and the metadata written into the exports
//! (port of `web/dx.py`). The OEM product-code table
//! (`oem/ansel/common/common-ProdCodeTable.dpi`) gives each code an ISO and,
//! per product, a product-line label. A code the table does not know gives
//! nothing.

use std::collections::HashMap;
use std::path::Path;

use ndarray::{Array2, Array3, ArrayView2, ArrayView3};
use serde::Serialize;

use crate::output::{ifd_entries, ifd_len, push_ifd, Tag};
use crate::ribbon::Raw;
use crate::{decode, flat, ice, stats, RAW_BLACK};

/// Spelling fixes for the table's labels (after title case).
const LABEL_FIXES: &[(&str, &str)] = &[("Illford", "Ilford"), ("Fujicolohr", "Fujicolor"), ("Kodakcolgold", "Kodacolor Gold")];

/// product -> (label, 16 ISO speeds by generation).
#[derive(Debug, Clone, Default)]
pub struct ProdTable(HashMap<i32, (String, [u32; 16])>);

/// A film the table knows.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Film {
    pub name: Option<String>,
    pub iso: u32,
    pub product: i32,
    pub generation: i32,
}

/// Python's `str.title()`.
fn title(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut prev_cased = false;
    for ch in s.chars() {
        if ch.is_alphabetic() {
            if prev_cased {
                out.extend(ch.to_lowercase());
            } else {
                out.extend(ch.to_uppercase());
            }
            prev_cased = true;
        } else {
            out.push(ch);
            prev_cased = false;
        }
    }
    out
}

impl ProdTable {
    /// `oem/ansel/common/common-ProdCodeTable.dpi` under the repo.
    pub fn path(repo: &Path) -> std::path::PathBuf {
        repo.join("oem").join("ansel").join("common").join("common-ProdCodeTable.dpi")
    }

    /// The file is a comment `#  <product> <label>` before each row of 16
    /// speeds. A missing file gives an empty table.
    pub fn read(path: &Path) -> ProdTable {
        let Ok(d) = std::fs::read(path) else { return ProdTable::default() };
        ProdTable::parse(&d.iter().map(|&b| b as char).collect::<String>())
    }

    pub fn parse(text: &str) -> ProdTable {
        let mut out = HashMap::new();
        let (mut product, mut label): (Option<i32>, String) = (None, String::new());
        let digits = |w: &str| !w.is_empty() && w.bytes().all(|b| b.is_ascii_digit());
        for line in text.lines() {
            let s = line.trim();
            if let Some(rest) = s.strip_prefix('#') {
                let mut words: Vec<&str> = rest.split_whitespace().collect();
                if words.first() == Some(&"ProdCode") {
                    words.remove(0);
                }
                if let Some(w) = words.first().filter(|w| digits(w)) {
                    product = w.parse().ok();
                    label = words[1..].join(" ");
                }
                continue;
            }
            let speeds: Vec<&str> = s.split_whitespace().collect();
            if let Some(p) = product {
                if speeds.len() == 16 && speeds.iter().all(|w| digits(w)) {
                    let v: [u32; 16] = std::array::from_fn(|i| speeds[i].parse().unwrap_or(0));
                    out.insert(p, (label.clone(), v));
                    product = None;
                }
            }
        }
        ProdTable(out)
    }

    /// The film for a code the table knows; `name` is None when the product
    /// has no label.
    pub fn lookup(&self, product: i32, generation: i32) -> Option<Film> {
        let (label, speeds) = self.0.get(&product)?;
        if !(0..16).contains(&generation) || speeds[generation as usize] == 0 {
            return None;
        }
        let iso = speeds[generation as usize];
        let mut name = (!label.is_empty()).then(|| title(label));
        if let Some(n) = name.as_mut() {
            for (wrong, right) in LABEL_FIXES {
                *n = n.replace(wrong, right);
            }
            if !n.split_whitespace().any(|w| w == iso.to_string()) {
                *n = format!("{n} {iso}");
            }
        }
        Some(Film { name, iso, product, generation })
    }
}

/// (product, generation) read during the scan of `raw` (the `dx` section of
/// its sidecar).
pub fn code_for_raw(raw: &Path) -> Option<(i32, i32)> {
    let v = pakon_sidecar::get(raw, pakon_sidecar::Section::Dx)?;
    let n = |k: &str| v.get(k).and_then(|x| x.as_i64().or_else(|| x.as_str()?.parse().ok())).map(|x| x as i32);
    Some((n("product")?, n("generation")?))
}

fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

/// An XMP packet: the film name as description and keyword, the ISO.
pub fn xmp(film: &Film) -> Vec<u8> {
    let mut props = Vec::new();
    if let Some(n) = &film.name {
        let n = escape(n);
        props.push(format!("<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">{n}</rdf:li></rdf:Alt></dc:description>"));
        props.push(format!("<dc:subject><rdf:Bag><rdf:li>{n}</rdf:li></rdf:Bag></dc:subject>"));
    }
    props.push(format!("<exif:ISOSpeedRatings><rdf:Seq><rdf:li>{}</rdf:li></rdf:Seq></exif:ISOSpeedRatings>", film.iso));
    format!(
        "<?xpacket begin=\"\u{feff}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n\
         <x:xmpmeta xmlns:x=\"adobe:ns:meta/\">\n \
         <rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">\n  \
         <rdf:Description rdf:about=\"\"\n    \
         xmlns:dc=\"http://purl.org/dc/elements/1.1/\"\n    \
         xmlns:exif=\"http://ns.adobe.com/exif/1.0/\">\n    \
         {}\n  \
         </rdf:Description>\n \
         </rdf:RDF>\n\
         </x:xmpmeta>\n\
         <?xpacket end=\"w\"?>",
        props.join("\n    ")
    )
    .into_bytes()
}

/// A little-endian EXIF block (`Exif\0\0` + TIFF): ImageDescription in
/// IFD0 when the film has a name, ISOSpeedRatings in the Exif IFD.
pub fn exif(film: &Film) -> Vec<u8> {
    let mut ifd0: Vec<Tag> = Vec::new();
    if let Some(n) = &film.name {
        let mut b = n.as_bytes().to_vec();
        b.push(0);
        ifd0.push((0x010E, 2, b.len() as u32, b));
    }
    ifd0.push((0x8769, 4, 1, vec![0; 4])); // Exif IFD pointer, patched below
    let iso = (film.iso.min(65535) as u16).to_le_bytes().to_vec();
    let exif_ifd: [Tag; 1] = [(0x8827, 3, 1, iso)];

    let mut t = b"II*\0\x08\0\0\0".to_vec();
    // IFD0 data (long values) after IFD0, then the Exif IFD
    let ifd0_end = 8 + ifd_len(ifd0.len());
    let (mut entries, data) = ifd_entries(&ifd0, ifd0_end);
    let exif_at = (ifd0_end + data.len()) as u32;
    entries.last_mut().unwrap()[8..12].copy_from_slice(&exif_at.to_le_bytes());
    push_ifd(&mut t, &entries);
    t.extend_from_slice(&data);
    let (exif_entries, _) = ifd_entries(&exif_ifd, 0);
    push_ifd(&mut t, &exif_entries);
    let mut out = b"Exif\0\0".to_vec();
    out.extend_from_slice(&t);
    out
}

/// Film type inferred from a scan's raw or flat-fielded RGB(+IR) samples.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InferredFilm {
    C41,
    Bw,
    Bwc41,
    Slide,
}

impl InferredFilm {
    /// API / sidecar string identifier for this film kind.
    pub fn as_str(self) -> &'static str {
        match self {
            InferredFilm::C41 => "c41",
            InferredFilm::Bw => "bw",
            InferredFilm::Bwc41 => "bwc41",
            InferredFilm::Slide => "slide",
        }
    }
}

/// Up to 128 evenly-spaced row indices in `(0.10 * total)..(0.90 * total)`,
/// or all `0..total` when `total <= 128`.
fn sample_row_indices(total: usize) -> Vec<usize> {
    const MAX_ROWS: usize = 128;
    if total <= MAX_ROWS {
        return (0..total).collect();
    }
    let start = (0.10 * total as f64) as usize;
    let end = (0.90 * total as f64) as usize;
    let span = end.saturating_sub(start);
    if span == 0 {
        return (0..MAX_ROWS).map(|i| i * total / MAX_ROWS).collect();
    }
    if span <= MAX_ROWS {
        (start..end).collect()
    } else {
        (0..MAX_ROWS).map(|i| start + i * span / MAX_ROWS).collect()
    }
}

/// True when `ir` shows substantial absorption (`p90 - p10 > 0.25 * max(p90, 1.0)`),
/// characteristic of metallic silver B&W film.
fn ir_absorbs(ir: Option<ArrayView2<u16>>, rows: &[usize], cols: &[usize]) -> bool {
    let Some(ir) = ir else { return false };
    let (ih, iw) = ir.dim();
    let mut vals = Vec::with_capacity(rows.len() * cols.len());
    for &y in rows {
        if y >= ih {
            continue;
        }
        for &x in cols {
            if x < iw {
                vals.push(ir[(y, x)] as f32);
            }
        }
    }
    if vals.is_empty() {
        return false;
    }
    let ir_p10 = stats::percentile(&mut vals.clone(), 10.0);
    let ir_p90 = stats::percentile(&mut vals, 90.0);
    (ir_p90 - ir_p10) > 0.25 * ir_p90.max(1.0)
}

/// Infer the film kind from a registered or sampled `(rows, cols, 3)` RGB image
/// and optional matching IR plane.
pub fn infer_film_kind(rgb: ArrayView3<u16>, ir_lane: bool, ir: Option<ArrayView2<u16>>) -> InferredFilm {
    let (rows, cols, ch) = rgb.dim();
    if rows == 0 || cols == 0 || ch < 3 {
        return InferredFilm::C41;
    }

    let row_indices = sample_row_indices(rows);
    let (c0, c1) = (cols / 8, (7 * cols) / 8);
    let col_indices: Vec<usize> = if c1 > c0 { (c0..c1).step_by(4).collect() } else { (0..cols).step_by(4).collect() };
    if col_indices.is_empty() {
        return InferredFilm::C41;
    }

    let mut valid_rows = Vec::with_capacity(row_indices.len());
    let mut valid_row_means = Vec::with_capacity(row_indices.len());
    let mut lit_pixels: Vec<[f32; 3]> = Vec::new();
    let mut lums: Vec<f32> = Vec::new();

    for y in row_indices {
        let mut row_sum = 0.0f32;
        let mut row_count = 0usize;
        let mut row_lit: Vec<[f32; 3]> = Vec::new();
        let mut row_lums: Vec<f32> = Vec::new();

        for &x in &col_indices {
            let (r, g, b) = (rgb[(y, x, 0)], rgb[(y, x, 1)], rgb[(y, x, 2)]);
            let mx = r.max(g).max(b);
            if mx < 63_500 {
                let lum = (r as f32 + g as f32 + b as f32) / 3.0;
                row_sum += lum;
                row_count += 1;
                if lum > 1500.0 && mx < 63_000 {
                    let rf = (r as f32 - RAW_BLACK).max(1.0);
                    let gf = (g as f32 - RAW_BLACK).max(1.0);
                    let bf = (b as f32 - RAW_BLACK).max(1.0);
                    row_lit.push([rf, gf, bf]);
                    row_lums.push((rf + gf + bf) / 3.0);
                }
            }
        }
        if row_count == 0 {
            continue;
        }
        let row_mean = row_sum / row_count as f32;
        if row_mean >= 60_000.0 {
            continue;
        }
        valid_rows.push(y);
        valid_row_means.push(row_mean);
        lit_pixels.extend(row_lit);
        lums.extend(row_lums);
    }

    if lit_pixels.is_empty() {
        return InferredFilm::C41;
    }

    let chroma_of = |p: [f32; 3]| -> f32 {
        let hi = p[0].max(p[1]).max(p[2]);
        let lo = p[0].min(p[1]).min(p[2]);
        (hi - lo) / hi
    };

    let mut chromas: Vec<f32> = lit_pixels.iter().copied().map(chroma_of).collect();
    let med_chroma = stats::percentile(&mut chromas.clone(), 50.0);
    let q90_chroma = stats::percentile(&mut chromas, 90.0);

    let lum_q75 = stats::percentile(&mut lums.clone(), 75.0);
    let mut top_ch: [Vec<f32>; 3] = Default::default();
    let mut all_ch: [Vec<f32>; 3] = std::array::from_fn(|_| Vec::with_capacity(lit_pixels.len()));
    for (p, &lum) in lit_pixels.iter().zip(&lums) {
        for c in 0..3 {
            all_ch[c].push(p[c]);
            if lum >= lum_q75 {
                top_ch[c].push(p[c]);
            }
        }
    }
    let [mut r_all, mut g_all, mut b_all] = all_ch;
    let [r_med, g_med, b_med] = [stats::median(&mut r_all), stats::median(&mut g_all), stats::median(&mut b_all)];
    let [r_hi, g_hi, b_hi] = if top_ch[0].is_empty() {
        [r_med, g_med, b_med]
    } else {
        let [mut r_top, mut g_top, mut b_top] = top_ch;
        [stats::median(&mut r_top), stats::median(&mut g_top), stats::median(&mut b_top)]
    };

    let orange_mask = (r_hi > g_hi * 1.22 && g_hi > b_hi * 1.15) || (r_med > g_med * 1.22 && g_med > b_med * 1.15);
    if orange_mask {
        let inv = [1.0 / r_hi.max(1.0), 1.0 / g_hi.max(1.0), 1.0 / b_hi.max(1.0)];
        let mut norm_c: Vec<f32> = lit_pixels.iter().map(|p| chroma_of([p[0] * inv[0], p[1] * inv[1], p[2] * inv[2]])).collect();
        let norm_p50 = stats::percentile(&mut norm_c.clone(), 50.0);
        let norm_p90 = stats::percentile(&mut norm_c, 90.0);
        if ir_lane && norm_p90 < 0.07 && norm_p50 < 0.035 && !ir_absorbs(ir, &valid_rows, &col_indices) {
            return InferredFilm::Bwc41;
        }
        return InferredFilm::C41;
    }

    if med_chroma < 0.07 && q90_chroma < 0.14 {
        if !ir_lane || ir_absorbs(ir, &valid_rows, &col_indices) {
            return InferredFilm::Bw;
        }
        return InferredFilm::Bwc41;
    }

    let dark_count = valid_row_means.iter().filter(|&&m| m < 2200.0).count();
    let dark_frac = dark_count as f32 / valid_row_means.len() as f32;
    let gap_p05 = stats::percentile(&mut valid_row_means.clone(), 5.0);
    let gap_p95 = stats::percentile(&mut valid_row_means, 95.0);
    if dark_frac >= 0.03 && gap_p05 < 2200.0 && gap_p95 > 8000.0 {
        InferredFilm::Slide
    } else {
        InferredFilm::C41
    }
}

/// Fast film-type sampler directly on a `.raw` scan file: reads at most 128
/// evenly-spaced scan lines, applies the raw's flat field if present, and
/// classifies with [`infer_film_kind`].
pub fn infer_film_kind_from_raw(raw_path: &Path) -> Option<InferredFilm> {
    let raw = Raw::open(raw_path).ok()?;
    let samples = raw.samples();
    if samples.is_empty() {
        return None;
    }
    let layout = flat::flat_row_layout(raw_path)
        .map(|(row_samples, ir_lane)| decode::Layout { row_samples, ir_lane })
        .or_else(|| decode::detect_row_layout(samples))?;
    let lw = layout.row_samples;
    let width = layout.width();
    let lines = samples.len() / lw;
    if lines == 0 || width == 0 {
        return None;
    }
    let img = ndarray::ArrayView2::from_shape((lines, lw), &samples[..lines * lw]).ok()?;
    let head = lines.min(500);
    let marker = decode::marker_column(img.slice(ndarray::s![..head, ..]), 0.6, head)
        .or_else(|| decode::marker_column(img, 0.6, 3000));
    let raw_bytes = raw.bytes();
    let resynced = marker.and_then(|m| {
        let ro = decode::build_row_offsets(raw_bytes, lw * 2, m);
        (ro.resyncs > 0 && !ro.offsets.is_empty()).then_some(ro.offsets)
    });

    let (ch, sampled_offsets, sampled_img) = if let Some(offsets) = resynced {
        let row_indices = sample_row_indices(offsets.len());
        let picked: Vec<usize> = row_indices.into_iter().map(|i| offsets[i]).collect();
        let ch = decode::deinterleave_offsets(raw_bytes, &picked, width);
        (ch, Some(picked), None)
    } else {
        let m = marker.unwrap_or(0);
        let row_indices = sample_row_indices(lines);
        let n_sampled = row_indices.len();
        let mut s_img = Array2::<u16>::zeros((n_sampled, lw));
        for (dst_y, &src_y) in row_indices.iter().enumerate() {
            s_img.row_mut(dst_y).assign(&img.row(src_y));
        }
        let ch = decode::deinterleave(s_img.view(), width, m);
        (ch, None, Some((s_img, m)))
    };

    let n_sampled = ch[0].nrows();
    if n_sampled == 0 {
        return None;
    }
    let mut rgb = Array3::<u16>::zeros((n_sampled, width, 3));
    for y in 0..n_sampled {
        for x in 0..width {
            for c in 0..3 {
                rgb[(y, x, c)] = ch[c][(y, x)];
            }
        }
    }

    let mut flat_json = None;
    if let Some((_path, fj)) = flat::find_flat_field(raw_path, None, Some(width)) {
        if let Ok(ff) = flat::load_flat_field(&fj, width) {
            flat::apply_flat_field(&mut rgb, &ff);
            flat_json = Some(fj);
        }
    }

    let ir = if layout.ir_lane {
        if let Some(ref picked) = sampled_offsets {
            flat_json
                .as_ref()
                .and_then(|fj| ice::ir_plane_offsets(raw_bytes, picked, width, fj, n_sampled, 0.9).ok())
                .map(|p| ice::ir_to_u16(&p))
                .or_else(|| {
                    Some(Array2::from_shape_fn((n_sampled, width), |(y, x)| {
                        let off = picked[y] + 2 * (3 * width + x);
                        u16::from_le_bytes([raw_bytes[off], raw_bytes[off + 1]])
                    }))
                })
        } else {
            let (ref s_img, m) = sampled_img.expect("non-resync path populated sampled_img");
            flat_json
                .as_ref()
                .and_then(|fj| ice::ir_plane(s_img.view(), m, fj, n_sampled, 0.9).ok())
                .map(|p| ice::ir_to_u16(&p))
                .or_else(|| {
                    Some(Array2::from_shape_fn((n_sampled, width), |(y, x)| {
                        s_img[(y, (3 * width + x + m) % lw)]
                    }))
                })
        }
    } else {
        None
    };

    Some(infer_film_kind(rgb.view(), layout.ir_lane, ir.as_ref().map(|a| a.view())))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn title_case_like_python() {
        assert_eq!(title("KODAK GOLD 400"), "Kodak Gold 400");
        assert_eq!(title("FUJI NPH400 PRO"), "Fuji Nph400 Pro");
        assert_eq!(title("3M COLOR"), "3M Color");
    }

    #[test]
    fn table_lookup() {
        let t = ProdTable::read(&ProdTable::path(Path::new(concat!(env!("CARGO_MANIFEST_DIR"), "/../../.."))));
        let name = |p, g| t.lookup(p, g).and_then(|f| f.name);
        assert_eq!(name(96, 1).as_deref(), Some("Kodak Gold 400 Gen 9"));
        assert_eq!(name(78, 13).as_deref(), Some("Kodak Gold Max Vr B&W Pj 400"));
        assert_eq!(name(43, 5).as_deref(), Some("Kodak Max/Supra 800"));
        assert_eq!(name(26, 2).as_deref(), Some("Konica Centuria 100"));
        assert_eq!(name(36, 8).as_deref(), Some("Fujicolor Reala Ace Super Npz 400"));
        assert_eq!(t.lookup(96, 14), None);
        assert_eq!(t.lookup(0, 0), None);
        let f = t.lookup(96, 1).unwrap();
        let want = "<?xpacket begin=\"\u{feff}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">\n <rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">\n  <rdf:Description rdf:about=\"\"\n    xmlns:dc=\"http://purl.org/dc/elements/1.1/\"\n    xmlns:exif=\"http://ns.adobe.com/exif/1.0/\">\n    <dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">Kodak Gold 400 Gen 9</rdf:li></rdf:Alt></dc:description>\n    <dc:subject><rdf:Bag><rdf:li>Kodak Gold 400 Gen 9</rdf:li></rdf:Bag></dc:subject>\n    <exif:ISOSpeedRatings><rdf:Seq><rdf:li>400</rdf:li></rdf:Seq></exif:ISOSpeedRatings>\n  </rdf:Description>\n </rdf:RDF>\n</x:xmpmeta>\n<?xpacket end=\"w\"?>";
        assert_eq!(String::from_utf8(xmp(&f)).unwrap(), want);
        assert_eq!(t.lookup(96, 16), None);
    }

    fn make_rgb(rows: usize, cols: usize, mut f: impl FnMut(usize, usize) -> [u16; 3]) -> Array3<u16> {
        let mut rgb = Array3::<u16>::zeros((rows, cols, 3));
        for y in 0..rows {
            for x in 0..cols {
                let p = f(y, x);
                rgb[(y, x, 0)] = p[0];
                rgb[(y, x, 1)] = p[1];
                rgb[(y, x, 2)] = p[2];
            }
        }
        rgb
    }

    fn write_synthetic_raw(path: &Path, rows: usize, lw: usize, ir_lane: bool, marker: usize, mut pixel: impl FnMut(usize, usize) -> [u16; 4]) {
        let width = if ir_lane { lw / 4 } else { lw / 3 };
        let mut bytes = Vec::with_capacity(rows * lw * 2);
        let mut row_buf = vec![0u16; lw];
        for y in 0..rows {
            row_buf.fill(0);
            for px in 0..width {
                let [r, g, b, ir] = pixel(y, px);
                row_buf[(3 * px + marker) % lw] = r & !1;
                row_buf[(3 * px + 1 + marker) % lw] = g & !1;
                row_buf[(3 * px + 2 + marker) % lw] = b & !1;
                if ir_lane {
                    row_buf[(3 * width + px + marker) % lw] = ir & !1;
                }
            }
            row_buf[marker % lw] |= 1;
            for &s in &row_buf {
                bytes.extend_from_slice(&s.to_le_bytes());
            }
        }
        std::fs::write(path, bytes).unwrap();
    }

    #[test]
    fn infer_c41_orange_masked_low_saturation() {
        // Orange mask: R > 1.22*G, G > 1.15*B; top-quartile base ~[36000, 20000, 12000]
        // with a mild colour shift so base-normalized chroma exceeds 0.07/0.035.
        let rgb = make_rgb(160, 64, |y, x| {
            if y % 4 == 0 {
                [36000, 20000, 12000]
            } else if x % 2 == 0 {
                [26000, 12000, 7500]
            } else {
                [20000, 14000, 6500]
            }
        });
        assert_eq!(infer_film_kind(rgb.view(), true, None), InferredFilm::C41);
    }

    #[test]
    fn infer_c41_calibrated_neutral_gap() {
        // Calibrated RGB without orange mask, neutral/bright gaps (no dark gap rows), chromatic scene.
        let rgb = make_rgb(160, 64, |y, x| {
            if y < 20 {
                [40000, 40000, 40000]
            } else if (x / 8) % 2 == 0 {
                [30000, 14000, 12000]
            } else {
                [12000, 28000, 16000]
            }
        });
        assert_eq!(infer_film_kind(rgb.view(), false, None), InferredFilm::C41);
    }

    #[test]
    fn infer_silver_bw_ir_off() {
        let rgb = make_rgb(160, 64, |y, _| {
            let v = 6000 + ((y * 173) % 30000) as u16;
            [v, v, v]
        });
        assert_eq!(infer_film_kind(rgb.view(), false, None), InferredFilm::Bw);
    }

    #[test]
    fn infer_silver_bw_with_ir_absorption() {
        let rgb = make_rgb(160, 64, |y, _| {
            let v = 6000 + ((y * 173) % 30000) as u16;
            [v, v, v]
        });
        // Half the rows have silver absorbing IR (12000), half clear base (55000).
        let ir = Array2::from_shape_fn((160, 64), |(y, _)| if y % 2 == 0 { 55000 } else { 12000 });
        assert_eq!(infer_film_kind(rgb.view(), true, Some(ir.view())), InferredFilm::Bw);
    }

    #[test]
    fn infer_chromogenic_bw_orange_masked_and_clear() {
        // Orange-masked chromogenic B&W (e.g. Kodak BW400CN) with flat IR
        let orange_bw = make_rgb(160, 64, |y, _| {
            let scale = if y % 3 == 0 { 1.0f32 } else { 0.45 };
            let r = (300.0 + 36000.0 * scale) as u16;
            let g = (300.0 + 20000.0 * scale) as u16;
            let b = (300.0 + 12000.0 * scale) as u16;
            [r, g, b]
        });
        let flat_ir = Array2::from_elem((160, 64), 52000u16);
        assert_eq!(infer_film_kind(orange_bw.view(), true, Some(flat_ir.view())), InferredFilm::Bwc41);

        // Achromatic chromogenic B&W (e.g. Ilford XP2) with IR lane and flat IR
        let clear_bw = make_rgb(160, 64, |y, _| {
            let v = 8000 + ((y * 151) % 28000) as u16;
            [v, v, v]
        });
        assert_eq!(infer_film_kind(clear_bw.view(), true, Some(flat_ir.view())), InferredFilm::Bwc41);
    }

    #[test]
    fn infer_slide_dark_gap() {
        // Chromatic, no orange mask, >= 3% dark gap rows (< 2200) and bright image rows (> 8000)
        let rgb = make_rgb(160, 64, |y, x| {
            if (72..84).contains(&y) {
                [500, 500, 500]
            } else if x < 32 {
                [36000, 18000, 12000]
            } else {
                [12000, 26000, 34000]
            }
        });
        assert_eq!(infer_film_kind(rgb.view(), true, None), InferredFilm::Slide);
    }

    #[test]
    fn infer_empty_or_black_fallback_to_c41() {
        let empty = Array3::<u16>::zeros((0, 0, 3));
        assert_eq!(infer_film_kind(empty.view(), false, None), InferredFilm::C41);

        let black = Array3::<u16>::from_elem((64, 32, 3), 400u16);
        assert_eq!(infer_film_kind(black.view(), false, None), InferredFilm::C41);

        let open_gate = Array3::<u16>::from_elem((64, 32, 3), 64000u16);
        assert_eq!(infer_film_kind(open_gate.view(), false, None), InferredFilm::C41);
    }

    #[test]
    fn infer_film_kind_from_raw_synthetic_files() {
        let dir = std::env::temp_dir().join(format!("pakon-image-film-infer-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        // 1) Slide raw (3000 samples/row, no IR, detected automatically via autocorrelation)
        let slide_raw = dir.join("slide.raw");
        write_synthetic_raw(&slide_raw, 160, 3000, false, 7, |y, px| {
            if y < 25 {
                [500, 500, 500, 0]
            } else {
                let ramp = (px * 30) as u16;
                [12000 + ramp, 22000 + ramp / 2, 16000, 0]
            }
        });
        assert_eq!(infer_film_kind_from_raw(&slide_raw), Some(InferredFilm::Slide));

        // 2) Silver B&W raw with IR lane (4000 samples/row, IR absorption)
        let bw_raw = dir.join("bw_ir.raw");
        write_synthetic_raw(&bw_raw, 120, 4000, true, 13, |y, px| {
            let v = 6000 + (px * 35) as u16;
            let ir = if y % 2 == 0 { 52000 } else { 10000 };
            [v, v, v, ir]
        });
        assert_eq!(infer_film_kind_from_raw(&bw_raw), Some(InferredFilm::Bw));

        // 3) Chromogenic B&W raw with IR lane + sidecar flat field (flat IR)
        let bwc41_raw = dir.join("bwc41.raw");
        write_synthetic_raw(&bwc41_raw, 40, 4000, true, 5, |y, px| {
            let s = if y % 2 == 0 { 0.8f32 } else { 0.4 } + (px as f32 / 5000.0);
            let r = (300.0 + 18000.0 * s) as u16;
            let g = (300.0 + 10000.0 * s) as u16;
            let b = (300.0 + 6000.0 * s) as u16;
            [r, g, b, 28000]
        });
        pakon_sidecar::set(
            &bwc41_raw,
            pakon_sidecar::Section::Flat,
            serde_json::json!({
                "line_px": 1000,
                "px0": 0,
                "black_px": 0,
                "row_samples": 4000,
                "ir_lane": true,
                "dark": vec![vec![300.0; 1000]; 3],
                "bright": vec![vec![32300.0; 1000]; 4],
            }),
        )
        .unwrap();
        assert_eq!(infer_film_kind_from_raw(&bwc41_raw), Some(InferredFilm::Bwc41));

        let _ = std::fs::remove_dir_all(&dir);
    }
}
