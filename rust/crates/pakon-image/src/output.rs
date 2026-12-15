//! Export files (the writers in `web/decode.py` and `make_contact_sheet`):
//! 16-bit TIFFs (raw negative and positive) and 8-bit JPEGs with the film's
//! DX metadata, thumbnails, the preview strip and the contact sheet.

use std::cell::RefCell;
use std::io::Write;
use std::path::Path;
use std::sync::OnceLock;

use jpeg_encoder::{ColorType, Encoder, ImageBuffer, JpegColorType, SamplingFactor};
use ndarray::{s, Array3, ArrayView2, ArrayView3, ArrayViewMut2, Axis, Zip};

use crate::colour::{self, Matrix};
use crate::film::{self, Film};

fn io_err(path: &Path) -> impl Fn(std::io::Error) -> String + '_ {
    move |e| format!("{}: {e}", path.display())
}

/// Samples of a 16-bit picture: (H, W, 3) RGB or (H, W) grey.
pub enum Picture16<'a> {
    Rgb(ArrayView3<'a, u16>),
    Grey(ArrayView2<'a, u16>),
}

/// One TIFF tag: (tag, type, count, value bytes); types 1 BYTE, 2 ASCII,
/// 3 SHORT, 4 LONG, 7 UNDEFINED.
pub(crate) type Tag = (u16, u16, u32, Vec<u8>);

/// Bytes an IFD of `n` entries takes: the count, the entries and the
/// next-IFD offset.
pub(crate) fn ifd_len(n: usize) -> usize {
    2 + 12 * n + 4
}

/// `tags` as IFD entries, and the data area holding the values longer than
/// 4 bytes (each started on a word boundary), which goes at file offset
/// `data_at`.
pub(crate) fn ifd_entries(tags: &[Tag], data_at: usize) -> (Vec<[u8; 12]>, Vec<u8>) {
    let mut data = Vec::new();
    let entries = tags
        .iter()
        .map(|(tag, ty, count, v)| {
            let mut e = [0u8; 12];
            e[0..2].copy_from_slice(&tag.to_le_bytes());
            e[2..4].copy_from_slice(&ty.to_le_bytes());
            e[4..8].copy_from_slice(&count.to_le_bytes());
            if v.len() > 4 {
                e[8..12].copy_from_slice(&((data_at + data.len()) as u32).to_le_bytes());
                data.extend_from_slice(v);
                if data.len() % 2 == 1 {
                    data.push(0);
                }
            } else {
                e[8..8 + v.len()].copy_from_slice(v);
            }
            e
        })
        .collect();
    (entries, data)
}

/// `entries` as an IFD with no next IFD, onto `out`.
pub(crate) fn push_ifd(out: &mut Vec<u8>, entries: &[[u8; 12]]) {
    out.extend_from_slice(&(entries.len() as u16).to_le_bytes());
    entries.iter().for_each(|e| out.extend_from_slice(e));
    out.extend_from_slice(&0u32.to_le_bytes());
}

fn s15_fixed16(v: f64) -> i32 {
    (v * 65536.0).round() as i32
}

fn icc_xyz_tag(xyz: [i32; 3]) -> Vec<u8> {
    let mut b = Vec::with_capacity(20);
    b.extend_from_slice(b"XYZ ");
    b.extend_from_slice(&[0u8; 4]);
    for v in xyz {
        b.extend_from_slice(&v.to_be_bytes());
    }
    b
}

fn icc_desc_tag(ascii: &[u8]) -> Vec<u8> {
    let mut b = Vec::with_capacity(38 + ascii.len() + 70);
    b.extend_from_slice(b"desc");
    b.extend_from_slice(&[0u8; 4]);
    b.extend_from_slice(&(ascii.len() as u32).to_be_bytes());
    b.extend_from_slice(ascii);
    b.extend_from_slice(&0u32.to_be_bytes()); // Unicode language code
    b.extend_from_slice(&0u32.to_be_bytes()); // Unicode count
    b.extend_from_slice(&0u16.to_be_bytes()); // ScriptCode code
    b.push(0); // ScriptCode count
    b.extend_from_slice(&[0u8; 67]); // ScriptCode string (fixed 67 bytes in ICC v2.1)
    b
}

fn icc_text_tag(ascii: &[u8]) -> Vec<u8> {
    let mut b = Vec::with_capacity(8 + ascii.len());
    b.extend_from_slice(b"text");
    b.extend_from_slice(&[0u8; 4]);
    b.extend_from_slice(ascii);
    b
}

fn icc_srgb_curv_tag() -> Vec<u8> {
    const N: usize = 41;
    let mut b = Vec::with_capacity(12 + N * 2);
    b.extend_from_slice(b"curv");
    b.extend_from_slice(&[0u8; 4]);
    b.extend_from_slice(&(N as u32).to_be_bytes());
    for i in 0..N {
        let s = i as f64 / (N - 1) as f64;
        let lin = if s <= 0.04045 { s / 12.92 } else { ((s + 0.055) / 1.055).powf(2.4) };
        let v = (lin * 65535.0).round().clamp(0.0, 65535.0) as u16;
        b.extend_from_slice(&v.to_be_bytes());
    }
    b
}

fn build_srgb_icc_profile() -> Vec<u8> {
    let desc = icc_desc_tag(b"sRGB IEC61966-2.1\0");
    let cprt = icc_text_tag(b"Public Domain\0");
    let wtpt = icc_xyz_tag([0x0000_F351, 0x0001_0000, 0x0001_16CC]);
    let r_xyz = icc_xyz_tag([0.43607, 0.22250, 0.01393].map(s15_fixed16));
    let g_xyz = icc_xyz_tag([0.38515, 0.71688, 0.09710].map(s15_fixed16));
    let b_xyz = icc_xyz_tag([0.14308, 0.06062, 0.71417].map(s15_fixed16));
    let trc = icc_srgb_curv_tag();

    let mut out = Vec::with_capacity(548);
    // 128-byte big-endian ICC v2.1 header
    out.extend_from_slice(&0u32.to_be_bytes()); // profile size, patched below
    out.extend_from_slice(&[0u8; 4]); // preferred CMM type
    out.extend_from_slice(&0x0210_0000u32.to_be_bytes()); // ICC v2.1.0
    out.extend_from_slice(b"mntr"); // display device class
    out.extend_from_slice(b"RGB "); // colour space
    out.extend_from_slice(b"XYZ "); // PCS
    for v in [2026u16, 1, 1, 0, 0, 0] {
        out.extend_from_slice(&v.to_be_bytes());
    }
    out.extend_from_slice(b"acsp"); // magic
    out.extend_from_slice(&[0u8; 4]); // primary platform
    out.extend_from_slice(&0u32.to_be_bytes()); // flags
    out.extend_from_slice(&[0u8; 4]); // device manufacturer
    out.extend_from_slice(&[0u8; 4]); // device model
    out.extend_from_slice(&[0u8; 8]); // device attributes
    out.extend_from_slice(&0u32.to_be_bytes()); // perceptual intent
    for v in [0x0000_F6D6i32, 0x0001_0000, 0x0000_D32D] {
        out.extend_from_slice(&v.to_be_bytes()); // PCS D50 illuminant
    }
    out.extend_from_slice(&[0u8; 4]); // creator
    out.extend_from_slice(&[0u8; 16]); // profile ID
    out.extend_from_slice(&[0u8; 28]); // reserved
    debug_assert_eq!(out.len(), 128);

    const TAG_COUNT: usize = 9;
    let data_start = 128 + 4 + TAG_COUNT * 12;
    let mut data = Vec::with_capacity(548 - data_start);
    let mut entries: [([u8; 4], u32, u32); TAG_COUNT] = [([0; 4], 0, 0); TAG_COUNT];
    let mut push_data = |payload: &[u8]| -> (u32, u32) {
        let off = (data_start + data.len()) as u32;
        data.extend_from_slice(payload);
        while data.len() % 4 != 0 {
            data.push(0);
        }
        (off, payload.len() as u32)
    };

    for (idx, (sig, payload)) in [
        (*b"desc", desc.as_slice()),
        (*b"cprt", cprt.as_slice()),
        (*b"wtpt", wtpt.as_slice()),
        (*b"rXYZ", r_xyz.as_slice()),
        (*b"gXYZ", g_xyz.as_slice()),
        (*b"bXYZ", b_xyz.as_slice()),
    ]
    .into_iter()
    .enumerate()
    {
        let (off, sz) = push_data(payload);
        entries[idx] = (sig, off, sz);
    }
    let (trc_off, trc_sz) = push_data(&trc);
    entries[6] = (*b"rTRC", trc_off, trc_sz);
    entries[7] = (*b"gTRC", trc_off, trc_sz);
    entries[8] = (*b"bTRC", trc_off, trc_sz);

    out.extend_from_slice(&(TAG_COUNT as u32).to_be_bytes());
    for (sig, off, sz) in entries {
        out.extend_from_slice(&sig);
        out.extend_from_slice(&off.to_be_bytes());
        out.extend_from_slice(&sz.to_be_bytes());
    }
    out.extend_from_slice(&data);

    let total = out.len() as u32;
    out[0..4].copy_from_slice(&total.to_be_bytes());
    out
}

/// Clean-room sRGB IEC61966-2.1 ICC v2.1 profile (cached).
pub fn srgb_icc_profile() -> Vec<u8> {
    static PROFILE: OnceLock<Vec<u8>> = OnceLock::new();
    PROFILE.get_or_init(build_srgb_icc_profile).clone()
}

/// An uncompressed baseline TIFF, 16 bits per sample, one strip, little
/// endian; with a film, its name as ImageDescription and the XMP packet
/// (tag 700), as `dx.tiff_kwargs` gives tifffile. Positive RGB pictures also
/// carry the sRGB ICC profile (tag 34675); 1-channel grey pictures do not.
pub fn tiff16_bytes(pic: &Picture16, film: Option<&Film>) -> Vec<u8> {
    let icc = matches!(pic, Picture16::Rgb(_)).then(srgb_icc_profile);
    tiff16_bytes_with_icc(pic, film, icc.as_deref())
}

/// [`tiff16_bytes`] without an ICC profile (for linear raw negatives).
pub fn tiff16_bytes_raw(pic: &Picture16, film: Option<&Film>) -> Vec<u8> {
    tiff16_bytes_with_icc(pic, film, None)
}

fn tiff16_bytes_with_icc(pic: &Picture16, film: Option<&Film>, icc: Option<&[u8]>) -> Vec<u8> {
    let mut out = tiff16_header(pic, film, icc);
    out.reserve(tiff16_pixel_len(pic));
    write_tiff16_pixels(&mut out, pic).expect("writing to a Vec does not fail");
    out
}

/// The pixels' byte count in [`tiff16_bytes`].
fn tiff16_pixel_len(pic: &Picture16) -> usize {
    2 * match pic {
        Picture16::Rgb(a) => a.len(),
        Picture16::Grey(a) => a.len(),
    }
}

/// [`tiff16_bytes`] up to its pixels (the header, the IFD and its values).
fn tiff16_header(pic: &Picture16, film: Option<&Film>, icc: Option<&[u8]>) -> Vec<u8> {
    let (h, w, spp, photometric) = match pic {
        Picture16::Rgb(a) => (a.len_of(Axis(0)), a.len_of(Axis(1)), 3u16, 2u16),
        Picture16::Grey(a) => (a.nrows(), a.ncols(), 1, 1),
    };
    let pixels = tiff16_pixel_len(pic);

    let mut tags: Vec<Tag> = Vec::new();
    let short = |v: u16| v.to_le_bytes().to_vec();
    let long = |v: u32| v.to_le_bytes().to_vec();
    tags.push((256, 4, 1, long(w as u32)));
    tags.push((257, 4, 1, long(h as u32)));
    tags.push((258, 3, spp as u32, (0..spp).flat_map(|_| 16u16.to_le_bytes()).collect()));
    tags.push((259, 3, 1, short(1)));
    tags.push((262, 3, 1, short(photometric)));
    if let Some(name) = film.and_then(|f| f.name.as_ref()) {
        let mut b = name.as_bytes().to_vec();
        b.push(0);
        tags.push((270, 2, b.len() as u32, b));
    }
    tags.push((273, 4, 1, long(0))); // StripOffsets, patched below
    tags.push((277, 3, 1, short(spp)));
    tags.push((278, 4, 1, long(h as u32)));
    tags.push((279, 4, 1, long(pixels as u32)));
    tags.push((284, 3, 1, short(1)));
    if let Some(f) = film {
        let x = film::xmp(f);
        tags.push((700, 1, x.len() as u32, x));
    }
    if let Some(icc) = icc.filter(|p| !p.is_empty()) {
        tags.push((34675, 7, icc.len() as u32, icc.to_vec()));
    }

    let ifd_at = 8usize;
    let (mut entries, extra) = ifd_entries(&tags, ifd_at + ifd_len(tags.len()));
    let strip_at = (ifd_at + ifd_len(tags.len()) + extra.len()) as u32;
    if let Some(k) = tags.iter().position(|t| t.0 == 273) {
        entries[k][8..12].copy_from_slice(&strip_at.to_le_bytes());
    }
    let mut out = Vec::with_capacity(strip_at as usize);
    out.extend_from_slice(b"II*\0");
    out.extend_from_slice(&(ifd_at as u32).to_le_bytes());
    push_ifd(&mut out, &entries);
    out.extend_from_slice(&extra);
    out
}

/// The pixels of [`tiff16_bytes`] onto `out`, a row at a time (ndarray's logical, row-major order whatever
/// the layout).
fn write_tiff16_pixels(out: &mut impl Write, pic: &Picture16) -> std::io::Result<()> {
    let mut row = vec![];
    let mut put = |out: &mut dyn Write, vals: &mut dyn Iterator<Item = u16>| {
        row.clear();
        vals.for_each(|v| row.extend_from_slice(&v.to_le_bytes()));
        out.write_all(&row)
    };
    match pic {
        Picture16::Rgb(a) => a.outer_iter().try_for_each(|r| put(out, &mut r.iter().copied())),
        Picture16::Grey(a) => a.outer_iter().try_for_each(|r| put(out, &mut r.iter().copied())),
    }
}

/// [`tiff16_bytes`] into `path`, streamed: no copy of the picture is made.
pub fn write_tiff16(path: &Path, pic: &Picture16, film: Option<&Film>) -> Result<(), String> {
    let icc = matches!(pic, Picture16::Rgb(_)).then(srgb_icc_profile);
    write_tiff16_with_icc(path, pic, film, icc.as_deref())
}

/// [`tiff16_bytes_raw`] into `path`, streamed without an ICC profile.
pub fn write_tiff16_raw(path: &Path, pic: &Picture16, film: Option<&Film>) -> Result<(), String> {
    write_tiff16_with_icc(path, pic, film, None)
}

fn write_tiff16_with_icc(path: &Path, pic: &Picture16, film: Option<&Film>, icc: Option<&[u8]>) -> Result<(), String> {
    let f = std::fs::File::create(path).map_err(io_err(path))?;
    let mut w = std::io::BufWriter::with_capacity(1 << 20, f);
    w.write_all(&tiff16_header(pic, film, icc)).map_err(io_err(path))?;
    write_tiff16_pixels(&mut w, pic).map_err(io_err(path))?;
    w.flush().map_err(io_err(path))
}

/// Convert a flat-fielded Pakon raw negative (16-bit linear, dark = `RAW_BLACK`, open gate = `64300`) into a
/// clean 16-bit sRGB-encoded negative TIFF tailored for Negative Lab Pro and other external inverters:
///
/// 1. Subtracts `RAW_BLACK` (300) so dense highlights do not carry an additive flare pedestal.
/// 2. When `negmat` is provided (colour negative), transforms exact floating-point density through the
///    scanner's 3×10 EEPROM `NegMatrix` (correcting the Pakon's narrowband LED crosstalk and per-channel
///    density slopes) and converts calibrated printing density back to linear transmittance.
/// 3. Normalizes consistently across the roll to `base` (when valid, mapping clear film base to `0.95`
///    linear with 5% headroom so slightly clearer edges never clip, and neutralizing the base so ICC
///    working-space conversions introduce zero cross-channel tint); otherwise normalizes to open gate.
/// 4. Encodes with the exact sRGB transfer function so both ICC-aware apps and apps assuming gamma ~2.2
///    recover exact linear transmittance without double-gamma contrast distortion.
pub fn nlp_negative(raw: ArrayView3<u16>, negmat: Option<&Matrix>, base: Option<[f64; 3]>) -> Array3<u16> {
    const OPEN_GATE: f32 = 64300.0;
    const OPEN_SPAN: f32 = 64000.0;
    const BASE_HEADROOM: f32 = 0.95;

    let base_ok = base.filter(|b| b.iter().all(|&v| v > 4000.0 && v < 64000.0));
    let mut out = Array3::<u16>::zeros(raw.dim());

    if let Some(m) = negmat {
        let (ref_raw, scale) = match base_ok {
            Some(b) => ([b[0] as f32, b[1] as f32, b[2] as f32], BASE_HEADROOM),
            None => ([OPEN_GATE; 3], 1.0f32),
        };
        let d_ref = ref_raw.map(colour::density_exact);
        let rpd_ref: [f32; 3] = std::array::from_fn(|c| colour::poly(&m[c], d_ref[0], d_ref[1], d_ref[2]));
        Zip::from(out.lanes_mut(Axis(2))).and(raw.lanes(Axis(2))).par_for_each(|mut o, p| {
            let d = [
                colour::density_exact(p[0] as f32),
                colour::density_exact(p[1] as f32),
                colour::density_exact(p[2] as f32),
            ];
            for c in 0..3 {
                let d_cal = (colour::poly(&m[c], d[0], d[1], d[2]) - rpd_ref[c]) / 1000.0;
                let t = (scale * 10.0f32.powf(-d_cal)).clamp(0.0, 1.0);
                o[c] = linear_to_srgb(t);
            }
        });
    } else {
        let (denom, scale) = match base_ok {
            Some(b) => ([b[0] as f32 - crate::RAW_BLACK, b[1] as f32 - crate::RAW_BLACK, b[2] as f32 - crate::RAW_BLACK], BASE_HEADROOM),
            None => ([OPEN_SPAN; 3], 1.0f32),
        };
        Zip::from(out.lanes_mut(Axis(2))).and(raw.lanes(Axis(2))).par_for_each(|mut o, p| {
            for c in 0..3 {
                let t = (scale * (p[c] as f32 - crate::RAW_BLACK) / denom[c]).clamp(0.0, 1.0);
                o[c] = linear_to_srgb(t);
            }
        });
    }
    out
}

/// Write an NLP-ready 16-bit sRGB-encoded negative TIFF with an embedded sRGB ICC profile and DX metadata.
pub fn write_nlp_tiff16(path: &Path, raw: ArrayView3<u16>, negmat: Option<&Matrix>, base: Option<[f64; 3]>, film: Option<&Film>) -> Result<(), String> {
    let prepared = nlp_negative(raw, negmat, base);
    write_tiff16(path, &Picture16::Rgb(prepared.view()), film)
}

/// A 16-bit RGB TIFF that [`write_tiff16`] wrote (little-endian, uncompressed, one strip), read back.
pub fn read_tiff16_rgb(path: &Path) -> Result<Array3<u16>, String> {
    let b = std::fs::read(path).map_err(io_err(path))?;
    let bad = || format!("{}: not a 16-bit RGB TIFF written by this app", path.display());
    let u16_at = |i: usize| i.checked_add(2).and_then(|end| b.get(i..end)).map(|s| u16::from_le_bytes([s[0], s[1]]));
    let u32_at = |i: usize| i.checked_add(4).and_then(|end| b.get(i..end)).map(|s| u32::from_le_bytes([s[0], s[1], s[2], s[3]]));
    if b.get(..4) != Some(b"II*\0") {
        return Err(bad());
    }
    let ifd = u32_at(4).ok_or_else(bad)? as usize;
    let n = u16_at(ifd).ok_or_else(bad)? as usize;
    let (mut w, mut h, mut spp, mut strip, mut compression, mut planar) = (0usize, 0usize, 0usize, 0usize, 1u16, 1u16);
    let mut bps_ok = false;
    for k in 0..n {
        let e = k.checked_mul(12).and_then(|o| ifd.checked_add(2)?.checked_add(o)).ok_or_else(bad)?;
        let (tag, kind) = (u16_at(e).ok_or_else(bad)?, u16_at(e + 2).ok_or_else(bad)?);
        let count = u32_at(e + 4).ok_or_else(bad)? as usize;
        // a SHORT value sits in the entry's first two bytes, a LONG in all four
        let value = if kind == 3 { u16_at(e + 8).map(u32::from) } else { u32_at(e + 8) }.ok_or_else(bad)? as usize;
        match tag {
            256 => w = value,
            257 => h = value,
            258 => {
                bps_ok = kind == 3
                    && match count {
                        1 => u16_at(e + 8) == Some(16),
                        3 => u32_at(e + 8)
                            .map(|o| o as usize)
                            .is_some_and(|off| [0, 2, 4].into_iter().all(|d| off.checked_add(d).and_then(u16_at) == Some(16))),
                        _ => false,
                    };
            }
            259 => compression = value as u16,
            273 => {
                if count != 1 {
                    return Err(bad());
                }
                strip = value;
            }
            277 => spp = value,
            284 => planar = value as u16,
            _ => {}
        }
    }
    let byte_len = w.checked_mul(h).and_then(|px| px.checked_mul(6)).ok_or_else(bad)?;
    let end = strip.checked_add(byte_len).ok_or_else(bad)?;
    if spp != 3 || compression != 1 || planar != 1 || !bps_ok || w == 0 || h == 0 || b.len() < end {
        return Err(bad());
    }
    let px = &b[strip..end];
    Ok(Array3::from_shape_fn((h, w, 3), |(y, x, c)| {
        let i = 2 * ((y * w + x) * 3 + c);
        u16::from_le_bytes([px[i], px[i + 1]])
    }))
}

/// A Pakon planar raw, as the Pakon software saves a frame with no colour correction: a 16-byte header (u32
/// LE: header size 16, width, height, 48 bits per pixel), then the R, G and B planes of u16 LE, each `height`
/// rows of `width`. Its samples are the flat-fielded 14-bit counts with the dark level taken out (the open
/// gate at 16000): `a`'s counts (a raw negative, the open gate at 64300) as `(v - RAW_BLACK) / 4`.
pub fn write_planar_raw(path: &Path, a: ArrayView3<u16>) -> Result<(), String> {
    let (h, w, c) = a.dim();
    if c != 3 {
        return Err(format!("{}: a planar raw needs RGB, not {c} channels", path.display()));
    }
    let f = std::fs::File::create(path).map_err(io_err(path))?;
    let mut out = std::io::BufWriter::with_capacity(1 << 20, f);
    let mut head = vec![];
    for v in [16u32, w as u32, h as u32, 48] {
        head.extend_from_slice(&v.to_le_bytes());
    }
    out.write_all(&head).map_err(io_err(path))?;
    let mut row = Vec::with_capacity(w * 2);
    for k in 0..3 {
        for y in 0..h {
            row.clear();
            for x in 0..w {
                let v = ((a[(y, x, k)] as f32 - crate::RAW_BLACK) / 4.0).round().clamp(0.0, 16383.0) as u16;
                row.extend_from_slice(&v.to_le_bytes());
            }
            out.write_all(&row).map_err(io_err(path))?;
        }
    }
    out.flush().map_err(io_err(path))
}

/// libjpeg's RGB -> YCbCr (`jccolor.c`, 16-bit fixed point): Y rounds half
/// up, Cb / Cr round with `ONE_HALF - 1`.
fn ycbcr(r: u8, g: u8, b: u8) -> [i32; 3] {
    let (r, g, b) = (r as i32, g as i32, b as i32);
    [
        (19595 * r + 38470 * g + 7471 * b + 0x8000) >> 16,
        (-11059 * r - 21709 * g + 32768 * b + (128 << 16) + 0x7FFF) >> 16,
        (32768 * r - 27439 * g - 5329 * b + (128 << 16) + 0x7FFF) >> 16,
    ]
}

#[derive(Default)]
struct RowPairCache {
    y1_row: Option<usize>,
    y1: Vec<u8>,
    cb: Vec<u8>,
    cr: Vec<u8>,
}

/// An RGB picture for the encoder, with the chroma averaged over each 2x2
/// block as libjpeg does (`h2v2_downsample`: a box filter, bias 1, 2, 1, 2
/// along the row, edges replicated). jpeg-encoder downsamples by keeping
/// the top-left sample of each block, which aliases film grain into colour
/// noise; with the block's average at every pixel, the sample it keeps is
/// libjpeg's.
struct Rgb420<'a> {
    img: ArrayView3<'a, u8>,
    cache: RefCell<RowPairCache>,
}

impl<'a> Rgb420<'a> {
    fn new(img: ArrayView3<'a, u8>) -> Self {
        Self { img, cache: RefCell::new(RowPairCache::default()) }
    }
}

impl ImageBuffer for Rgb420<'_> {
    fn get_jpeg_color_type(&self) -> JpegColorType {
        JpegColorType::Ycbcr
    }
    fn width(&self) -> u16 {
        self.img.dim().1 as u16
    }
    fn height(&self) -> u16 {
        self.img.dim().0 as u16
    }
    fn fill_buffers(&self, y: u16, buffers: &mut [Vec<u8>; 4]) {
        let (h, w, _) = self.img.dim();
        if h == 0 || w == 0 {
            return;
        }
        let img = &self.img;
        let y = (y as usize).min(h - 1);
        let mut cache = self.cache.borrow_mut();
        if y % 2 == 1 && cache.y1_row == Some(y) {
            buffers[0].extend_from_slice(&cache.y1);
            buffers[1].extend_from_slice(&cache.cb);
            buffers[2].extend_from_slice(&cache.cr);
            return;
        }
        let px = |yy: usize, xx: usize| ycbcr(img[(yy, xx, 0)], img[(yy, xx, 1)], img[(yy, xx, 2)]);
        let (y0, y1) = (y & !1, ((y & !1) + 1).min(h - 1));
        if y % 2 == 0 {
            let has_y1 = y1 != y0;
            cache.y1.clear();
            cache.cb.clear();
            cache.cr.clear();
            for x in (0..w).step_by(2) {
                let x1 = (x + 1).min(w - 1);
                let has_x1 = x1 != x;
                let bias = if (x / 2) % 2 == 0 { 1 } else { 2 };
                let a00 = px(y0, x);
                let a01 = if has_x1 { px(y0, x1) } else { a00 };
                let a10 = if has_y1 { px(y1, x) } else { a00 };
                let a11 = if has_y1 { if has_x1 { px(y1, x1) } else { a10 } } else { a01 };
                let cb = ((a00[1] + a01[1] + a10[1] + a11[1] + bias) >> 2) as u8;
                let cr = ((a00[2] + a01[2] + a10[2] + a11[2] + bias) >> 2) as u8;
                buffers[0].push(a00[0] as u8);
                buffers[1].push(cb);
                buffers[2].push(cr);
                if has_x1 {
                    buffers[0].push(a01[0] as u8);
                    buffers[1].push(cb);
                    buffers[2].push(cr);
                }
                if has_y1 {
                    cache.y1.push(a10[0] as u8);
                    cache.cb.push(cb);
                    cache.cr.push(cr);
                    if has_x1 {
                        cache.y1.push(a11[0] as u8);
                        cache.cb.push(cb);
                        cache.cr.push(cr);
                    }
                }
            }
            cache.y1_row = has_y1.then_some(y1);
        } else {
            // Fallback for out-of-order odd-row requests without a cached even row.
            for x in (0..w).step_by(2) {
                let x1 = (x + 1).min(w - 1);
                let has_x1 = x1 != x;
                let bias = if (x / 2) % 2 == 0 { 1 } else { 2 };
                let a00 = px(y0, x);
                let a01 = if has_x1 { px(y0, x1) } else { a00 };
                let a10 = px(y, x);
                let a11 = if has_x1 { px(y, x1) } else { a10 };
                let cb = ((a00[1] + a01[1] + a10[1] + a11[1] + bias) >> 2) as u8;
                let cr = ((a00[2] + a01[2] + a10[2] + a11[2] + bias) >> 2) as u8;
                buffers[0].push(a10[0] as u8);
                buffers[1].push(cb);
                buffers[2].push(cr);
                if has_x1 {
                    buffers[0].push(a11[0] as u8);
                    buffers[1].push(cb);
                    buffers[2].push(cr);
                }
            }
        }
    }
}

/// An 8-bit (H, W, 3) or (H, W, 1) picture as JPEG at `quality` (4:2:0
/// like Pillow, the chroma averaged as libjpeg does), with the film's EXIF
/// and XMP.
pub fn jpeg_bytes(img: ArrayView3<u8>, quality: u8, film: Option<&Film>) -> Result<Vec<u8>, String> {
    let (h, w, c) = img.dim();
    if w == 0 || h == 0 {
        return Err(format!("cannot encode empty {w}x{h} image as JPEG"));
    }
    if c != 1 && c != 3 {
        return Err(format!("JPEG requires 1 or 3 channels, got {c}"));
    }
    if w > 65535 || h > 65535 {
        return Err(format!("{w}x{h} is too large for JPEG"));
    }
    let mut out = Vec::new();
    let mut enc = Encoder::new(&mut out, quality);
    enc.set_sampling_factor(SamplingFactor::F_2_2);
    if let Some(f) = film {
        enc.add_app_segment(1, &film::exif(f)).map_err(|e| format!("{e:?}"))?;
        let mut x = b"http://ns.adobe.com/xap/1.0/\0".to_vec();
        x.extend_from_slice(&film::xmp(f));
        enc.add_app_segment(1, &x).map_err(|e| format!("{e:?}"))?;
    }
    if c == 1 {
        let data: Vec<u8> = img.iter().copied().collect();
        enc.encode(&data, w as u16, h as u16, ColorType::Luma).map_err(|e| format!("{e:?}"))?;
    } else {
        enc.add_icc_profile(&srgb_icc_profile()).map_err(|e| format!("{e:?}"))?;
        enc.encode_image(Rgb420::new(img)).map_err(|e| format!("{e:?}"))?;
    }
    Ok(out)
}

pub fn write_jpeg(path: &Path, img: ArrayView3<u8>, quality: u8, film: Option<&Film>) -> Result<(), String> {
    std::fs::write(path, jpeg_bytes(img, quality, film)?).map_err(io_err(path))
}

/// 16-bit positive -> 8-bit (`pos >> 8`), (H, W, 3) or (H, W, 1).
pub fn to_u8(pic: &Picture16) -> Array3<u8> {
    match pic {
        Picture16::Rgb(a) => a.mapv(|v| (v >> 8) as u8),
        Picture16::Grey(a) => a.mapv(|v| (v >> 8) as u8).insert_axis(Axis(2)),
    }
}

/// sRGB-encoded 16-bit sample -> linear light, 0..1.
fn srgb_to_linear(v: u16) -> f32 {
    let s = v as f32 / 65535.0;
    if s <= 0.04045 {
        s / 12.92
    } else {
        ((s + 0.055) / 1.055).powf(2.4)
    }
}

/// Linear light 0..1 -> sRGB-encoded 16-bit sample.
fn linear_to_srgb(l: f32) -> u16 {
    let l = l.clamp(0.0, 1.0);
    let s = if l <= 0.0031308 { 12.92 * l } else { 1.055 * l.powf(1.0 / 2.4) - 0.055 };
    (s * 65535.0).round().clamp(0.0, 65535.0) as u16
}

/// An automatic black point for one channel of an sRGB-encoded 16-bit picture: its 0.1st percentile, in
/// linear light and at most 0.12, becomes black and the rest is stretched to keep white. For other
/// scanners' files and camera photos of film, whose shadows the render leaves grey.
pub fn auto_black_point(ch: ArrayViewMut2<u16>) {
    auto_black_point_within(ch, 0.0)
}

/// [`auto_black_point`], its shadows measured only inside the channel with `inset` (0..0.45) of its height
/// and width taken off each side (the sprocket holes and rebate a camera scan may hold); applied to all of it.
pub fn auto_black_point_within(mut ch: ArrayViewMut2<u16>, inset: f32) {
    let mut hist = vec![0u64; 65536];
    let (h, w) = ch.dim();
    let (dy, dx) = (inset_px(h, inset), inset_px(w, inset));
    let inner = ch.slice(ndarray::s![dy..h - dy, dx..w - dx]);
    for &v in inner.iter() {
        hist[v as usize] += 1;
    }
    let want = (inner.len() as f64 * 0.001) as u64;
    let (mut acc, mut at) = (0u64, 0u16);
    for (i, &c) in hist.iter().enumerate() {
        acc += c;
        if acc > want {
            at = i as u16;
            break;
        }
    }
    let b = srgb_to_linear(at).min(0.12);
    if b <= 0.0 {
        return;
    }
    let lut: Vec<u16> = (0..=65535u16).map(|v| linear_to_srgb((srgb_to_linear(v) - b) / (1.0 - b))).collect();
    ch.mapv_inplace(|v| lut[v as usize]);
}

/// Pixels taken off each end of a side of `n` by an inset of `inset` (0..0.45 of it; at least one pixel left).
pub fn inset_px(n: usize, inset: f32) -> usize {
    ((n as f32 * inset.clamp(0.0, 0.45)).round() as usize).min(n.saturating_sub(1) / 2)
}

/// The export thumbnail: every `step`-th pixel, `step` keeping both sides
/// near 600 (`rendered[::step, ::step]`).
pub fn thumbnail(img: ArrayView3<u8>) -> Array3<u8> {
    let (h, w, _) = img.dim();
    let step = (h / 600).max(w / 600).max(1);
    img.slice(s![..;step, ..;step, ..]).to_owned()
}

/// The preview strip: the ribbon's long axis horizontal (`np.rot90(k=1)`).
pub fn preview_strip(img: ArrayView3<u8>) -> Array3<u8> {
    let mut v = img;
    v.swap_axes(0, 1);
    v.invert_axis(Axis(0));
    v.as_standard_layout().into_owned()
}

/// A tiny 5x7 font for the contact-sheet labels when no TrueType font is
/// found ("Frame 0".."9").
fn bitmap_glyph(ch: char) -> Option<[u8; 7]> {
    Some(match ch {
        'F' => [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10],
        'r' => [0x00, 0x00, 0x16, 0x19, 0x10, 0x10, 0x10],
        'a' => [0x00, 0x00, 0x0E, 0x01, 0x0F, 0x11, 0x0F],
        'm' => [0x00, 0x00, 0x1A, 0x15, 0x15, 0x15, 0x15],
        'e' => [0x00, 0x00, 0x0E, 0x11, 0x1F, 0x10, 0x0E],
        '0' => [0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E],
        '1' => [0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E],
        '2' => [0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F],
        '3' => [0x1F, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0E],
        '4' => [0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02],
        '5' => [0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E],
        '6' => [0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E],
        '7' => [0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
        '8' => [0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E],
        '9' => [0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C],
        ' ' => [0; 7],
        _ => return None,
    })
}

const FONTS: &[&str] = &["/System/Library/Fonts/Supplemental/Arial.ttf", "C:\\Windows\\Fonts\\arial.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"];

/// Draw `text` at (x, y) top-left onto an RGB canvas, 16 px.
fn draw_text(canvas: &mut image::RgbImage, x: i32, y: i32, text: &str, fg: [u8; 3], font: Option<&ab_glyph::FontVec>) {
    use ab_glyph::{Font, ScaleFont};
    let (cw, ch) = (canvas.width() as i32, canvas.height() as i32);
    let mut blend = |px: i32, py: i32, a: f32| {
        if px >= 0 && py >= 0 && px < cw && py < ch && a > 0.0 {
            let p = canvas.get_pixel_mut(px as u32, py as u32);
            for c in 0..3 {
                p[c] = (p[c] as f32 * (1.0 - a) + fg[c] as f32 * a).round() as u8;
            }
        }
    };
    match font {
        Some(f) => {
            let sf = f.as_scaled(ab_glyph::PxScale::from(16.0));
            let mut pen = x as f32;
            let base = y as f32 + sf.ascent();
            for c in text.chars() {
                let mut g = sf.scaled_glyph(c);
                g.position = ab_glyph::point(pen, base);
                pen += sf.h_advance(g.id);
                if let Some(o) = f.outline_glyph(g) {
                    let b = o.px_bounds();
                    o.draw(|gx, gy, a| blend(b.min.x as i32 + gx as i32, b.min.y as i32 + gy as i32, a));
                }
            }
        }
        None => {
            let mut pen = x;
            for c in text.chars() {
                if let Some(rows) = bitmap_glyph(c) {
                    for (ry, bits) in rows.iter().enumerate() {
                        for rx in 0..5 {
                            if bits >> (4 - rx) & 1 == 1 {
                                for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                                    blend(pen + 2 * rx + dx, y + 2 * ry as i32 + dy, 1.0);
                                }
                            }
                        }
                    }
                }
                pen += 12;
            }
        }
    }
}

/// The size of a `w`×`h` picture fitted inside a `bw`×`bh` box, its shape
/// kept.
fn fit_in(w: u32, h: u32, bw: u32, bh: u32) -> (u32, u32) {
    let s = (bw as f64 / w.max(1) as f64).min(bh as f64 / h.max(1) as f64);
    (((w as f64 * s).round() as u32).clamp(1, bw), ((h as f64 * s).round() as u32).clamp(1, bh))
}

/// The contact sheet's cell: the long side `long`, the shape the roll's
/// frames have most (the median aspect), so a turned frame, a half frame
/// or a panorama among them keeps its own shape inside it.
fn cell_size(sizes: &[(u32, u32)], long: u32) -> (u32, u32) {
    let long = long.max(1);
    let mut aspects: Vec<f64> = sizes.iter().map(|&(w, h)| w as f64 / h.max(1) as f64).collect();
    aspects.sort_by(f64::total_cmp);
    let a = aspects.get(aspects.len() / 2).copied().unwrap_or(1.5);
    if a >= 1.0 {
        (long, ((long as f64 / a).round() as u32).max(1))
    } else {
        (((long as f64 * a).round() as u32).max(1), long)
    }
}

/// Tile the rendered frame JPEGs (index, path, degrees clockwise to turn
/// it) into one labelled sheet (`make_contact_sheet`): 6 columns of cells
/// 480 px on their long side, each frame turned, Lanczos-resized to fit its
/// cell with its own shape and centred, "Frame NN" under each.
pub fn contact_sheet(frames: &[(usize, &Path, i32)]) -> Result<Option<image::RgbImage>, String> {
    let (cols, long, pad, label_h) = (6u32, 480u32, 10u32, 26u32);
    let (bg, fg) = ([22u8, 22, 22], [226u8, 226, 226]);
    let items: Vec<&(usize, &Path, i32)> = frames.iter().filter(|(_, p, _)| p.is_file()).collect();
    if items.is_empty() {
        return Ok(None);
    }
    let quarter = |turn: i32| turn.rem_euclid(180) == 90;
    // each frame's size once turned
    let sizes: Vec<(u32, u32)> = items
        .iter()
        .map(|(_, p, turn)| {
            let (w, h) = image::image_dimensions(p).map_err(|e| format!("{}: {e}", p.display()))?;
            Ok(if quarter(*turn) { (h, w) } else { (w, h) })
        })
        .collect::<Result<_, String>>()?;
    let (cell_w, cell_h) = cell_size(&sizes, long);
    let cols = cols.min(items.len() as u32);
    let rows = (items.len() as u32).div_ceil(cols);
    let (sw, sh) = (cols * cell_w + (cols + 1) * pad, rows * (cell_h + label_h) + (rows + 1) * pad);
    let mut sheet = image::RgbImage::from_pixel(sw, sh, image::Rgb(bg));
    let font = FONTS.iter().find_map(|p| ab_glyph::FontVec::try_from_vec(std::fs::read(p).ok()?).ok());
    // decoding and shrinking the full-size frames is the work: all at once
    use rayon::prelude::*;
    let thumbs: Vec<image::RgbImage> = items
        .par_iter()
        .map(|(_, path, turn)| {
            let im = image::open(path).map(|i| i.to_rgb8()).map_err(|e| format!("{}: {e}", path.display()))?;
            // shrink first, turn the small one
            let (tw, th) = if quarter(*turn) { (im.height(), im.width()) } else { (im.width(), im.height()) };
            let (w, h) = fit_in(tw, th, cell_w, cell_h);
            let (rw, rh) = if quarter(*turn) { (h, w) } else { (w, h) };
            let small = image::imageops::resize(&im, rw, rh, image::imageops::FilterType::Lanczos3);
            Ok(match turn.rem_euclid(360) {
                90 => image::imageops::rotate90(&small),
                180 => image::imageops::rotate180(&small),
                270 => image::imageops::rotate270(&small),
                _ => small,
            })
        })
        .collect::<Result<_, String>>()?;
    for (k, ((index, _, _), thumb)) in items.iter().zip(&thumbs).enumerate() {
        let (r, c) = (k as u32 / cols, k as u32 % cols);
        let x = pad + c * (cell_w + pad);
        let y = pad + r * (cell_h + label_h + pad);
        let (dx, dy) = ((cell_w - thumb.width()) / 2, (cell_h - thumb.height()) / 2);
        image::imageops::replace(&mut sheet, thumb, (x + dx) as i64, (y + dy) as i64);
        draw_text(&mut sheet, x as i32 + 2, (y + cell_h + 4) as i32, &format!("Frame {index:02}"), fg, font.as_ref());
    }
    Ok(Some(sheet))
}

/// `contact_sheet` saved as a quality-90 JPEG; false when there are no frames.
pub fn write_contact_sheet(path: &Path, frames: &[(usize, &Path, i32)]) -> Result<bool, String> {
    let Some(sheet) = contact_sheet(frames)? else { return Ok(false) };
    let (w, h) = sheet.dimensions();
    let a = Array3::from_shape_vec((h as usize, w as usize, 3), sheet.into_raw()).map_err(|e| e.to_string())?;
    write_jpeg(path, a.view(), 90, None)?;
    Ok(true)
}

#[cfg(test)]
mod tests {
    #[test]
    fn raw_negative_to_planar_raw() {
        use ndarray::Array3;
        let dir = std::env::temp_dir().join(format!("planar-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        // a raw negative: the open gate (64300), the dark level (300), and below it
        let a = Array3::from_shape_fn((3, 5, 3), |(y, x, c)| [64300u16, 300, 100, 4300 + 4 * x as u16][(y + c) % 4]);
        let tif = dir.join("neg.tif");
        super::write_tiff16(&tif, &super::Picture16::Rgb(a.view()), None).unwrap();
        let back = super::read_tiff16_rgb(&tif).unwrap();
        assert_eq!(back, a, "the TIFF reads back as written");

        let raw = dir.join("neg.raw");
        super::write_planar_raw(&raw, back.view()).unwrap();
        let b = std::fs::read(&raw).unwrap();
        let word = |k: usize| u32::from_le_bytes(b[4 * k..4 * k + 4].try_into().unwrap());
        assert_eq!([word(0), word(1), word(2), word(3)], [16, 5, 3, 48]);
        assert_eq!(b.len(), 16 + 5 * 3 * 6);
        // plane c, row y, column x
        let at = |c: usize, y: usize, x: usize| u16::from_le_bytes(b[16 + 2 * ((c * 3 + y) * 5 + x)..][..2].try_into().unwrap());
        for (y, x, c) in [(0, 0, 0), (1, 2, 0), (2, 4, 1), (0, 3, 2), (2, 1, 2)] {
            let want = ((a[(y, x, c)] as f32 - 300.0) / 4.0).round().clamp(0.0, 16383.0) as u16;
            assert_eq!(at(c, y, x), want, "({y}, {x}, {c})");
        }
        assert_eq!(at(0, 0, 0), 16000, "the open gate at the Pakon's 16000");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn auto_black_point_lifts_grey_shadows_to_black() {
        use ndarray::Array2;
        // a ramp from 8000 (grey shadows) to white
        let mut a = Array2::from_shape_fn((100, 100), |(y, x)| (8000 + (y * 100 + x) * 5753 / 1000) as u16);
        super::auto_black_point(a.view_mut());
        let (lo, hi) = (*a.iter().min().unwrap(), *a.iter().max().unwrap());
        assert!(lo < 300, "darkest {lo}");
        assert!(hi > 65000, "lightest {hi}");
    }

    #[test]
    fn auto_black_point_leaves_black_alone() {
        use ndarray::Array2;
        // the first row (1 %) true black
        let mut a = Array2::from_shape_fn((100, 100), |(y, x)| ((y * 100 + x) * 6) as u16 * (y > 0) as u16);
        let before = a.clone();
        super::auto_black_point(a.view_mut());
        assert_eq!(a, before);
    }

    #[test]
    fn auto_black_point_stops_at_its_cap() {
        use ndarray::Array2;
        // everything mid grey: the black point is capped, so the picture darkens but keeps detail
        let mut a = Array2::from_elem((10, 10), 50000u16);
        super::auto_black_point(a.view_mut());
        assert!(a[(0, 0)] > 30000 && a[(0, 0)] < 50000, "{}", a[(0, 0)]);
    }

    use super::*;

    #[test]
    fn sheet_cells_keep_each_frame_shape() {
        // a roll of 3:2 frames with one turned and one panorama
        let sizes = [(3000, 2000), (3000, 2000), (2000, 3000), (5530, 2000), (3000, 2000)];
        let (cw, ch) = cell_size(&sizes, 480);
        assert_eq!((cw, ch), (480, 320));
        assert_eq!(fit_in(2000, 3000, cw, ch), (213, 320), "the turned frame stands up");
        assert_eq!(fit_in(5530, 2000, cw, ch), (480, 174), "the panorama stays wide");
        // a half-frame roll: portrait cells
        assert_eq!(cell_size(&[(1500, 2000), (1500, 2000)], 480), (360, 480));
    }
    use ndarray::Array2;

    #[test]
    fn libjpeg_colour_conversion() {
        assert_eq!(ycbcr(0, 0, 0), [0, 128, 128]);
        assert_eq!(ycbcr(255, 255, 255), [255, 128, 128]);
        assert_eq!(ycbcr(255, 0, 0), [76, 85, 255]);
        assert_eq!(ycbcr(0, 0, 255), [29, 255, 107]);
    }

    #[test]
    fn jpeg_chroma_is_the_block_average() {
        // each 2x2 block: red top-left, blue elsewhere. Kept top-left
        // chroma would decode reddish; the average is mostly blue.
        let img = Array3::from_shape_fn((64, 64, 3), |(y, x, c)| {
            let red = y % 2 == 0 && x % 2 == 0;
            match (red, c) {
                (true, 0) | (false, 2) => 255u8,
                _ => 0,
            }
        });
        let bytes = jpeg_bytes(img.view(), 95, None).unwrap();
        let dec = image::load_from_memory(&bytes).unwrap().to_rgb8();
        let mean = |c: usize| dec.pixels().map(|p| p[c] as f64).sum::<f64>() / (64.0 * 64.0);
        assert!(mean(2) > 150.0 && mean(0) < 120.0, "R {} B {}", mean(0), mean(2));
    }

    #[test]
    fn write_tiff16_is_tiff16_bytes() {
        let a = Array3::<u16>::from_shape_fn((5, 7, 3), |(y, x, c)| (y * 1000 + x * 10 + c) as u16);
        // turned: not in standard layout
        let t = a.view().permuted_axes([1, 0, 2]);
        let f = Film { name: Some("Kodak Gold 400 Gen 9".into()), iso: 400, product: 96, generation: 1 };
        let dir = std::env::temp_dir().join(format!("tiff16_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        for (k, pic) in [Picture16::Rgb(a.view()), Picture16::Rgb(t)].iter().enumerate() {
            let p = dir.join(format!("{k}.tif"));
            write_tiff16(&p, pic, Some(&f)).unwrap();
            assert_eq!(std::fs::read(&p).unwrap(), tiff16_bytes(pic, Some(&f)));
        }
        let g = Array2::<u16>::from_shape_fn((3, 4), |(y, x)| (y * 4 + x) as u16);
        let p = dir.join("g.tif");
        write_tiff16(&p, &Picture16::Grey(g.t()), None).unwrap();
        assert_eq!(std::fs::read(&p).unwrap(), tiff16_bytes(&Picture16::Grey(g.t()), None));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn tiff_layout() {
        let a = Array3::<u16>::from_shape_fn((3, 4, 3), |(y, x, c)| (y * 100 + x * 10 + c) as u16);
        let f = Film { name: Some("Kodak Gold 400 Gen 9".into()), iso: 400, product: 96, generation: 1 };
        let b = tiff16_bytes(&Picture16::Rgb(a.view()), Some(&f));
        assert_eq!(&b[..4], b"II*\0");
        let n = u16::from_le_bytes([b[8], b[9]]) as usize;
        let tag = |t: u16| {
            (0..n).map(|i| 10 + 12 * i).find(|&e| u16::from_le_bytes([b[e], b[e + 1]]) == t).map(|e| u32::from_le_bytes(b[e + 8..e + 12].try_into().unwrap()))
        };
        let off = tag(273).unwrap() as usize;
        assert_eq!(tag(279), Some(72));
        assert_eq!(u16::from_le_bytes([b[off + 2 * 7], b[off + 2 * 7 + 1]]), 21); // (0, 2, 1)
        assert_eq!(b.len(), off + 72);
        assert!(tag(700).is_some() && tag(270).is_some());
        let g = Array2::<u16>::zeros((2, 2));
        let b = tiff16_bytes(&Picture16::Grey(g.view()), None);
        assert_eq!(b.len(), 8 + 2 + 12 * 10 + 4 + 8);
    }

    #[test]
    fn jpeg_roundtrip_and_strip() {
        let a = Array3::<u8>::from_shape_fn((40, 60, 3), |(y, x, c)| (y * 3 + x * 2 + c * 40) as u8);
        let f = Film { name: Some("Kodak Gold 400 Gen 9".into()), iso: 400, product: 96, generation: 1 };
        let j = jpeg_bytes(a.view(), 92, Some(&f)).unwrap();
        let im = image::load_from_memory(&j).unwrap().to_rgb8();
        assert_eq!(im.dimensions(), (60, 40));
        assert!(j.windows(4).any(|w| w == b"Exif"));
        let p = preview_strip(a.view());
        assert_eq!(p.dim(), (60, 40, 3));
        assert_eq!(p[(0, 0, 0)], a[(0, 59, 0)]); // rot90: out[i, j] = a[j, W - 1 - i]
        assert_eq!(thumbnail(a.view()).dim(), (40, 60, 3));
    }

    #[test]
    fn jpeg_guards_and_odd_dims_match_reference() {
        assert!(jpeg_bytes(Array3::<u8>::zeros((0, 4, 3)).view(), 90, None).is_err());
        assert!(jpeg_bytes(Array3::<u8>::zeros((4, 0, 3)).view(), 90, None).is_err());
        assert!(jpeg_bytes(Array3::<u8>::zeros((4, 4, 2)).view(), 90, None).is_err());

        for (h, w) in [(1, 1), (3, 5), (5, 3), (4, 4)] {
            let a = Array3::from_shape_fn((h, w, 3), |(y, x, c)| ((y * 53 + x * 29 + c * 97) % 256) as u8);
            let buf = Rgb420::new(a.view());
            let mut got = [Vec::new(), Vec::new(), Vec::new(), Vec::new()];
            for y in 0..h as u16 {
                buf.fill_buffers(y, &mut got);
            }
            // Reference: original per-pixel 2x2 average
            let mut want = [Vec::new(), Vec::new(), Vec::new()];
            for y in 0..h {
                let (y0, y1) = (y & !1, ((y & !1) + 1).min(h - 1));
                let mut chroma = [0u8; 2];
                for x in 0..w {
                    if x % 2 == 0 {
                        let x1 = (x + 1).min(w - 1);
                        let bias = if (x / 2) % 2 == 0 { 1 } else { 2 };
                        let px = |yy: usize, xx: usize| ycbcr(a[(yy, xx, 0)], a[(yy, xx, 1)], a[(yy, xx, 2)]);
                        let q = [px(y0, x), px(y0, x1), px(y1, x), px(y1, x1)];
                        for c in 0..2 {
                            chroma[c] = ((q[0][c + 1] + q[1][c + 1] + q[2][c + 1] + q[3][c + 1] + bias) >> 2) as u8;
                        }
                    }
                    want[0].push(ycbcr(a[(y, x, 0)], a[(y, x, 1)], a[(y, x, 2)])[0] as u8);
                    want[1].push(chroma[0]);
                    want[2].push(chroma[1]);
                }
            }
            assert_eq!(got[0], want[0], "Y mismatch for {h}x{w}");
            assert_eq!(got[1], want[1], "Cb mismatch for {h}x{w}");
            assert_eq!(got[2], want[2], "Cr mismatch for {h}x{w}");
            assert!(jpeg_bytes(a.view(), 90, None).is_ok());
        }
    }

    #[test]
    fn cell_size_never_zero_and_read_tiff16_validates_tags() {
        assert_eq!(cell_size(&[(10000, 1)], 480), (480, 1));
        assert_eq!(cell_size(&[(1, 10000)], 480), (1, 480));
        assert_eq!(cell_size(&[(0, 100)], 480), (1, 480));

        let a = Array3::<u16>::from_shape_fn((2, 3, 3), |(y, x, c)| (y * 10 + x + c) as u16);
        let mut tiff = tiff16_bytes(&Picture16::Rgb(a.view()), None);
        let dir = std::env::temp_dir().join(format!("tiff16_val_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("test.tif");

        // Corrupt PlanarConfiguration (tag 284) to 2
        let n = u16::from_le_bytes([tiff[8], tiff[9]]) as usize;
        for i in 0..n {
            let e = 10 + 12 * i;
            if u16::from_le_bytes([tiff[e], tiff[e + 1]]) == 284 {
                tiff[e + 8..e + 10].copy_from_slice(&2u16.to_le_bytes());
            }
        }
        std::fs::write(&p, &tiff).unwrap();
        assert!(read_tiff16_rgb(&p).is_err());

        // Fix PlanarConfiguration back to 1, corrupt BitsPerSample[0] to 8
        let mut tiff2 = tiff16_bytes(&Picture16::Rgb(a.view()), None);
        for i in 0..n {
            let e = 10 + 12 * i;
            if u16::from_le_bytes([tiff2[e], tiff2[e + 1]]) == 258 {
                let off = u32::from_le_bytes(tiff2[e + 8..e + 12].try_into().unwrap()) as usize;
                tiff2[off..off + 2].copy_from_slice(&8u16.to_le_bytes());
            }
        }
        std::fs::write(&p, &tiff2).unwrap();
        assert!(read_tiff16_rgb(&p).is_err());

        let _ = std::fs::remove_dir_all(&dir);
    }

    fn parse_tiff_ifd(b: &[u8]) -> Vec<(u16, u16, u32, u32)> {
        assert_eq!(&b[..4], b"II*\0");
        let ifd = u32::from_le_bytes(b[4..8].try_into().unwrap()) as usize;
        let n = u16::from_le_bytes([b[ifd], b[ifd + 1]]) as usize;
        (0..n)
            .map(|i| {
                let e = ifd + 2 + 12 * i;
                (
                    u16::from_le_bytes([b[e], b[e + 1]]),
                    u16::from_le_bytes([b[e + 2], b[e + 3]]),
                    u32::from_le_bytes(b[e + 4..e + 8].try_into().unwrap()),
                    u32::from_le_bytes(b[e + 8..e + 12].try_into().unwrap()),
                )
            })
            .collect()
    }

    #[test]
    fn srgb_icc_profile_is_valid_v21() {
        let icc = srgb_icc_profile();
        assert_eq!(icc, srgb_icc_profile());
        assert_eq!(icc.len() % 4, 0);
        assert_eq!(icc.len(), 548);

        let be_u32 = |o: usize| u32::from_be_bytes(icc[o..o + 4].try_into().unwrap());
        let be_i32 = |o: usize| i32::from_be_bytes(icc[o..o + 4].try_into().unwrap());
        let be_u16 = |o: usize| u16::from_be_bytes(icc[o..o + 2].try_into().unwrap());

        assert_eq!(be_u32(0) as usize, icc.len());
        assert_eq!(be_u32(8), 0x0210_0000);
        assert_eq!(&icc[12..16], b"mntr");
        assert_eq!(&icc[16..20], b"RGB ");
        assert_eq!(&icc[20..24], b"XYZ ");
        assert_eq!((be_u16(24), be_u16(26), be_u16(28)), (2026, 1, 1));
        assert_eq!(&icc[36..40], b"acsp");
        assert_eq!(be_u32(64), 0); // Perceptual
        assert_eq!([be_i32(68), be_i32(72), be_i32(76)], [0x0000_F6D6, 0x0001_0000, 0x0000_D32D]);

        let tag_count = be_u32(128) as usize;
        assert_eq!(tag_count, 9);
        let mut tags = std::collections::HashMap::new();
        for i in 0..tag_count {
            let e = 132 + 12 * i;
            let sig: [u8; 4] = icc[e..e + 4].try_into().unwrap();
            let off = be_u32(e + 4) as usize;
            let sz = be_u32(e + 8) as usize;
            assert_eq!(off % 4, 0, "tag {:?} offset not 4-byte aligned", std::str::from_utf8(&sig));
            assert!(off + sz <= icc.len());
            tags.insert(sig, (off, sz));
        }

        let (desc_off, desc_sz) = tags[b"desc"];
        assert_eq!(desc_sz, 108);
        assert_eq!(&icc[desc_off..desc_off + 4], b"desc");
        assert!(icc[desc_off..desc_off + desc_sz].windows(18).any(|w| w == b"sRGB IEC61966-2.1\0"));

        let (cprt_off, cprt_sz) = tags[b"cprt"];
        assert_eq!(&icc[cprt_off..cprt_off + 4], b"text");
        assert!(icc[cprt_off..cprt_off + cprt_sz].windows(14).any(|w| w == b"Public Domain\0"));

        let read_xyz = |sig: &[u8; 4]| -> [f64; 3] {
            let (off, sz) = tags[sig];
            assert_eq!(sz, 20);
            assert_eq!(&icc[off..off + 4], b"XYZ ");
            [
                be_i32(off + 8) as f64 / 65536.0,
                be_i32(off + 12) as f64 / 65536.0,
                be_i32(off + 16) as f64 / 65536.0,
            ]
        };
        let r = read_xyz(b"rXYZ");
        let g = read_xyz(b"gXYZ");
        let b = read_xyz(b"bXYZ");
        let d50 = [0x0000_F6D6 as f64 / 65536.0, 1.0, 0x0000_D32D as f64 / 65536.0];
        for c in 0..3 {
            let sum = r[c] + g[c] + b[c];
            assert!((sum - d50[c]).abs() < 1e-3, "channel {c}: sum={sum} vs D50={}", d50[c]);
        }

        assert_eq!(tags[b"rTRC"], tags[b"gTRC"]);
        assert_eq!(tags[b"gTRC"], tags[b"bTRC"]);
        let (trc_off, trc_sz) = tags[b"rTRC"];
        assert_eq!(&icc[trc_off..trc_off + 4], b"curv");
        assert_eq!(be_u32(trc_off + 8), 41);
        assert_eq!(trc_sz, 12 + 41 * 2);
        assert_eq!(be_u16(trc_off + 12), 0);
        assert_eq!(be_u16(trc_off + 12 + 40 * 2), 65535);
    }

    #[test]
    fn tiff16_icc_only_on_positive_rgb() {
        let a = Array3::<u16>::from_elem((3, 4, 3), 1000);
        let f = Film { name: Some("Portra 400".into()), iso: 400, product: 1, generation: 1 };
        let icc = srgb_icc_profile();

        let pos_rgb = tiff16_bytes(&Picture16::Rgb(a.view()), Some(&f));
        let entries = parse_tiff_ifd(&pos_rgb);
        assert!(entries.windows(2).all(|w| w[0].0 < w[1].0), "IFD tags not strictly ascending: {entries:?}");
        let icc_tag = entries.iter().find(|e| e.0 == 34675).expect("RGB TIFF missing tag 34675");
        assert_eq!(icc_tag.1, 7);
        assert_eq!(icc_tag.2 as usize, icc.len());
        let off = icc_tag.3 as usize;
        assert_eq!(&pos_rgb[off..off + icc.len()], icc.as_slice());

        let raw_rgb = tiff16_bytes_raw(&Picture16::Rgb(a.view()), Some(&f));
        let raw_entries = parse_tiff_ifd(&raw_rgb);
        assert!(raw_entries.windows(2).all(|w| w[0].0 < w[1].0));
        assert!(!raw_entries.iter().any(|e| e.0 == 34675), "raw TIFF must not carry tag 34675");

        let dir = std::env::temp_dir().join(format!("tiff16_raw_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let raw_path = dir.join("raw.tif");
        write_tiff16_raw(&raw_path, &Picture16::Rgb(a.view()), Some(&f)).unwrap();
        assert_eq!(std::fs::read(&raw_path).unwrap(), raw_rgb);
        let _ = std::fs::remove_dir_all(&dir);

        let g = Array2::<u16>::from_elem((3, 4), 2000);
        let grey = tiff16_bytes(&Picture16::Grey(g.view()), Some(&f));
        let grey_entries = parse_tiff_ifd(&grey);
        assert!(grey_entries.windows(2).all(|w| w[0].0 < w[1].0));
        assert_eq!(grey_entries.iter().find(|e| e.0 == 277).unwrap().3, 1);
        assert_eq!(grey_entries.iter().find(|e| e.0 == 262).unwrap().3, 1);
        assert!(!grey_entries.iter().any(|e| e.0 == 34675), "grey TIFF must not carry tag 34675");
    }

    #[test]
    fn jpeg_icc_only_on_rgb() {
        let rgb = Array3::<u8>::from_shape_fn((16, 16, 3), |(y, x, c)| ((y * 13 + x * 7 + c * 40) % 256) as u8);
        let rgb_jpg = jpeg_bytes(rgb.view(), 90, None).unwrap();
        assert!(rgb_jpg.windows(14).any(|w| w == b"ICC_PROFILE\0\x01\x01"));
        let icc = srgb_icc_profile();
        assert!(rgb_jpg.windows(icc.len()).any(|w| w == icc.as_slice()));
        let dec = image::load_from_memory(&rgb_jpg).unwrap().to_rgb8();
        assert_eq!(dec.dimensions(), (16, 16));

        let luma = Array3::<u8>::from_shape_fn((16, 16, 1), |(y, x, _)| ((y * 13 + x * 7) % 256) as u8);
        let luma_jpg = jpeg_bytes(luma.view(), 90, None).unwrap();
        assert!(!luma_jpg.windows(11).any(|w| w == b"ICC_PROFILE"));
        let dec_luma = image::load_from_memory(&luma_jpg).unwrap().to_luma8();
        assert_eq!(dec_luma.dimensions(), (16, 16));
    }

    #[test]
    fn nlp_negative_calibrates_and_normalizes_for_nlp() {
        let base = [43000.0, 29200.0, 28000.0];
        let m = colour::psi24_neg_matrix_default();
        // Pixel 0: exact film base -> should land cleanly at linear_to_srgb(0.95) on all 3 channels
        // Pixel 1: dark floor (RAW_BLACK = 300) -> near black (not lifted by 300 pedestal)
        // Pixel 2: midtone negative -> sRGB encoded (much brighter than raw linear)
        let mut raw = Array3::<u16>::zeros((1, 3, 3));
        for c in 0..3 {
            raw[(0, 0, c)] = base[c] as u16;
            raw[(0, 1, c)] = 300;
            raw[(0, 2, c)] = [16000, 12000, 11000][c];
        }
        let out = nlp_negative(raw.view(), Some(&m), Some(base));
        let want_base = linear_to_srgb(0.95);
        for c in 0..3 {
            assert!((out[(0, 0, c)] as i32 - want_base as i32).abs() <= 2, "base ch {c}: {} vs {want_base}", out[(0, 0, c)]);
            assert!(out[(0, 1, c)] < 200, "dark floor ch {c}: {}", out[(0, 1, c)]);
            // sRGB encoding lifts linear ~0.35-0.45 midtones above 35000
            assert!(out[(0, 2, c)] > 35000 && out[(0, 2, c)] < want_base, "midtone ch {c}: {}", out[(0, 2, c)]);
        }

        // Open-gate fallback (no base, no matrix): RAW_BLACK -> 0, 64300 -> 65535
        let mut bw = Array3::<u16>::zeros((1, 2, 3));
        for c in 0..3 {
            bw[(0, 0, c)] = 300;
            bw[(0, 1, c)] = 64300;
        }
        let bw_out = nlp_negative(bw.view(), None, None);
        for c in 0..3 {
            assert_eq!(bw_out[(0, 0, c)], 0);
            assert_eq!(bw_out[(0, 1, c)], 65535);
        }

        // write_nlp_tiff16 embeds the sRGB ICC profile and round-trips pixels
        let dir = std::env::temp_dir().join(format!("nlp_tiff_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("nlp.tif");
        write_nlp_tiff16(&p, raw.view(), Some(&m), Some(base), None).unwrap();
        let bytes = std::fs::read(&p).unwrap();
        let n = u16::from_le_bytes([bytes[8], bytes[9]]) as usize;
        assert!((0..n).any(|i| u16::from_le_bytes([bytes[10 + 12 * i], bytes[10 + 12 * i + 1]]) == 34675));
        assert_eq!(read_tiff16_rgb(&p).unwrap(), out);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
