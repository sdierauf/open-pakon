//! Convert a folder of OpenPakon raw negative 16-bit TIFFs into NLP-ready
//! calibrated sRGB 16-bit TIFFs with embedded sRGB ICC profiles:
//!
//!   cargo run --release -p pakon-image --example nlp_tiff -- <RAW_DIR> <OUT_DIR> [EEPROM_REPORT_JSON]
use std::path::PathBuf;

use pakon_image::colour::{self, Matrix};
use pakon_image::output;
use pakon_image::stats;

fn load_negmat(path: &std::path::Path) -> Result<Matrix, String> {
    let text = std::fs::read_to_string(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let v: serde_json::Value = serde_json::from_str(&text).map_err(|e| format!("{}: {e}", path.display()))?;
    let rows = v["decoded"]["negative_matrix"].as_array().ok_or("missing decoded.negative_matrix")?;
    let mut m = [[0.0f32; 10]; 3];
    for (r, row) in rows.iter().take(3).enumerate() {
        let cols = row.as_array().ok_or("matrix row not array")?;
        for (c, val) in cols.iter().take(10).enumerate() {
            m[r][c] = val.as_f64().ok_or("matrix coeff not f64")? as f32;
        }
    }
    Ok(m)
}

fn main() -> Result<(), String> {
    let mut args = std::env::args().skip(1);
    let raw_dir = PathBuf::from(args.next().ok_or("usage: nlp_tiff <RAW_DIR> <OUT_DIR> [EEPROM_REPORT_JSON]")?);
    let out_dir = PathBuf::from(args.next().ok_or("missing OUT_DIR")?);
    let negmat = match args.next() {
        Some(p) => load_negmat(std::path::Path::new(&p))?,
        None => colour::psi24_neg_matrix_default(),
    };

    let mut files: Vec<PathBuf> = std::fs::read_dir(&raw_dir)
        .map_err(|e| format!("{}: {e}", raw_dir.display()))?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| {
            let name = p.file_name().and_then(|n| n.to_str()).unwrap_or("");
            !name.starts_with("._") && p.extension().is_some_and(|e| e.eq_ignore_ascii_case("tif") || e.eq_ignore_ascii_case("tiff"))
        })
        .collect();
    files.sort();
    if files.is_empty() {
        return Err(format!("no .tif files found in {}", raw_dir.display()));
    }

    // Measure roll-wide film base (Dmin): median across frames of each channel's 99.5th percentile below 63000.
    let mut per_frame = [[Vec::<f32>::new(), Vec::new(), Vec::new()]];
    for f in &files {
        let img = output::read_tiff16_rgb(f)?;
        let (h, w, _) = img.dim();
        for c in 0..3 {
            let mut vals: Vec<f32> = Vec::with_capacity((h / 4) * (w / 4));
            for y in (0..h).step_by(4) {
                for x in (0..w).step_by(4) {
                    let v = img[(y, x, c)] as f32;
                    if v < 63000.0 {
                        vals.push(v);
                    }
                }
            }
            if !vals.is_empty() {
                per_frame[0][c].push(stats::percentile(&mut vals, 99.5));
            }
        }
    }
    let base: [f64; 3] = std::array::from_fn(|c| stats::median(&mut per_frame[0][c]) as f64);
    eprintln!("Roll film base (Dmin): R={:.1} G={:.1} B={:.1}", base[0], base[1], base[2]);

    std::fs::create_dir_all(&out_dir).map_err(|e| format!("{}: {e}", out_dir.display()))?;
    for (i, f) in files.iter().enumerate() {
        let name = f.file_name().unwrap();
        let dst = out_dir.join(name);
        let raw = output::read_tiff16_rgb(f)?;
        output::write_nlp_tiff16(&dst, raw.view(), Some(&negmat), Some(base), None)?;
        eprintln!("[{}/{}] wrote {}", i + 1, files.len(), dst.display());
    }
    Ok(())
}
