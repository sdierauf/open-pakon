# PakonImageAutoGrade

This target turns frame measurements and optional image samples into slider grades for color negative, monochrome negative, and reversal film. Color negative grading is orchestrated by `AutoGrade.solveV2`; the renderer applies the resulting `AutoGrade.Result` and optional spatial local contrast.

## Pipeline

1. `ActiveFrameROI` and the frame analyzer measure the active area, density and percentiles.
2. `FilmPhysics` and `ColorConstancy` estimate exposure, neutral balance and zone casts. `RollSessionGraph` pools compatible frames and supplies bounded exposure preferences before fitting.
3. `AutoGradeProfiles` builds the photographic target using `AutoGrade.defaultProfile` (`blackPoint: 6.0`, `shadowOpenness: 0.0`, no default shadow lift). Nine controls cover black depth, shadow openness, midtone contrast and brightness, shoulder and white, warmth, chroma and skin warmth.
4. `AutoGradeV2` fits and validates editable scanner adjustments against that target using `ClosedLoopSolver`. Roll context and optional face constraints enter the fit. The app renderer applies the result and any enabled spatial local contrast.

The scanner fit uses the neutral toe to set its p05 and p10 protection targets. Shadow openness optionally controls a separate local luma curve on the fitted color-negative grade (disabled at `shadowOpenness: 0.0`). A denser sample (576-sample budget) predicts the final sRGB range and fits the lift above p02 and below p25. The fit skips collapsed shadows and reduces lift for noisy or low-key negatives. A slope limit preserves monotonicity and a shared RGB delta preserves channel differences. The same grade parameter persists in the sidecar and runs on the 16-bit preview and export paths after color and spatial contrast.

B&W negative and slide modes have dedicated solvers (`BWZoneSystem` and `SlideAutoGrade`) in the application dispatch path. They are not the color-negative print-profile path.

## Solver and render alignment

`ClosedLoopSolver` samples the active ROI with a nominal budget of 144 pixels. It varies offsets deterministically across grid cells to reduce aliasing in regularly patterned images. It uses exact post-PFD RPD with the `rpd.srgb52.u8` table when available and pseudo-RPD otherwise. It performs bounded coordinate descent for balance, crossover and tone, then selects saturation and optionally polishes tone after saturation.

Hard safety limits are ±500 for tone and RGB sliders and −5…5 for saturation. The solver further constrains moves using shared color-negative contrast bounds and per-target ranges for lights, darks, whites, blacks, and crossover. `AutoGradeV2` supplies narrower color-negative ranges; the solver's `TargetSpec` defaults are fallback bounds.

The predictor and saturation search follow the renderer's color stage order. They apply the RPD user adjustments, convert to linear sRGB, and apply vibrance. The RPD prediction is cached per sample during saturation search. Tone polish evaluates post-saturation lightness and clipping. The final score also includes the color terms.

Spatial CLAHE runs in the renderer and is not modeled by the per-sample solver. Treat solver scores as an approximation for that stage and verify final behavior with rendered exports, especially when CLAHE is enabled.

## Core files

| File | Role |
| --- | --- |
| `AutoGradeV2.swift` | Color-negative orchestration, balance/profile targets, safety bounds, pre-fit session context. |
| `AutoGradeProfiles.swift` | `PrintProfile`, `AutoGrade.defaultProfile`, monotone `PrintToneCurve`, and percentile-derived `PrintTone` seed/targets. |
| `ClosedLoopSolver.swift` | Pixel predictor, loss functions, saturation selection, and bounded coordinate descent. |
| `AutoGradeWarmStart.swift` | Frame statistics and stats-only solve inputs. |
| `ActiveFrameROI.swift` | Active-frame crop detection. |
| `ColorConstancy.swift` | Frame illuminant and zone-cast estimates. |
| `FilmPhysics.swift` | Film/emulsion priors and safe exposure/shadow estimates. |
| `SceneDescriptors.swift` | Continuous scene-key weights and session pooling. |
| `RollSessionGraph.swift` | Frame grouping and session-level balance context. |
| `BWZoneSystem.swift`, `SlideAutoGrade.swift` | Dedicated monochrome-negative and reversal solvers. |
| `Oklab.swift` | Oklab conversions, pseudo-RPD, vibrance, and gamut helpers. |

## Verification

Run the full Release test suite.

```sh
swift test -c release
```

Run focused print-tone and solver regressions.

```sh
swift test -c release --filter 'printToneCurveIsMonotoneAndSmoothAcrossEdgeCases|closedLoopSolverConvergesAndHonorsScopesEndpointsTasteBiasAndSkin|pakonPreservesSeparationOnScannerRamp'
```

The real-roll exporter is a test harness. Set an output directory to enable it; otherwise the test returns without exporting. Put `selected_frames.json` in the output directory's parent if a selected-frame manifest is needed.

```sh
PAKON_REAL_ROLL_AB_DIR=/tmp/pakon-auto-grade \
  swift test -c release --filter realRollABExporter
```

Optional exporter settings include `PAKON_AB_RENDER_SIZE=full`, `PAKON_AB_VISION=1`, `PAKON_AB_SINGLE_DIAG=1`, `PAKON_AB_ONLY_ROLLS=slug1,slug2`, and `PAKON_AB_ENGINE`. Confirm that the command rebuilt the current tests and inspect the export log and `metrics.json`; a passing command alone does not establish image quality.
