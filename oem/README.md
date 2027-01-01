# OEM Data Files

Plain-text parameter tables from the original Kodak/Pakon F-X35 Windows software
(`F-X35 COM SERVER` in the `fx35install` package) read as-is by the native Swift
imaging pipeline. Nothing here is modified, and no OEM Windows DLLs or x86
emulators are included or executed in this macOS port.

| File | What it is | Used for |
|---|---|---|
| `ansel/common/common-ProdCodeTable.dpi` | DX product/generation code → ISO and film product-line label (revised to 2006) | Film name and ISO in exported EXIF/XMP metadata (`Sources/PakonImage/Film.swift`) |
| `ansel/noiseTable/negative35-0100.tbl` | Noise σ per 12-bit RPD code value (R, G, B) for 35 mm colour negative | PSI 3 NRA star bilateral noise reduction (`Sources/PakonImage/AnselStages.swift`, `MetalEngine.swift`) |
| `ansel/falloff/falloff-srcType-SUC-NEGATIVE_35-NO.dpi` | Lens falloff parameters for 35 mm colour negative (`scale`, `max`, `stops`) | PSI 3 radial lens falloff compensation (`Sources/PakonImage/RollEngine.swift`, `Colour.swift`) |

Paths under `ansel/` mirror `anselinstalldir/dataPathItems/` in the OEM install.
The Kodak ICC profiles (`rpd.pf`, `rpd_24.pf`, `romm.pf`, `ColRevLut1.pf`,
saturation, and B&W tone profiles) live in `profiles/`.

These third-party files are **not** covered by the AGPL license of this project;
see [`NOTICE`](../NOTICE).

## `fdia/`: Fuji Frontier (FDIA)

The data the Frontier engine (`Sources/PakonImageFrontier/`) reads. It comes from Fuji's FDIA
software for the Frontier scanners, not from the Pakon install. Each file is listed with its size and sha256 in
`manifest.json` or `manifest_uo.json` and checked when it is loaded; nothing is compiled in, so the program builds
without this folder and only the Frontier engine needs it. The bundle was made by fdia-port's exporters (`fdia_port` in the manifests).

| File | What it is | Origin |
|---|---|---|
| `nega_ref.bin`, `nega_ref_full.bin` | `NegaRefParam.dat` (first 0x4000 bytes, and whole) | FDIA parameter file, as shipped |
| `nega_ae.bin`, `nega_awb.bin` | `NegaAeParam.dat`, `NegaAwbParam.dat`: auto exposure and auto white balance | FDIA parameter files, as shipped |
| `nega_k.i64`, `nega_k_old.i64`, `nega_gain.f64` | NegaInput matrix (installed and older version) as `trunc(m · 8192)`, and its gains | From FDIA's `NegaInput` profiles |
| `stdtone.i64` | Standard tone curve | FDIA's `STDTONE` parameter data |
| `ht_tbl.bin`, `mht.i64` | Hyper Tone table and manual Hyper Tone table | `NegaRefParam.dat` (+0x7c00, +0x7490) |
| `c3d_f.*`, `out_f.*` | The float colour and output 3D LUTs, in the index / weight form `render16` reads (optional `c3d_i.*`, `out_i.*` integer copies are only needed for `fdia8` and its parity test, not shipped here) | FDIA's LUTs, rearranged by the port |
| `tbl.bin`, `tbl_36054.bin`, `par.bin`, `conv_lut.bin` | Class stage and under/over tables and parameters, as FdiaSetup.dll holds them in memory | Tables in FDIA's DLLs |
| `cascade_program.bin`, `cascade_image.bin`, `verify_blob.bin` | The face detector's cascade and verifier tables | Converted from FDIA's machine code and tables |
| `sharp_static.bin` | The static head of Hyper-Sharpness's parameter block | Tables in FDIA's DLLs |
| `c41_base.f64` | Generic C-41 film base, 0.25 / 0.65 / 0.95 D | Chosen by the port, not a Fuji file |
| `matrix_pakon.f64`, `matrix_pakon_pc.f64` | Input matrix from a Pakon scan to FDIA's input, and the same with its rows scaled 1.24 / 1.37 / 1.32 | Fitted by the port on one F-135+'s scans (the reference unit) |
| `unit_ref_jacobian.f64` | The reference unit's EEPROM NegMatrix linearised at a C-41 midtone (3×3) | Lets the input matrix follow another unit's own EEPROM; the NegMatrix itself is not shipped |
| `fit_pconi_base.json` | The analysis settings of the profile (`pakon-pc-oni`) | Fitted by the port against reference renders |
