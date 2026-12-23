# `PakonImageAutoGrade` — Auto-Grading Engine Architecture & Color Science

`PakonImageAutoGrade` is OpenPakon's headless auto-grading engine for film scans (C-41 color negative, ECN-2 cinema negative, B&W negative, and E-6/Kodachrome reversal slide). It consumes decoded 8-bit thumbnails (`ImageU8`), optional exact `postPfdRpd` density planes (`ImageF32`), resolved film metadata (`FilmPhysicsInput` with `dmin`, stock name, and nominal ISO), and optional Vision semantic hints (`SemanticFrameContext`), and emits slider adjustments (`AutoGrade.Result`), an optional print-paper `LabLookKind` (`LabLookDNA`), and a structured diagnosis (`AutoGrade.AutoGradeDiagnosis`).

> **Source Location:** `Sources/PakonImageAutoGrade/` (7,490 lines across 12 Swift files; Swift 5 language mode; links `Accelerate`; depends on `PakonImageCore` and `PakonImageContracts`).

---

## High-Level Overview

### Module Boundary & Target Dependencies (`Package.swift`)

```mermaid
flowchart LR
    Contracts["PakonImageContracts (AutoGradeContracts, LabLookDNA)"]
    Core["PakonImageCore (ImageTypes, ProdTable)"]
    Auto["PakonImageAutoGrade (This Module)"]
    Colour["PakonImageColour (Balance, Colour, ICC)"]
    Vision["PakonImageVision (VisionSemantics, FeaturePrint)"]
    Director["PakonImageLabDirector (LabDirector, FoundationModels)"]
    Decode["PakonImageDecode (RAW / Ribbon Decode)"]
    Umbrella["PakonImage (Umbrella Target)"]
    AppCore["PakonCore (RollManager+AutoGrade, TasteProfileStore)"]

    Contracts --> Core
    Contracts --> Auto
    Core --> Auto
    Core --> Colour
    Core --> Decode
    Auto --> Vision
    Auto --> Director
    Decode --> Umbrella
    Colour --> Umbrella
    Auto --> Umbrella
    Umbrella --> AppCore
    Vision --> AppCore
    Director --> AppCore
```

- Neither `PakonImageAutoGrade` nor `PakonImageColour` depends on `PakonImageDecode`; both depend on `PakonImageCore`.
- `PakonImageColour` receives `PakonImageContracts` transitively via `PakonImageCore`'s `@_exported import PakonImageContracts` (`ImageTypes.swift:5`).
- `PakonImageVision` and `PakonImageLabDirector` both depend on `PakonImageAutoGrade` (keeping `PakonImageAutoGrade` free of `Vision` and `FoundationModels`). `PakonImageVision` registers `VisionFeaturePrintProvider` at runtime into `RollSessionGraph.featureDistanceProvider`.
- `PakonCore` consumes `PakonImageAutoGrade`, `PakonImageColour`, and `PakonImageDecode` through the `PakonImage` umbrella target.

| File | Lines | Responsibility |
| --- | ---: | --- |
| `ActiveFrameROI.swift` | 217 | Detects dark/bright rebate and border strips so frame statistics ignore sprocket edges (`AutoGrade.detectActiveROI`). |
| `AutoGradeProfiles.swift` | 197 | Defines the 6 `FlavorProfile` targets (`.pakon`, `.frontier`, `.noritsu`, `.nlp`, `.carmencita`, `.ecn2`). |
| `AutoGradeWarmStart.swift` | 1,137 | Histogram/percentile analysis, sky/warm/pale-cyan exclusion pools, WB stats, `snapZeroCenteredRGB`, `weightedMedian`, and the **V1 `AutoGrade.solve()`** analytical baseline actively called per session by V2. |
| `ColorConstancy.swift` | 763 | Multi-illuminant estimator (Shades of Grey, Grey Edge, Specular Anchor), pale-cyan water exclusion, McCamy CCT & Krystek Duv, illuminant-relative zone casts, and `MoodMode` orthogonal adaptation. |
| `FilmPhysics.swift` | 318 | Emulsion classification, stock priors, non-sentinel `dmin` aging/base-fog detection, crossover priors, high-ISO cap, thin-negative noise floor, and EV shift. |
| `RollSessionGraph.swift` | 389 | Deterministic seed-node greedy clustering + 1-pass medoid refinement over illuminant, EV, and optional Vision FeaturePrint; anchor scoring and residual crossover pooling. |
| `SceneDescriptors.swift` | 348 | Continuous smoothstep scene weights (`highKey`, `backlit`, `lowKey`, `flatHazy`) and session-level pooling. |
| `Oklab.swift` | 538 | Ottosson Oklab/sRGB conversions (`vvcbrtf` batch path), soft gamut clipping, skin/sky locus weights, `applyRpdUser`, `applyZoneAdjustRPD`, `linearToPseudoRPD`, and `applyVibrancePunch`. |
| `ClosedLoopSolver.swift` | 1,445 | 4-stage coordinate-descent optimizer over ROI sample pixels (real `rpd.srgb52.u8` LUT, `RpdLinearTable`, or pseudo-RPD) matching the live render pipeline including `LabLookDNA`. |
| `AutoGradeV2.swift` | 1,160 | Orchestrates the V2 pipeline, daylight warmth ramp, confirmed magenta-shadow guard, face-only `subjectMinL`, separated `blacks`/`darks`, restrained contrast bounds, `TasteBias` folding, and Stage 6.5 session tone consistency. |
| `BWZoneSystem.swift` | 560 | Monochrome Ansel Adams Zone 0–X analyzer and 5-grade solver (`.soft15`, `.classic25`, `.punch35`, `.highKey`, `.seleniumSplit`). |
| `SlideAutoGrade.swift` | 418 | Reversal film solver with Kodak subtractive CP filtration (`+C/+M/+Y`), UV/cyan veil aging, highlight-first protection, and `Dmax` preservation. |

### Coordinate Spaces

| Space | Representation | Used By | Conversion / Scale |
| --- | --- | --- | --- |
| Raw Pakon RPD | `Float32` density-like plane (`postPfdRpd`) | `Balance.swift`, `Oklab.applyRpdUser`, `Oklab.applyZoneAdjustRPD`, `ClosedLoopSolver` | Real `rpd.srgb52.u8` LUT when `postPfdRpd` exists; pseudo-RPD in `Oklab.swift` uses `rpdPerStop = 155.0`, `pivotLinear = 0.184`, `Colour.contrastPivot = 1550` |
| 8-bit sRGB | `ImageU8` (`0...255`) | `ActiveFrameROI`, `AutoGradeWarmStart`, `ColorConstancy`, `SceneDescriptors`, `ClosedLoopSolver`, `BWZoneSystem`, `SlideAutoGrade` | `(54*R + 183*G + 19*B) >> 8` (except `SceneDescriptors.swift`, which uses Rec.709 integer `(2126*R + 7152*G + 722*B + 5000) / 10000` over a fixed 6% inset) |
| Linear sRGB | `SIMD3<Float>` (`0...1`) | `ColorConstancy`, `FilmPhysics.estimateEVShift`, `LabLookDNA` | Piecewise sRGB transfer (`0.04045` / `0.0031308`); Minkowski casts scaled by `1 / 2.2` to match gamma-domain `log10` |
| Zero-Sum Log10 Cast | `SIMD3<Double>` (`r + g + b == 0`) | `AutoGradeWarmStart`, `ColorConstancy`, `RollSessionGraph`, `AutoGradeV2` | Orthonormal basis: `cctBasis = (1/sqrt(2), 0, -1/sqrt(2))`, `tintBasis = (-1/sqrt(6), 2/sqrt(6), -1/sqrt(6))` |
| CIE `L*a*b*` (D50) | `L*` in `[0, 100]`, `a*, b*` in `[-128, 127]` | `LabLookDNA` (shared with `ICC.swift`) | Exact D50 XYZ matrices matching `ICC.d50M` / `ICC.d50Inv`, whitepoint `(0.9642, 1.0, 0.8249)` |
| Oklab | `L` in `[0, 1]`, `a, b` chromatic | `Oklab`, `ColorConstancy` skin locus, `ClosedLoopSolver` | Perceptually uniform Euclidean distance (`deltaE`) and skin hue center (`~50°`) |
| Slider Space | `Int32` | `AutoGrade.Result` | Hard clamps: tone/RGB `±500`, saturation `-5...5`. Solvers usually snap to multiples of `5` (see Section 11 for `±1` exceptions) |

### End-to-End Pipeline (Decode -> Dispatch -> Solvers)

```mermaid
flowchart TD
    Raw["Raw 16-bit Scan Crops + EEPROM"]
    Upstream["Upstream Balance.swift (SCP zero-pivot + Dmin check + SBA)"]
    Inputs["Frame Inputs (ImageU8, optional postPfdRpd, dmin, stock/ISO, VisionHints)"]
    ROIStats["ActiveFrameROI + FrameStats (runs for all roll types)"]
    Dispatch{"RollManager Dispatch (scanner film mode)"}
    BW["BWZoneSystem.solve + buildSessionSummary"]
    Slide["SlideAutoGrade.solve + buildSessionSummary"]
    Phys["FilmPhysics (emulsionClass, dmin aging, noise floor, EV shift)"]
    CC["ColorConstancy (SoG + GreyEdge + Specular + CCT/Duv)"]
    Graph["RollSessionGraph.cluster (illum, EV, optional Vision FeaturePrint)"]
    RawScene["SceneDescriptors.analyzeScene"]
    PoolScene["poolSceneProfiles (30% toward session median)"]
    V1["V1 AutoGrade.solve (per-session legacyBase)"]
    Warm["AutoGradeV2 Warm-Start (daylight ramp, magenta-shadow guard, TasteBias)"]
    Loop["ClosedLoopSolver (4-stage Oklab + LabLookDNA)"]
    S65["Stage 6.5 Session Tone Consistency"]
    Out["AutoGrade.SolveOutputV2 (results: [Int: AutoGradeResultV2], sessionSummary)"]

    Raw --> Upstream --> Inputs --> ROIStats --> Dispatch
    Dispatch -- "film.isGrey" --> BW
    Dispatch -- "film == .slide" --> Slide
    Dispatch -- "Color Negative" --> Phys
    ROIStats --> CC --> Graph
    Phys --> Graph
    ROIStats --> RawScene --> PoolScene
    Graph --> PoolScene
    Graph --> V1 --> Warm
    PoolScene --> Warm
    Phys --> Warm
    Phys --> Loop
    PoolScene --> Loop
    Warm --> Loop --> S65 --> Out
```

> **Important:** Emulsion dispatch to `BWZoneSystem` or `SlideAutoGrade` happens exclusively inside `RollManager+AutoGrade.swift` based on the scanner's `film.isGrey` / `film == .slide` mode — never on `FilmPhysics.EmulsionClass` and never inside `AutoGrade.solveV2`. Calling `AutoGrade.solveV2` directly with `isGrey: true` or `isSlide: true` runs V2's own internal B&W (`bwGradeParameters`) or slide (`labLook = .none`) path.

---

## 1. Upstream Conditioning & Active ROI Detection

Files: `Sources/PakonImageCore/ImageTypes.swift`, `Sources/PakonImageColour/Balance.swift`, `Sources/PakonImageAutoGrade/ActiveFrameROI.swift`

Before `PakonImageAutoGrade` receives 8-bit previews, `Balance.swift` performs roll-level negative conditioning on 16-bit crops:

- **`RollEnv.init`** (`ImageTypes.swift:63-91`) defaults to **`useFalloff = false`** (line `70`; no synthetic SUC edge darkening).
- **`measureDmin`:** Samples 12 bands × 1,500 rows taking the 99.5th percentile below the `63000.0` saturation cutoff.
- **`rollBalance`:** Applies `oemBalanceStrength = 0.5`.
- **`nativeSceneBalance`:** Samples a 5% inset `~64×96` grid (`< 4000` RPD), runs 3-iteration zero-pivot IRLS (`sigma = 150`) chroma-weighted **`scpGain`** (clamped `0.72...1.38`, `prop = 0.85`), and then evaluates **`validSceneDmin`** *post-`scpGain`* so a healthy C-41 orange mask is never double-counted:
  - `healthyBaseFloor = max(baseTargetRpd, 860.0)`
  - `spreadWeight` floor `320.0`, `compWeight` scale `0.22`, nudge clamped `0.97...1.03`
  - Per-frame SBA: `targetMidRpd = 1565.0`, `hiCap = 2090.0`, `expStrength = 0.50`, `colStrength = 0.28`, `expShift` in `[-260, 300]`, and `colShift` clamped `[-110, 110]` *before* subtracting `colMean` (so opposite-polarity clamping can yield up to `±146.7` zero-centered).
  - Optional `premium` tone curves (`span < 900 ? 1.12 : 0.96` around `Colour.contrastPivot`, `aggr = 1` AST vs `2` Citras/PFD).
  - *Unit-scale note:* `Balance.swift:290` treats `dmin` `maxChan <= 1.5` as normalized `[0, 1]`, while `FilmPhysics.swift:190` uses `maxChan > 2.0 ? 65535.0 : 1.0`.

Inside `PakonImageAutoGrade`, `AutoGrade.detectActiveROI(image:)` (`ActiveFrameROI.swift`) strips dark film borders and blown scanner rebates before histograms or color constancy read pixels.

```mermaid
flowchart TD
    Start["Full Frame (cols x rows)"] --> Init["edge = 0.02, nonBorderRun = 0, maxTrim = min(0.22 * dim, dim / 4)"]
    Init --> Check{"stdDev < 7.0 AND (mean < 16.0 OR mean > 242.0)?"}
    Check -- "Yes (Border)" --> Reset["lastBorder = edge, nonBorderRun = 0, step inward (up to 64 pts/line)"]
    Check -- "No (Content)" --> Inc["nonBorderRun += 1"]
    Inc --> Done{"nonBorderRun >= 2?"}
    Done -- "No (1-line noise tolerance)" --> Next{"edge <= maxTrim?"}
    Reset --> Next
    Next -- "Yes" --> Check
    Next -- "No" --> Cross{"lastBorder crossed defaultInset (0.06)?"}
    Done -- "Yes" --> Cross
    Cross -- "Yes" --> Trim["Trim 2 guard px past lastBorder (top/left: +3 incl., bot/right: -2 excl.)"]
    Cross -- "No" --> Default["Keep default 0.06 inset"]
    Trim --> Guard["Guarantee active span >= 56% per axis"]
    Default --> Guard
```

### ROI Trim Geometry Illustration

```text
+--------------------------------------------------+
|         dark/white film rebate (border)          |  <- scanned 0.02..min(0.22, 0.25)
|   +------------------------------------------+   |
|   | . . . defaultInset = 0.06 (6%) . . . . . |   |  <- if border crosses 0.06,
|   | .  +--------------------------------+  . |   |     trim +2 px past last border
|   | .  |                                |  . |   |
|   | .  |   Active Frame ROI             |  . |   |  <- guaranteed >= 56%
|   | .  |   (>= 56% width x >= 56% height)| . |   |     of full width & height
|   | .  |                                |  . |   |
|   | .  +--------------------------------+  . |   |
|   +------------------------------------------+   |
+--------------------------------------------------+
```

---

## 2. Frame Statistics, Exclusion Pools & V1 Baseline

File: `Sources/PakonImageAutoGrade/AutoGradeWarmStart.swift`

`AutoGrade.analyze(image:)` computes `yHist`, `rHist`, `gHist`, `bHist`, and `cHist` over the active ROI (using `strideStep = 2` when `roiW * roiH > 120_000`). It extracts percentiles (`y01...y99`, `r50/g50/b50`, `r98/g98/b98`, `c50/c85`), scene coverage fractions, and spatial mean lumas:

- `upperHalfMeanY` (top 45% of ROI), `lowerHalfMeanY` (bottom 45% of ROI), `centerMeanY` (middle 50% × 50% of ROI).
- Coverage fractions: `brightNeutralFrac` (`luma >= 148 && relChroma < 0.11 && |r-b| <= 18 && |g-r| <= 14`), `darkFrac` (`luma < 45`), `skyCoolFrac` (`isSkyHue && luma >= 60`), `warmSubjectFrac` (`r > g + 12 && r > b + 20 && luma in 50...230`), `foliageFrac` (`g > r + 8 && g > b + 12 && luma in 35...200`).

Pixels are accumulated into three Gaussian-chroma-weighted `log10` luma pools with **asymmetric** hue exclusions:

```text
Luma (0..255):
0        18        45        90       95             160       215      248  253 255
|---------|---------|---------|--------|--------------|---------|--------|----|---|
          [========== inSh ===========]  (no hue exclusions!)
                    [============== inMid ======================]  (!sky, !warm, !paleSkyWater)
                                                      [======== inHigh =======]  (!sky, !paleSkyHi; mx<253)
          sigma=0.18          sigma=0.18                        sigma=0.20
```

| Pool | Predicate / Exclusions | Purpose |
| --- | --- | --- |
| `sumSh` | `luma in 18...95`, `sigma = 0.18` (no hue exclusions) | Shadow WB & crossover baseline (`shFrac >= 0.015`). |
| `sumMid` / `sumMidNoCyan` | `luma in 45...215`, `sigma = 0.18`; `!isSkyHue` (`b > r + 20 && g > r + 10`) AND `!isWarmChroma` (`r > b + 28 && relChroma > 0.36 && luma >= 45`); `NoCyan` also excludes `isPaleSkyWater` (`b > r + 8 && g > r + 6 && luma >= 90`) | Midtone WB free of blue sky, warm foliage/subjects (keeping mild-tungsten walls at `relChroma ~ 0.27`), and pale-cyan lake reflections. |
| `sumHi` / `sumHiNoCyan` | `luma in 160...248 && mx < 253`, `sigma = 0.20`; `!isSkyHue` **only** (never `isWarmChroma`); `NoCyan` also excludes `isPaleSkyHi` (`b > r + 8 && g > r + 6`) | Highlight WB free of blue sky and pale-cyan horizon bands. |

```mermaid
flowchart TD
    Mid["Midtone WB Pool"] --> M1{"skyCoolFrac >= 0.04 AND midNoCyanFrac >= 0.04?"}
    M1 -- "Yes" --> MidNC["sumMidNoCyan"]
    M1 -- "No" --> M2{"sumMidW * invSamples >= 0.04?"}
    M2 -- "Yes" --> MidClean["sumMid (!sky, !warm)"]
    M2 -- "No" --> MidAll["Fallback: sumMidAll"]

    Hi["Highlight WB Pool"] --> H1{"skyCoolFrac >= 0.04 AND hiNoCyanFrac >= 0.02?"}
    H1 -- "Yes" --> HiNC["sumHiNoCyan"]
    H1 -- "No" --> H2{"sumHiW * invSamples >= 0.02?"}
    H2 -- "Yes" --> HiClean["sumHi (!sky only)"]
    H2 -- "No" --> HiAll["Fallback: sumHiAll"]

    MidNC --> Valid{"midValid (>=0.02) & highValid (>=0.008)?"}
    MidClean --> Valid
    MidAll --> Valid
    HiNC --> Valid
    HiClean --> Valid
    HiAll --> Valid

    Valid -- "Both valid" --> Blend["0.80 * midCast + 0.20 * hiCast"]
    Valid -- "Mid only" --> UseMid["Use midCast"]
    Valid -- "Hi only" --> UseHi["Use hiCast"]
    Valid -- "Neither" --> MedFB["0.5 * zeroCenteredLog10(r50,g50,b50), wbConf = 0.15"]
    Blend --> TintKeep["If midTint < -0.003 && hiTint > 0.002: cctAxis*(0.80*midCct+0.20*hiCct) + tintAxis*midTint"]
```

Confidence formula when mid or high pool is valid:

```text
wbConfidence = clamp(0.15, 1.0, min(1, midFrac / 0.22) * 0.70 + min(1, highFrac / 0.05) * 0.30)
```

### V1 Analytical Baseline (`AutoGrade.solve`) & Utilities

`AutoGradeWarmStart.swift` (lines 640–1137) is **not dead code**: `AutoGradeV2.swift:161-170` actively invokes `AutoGrade.solve(frames:isGrey:flavor:)` per lighting-session cluster to generate `legacyBase` (initial exposure, contrast, lights/darks/whites/blacks, saturation, and crossover warm-start). It uses convex `SceneProfile` weights with session pooling (`poolW = 0.38 - 0.23 * max(wHK, wBL)` for **contrast** `effC`, `bPoolW = 0.30 - 0.20 * max(wHK, wBL)` for **brightness** `effB`). The file also provides `weightedMedian` and residual-preserving zero-sum `snapZeroCenteredRGB` (snapping to multiples of `5` while distributing rounding residuals to maintain `r + g + b == 0`).

---

## 3. Multi-Illuminant Color Constancy

File: `Sources/PakonImageAutoGrade/ColorConstancy.swift`

`ColorConstancy.estimate(image:stats:semantic:)` fuses three linear-RGB illuminant estimators, scales to gamma-2.2 `log10` (`* 1 / 2.2`), optionally blends reliable neutral `FrameStats`, and computes McCamy CCT / Krystek Duv and illuminant-relative zone casts **in parallel** from `fusedLog`.

```mermaid
flowchart TD
    Px["ROI Linear RGB Pixels (mx in 8..253)"] --> Mask["Skin, Sky, Warm & Pale-Cyan Water Flags"]
    Mask --> SoG["Shades of Grey (Minkowski p = 6.0, base w = 0.62)"]
    Mask --> GE["Grey Edge (1st-order grad 0.008 < maxE < 0.75, p = 4.0, base w = 0.20)"]
    Mask --> Spec["Specular Anchor (luma 182..248, relChroma < 0.24, valid >= 0.012, w = 0.18 or 0.40)"]

    SoG --> Fuse["Adaptive Fusion (drop Spec if disagree >= 0.22)"]
    GE --> Fuse
    Spec --> Fuse
    Fuse --> Scale["Scale linear log10 by 1 / 2.2"]
    Scale --> StatsBlend{"stats.wbConfidence >= 0.32?"}
    StatsBlend -- "Yes" --> Gate["Strong-illuminant gate: ||sogLog|| >= 0.095 && !hasCoolSky"]
    StatsBlend -- "No" --> Fused["fusedLog (zero-centered)"]
    Gate --> Fused
    Fused --> CCT["McCamy CCT (1800..15000K) & 97-pt Krystek (1985) UCS Duv"]
    Fused --> Zones["Zone Casts relative to fusedLog (luma 28..95 & 160..248, !isSkin)"]
```

### Pool Selection, Pale-Cyan Water Exclusion & Safeguards

- **Concrete-as-Skin Guard:** When Vision reports no faces (`!hasFaces || skinFraction < 0.005`), `hasNoVisionSkin` forces `isSkin = false` so sunlit concrete/sandstone is never excluded. Without a Vision skin mask, `trustSkinExclusion` requires `skinFrac <= 0.35`.
- **Warm Subject & Pale-Cyan Water Exclusion:**
  - `isWarmSubject = (ri > bi + 28 && ri > gi + 8 && relChroma > 0.36 && luma >= 45)` (stricter by `ri > gi + 8` than `AutoGradeWarmStart.isWarmChroma`).
  - `isPaleCyanWater = !isSky && (bi > ri + 8 && gi > ri + 6 && luma >= 90 && relChroma >= 0.08)` — added in V3.6 so single-frame lake reflections do not inject a spurious `+G` bias (`G = -5` magenta shift) into Shades of Grey or Grey Edge, while the `relChroma >= 0.08` floor keeps near-neutral cool-tinted white walls (`relChroma ~ 0.045`) in the WB pool.
  - `useBalancedPool = hasCoolSky || hasBrightNeutral`, where `hasCoolSky = skyFrac >= 0.03 || stats.skyCoolFrac >= 0.04` and `hasBrightNeutral = brightNeutralFrac >= 0.05 && ||stats.cast|| < 0.035 && sogPreLogMag < 0.095` (pre-pass non-sky SoG magnitude prevents shifted blue sky under tungsten from impersonating clouds/snow).
- **Exact Pool Fallback Order (note: SoG uses `>= 8%` fraction; Grey Edge uses `>= 24` edge pixels):**
  - When `trustSkinExclusion == true`: `BalNoCyan` (if `hasCoolSky`) → `Bal` (if `useBalancedPool`) → `Filtered` (`!sky && !skin`) → `NoSky` (`!sky`) → **`All`** (sky can leak back only if `NoSky` fails).
  - When `trustSkinExclusion == false`: `NoSkyBalNoCyan` (if `hasCoolSky`) → `NoSkyBal` (if `useBalancedPool`) → `NoSky` (`!sky`) → **`All`**.
- **Grey Edge Neighbor Checks:** Skips edge pixels if `(xNext, y)` or `(x, yNext)` is `>= 254` or flagged sky (or skin in skin-excluded pools).
- **Specular Anchor Boost:** `wSpec` increases from `0.18` to `0.40` only when `neutralMidCount == 0 && (stats?.wbConfidence ?? 0) < 0.32`.
- **`stats` Agreement Ramp & Confidence:** When `isStrongIlluminant` (`||sogLog|| >= 0.095 && !hasCoolSky`), `agree` ramps down `0.025 → 0.070`; `stWeight = min(0.90, max(0, (wbConf - 0.18) / 0.48)) * agree`. Magenta-preserving tint override (`stTint < -0.003 && sogTint > 0.001`) requires `!isStrongIlluminant && agree > 0`. Estimator confidence combines `neutralFrac/0.22 * 0.55 + specFrac/0.05 * 0.25 + (geValid ? 0.20 : 0)` modulated by `0.55 + 0.45 * max(0.35, 1 - ||sogVec - geVec|| * 1.4)`.
- **Zone Casts:** Computed *after* `CCT`/`Duv` from `fusedLog` using `!isSkin` candidates: shadow (`luma 28..95`, `!isSky`, `sigma = 0.050`, valid `>= 0.015`) and highlight (`luma 160..248`, `sigma = 0.060`, prefers `!isSky` when `hiW * invTotal >= 0.015`, falling back to `hiAll`, valid `>= 0.008`).
- **Stats-Only Fallback:** `ColorConstancy.estimate(from: FrameStats)` provides a fallback overload when no `ImageU8` is passed.

### Orthogonal CCT / Tint Plane & `MoodMode` Adaptation

```text
                +G (Green tint)
                ^  tintBasis = (-1/sqrt(6), +2/sqrt(6), -1/sqrt(6))
                |
                |     * cast = cctProj * cctBasis + tintProj * tintBasis
                |
  Cool (Blue) <-+-----------------> Warm (Red / Tungsten)
  (-cctBasis)   |                   cctBasis = (+1/sqrt(2), 0, -1/sqrt(2))
                |
                v
                -G (Magenta tint)
```

| `MoodMode` | `cctAdaptationFactor` (R↔B) | `tintAdaptationFactor` (G↔M) | Effect |
| --- | ---: | ---: | --- |
| `.neutral` | `1.00` | `1.00` | Full neutralization of both temperature and tint. |
| `.natural` (fixed app default) | `0.72` | `0.85` | Removes green/magenta casts decisively while preserving subtle scene warmth. |
| `.preserveMood` | `0.38` | `0.60` | Retains golden-hour / candlelight warmth while taming tint shifts. |
| `.exactMatch` | `0.00` | `0.00` | Zero adaptation; preserves raw scanned cast. |

> **UI Note:** Starting in V3.6, `MoodMode` and `AutoGradeScope` controls have been removed from the toolbar, Settings, and Ring-Around UI to keep Auto Grade predictable and uncluttered (app always runs `.natural` / `.all`). Both types remain in `PakonImageContracts` for tests and backward-compatible `Codable` decoding.

---

## 4. Film Physics & Emulsion Aging

Files: `Sources/PakonImageAutoGrade/FilmPhysics.swift`, `Sources/PakonImageCore/ProdTable.swift`

`FilmPhysicsInput` carries **already-resolved** `filmStockName: String?` and `nominalISO: UInt32?` (raw DX product/generation lookup runs upstream via `ProdTable.lookup` in `RollExporter`, `ScannerScanPipeline`, and `WorkDirIndexStore`).

### Upstream DX Code Resolution (`ProdTable.swift`)

`ProdTable.lookup` guards `Int(generation) < speeds.count && speeds[Int(generation)] != 0`. Zero-speed legacy entries (like `#95 KODAK ROYAL GOLD 135`) fall through three tiers:
1. `modernGenerationFallbacks`: `(95, 7) → "Kodak UltraMax 400" (ISO 400)`, `(95, 11) → "Kodak Ektar 100" (ISO 100)` (skips `pythonTitle` casing).
2. `modernFallbacks`: any other product `95` zero-speed generation → `"Kodak Ektar 100" (ISO 100)`.
3. Post-processing applies `labelFixes` typo patches, `pythonTitle` casing, and automatic ISO suffix appending.

### Classification Precedence & Emulsion Priors

Precedence: **`.bwNegative` > `.reversalSlide` > `.experimental` > `.ecn2CinemaNegative` > `.c41ColorNegative`**. `isTungsten` matches `500t / 800t / 200t / 320t / 160t / tungsten` on any non-B&W stock.

| Class / Stock Pattern | `contrastPriorScale` | `saturationPriorOffset` | `preferredLabLook` | Aging Zero-Drift Base (`dmin`) |
| --- | ---: | ---: | --- | --- |
| `.c41ColorNegative` (default) | `1.00` | `0.00` | `fallbackFlavor.labLookKind` | `meanNorm >= 0.44`, `R/G in [1.15, 1.90]`, `B/G in [0.50, 0.96]` |
| C-41: `portra` / `400h` / `pro400h` | `0.95` | `0.00` | `.noritsu` | Same C-41 mask bounds |
| C-41: `ektar` | `1.06` | `+0.60` | `.frontier` | Same C-41 mask bounds |
| C-41: `superia` / `ultramax` | `1.02` | `+0.25` | `.pakon` | Same C-41 mask bounds |
| C-41: `gold` / `colorplus` | `1.00` | `+0.10` | `.pakon` | Same C-41 mask bounds |
| `.ecn2CinemaNegative` | `0.86` | `-0.20` | `.ecn2Cinema` | Same C-41/ECN-2 mask bounds; tungsten targets `3200K` |
| `.bwNegative` | `1.05` | `0.00` | `.none` | `meanNorm >= 0.55`, `R/G ≈ B/G ≈ 1.0` |
| `.reversalSlide` | `1.08` | `+0.10` | `.pakon` *(overridden to `.none` by `SlideAutoGrade` / `AutoGradeV2`)* | `meanNorm >= 0.68`, `R/G ≈ B/G ≈ 1.0` |
| `.experimental` | `0.96` | `0.00` | `.nlp` | `meanNorm >= 0.35`, `maskDrift = 0`, `fogDrop <= 0.8` |

> *(Note: a stale comment at `FilmPhysics.swift:200-201` mentions `R/G [1.20, 1.85], B/G [0.52, 0.90]`, but the executed code on lines 202–204 uses `[1.15, 1.90]` and `[0.50, 0.96]`.)*

```mermaid
flowchart TD
    Dmin{"Non-sentinel dmin? (not [1, 1, 1] or <= 0)"}
    Dmin -- "Yes" --> Score["agingScore = 0.62 * fogDrop + 0.38 * maskDrift"]
    Dmin -- "No" --> Zero["agingScore = 0.0"]
    Score --> Lift{"agingScore > 0.15 AND y02 > 18 AND span < 175?"}
    Lift -- "Yes" --> Bump["agingScore = min(1, agingScore + 0.12)"]
    Lift -- "No" --> Thresh
    Bump --> Thresh{"agingScore >= 0.30 AND (C-41 OR ECN-2)?"}
    Thresh -- "Yes" --> Prior["Apply aging hi/sh crossover priors + contrastScale = min(1.12, scale + 0.08*sev)"]
    Thresh -- "No" --> IsoCap
    Zero --> IsoCap{"ISO >= 800 AND non-B&W?"}
    IsoCap -- "Yes" --> CapIso["contrastScale = min(contrastScale, 0.96)"]
    IsoCap -- "No" --> Floor
    Prior --> Floor["thinNegativeNoiseFloor = ageTerm + isoTerm + thinTerm"]
    CapIso --> Floor
    Floor --> Safe["maxSafeShadowLift = clamp(35, 120, 120 - 80 * clamp(floor, 0, 1))"]
```

- **Noise floor terms:** `ageTerm = 0.45 * agingScore`; `isoTerm = 0.40` (`>= 1600`), `0.25` (`>= 800`), `0.10` (`>= 400`); `thinTerm = smoothstep(95, 55, y50) * smoothstep(22, 6, y05) * 0.45`. Effective minimum of `maxSafeShadowLift` is `40` (the `35` lower clamp is unreachable).
- **EV Shift:** `evShift = clamp(-4.0, 4.0, log2(lin(y50 / 255) / lin(targetMid / 255)))` (default `targetMid = 136.0`).

---

## 5. Roll Lighting-Session Graph

File: `Sources/PakonImageAutoGrade/RollSessionGraph.swift`

`RollSessionGraph.cluster` groups compatible frames so WB and crossover estimates pool cleanly across consistent light without smearing tungsten shots into daylight shots.

```mermaid
flowchart TD
    In["Sorted FrameNodes (index, stats, illuminant, evShift, semantic)"]
    Bypass{"enabled AND count > 1?"}
    Single["Single Cluster (all nodes)"]
    Greedy["Seed-Node Greedy Pass (compare vs cluster[0]; thresh = 1.25; color mean-cast drift <= 0.10)"]
    Refine["1-Pass Medoid Refinement (nearest medoid by ||dCast|| + 0.05*|dEV|; hardSplit only, fallback = initial cluster)"]
    Pool["Anchor Selection + Weighted-Median WB + Residual Crossover Pooling"]

    In --> Bypass
    Bypass -- "No" --> Single --> Pool
    Bypass -- "Yes" --> Greedy --> Refine --> Pool
```

### Distance Metrics, Hard Splits & Visual Provider

- **Color Distance:** `d = (illumDist / 0.075) + (evDist / 2.8) + (visDist != nil ? 0.22 * visDist / 0.50 : 0)`.
  - 4 Hard splits: `illumDist > 0.085 || cctRatio > 1.38 || evDist > 3.0 || (visDist > 0.90 && illumDist > 0.07)`.
- **B&W Distance:** `d = evDist / 1.35`; if `visDist != nil`, `d = 0.65 * (evDist / 1.35) + 0.35 * (visDist / 0.35)`. Hard splits: `evDist > 2.4 || visDist > 0.72`.
- **Visual Distance Provider:** Thread-safe `NSLock`-guarded `RollSessionGraph.featureDistanceProvider` (installed by `PakonImageVision` so this module stays Vision-free), with cosine-distance fallback `1 - cosSim` on `sessionEmbedding`.

```text
Color Distance Space (2D slice: illuminant delta vs EV delta)

  EV |       x (f05, +3.5 EV vs anchor)   <- hard split (evDist > 3.0)
     |
     |   +---[ Session 0 ]---+          +---[ Session 1 ]---+
     |   |  (f01)   (f02)*   |          |  (f08)*   (f09)   |
     |   |     (f03)         |   gap    |     (f10)         |
     |   +-------------------+  >0.085  +-------------------+
     +--------------------------------------------------------> log10 illum
         Daylight (~5500K)              Tungsten (~3000K)
         * = chosen anchor
```

### Anchor Scoring & Residual Pooling

```text
evTerm = 1 - min(|evShift|, 3) / 3
aesthetics = semantic?.aestheticsScore ?? 0.5
neutral = brightNeutralFrac > 0.02 ? 1 : 0
smudgePenalty = (smudgeConfidence > 0.5) ? 0.25 : 0.0
score = 0.45 * confidence + 0.25 * evTerm + 0.20 * aesthetics + 0.10 * neutral - smudgePenalty
```

- Ties break by earliest frame index. User-pinned anchors blend **60% pinned anchor / 40% confidence-weighted session median**.
- Component-wise `weightedMedian` (re-zero-centered) computes session WB; residual crossover pools only frames with `highlightConfidence > 0.05` / `shadowConfidence > 0.10`, subtracting **each frame's own `logCast`** first.
- `lightingLabel` CCT buckets: `<3500K` Tungsten, `<4400K` Warm Indoor, `<5100K` Warm Daylight, `<6300K` Daylight, `<7800K` Overcast, `>=7800K` Cool Shade.

---

## 6. Scene Descriptors & Flavor Profiles

Files: `Sources/PakonImageAutoGrade/SceneDescriptors.swift`, `Sources/PakonImageAutoGrade/AutoGradeProfiles.swift`

`SceneDescriptors.analyzeScene` computes four continuous smoothstep weights (`wHK`, `wBL`, `wLK`, `wFH`) rather than brittle hard cliffs, and `poolSceneProfiles` blends `wHK` and `wLK` **30% toward the session median**.

```text
Smoothstep Transition Curve:  t = clamp((x - e0)/(e1 - e0), 0, 1);  s(t) = t^2 * (3 - 2t)

Weight
 1.0 |                     .--------
     |                  .-'
 0.5 |               .-'
     |            .-'
 0.0 |-----------'
     +----------+----------+--------> metric x
                e0         e1
```

- **`wHK` (High-Key):** `max(primaryHK, secondaryHK)` with `snowOrCloudFraction` boost (`0.35 * ss(0.18, 0.50) * ss(125, 160, y50)`) and face/subject damping (`0.55 * ss(160, 125, y50)`).
- **`wBL` (Backlit):** Combines:
  - Vision subject-surround luma gap (`mask > 0.5` vs `mask < 0.2`, `subjectLumaGap` `42 → 95`, `y95` `192 → 230`, `subjMeanY` `170 → 115`), modulated by `snowCloudDamp` (`0.35 → 0.65`) when cross-suppressing `wHK`.
  - **Two orthogonal half-frame splits:** `grad = max(|upperMean - lowerMean|, |leftMean - rightMean|)` over a fixed 6% inset ROI (fallback `max(0, upperHalfMeanY - lowerHalfMeanY)` when `image == nil`).
  - Histogram bimodality (`wBimodal`, scaled `0.85`).
- **`wLK` (Low-Key):** `ss(94, 68, y50) * ss(0.28, 0.46, darkFrac) * (1 - 0.85*wBL) * (1 - 0.9*wHK)`, multiplied by `0.60` when `hasFaces == true`.
- **`wFH` (Flat/Hazy):** `ss(178, 138, span) * ss(0.14, 0.04, darkFrac)` damped by `1 - 0.75 * (wHK, wBL, wLK)`.
- **`buildSceneProfile`:** `hkDarks` in `[-35, -15]`, `contrastScale` clamped `[0.42, 1.0]`, `maxContrastCap` active only when `max(wHK, wBL, wLK) >= 0.35`, discrete `SceneKind` defaults to `.standard` if `bestW < 0.45`.

### Complete `FlavorProfile` Table (`AutoGradeProfiles.swift`)

| Flavor | `targetMid` | `targetWhite` | `targetBlack` | `hiCeiling` | `brightGain` | `warmBias` (R/G/B) | `hiBias` / `shBias` | `lights` / `darks` / `whites` / `blacks` | `targetSpan` | `baseContrastBoost` / `maxContrast` | `baseSat` | `vivid` / `muted` |
| --- | ---: | ---: | ---: | ---: | ---: | --- | --- | --- | ---: | --- | ---: | --- |
| `.pakon` | `139` | `235` | `6.0` | `244` | `475` | `(+8, 0, -8)` | `(0,0,0)` / `(0,0,0)` | `-10 / -4 / -8 / -6` | `228` | `+10 / 155` | `2` | `0.44 / 0.27` |
| `.frontier` | `136` | `238` | `5.0` | `247` | `470` | `(+10, 0, -10)` | `(+4,0,-4)` / `(0,0,0)` | `-12 / -12 / 0 / -12` | `236` | `+42 / 175` | `2` | `0.48 / 0.30` |
| `.noritsu` | `144` | `236` | `7.5` | `245` | `485` | `(+8, 0, -8)` | `(0,0,0)` / `(0,0,0)` | `-10 / +4 / -8 / 0` | `224` | `-5 / 130` | `1` | `0.42 / 0.23` |
| `.nlp` | `144` | `226` | `3.5` | `235` | `475` | `(+8, 0, -8)` | `(0,0,0)` / `(0,0,0)` | `-16 / 0 / -18 / -4` | `218` | `-20 / 140` | `1` | `0.45 / 0.26` |
| `.carmencita` | `144` | `232` | `9.0` | `242` | `490` | `(+14, 0, -14)` | `(+6,0,-6)` / `(+2,0,-2)` | `-10 / 0 / -10 / 0` | `218` | `0 / 135` | `2` | `0.46 / 0.26` |
| `.ecn2` | `135` | `229` | `9.0` | `242` | `465` | `(+8, 0, -8)` | `(+8,0,-8)` / `(-6,0,+6)` | `-14 / +2 / -10 / 0` | `222` | `-5 / 125` | `1` | `0.44 / 0.25` |

---

## 7. Analytical Warm-Start, Daylight Ramp & Magenta-Shadow Guard

File: `Sources/PakonImageAutoGrade/AutoGradeV2.swift`

`AutoGrade.solveV2` conditions the session-pooled illuminant, checks `MoodMode`, applies warm-start gains (`WB: 1100/220`, `Hi: 920/90/7`, `Sh: 420*0.25/25/8`), avoids double-stacking creative biases with `LabLookDNA`, and folds `TasteBias` safely into `TargetSpec`.

```mermaid
flowchart TD
    Size{"sessionSize > 1?"}
    Size -- "Yes" --> Pool["Session Blend (poolW in 0.28..0.84, relaxed on lighting shifts)"]
    Size -- "No" --> Single["Single-Frame Damp (0.85 * (0.45 + 0.55 * conf))"]
    Pool --> MoodGate{"!effectiveGrey AND (mood == .natural OR .preserveMood)?"}
    Single --> MoodGate
    MoodGate -- "No (.neutral/.exactMatch/B&W)" --> Mag
    MoodGate -- "Yes" --> Tung{"isTungstenBalanced AND warm?"}
    Tung -- "Yes" --> TungYes["Target ~3200K (cctScale down to 0.35), full tint"]
    Tung -- "No" --> Day["Daylight Ramp (effCCT 4800K..5400K + warmProj unclamp)"]
    TungYes --> Mag
    Day --> Mag{"hasConfirmedMagentaShadows?"}
    Mag -- "Yes" --> MagGuard["Clamp 0 < cast.y < 0.012 tintProj <= 0"]
    Mag -- "No" --> Adapt["ColorConstancy.applyMoodAdaptation"]
    MagGuard --> Adapt
    Adapt --> WarmBias["flavorWarmFactor (LabLook: 0 except .noritsu=0.25; no LabLook: .nlp=0, .pakon=0.5, else 1.0) * neutralFogDamp"]
    WarmBias --> Split["skipFlavorSplitTone when LabLook matches (.ecn2/.frontier/.carmencita)"]
    Split --> ShCap["Shadow Crossover Cap (frameMaxShadowGreen = 5, or 15 on 4+ strong magenta / 3+ aged magenta)"]
```

### Daylight Warmth Ramp (Two Independent Factors)

In `.natural` and `.preserveMood` (skipped in `.neutral` and `.exactMatch`):

```text
Factor A (CCT ramp):  t = clamp((effCCT - 4800) / 600, 0, 1)
  baseCctScale
   1.00 |----.
   0.72 |     '------------  std floorFactor = 0.72
   0.55 |     '------------  if warmSubjectFrac >= 0.28
        +----+----+--------> effCCT (K)
           4800 5400

Factor B (strong-warm unclamp):  strongWarmT = clamp((warmProj - 0.018) / 0.022, 0, 1)
  cctScale
   1.00 |                 .------  full correction for strong orange casts
   base |----------------'
        +----------------+------+--> warmProj (log10 R-B projection)
                       0.018  0.040
```

- **Confirmed Magenta-Shadow Guard:** Triggered when `(shadowCast.y < -0.024 && shadowCast.x > 0.015 && shadowConfidence >= 0.20)` OR `(sessionSize >= 3 && sessionShRes.y < -0.008 && sessionShRes.x > 0.005)`. Prevents `guardedCast` from drifting green and floors **`shEffMix` (the measured magenta shadow cast, `y < 0`)** to at least `x >= 0.012, y <= -0.014` before zero-centering (so `-shEffMix * 420` pushes positive green; note `minMagFloor.z = 0.002` is unused before zero-centering).
- **`frameMaxShadowGreen`:** `15` when `(sessionSize >= 4 && sessionShRes.y < -0.055)` (no aging required) OR `(sessionSize >= 3 && sessionShRes.y < -0.035 && agingScore >= 0.35)`; otherwise `5`.
- **V3.6 / V3.7 Shadow Detail vs. True-Black Separation:**
  - For `.nlp` (`!effectiveGrey && !isSlide && s.y02 <= targetBlack + 12.0 && s.y25 in 10...70`), `estPostY25` cooperates with `LabLookDNA.nlp`'s `blackPin` + open-shadow curve by adding a smooth boost `openBoost = 14.0 - 6.0 * clamp(max(bBL, bLK) / 0.45, 0, 1)` (capped at `82.0`, plus `6.0 * bBL` when `hasFaces`). For non-NLP flavors, `estPostY25` only pulls `s.y25` downward when `s.y02 > targetBlack + 4.0 && (s.y25 > 65.0 || s.y02 > targetBlack + 12.0)`, and preserves `s.y25` on already-dark shadow frames (`s.y25 in 12...55`).
  - `colorDarksLower`: driven by `FlavorProfile.darksLower` (`.nlp` = `-5`, `.noritsu`/`.ecn2`/`.carmencita` = `-20`, `.pakon` = `-25`, `.frontier` = `-35`); `colorBlacksUpper`: driven by `FlavorProfile.maxBlacksLift` (capped by `min(30, maxDarkLift)`; `.carmencita` = `10`, others = `0`).
  - `colorDarksUpperBase`: `45` (`backlitWeight >= 0.45 && hasSkin`), `30` (`.nlp` — since `blackPin = 1.38` + `blacks <= 0` + asymmetric `wBlk = 3.2` keep pure blacks anchored at true black), `20` (dark/backlit/low-key no-face for non-Frontier/non-NLP; `15` for `.frontier`), or `25` (standard), capped by `framePhysics.maxSafeShadowLift`.
- **V3.6 Face-Only `subjectMinL`:** `hasFaces` requires `semantic.hasFaces == true && semantic.skinFraction >= 0.015`. `subjectMinL = 0.42` only when `hasFaces`; `0.0` otherwise (never lifts dark jackets, hair, or silhouettes via Vision's generic `subjectMask`).
- **Contrast Prior Note:** V2 overrides `FlavorProfile.baseContrastBoost` with restrained RA-4 LUT `preferredContrast` targets (`.nlp: -15`, `.noritsu/.ecn2: -10`, `.pakon/.carmencita: 0`, `.frontier: +25`), while `AutoGradeWarmStart` and `LabDirectorTools` still read `p.baseContrastBoost`.
- **`TasteBias` Folding:** Inside `solveV2` (`useClosedLoop == true`), all `TasteBias` offsets fold into `TargetSpec` (divisors: `1200` brightness, `1400` lights/darks, `1600` whites/blacks, `1100` RGB, `2100` hiRGB, `1860` shRGB, `0.025` chroma; expanding contrast to `-180...260` and sat to `-5...5`) and `ClosedLoopSolver.solve` receives `tasteBias: nil` so safety rails remain active. When `useClosedLoop == false`, `applyTasteBiasAndClamp` applies offsets post-hoc.
- **Additional Warm-Start Details:** Daylight highlight warm-cast damping (`1 - 0.78 * t`, `< 0.012` deadzone), Vision face-only backlit lift (`+15` brightness & darks), ECN-2 contrast scaling, and `effectiveGrey` `bwGradeParameters` path inside `solveV2`.

---

## 8. Oklab Color Space & Print-Paper `LabLookDNA`

Files: `Sources/PakonImageAutoGrade/Oklab.swift`, `Sources/PakonImageContracts/LabLookDNA.swift`

`Oklab.swift` implements Ottosson sRGB↔LMS↔Oklab matrices (`Accelerate` `vvcbrtf` batch path for `n >= 64`), `softShoulder` / 10-step binary-search `softGamutClipOklab` / `softGamutMapLinear`, `skinLocusWeight`, `skyLocusWeight`, and exact parity with `PakonImageColour`'s live RPD shader.

```mermaid
flowchart LR
    In["Sample (postPfdRpd or linearToPseudoRPD: 1550 + log2(c/0.184)*155)"]
    User["Oklab.applyRpdUser (contrastSlope around 1550 + global offsets)"]
    Zone["Oklab.applyZoneAdjustRPD (lights/darks/whites/blacks/hiCol/shCol)"]
    OutMap["rpd.srgb52.u8 LUT -> srgbToLinear (fallback: sample.linear * exp2(dR/155), 0 if rpdOut <= 0.5)"]
    DNA["LabLookDNA.applyLinearSrgb (D50 XYZ -> CIE L*a*b* -> D50 XYZ -> lin sRGB)"]
    OkBase["Oklab.linearToOklab -> labBase (Stages 1 & 2)"]
    Vib["Oklab.applyVibrancePunch -> labSat (Stages 3 & 4)"]

    In --> User --> Zone --> OutMap --> DNA --> OkBase --> Vib
```

### Exact RPD Zone-Weight Masks (`Oklab.swift:355-374`)

High-zone masks are **monotonic steps** staying `1.0` through `4095`; low-zone masks heavily **overlap** (`blacks` and `darks` both start at `1.0`):

```text
High Masks (monotonic / shelf)                  Low Masks (overlapping)
1.0 |            .----------- wHi (1350..2250)  1.0 |------.  wSh (1 - ss(850..1750))
    |         .-'     .------ wWht (1600..2300)     |---.   '-.
0.5 |       .'      .'   .--- wHiCol (2350..3100)   |    '-.   '-.  wBlk (1 - ss(750..1400))
    |     .'      .'   .'     tapers 1.0 -> 0.5     |  /\   '-.   '-.  wShCol (wSh * ss(450..900))
0.0 |----'-------'----'------------------------>    |-'  '-----'-----'------------------------>
    0   1350  1600  2250 2350    3100     4095      0  450  750 850  1400 1750            4095
```

- Negative `lights` 2-stage mask: `0.40 * ss(1300..2200) + 0.60 * ss(1850..3350)`.
- Negative `whites` 2-stage mask: `0.35 * ss(1600..2350) + 0.65 * ss(2000..3300)`.
- `softHighlightStep` compresses positive increments past knee `3200` toward ceiling `4095`.

### `LabLookDNA` Transform & Presets (`LabLookDNA.swift`)

Monotonic lightness mapping `t` in `[0, 1]` pinning `0 -> 0` and `1 -> 1`:

```text
applyToneL(t) = t - contrast * sin(2 * pi * t) / (2 * pi) + toe * t * (1 - t)^2 - shoulder * t^2 * (1 - t) + midLift * 4 * t * (1 - t) - blackPin * t * (1 - t) * exp(-t / 0.055)
```

The localized `blackPin` term pulls Kodak's RA-4 LUT black floor (`sRGB 2..7`, `t ~ 0.02`) cleanly down toward true black while decaying exponentially before `sRGB 20..65` shadow detail so `toe` / `contrast` / `midLift` can open lower shadows without lifting pure black.

Chromatic stages apply `blackSafe`/`paperSafe` edge tapers, zoned `shMask`/`midMask`/`hiMask` crossovers, vibrance-weighted `chromaScale` (`1 / (1 + (c/48)^2)`), `skinPeachA/B` around `50°` (`cosSkin` `0.84 → 0.97`, nonzero across `+17.1°..+82.9°`), `greenTwist` (Quadrant II), `cyanSkyShift` rotation + `+8%` high-L sky chroma recovery (Quadrant III), and `redPurityBoost` (`1.0` on `a*`, `0.45` on `b*`).

| Preset | `contrast` | `toe` | `shoulder` | `midLift` | `blackPin` | `sh (a, b)` | `mid (a, b)` | `hi (a, b)` | `chromaScale` | `skinPeach (a, b)` | `greenTwist` | `cyanSkyShift` | `redPurityBoost` |
| --- | ---: | ---: | ---: | ---: | ---: | --- | --- | --- | ---: | --- | ---: | ---: | ---: |
| `.pakon` | `-0.16` | `+0.06` | `+0.18` | `+0.018` | `0.70` | `(-0.1, 0.0)` | `(-0.1, +0.4)` | `(0.0, +0.4)` | `+0.12` | `(+0.4, +0.5)` | `0.00` | `0.22` | `0.14` |
| `.frontier` | `+0.06` | `-0.02` | `+0.12` | `0.000` | `0.00` | `(-0.7, -0.8)` | `(+0.5, +1.8)` | `(+0.1, +0.5)` | `+0.14` | `(+0.5, +0.8)` | `+0.06` | `0.20` | `0.15` |
| `.noritsu` | `-0.18` | `+0.14` | `+0.14` | `+0.025` | `0.00` | `(+0.3, +0.5)` | `(+0.5, +0.7)` | `(+0.2, +0.3)` | `+0.06` | `(+1.1, +0.9)` | `-0.02` | `0.15` | `0.08` |
| `.nlp` | `-0.28` | `+0.18` | `+0.36` | `+0.045` | `1.38` | `(0.0, 0.0)` | `(-0.2, 0.0)` | `(-0.2, -0.2)` | `+0.08` | `(+0.3, +0.4)` | `+0.01` | `0.16` | `0.10` |
| `.carmencita` | `-0.14` | `+0.10` | `+0.23` | `+0.022` | `0.00` | `(+0.1, +1.1)` | `(+0.4, +2.4)` | `(+0.5, +1.6)` | `+0.08` | `(+0.8, +1.0)` | `+0.01` | `0.14` | `0.10` | *(+ `highlightChromaRolloff: 0.22`, `skinHueShiftRad: 0.045`)*
| `.ecn2Cinema` | `-0.16` | `+0.12` | `+0.24` | `+0.010` | `0.00` | `(-2.4, -3.0)` | `(+0.1, +0.3)` | `(+1.4, +2.4)` | `-0.05` | `(+0.6, +0.7)` | `-0.04` | `0.00` | `0.06` |

### `redPurityBoost` vs. Skin Hue Angles (`LabLookDNA.swift:109-156`)

```text
CIE a*b* Hue Angle (atan2(b*, a*))

 -14.0°      +2.9°               +17.1°      +33.0°     +42.9°  +45°   +50°    +65°    +82.9°
---|-----------|-------------------|-----------|----------|------|------|------|------|--->
   [..ramp up..][===== plateau 1.0 ===========][.ramp dn.]       [= Fitzpatrick core =]
   (exact atan(-0.25..0.93) support: -14.0°..+42.9°)
                                   [............ LabLookDNA skinW nonzero ............]
```

*(Note: `LabLookDNA.swift:154`'s comment mentions `-8.5°`, but `atan(0.05) = +2.9°` (`redPurityBoost` block lines `152–162`). Zero overlap holds against the `45°..65°` Fitzpatrick core; the soft `skinW` tail overlaps `-14.0°..+42.9°` across `+17.1°..+42.9°`.)*

**`Oklab.applyVibrancePunch`:** When `saturation > 0`, applies neutral gate, highlight roll-off, vibrance roll-off, positive-boost skin attenuation (`a * (1 + boost * (1 - 0.32 * skinW))`, `b * (1 + boost * (1 - 0.14 * skinW))`), and subtractive dye darkening (`L -= dC * 0.24 * lMask`). When `saturation < 0`, applies uniform linear desaturation `max(0, 1 + 0.16 * s)` with no skin/neutral/highlight guard or `L` darkening.

---

## 9. Closed-Loop Coordinate-Descent Solver & Stage 6.5

Files: `Sources/PakonImageAutoGrade/ClosedLoopSolver.swift`, `Sources/PakonImageAutoGrade/AutoGradeV2.swift`

`ClosedLoopSolver.solve` optimizes a grid of ROI sample pixels (`stride = ceil(sqrt(totalROI / 144))`, typically `~144` pixels with `reserveCapacity(maxSamples + 32)`; stats-only fallback synthesizes `22` pixels via `samplePixels(fromStats:)`). Neutral color targets use three pure-achromatic probes (`mid = 0.465`, `high = 0.80`, `shadow = 0.24`) evaluated with color-only adjusts so tone/sat edits never trigger WB seesaws.

```mermaid
flowchart TD
    Init["Warm-Start Init (zero-reset only if maxToneDeltaFromInitial == nil & worse than zero)"]
    S1["Stage 1: Color & Crossover (wb steps: 35,20,10,5; cross steps: 25,15,10,5)"]
    S2["Stage 2: Tone (tone steps: 40,20,10,5; endpt steps: 35,20,10,5)"]
    S3["Stage 3: Decoupled Saturation (non-sky gamut guard 6%/14%; s=3: 2%/5%)"]
    S4{"allowTone AND allowPostSatTonePolish AND sat != 0?"}
    S4Run["Stage 4: Post-Sat Tone Polish (brightness, lights at steps 10, 5 using labSat.L)"]
    Diag["buildFrameDiagnosis (note: runs BEFORE Stage 6.5)"]
    S65["Stage 6.5 Roll Post-Pass (useSessionGraph AND all/toneOnly; runs even if useClosedLoop == false)"]

    Init --> S1 --> S2 --> S3 --> S4
    S4 -- "Yes" --> S4Run --> Diag --> S65
    S4 -- "No" --> Diag --> S65
```

### Step Schedule, Search Bounds & Loss Weights

Each of the 4 multi-scale passes optimizes the same parameter set (up to 2 inner sweeps per pass) using `(tone, endpt, wb, cross)`: `(40, 35, 35, 25) → (20, 20, 20, 15) → (10, 10, 10, 10) → (5, 5, 5, 5)`. Chromatic moves explore 6 zero-sum directions: `(±1, ∓1, 0)`, `(±1, 0, ∓1)`, `(0, ±1, ∓1)`. `ClosedLoopSolver` hard limits are `RGB ±240`, `hiRGB ±150`, and `brightness ±260`; `TargetSpec` defaults are `lights -260...220`, `whites -240...220`, `blacks -220...200`, `shRGB ±130` (tightened by `AutoGradeV2` color mode to `lights -95...45`, `whites -100...55`, `blacks -85...0`, `shRGB ±25`).

- **Stage 1 (Color & Crossover):**
  - `wb` mid-probe: `48.0 * (0.45 + 0.55 * wbConf) * dAB^2`; `hi` crossover: `30.0 * (0.4 + 0.6 * hiConf) * dHi^2`; `sh` crossover: `26.0 * (0.4 + 0.6 * shConf) * dSh^2`. Skips `hi`/`sh` moves when both target and init are zero.
  - `lowConfGuard` tapers `colorClipSum` from `2.5` at `wbConf <= 0.18` to `0.0` at `>= 0.35`.
  - **Skin-hue loss:** `4.0 * (skinHueErrSum / skinWSum)` (`skinWeight`-weighted mean of `excess^2 + driftExcess^2 + 4 * clipSkin^2`; `±0.21 rad` deadzone around `50°`, `0.09 rad` drift deadzone, skin clip guard `pred.L > 0.90 && orig.L < 0.86`). **`strongGlobalShift`** is a **`Bool`** (`simd_length(target.targetNeutralShiftAB) > 0.010`) that zeroes `driftExcess = 0.0` so strong global WB shifts are not blocked by skin-drift regularization.
- **Stage 2 (Tone):**
  - 5 Oklab `L` quantiles with **V3.6 asymmetric black-anchor weight**: `eMid` (`2.6`), `eWht` (`2.4`), `eBlk` (**`3.2` when `p02 > targetBlackL`, else `1.8`**), `eHi` (`1.3`), `eSh` (`1.1`).
  - Highlight overflow `10.0 * ov^2` (knee `2300/220` for exact RPD, `0.96` linear); shadow crush `8.0 * (0.016 - L)^2` when `orig.L > 0.065`.
  - **V3.6 skin-first `subjectMinL`:** Accumulates `skinLSum/skinLWSum` separately from `subjLSum/subjWSum`; uses skin when `skinLWSum > 0.5`, and falls back to `subjectWeight` **only when `!target.protectSkin`** (so small-face portraits never lift dark clothing via `subjectMask`). Penalty reduced to **`1.4 * (under^2 + over^2)`** against `[subjectMinL, 0.88]`.
  - Contrast prior: `0.045 * ((contrast - prefC) / 100)^2`; L2 regularization: `0.000018 * contrastRegularization`.
  - `maxToneDeltaFromInitial`: `nil` when `postPfdRpd != nil`, else `75` (B&W) or `95` (color).
- **Stage 3 (Saturation):** `14.0 * eC^2 + 0.30 * newNonSkyClip + 0.12 * severeClip + 0.04 * skyBlowout + 0.0028 * (s - effPref)^2`. Caps at `0` if `preSatC85 > 0.185`; allows `s = 3` only when `preSatC85 < targetChroma85 - 0.045` and clip `<= 2%/5%`. (`AutoGradeV2` caps `maxSat = 1` upstream on fog/overcast frames where `c85 < 0.14 || brightNeutralFrac >= 0.20`.)
- **Stage 4 (Post-Sat Tone Polish):** Same quantile loss evaluated on `detailed.labSat.L` plus `0.30 * outOfGamutFrac` (`epsilon = 1e-3`) to compensate Helmholtz-Kohlrausch darkening.
- **Stage 6.5 (Session Tone Consistency):** For non-extreme frames (`max(wBL, wHK, wLK) < 0.55`) in sessions with `>= 2` frames, pulls `contrast` **25%** toward the `max(0.2, conf)`-weighted session median and `brightness` **20%** toward the EV-adjusted median (`brightness + evShift * 120.0`). *Note:* `buildFrameDiagnosis` runs **before** Stage 6.5, so diagnosis summaries and `residualDeltaE` reflect pre-Stage-6.5 values.

### V3.7 Per-Flavor Default Solver Bounds (`AutoGradeV2.swift`)

*(Pre-stock-prior, pre-fog, pre-`.exactMatch`, and pre-`TasteBias` defaults.)*

| Flavor | `contrastRange` | `preferredContrast` | `darksLower` | `baseC85` | `prefSat` | `satRange` |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| `.pakon` | `-50...70` | `0` | `-25` | `0.158` | `2` (`1` if `c85 > 0.34`) | `-1...2` |
| `.frontier` | `-30...110` | `+25` | `-35` | `0.174` | `2` | `-1...2` |
| `.noritsu` | `-60...55` | `-10` | `-20` | `0.142` | `1` | `-1...2` |
| `.nlp` | `-50...25` | `-15` | `-5` | `0.158` | `2` (`1` if `c85 > 0.34`) | `-1...2` |
| `.carmencita` | `-50...65` | `0` | `-20` | `0.155` | `2` (`1` if `c85 > 0.34`) | `-1...2` |
| `.ecn2` | `-60...50` | `-10` | `-20` | `0.125` | `1` | `-1...1` |
| B&W (`effectiveGrey`) | `-60...240` | `nil` (free) | `-180` | `0.000` | `0` | `0...0` |

### `RpdOutputCurve` (Kodak RA-4 LUT vs. Linear Density)

Settings exposes **Color Pipeline → Negative Output Curve** (`RpdOutputCurve`):
- **`.kodakRA4` (Default):** Uses Kodak's `rpd.srgb52.u8` print-paper LUT (`clipKnee = 2300.0` in `ClosedLoopSolver`) and `rpd.pf`-backed `ICC.adjustedTable`.
- **`.linearDensity`:** Uses `RpdLinearTable.shared` (52³ scene-linear RPD curve, `pivotRpd = 1550`, `pivotLin = 0.184`, `rpdPerStop = 215`, `blackFloorRpd = 540`, C¹ shoulder knee `0.72`, row-normalized Kodak RPD primary matrix; `clipKnee = 2650.0`) and `ICC.adjustedTableFromSrgbBase` (bypassing `rpd.pf`). For `.linearDensity` color solves, `AutoGradeV2` widens the upper contrast bound to `max(p.contrastRange.upperBound, flavor == .frontier ? 130 : 95)` and raises `preferredContrast` (`.nlp: 0`, `.noritsu/.ecn2: +5`, `.pakon/.carmencita: +15`, `.frontier: +40`) to match the flatter base curve.

---

## 10. Specialized Solvers: B&W Zone System & Reversal Slide

Files: `Sources/PakonImageAutoGrade/BWZoneSystem.swift`, `Sources/PakonImageAutoGrade/SlideAutoGrade.swift`

```mermaid
flowchart TD
    Mode["Scanner Film Mode (RollManager+AutoGrade)"] --> G{"film.isGrey?"}
    G -- "Yes" --> BW["BWZoneSystem.solve (strictly zeroes RGB, sat, hiRGB, shRGB)"]
    G -- "No" --> S{"film == .slide?"}
    S -- "Yes" --> SL["SlideAutoGrade.solve (per-frame CP filter, Dmax safe)"]
    S -- "No" --> V2["AutoGrade.solveV2 (closed-loop + LabLookDNA)"]
```

### B&W Zone System (`BWZoneSystem.swift`)

Maps active-ROI luma into Ansel Adams Zone bands (anchors: Zone I `p02`, Zone III `p12`, Zone V `p50`, Zone VIII `p95`; piecewise-CDF fallback from `FrameStats`):

```text
Luma:  0            63  64         114 115  140 141        198 199         255
       |--- 0..II ---|  |--- III..IV ---| |-V-| |--- VI..VII ---| |-- VIII..X --|
        deep black &     textured shadow   mid   bright values &   delicate hi &
       barely textured   & dark tones      grey  light skin        specular white
```

| `BWGrade` | `baseContrast` | `targetSpan` | `contrast` Range | `Z3 / Z5 / Z8` | `white / black` | `lights / darks / whites / blacks` | `brightGain` | Toning Hint |
| --- | ---: | ---: | --- | --- | --- | --- | ---: | --- |
| `.soft15` | `-35` | `212` | `-95...90` | `66 / 132 / 216` | `228 / 18` | `-24 / +32 / -22 / +24` | `455` | `Tone.none` |
| `.classic25` | `+42` | `238` | `-60...190` | `46 / 128 / 226` | `236 / 6` | `-10 / -8 / 0 / -14` | `475` | `Tone.none` |
| `.punch35` | `+130` | `252` | `10...265` | `38 / 124 / 234` | `242 / 5` | `+16 / -36 / +34 / -42` | `485` | `Tone.none` |
| `.highKey` | `-12` | `204` | `-80...115` | `80 / 158 / 236` | `244 / 22` | `+30 / +54 / +20 / +36` | `505` | `Tone.none` |
| `.seleniumSplit` | `+86` | `248` | `-25...230` | `44 / 130 / 229` | `239 / 7` | `-6 / -18 / +12 / -28` | `480` | `Tone.cold` |

- `moodDamp`: `.neutral = 1.0`, `.natural = 0.88`, `.preserveMood = 0.62`, `.exactMatch = 0.0` (feedback floor `0.35`).
- Contrast stretch uses factor `420`; `slopeApprox` projects zones around pivot `124`. Zone V placement: `2.2 * log10(targetV / max(estZ5, 16)) * brightGain` capped against `246` highlight ceiling.
- Feedback gains: `darks 1.45` (`-200...180`), `lights 1.65` (`-220...180`), `blacks 2.8` (`-180...140`), `whites 2.4` (`-180...150`), `brightness` `-180...240`. Non-tonal scopes short-circuit to empty `Result()`. *(Unlike `solveV2(effectiveGrey: true)`, `BWZoneSystem.solve` is purely analytical and never runs `ClosedLoopSolver`.)*

### Reversal Slide Solver (`SlideAutoGrade.swift`)

Strictly **per-frame** (does not invoke `ColorConstancy` or session WB pooling). Uses Kodak subtractive CP filtration (`scale = 42.0`, zero-based, capped at `25`: `-corrR → +C`, `-corrG → +M`, `-corrB → +Y`) and linear CCT heuristic `clamp(2200, 12000, 5500 - 14000 * (castR - castB))`.

- **Slider Gains & Limits:** `RGB 820 / ±110`, `hiRGB 1350 / ±60`, `shRGB 700 / ±55`, `contrast -35...50`, `brightness -85...85`, `lights -110...50`, `darks -60...45`, `whites -90...45`, `blacks -10...35` when `y02 <= 12` (safety lift `15 * toneDamp` only if `y02 <= 2`, plus `tasteBias?.blacksOffset`) or `-60...35` when `y02 > 12`, `saturation -2...2`.
- **`filmAgingScore`** (`uvCyanCast*5.2 + magentaDyeShift*4.5 + crossoverMag*2.8 + fadedDmax*0.45`) is **diagnostic-only**.

---

## 11. Live Integration, Concurrency & Safety Invariants

Caller: `Sources/PakonCore/RollManager+AutoGrade.swift` (2,520 lines)

```mermaid
sequenceDiagram
    participant UI as SwiftUI / User Action
    participant RM as RollManager (@MainActor)
    participant PQ as previewQueue (1 seq or 2..6 workers)
    participant TD as Task.detached (userInitiated)
    participant AG as PakonImageAutoGrade

    UI->>RM: autoGradeSelectedFrames (gen N)
    RM->>PQ: Extract ImageU8 (+ postPfdRpd only if !isGrey && !isSlide) + AutoGrade.analyze
    PQ->>TD: Spawn unstructured Task.detached off MainActor
    opt useVision == true
        TD->>TD: Vision TaskGroup (max 4) -> [Int: SemanticFrameContext]
    end
    TD->>AG: Dispatch film.isGrey -> BW / film == .slide -> Slide / else solveV2
    AG-->>TD: SolveOutputV2 (or [Int: AutoGradeResultV2] + buildSessionSummary)
    TD-->>RM: MainActor.run (guard rollSessionGen, counter.current() == gen, previewer === prev, boxes[idx] == expectedBox)
    RM->>UI: applyAutoGradeOutputV2 + pushAdjustUndo + statusText
```

### Additional `RollManager+AutoGrade` Subsystems

- **Simplified UI (V3.6):** Scope and Mood controls are removed from `AutoGradeControlsView`, `SettingsView`, `AdjustView` (`⇧A`), `PakonApp` command menus, and Ring-Around; `AutoGradeStore` fixes `scope = .all` and `moodMode = .natural`, and neither `autoGradeSelectedFrames` nor Lab Director mutates them (retaining `SettingsStore` `Codable` compatibility).
- **Anchor Pinning & Propagation:** `toggleAnchorFrame` and `propagateAnchorToSession` propagate relative deltas from `autoGrade.lastResults[index]` (or direct copy if ungraded).
- **Personal Lab Tech (`TasteProfileStore`):** `recordTasteFeedbackForSelectedFrames` / `recordTasteFeedbackForAutoGradedRoll` deduplicated per `rollSessionGen` via `recordedTasteAdjusts`; stock key resolved via `dxFilmOverride → meta?.dx?.name → film.name`.
- **Ring-Around Sheet:** `openRingAroundSheet` / `applyRingAroundCandidate` generate progressive comparisons across the 6 Flavors (with `useLabLookDNA: enableLabLookDNA` on color negatives, `.none` on slides) or 5 B&W Paper Grades (mood variants removed in V3.6).
- **Lab Director & Vision Hooks:** `CachedMetrics` feeds `PakonImageLabDirector` (deterministic parser or async Apple Intelligence `FoundationModels` with `64×48` live telemetry, `512px` Vision downscale, per-session chaining, and Before/After compare); `VisionFeaturePrintProvider.install()` (called in `RollManager.swift:675`) registers `RollSessionGraph.featureDistanceProvider`; `tapToBalanceRegion` and `autoOrient` (dihedral flip parity) run through `PakonImageVision`.

### Safety Invariants & Caveats

1. **Range Clamps (and Grid Exceptions):** `ClosedLoopSolver.clampHardSafety` enforces **`±500`** for tone/RGB sliders and **`-5...5`** for saturation (slides `-2...2`, B&W `0`). Most solver paths snap to multiples of `5`, with three documented `±1` exceptions: `applyTasteBiasAndClamp` (`zeroSumInts` steps by `±1`), `shadowGreen` cap redistribution (`excess / 2` splits odd `5` into `+2`/`+3`, e.g. `(-8, 5, 3)`), and `TasteBias.contrastOffset` range clamping.
2. **Zero-Sum Chromatic Edits:** `red + green + blue == 0`, `highlightRed + highlightGreen + highlightBlue == 0`, and `shadowRed + shadowGreen + shadowBlue == 0` are preserved after snapping and `frameMaxShadowGreen` clamping.
3. **`AutoGradeScope` Gating:** Inside `PakonImageAutoGrade`, non-targeted fields are **zeroed out** in `AutoGrade.Result`. Preserving existing slider values for non-targeted fields happens in the caller (`RollManager.applyAutoGradeOutputV2`).
4. **Monochrome Isolation:** B&W frames strictly zero all RGB, saturation, and crossover channels and force `labLook = .none`.
5. **Determinism Caveat:** Math has no randomness or wall-clock dependencies, **but** outputs depend on: (a) mutable global static `RollSessionGraph.featureDistanceProvider` when installed by `VisionFeaturePrintProvider`, (b) presence of `postPfdRpd` (switches LUT path and `maxToneDeltaFromInitial`), and (c) bundle availability of `ClosedLoopSolver.cachedRpdTable` (`rpd.srgb52.u8`).
