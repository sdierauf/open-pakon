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
