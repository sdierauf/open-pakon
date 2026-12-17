//! Export all frames of a Pakon `.raw` roll as camera-adapted 16-bit Linear DNGs using the exact
//! OpenPakon production pipeline:
//!
//!   cargo run --release -p pakon-roll --example export_dng -- <SCAN_RAW> <OUT_DIR> [REPO_ROOT] [--borders]
use std::path::PathBuf;

use pakon_image::framing::Format;
use pakon_image::output;
use pakon_roll::{Env, ExportRequest, FilmKind};
use pakon_sidecar::{self as sidecar, Section};

fn main() -> Result<(), String> {
    let mut raw_borders = false;
    let mut pos = Vec::new();
    for a in std::env::args().skip(1) {
        if a == "--borders" {
            raw_borders = true;
        } else {
            pos.push(a);
        }
    }
    let mut args = pos.into_iter();
    let raw = PathBuf::from(args.next().ok_or("usage: export_dng <SCAN_RAW> <OUT_DIR> [REPO_ROOT] [--borders]")?);
    let out_dir = PathBuf::from(args.next().ok_or("missing OUT_DIR")?);
    let repo = args.next().map(PathBuf::from).unwrap_or_else(|| PathBuf::from("."));

    let work_dir = std::env::temp_dir().join(format!("pakon-export-dng-{}", std::process::id()));
    let mut env = Env::from_env(&repo, None);
    env.work_dir = work_dir.clone();

    let film_str = sidecar::get_str(&raw, Section::Film).unwrap_or_else(|| "c41".to_string());
    let film: FilmKind = serde_json::from_value(serde_json::json!(film_str)).unwrap_or_default();
    let fmt_str = sidecar::get_str(&raw, Section::Format).unwrap_or_else(|| "full".to_string());
    let fmt: Format = serde_json::from_value(serde_json::json!(fmt_str)).unwrap_or_default();

    let log_prog = |step: &str, pct: f64| eprintln!("[{:3.0}%] {step}", pct * 100.0);
    let meta = pakon_roll::prescan(&env, &raw, film, fmt, Some(&log_prog))?;

    let saved = sidecar::get(&raw, Section::Crops).filter(|c| c["rows"].as_u64() == Some(meta.rows as u64));
    let (centres, widths) = match &saved {
        Some(c) => {
            let cs: Vec<i64> = c["centres"].as_array().map(|a| a.iter().filter_map(|v| v.as_i64()).collect()).unwrap_or_default();
            let ws: Option<Vec<usize>> = c["widths"].as_array().map(|a| a.iter().filter_map(|v| v.as_u64().map(|x| x as usize)).collect());
            if cs.is_empty() { (meta.centres.clone(), None) } else { (cs, ws) }
        }
        None => (meta.centres.clone(), None),
    };

    let f32s = |v: [f64; 3]| v.map(|x| x as f32);
    let req = ExportRequest {
        ribbon: PathBuf::from(&meta.ribbon),
        base: f32s(meta.base),
        centres,
        widths,
        rotate: 90,
        frame_w: meta.frame_w,
        rpd_balance: meta.rpd_balance.map(|b| b.map(f32s)),
        roll_centres: Some(meta.centres.clone()),
        film: meta.film,
        flare: meta.flare.map(f32s),
        dx_film: pakon_roll::dx_for_raw(&repo, &raw),
        ice: meta.ice,
        sba_dpi: meta.sba_dpi.clone(),
        scene_dmin: meta.scene_dmin,
        raw_borders,
        ..Default::default()
    };

    std::fs::create_dir_all(&out_dir).map_err(|e| format!("{}: {e}", out_dir.display()))?;
    let out = &out_dir;
    let written = pakon_roll::export_frames_with(&env, &req, Some(&log_prog), |f| {
        let dst = out.join(format!("frame_{:02}.dng", f.index));
        output::write_linear_dng(&dst, f.raw_negative, f.raw_base, f.film == FilmKind::C41, f.raw_red_scale, f.dx)?;
        let (h, w, _) = f.raw_negative.dim();
        Ok((f.index, dst, w, h, f.raw_base, f.raw_red_scale))
    })?;

    if let Some((_, _, w, h, base, red_scale)) = written.first() {
        eprintln!(
            "Exported {} Linear DNGs to {} ({w}x{h}, raw_base={base:?}, raw_red_scale={red_scale:.3})",
            written.len(),
            out_dir.display()
        );
    }
    let _ = std::fs::remove_dir_all(&work_dir);
    Ok(())
}
