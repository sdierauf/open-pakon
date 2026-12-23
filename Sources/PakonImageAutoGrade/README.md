# `PakonImageAutoGrade` — Auto-Grading Engine Architecture & Color Science

`PakonImageAutoGrade` is OpenPakon's headless, deterministic auto-grading engine for film scans (C-41 color negative, ECN-2 cinema negative, B&W negative, and E-6/Kodachrome reversal slide). It consumes decoded thumbnails, optional exact `postPfdRpd` render planes, film metadata (`dmin`, DX code, stock/ISO), and optional Vision semantic hints, and emits reproducible slider adjustments (`AutoGrade.Result`), an optional print-paper `LabLookKind` (`LabLookDNA`), and a structured human-readable diagnosis.

> **Source Location:** `Sources/PakonImageAutoGrade/` (7,359 lines across 12 Swift files; Swift 5 language mode; links `Accelerate`, depends on `PakonImageCore` and `PakonImageContracts`).

---

## High-Level Overview

### Module Boundary & Collaborators

```mermaid
flowchart LR
    Decode["PakonImageDecode & PakonImageCore (ProdTable, ImageTypes)"]
    Colour["PakonImageColour (Balance.swift, Colour.swift, ICC.swift)"]
    Vision["PakonImageVision (VisionSemantics, FeaturePrint)"]
    Contracts["PakonImageContracts (AutoGradeContracts, LabLookDNA)"]
    Auto["PakonImageAutoGrade (This Module)"]
    Core["PakonCore (RollManager+AutoGrade, TasteProfileStore)"]

    Decode --> Colour
    Decode --> Auto
    Contracts --> Auto
    Contracts --> Colour
    Vision --> Core
    Colour --> Core
    Auto --> Core
```

| File | Lines | Responsibility |
| --- | ---: | --- |
| `ActiveFrameROI.swift` | 217 | Detects dark/bright rebate and border strips so frame statistics ignore sprocket edges. |
| `AutoGradeProfiles.swift` | 162 | Defines the 6 `FlavorProfile` targets (`.pakon`, `.frontier`, `.noritsu`, `.nlp`, `.carmencita`, `.ecn2`). |
| `AutoGradeWarmStart.swift` | 1,137 | Histogram/percentile analysis, sky/warm exclusion pools, shadow/mid/highlight WB stats, and V1 analytical warm-start solver. |
| `ColorConstancy.swift` | 738 | Multi-illuminant estimator (Shades of Grey, Grey Edge, Specular Anchor), Krystek Duv & McCamy CCT, zone casts, and `MoodMode` orthogonal adaptation. |
| `FilmPhysics.swift` | 318 | Emulsion classification, DX/stock priors, non-sentinel `dmin` aging/base-fog detection, crossover priors, thin-negative noise floor, and EV shift. |
| `RollSessionGraph.swift` | 389 | Greedy centroid-medoid clustering across illuminant, EV, and optional Vision FeaturePrint; anchor scoring and residual crossover pooling. |
| `SceneDescriptors.swift` | 348 | Continuous smoothstep scene weights (`highKey`, `backlit`, `lowKey`, `flatHazy`) and session-level pooling. |
| `Oklab.swift` | 538 | Fast Oklab/sRGB conversions, skin-locus weighting, exact RPD-domain `applyZoneAdjustRPD`, vibrance punch, and subtractive dye darkening. |
| `ClosedLoopSolver.swift` | 1,413 | 4-stage coordinate-descent optimizer over ROI sample pixels (real `rpd.srgb52.u8` LUT or pseudo-RPD) matching the live render math including `LabLookDNA`. |
| `AutoGradeV2.swift` | 1,121 | Orchestrates the end-to-end V2 pipeline, daylight warmth ramp, confirmed magenta-shadow guards, `TasteBias` folding, and Stage 6.5 session tone consistency. |
| `BWZoneSystem.swift` | 560 | Monochrome Ansel Adams Zone 0–X analyzer and 5-grade solver (`.soft15`, `.classic25`, `.punch35`, `.highKey`, `.seleniumSplit`). |
| `SlideAutoGrade.swift` | 418 | Reversal film solver with Kodak subtractive CP filtration (`+C/+M/+Y`), UV/cyan veil aging, highlight-first protection, and `Dmax` preservation. |

### Coordinate Spaces

| Space | Representation | Used By | Conversion / Scale |
| --- | --- | --- | --- |
| Raw Pakon RPD | `Float32` density-like plane (`postPfdRpd`) | `Balance.swift`, `Oklab.applyZoneAdjustRPD`, `ClosedLoopSolver` | `rpdPerStop = 155.0`, `pivotLinear = 0.184` (`Colour.contrastPivot = 1550`) |
| 8-bit sRGB | `ImageU8` (`0...255`) | `ActiveFrameROI`, `AutoGradeWarmStart`, `BWZoneSystem`, `SlideAutoGrade` | `luma = (54*R + 183*G + 19*B) >> 8` |
| Linear sRGB | `SIMD3<Float>` (`0...1`) | `ColorConstancy`, `FilmPhysics.estimateEVShift`, `LabLookDNA` | Piecewise sRGB transfer (`Oklab.srgbToLinear`); Minkowski casts scaled by `1 / 2.2` to match gamma-domain `log10` |
| Zero-Sum Log10 Cast | `SIMD3<Double>` (`r + g + b == 0`) | `AutoGradeWarmStart`, `ColorConstancy`, `RollSessionGraph`, `AutoGradeV2` | Orthonormal basis: `cctBasis = (1/sqrt(2), 0, -1/sqrt(2))`, `tintBasis = (-1/sqrt(6), 2/sqrt(6), -1/sqrt(6))` |
| CIE `L*a*b*` (D50) | `L*` in `[0, 100]`, `a*, b*` in `[-128, 127]` | `LabLookDNA` (shared with `ICC.swift`) | Exact D50 XYZ matrices matching `ICC.d50M` / `ICC.d50Inv` |
| Oklab | `L` in `[0, 1]`, `a, b` chromatic | `Oklab`, `ColorConstancy` skin locus, `ClosedLoopSolver` | Perceptually uniform Euclidean distance (`deltaE`) and skin hue angle (~`50°`) |
| Slider Space | `Int32` multiples of `5` (sat `1`) | `AutoGrade.Result` | Hard clamps: tone/RGB `±500`, saturation `-5...5` |

### End-to-End V2 Pipeline

```mermaid
flowchart TD
    In["Roll Frames (ImageU8, optional postPfdRpd, dmin, DX, VisionHints)"]
    Dispatch{"Emulsion Dispatch"}
    BW["BWZoneSystem.solve (Zones 0-X, RGB/Sat zeroed)"]
    Slide["SlideAutoGrade.solve (CP Filter, Dmax safe)"]
    Upstream["Upstream Balance.swift (SCP zero-pivot + Dmin check + SBA)"]
    ROI["1. ActiveFrameROI (trim film rebate)"]
    Stats["2. FrameStats (histograms, sky/warm pools)"]
    CC["3. ColorConstancy (SoG + GreyEdge + Specular + CCT/Duv)"]
    Phys["4. FilmPhysics (emulsion class, dmin aging, noise floor)"]
    Scene["5. SceneDescriptors (continuous smoothstep weights)"]
    Graph["6. RollSessionGraph (cluster, anchor, residual crossover)"]
    Warm["7. Analytical Warm-Start (daylight ramp, magenta-shadow guard)"]
    Loop["8. ClosedLoopSolver (4-stage Oklab + LabLookDNA)"]
    S65["9. Stage 6.5 Session Tone Consistency"]
    Out["AutoGradeResultV2 (Result + LabLookKind + Diagnosis)"]

    In --> Dispatch
    Dispatch -- "isGrey" --> BW --> Out
    Dispatch -- "isSlide" --> Slide --> Out
    Dispatch -- "Color Negative" --> Upstream --> ROI --> Stats --> CC --> Graph
    Stats --> Phys --> Warm
    Stats --> Scene --> Graph
    Graph --> Warm --> Loop --> S65 --> Out
```

---

## 1. Upstream Conditioning & Active ROI Detection

Files: `Sources/PakonImageColour/Balance.swift`, `Sources/PakonImageCore/ProdTable.swift`, `Sources/PakonImageAutoGrade/ActiveFrameROI.swift`

Before `PakonImageAutoGrade` sees an 8-bit preview, `Balance.swift` performs roll-level negative conditioning in RPD space. `RollEnv.init` defaults to **`useFalloff = false`** (no synthetic SUC edge darkening). `nativeSceneBalance` applies a roll-wide zero-pivot IRLS chroma-weighted **`scpGain`** (clamped `0.72...1.38`, `prop = 0.85`), then evaluates **`validSceneDmin`** *post-`scpGain`* so a healthy C-41 orange mask is never double-counted:

- `healthyBaseFloor = max(baseTargetRpd, 860.0)`
- `spreadWeight` floor `320.0`, `compWeight` scale `0.22`, nudge clamped `0.97...1.03`
- Per-frame SBA: `targetMidRpd = 1565.0`, `hiCap = 2090.0`, `expStrength = 0.50`, `colStrength = 0.28`, `expShift` in `[-260, 300]`, `colShift` in `[-110, 110]`

Inside `PakonImageAutoGrade`, `ActiveFrameROI.detectActiveROI` strips black film borders and blown scanner edges before any histogram or color constancy pass reads pixels.

```mermaid
flowchart LR
    Start["Full Frame (cols x rows)"] --> Scan["Scan each edge inward from 0.02 to maxTrim (0.22)"]
    Scan --> Check{"stdDev < 7.0 AND (mean < 16.0 OR mean > 242.0)?"}
    Check -- "Yes (Border Line)" --> Advance["Continue inward (up to 64 samples/line)"]
    Check -- "No (2 consecutive lines)" --> Cross{"Border crossed defaultInset (0.06)?"}
    Cross -- "Yes" --> Trim["Trim edge to border + 2 px"]
    Cross -- "No" --> Default["Keep default 0.06 inset"]
    Trim --> Guard["Guarantee active span >= 56% per axis"]
    Default --> Guard
```

### ROI Trim Geometry Illustration

```text
+--------------------------------------------------+
|         dark/white film rebate (border)          |  <- scanned 0.02..0.22
|   +------------------------------------------+   |
|   | . . . defaultInset = 0.06 (6%) . . . . . |   |  <- if border crosses 0.06,
|   | .  +--------------------------------+  . |   |     trim +2 px past border
|   | .  |                                |  . |   |
|   | .  |   Active Frame ROI             |  . |   |  <- guaranteed >= 56%
|   | .  |   (>= 56% width x >= 56% height)| . |   |     of full width & height
|   | .  |                                |  . |   |
|   | .  +--------------------------------+  . |   |
|   +------------------------------------------+   |
+--------------------------------------------------+
```

---

## 2. Frame Statistics & Exclusion Pools

File: `Sources/PakonImageAutoGrade/AutoGradeWarmStart.swift`

`AutoGrade.analyze(image:)` computes luma, RGB, and chroma histograms (`yHist`, `rHist`, `gHist`, `bHist`, `cHist`) over the active ROI, extracting percentiles (`y01...y99`, `r50/g50/b50`, `r98/g98/b98`, `c50/c85`), scene coverage fractions (`brightNeutralFrac`, `darkFrac`, `skyCoolFrac`, `warmSubjectFrac`, `foliageFrac`), and spatial mean luma (`upper/lower/centerMeanY`).

To prevent blue skies, warm autumn foliage, or pale-cyan lake reflections from poisoning white balance, pixels are sorted into three Gaussian-chroma-weighted luma pools with explicit hue exclusions:

```text
Luma (0..255):
0        18        45        90       95             160       215      248  253 255
|---------|---------|---------|--------|--------------|---------|--------|----|---|
          [========== inSh ===========]
                    [============== inMid ======================]
                                                      [======== inHigh =======]
          sigma=0.18          sigma=0.18                        sigma=0.20 (mx<253)
```

| Exclusion Rule | Predicate | Purpose |
| --- | --- | --- |
| `isSkyHue` | `b > r + 20 && g > r + 10` | Drops saturated blue sky pixels from neutral WB pools. |
| `isWarmChroma` | `r > b + 28 && relChroma > 0.36 && luma >= 45` | Drops warm foliage/subjects while keeping mild-tungsten walls (`relChroma ~ 0.27`). |
| `isPaleSkyWater` | `b > r + 8 && g > r + 6 && luma >= 90` | Excludes pale-cyan lake reflections and bright haze from midtone WB stats. |
| `isPaleSkyHi` | `b > r + 8 && g > r + 6` | Excludes pale-cyan horizon bands from highlight WB stats. |

```mermaid
flowchart TD
    Mid["Midtone WB Pool"] --> M1{"skyCoolFrac >= 0.04 AND midNoCyanFrac >= 0.04?"}
    M1 -- "Yes" --> MidNoCyan["Use sumMidNoCyan"]
    M1 -- "No" --> M2{"sumMid weight >= 0.04?"}
    M2 -- "Yes" --> MidClean["Use sumMid (no sky/warm)"]
    M2 -- "No" --> MidAll["Fallback: sumMidAll"]

    Hi["Highlight WB Pool"] --> H1{"skyCoolFrac >= 0.04 AND hiNoCyanFrac >= 0.02?"}
    H1 -- "Yes" --> HiNoCyan["Use sumHiNoCyan"]
    H1 -- "No" --> H2{"sumHi weight >= 0.02?"}
    H2 -- "Yes" --> HiClean["Use sumHi (no sky/warm)"]
    H2 -- "No" --> HiAll["Fallback: sumHiAll"]

    MidNoCyan --> Blend["0.80 * midCast + 0.20 * hiCast"]
    MidClean --> Blend
    MidAll --> Blend
    HiNoCyan --> Blend
    HiClean --> Blend
    HiAll --> Blend
    Blend --> TintKeep["Preserve midTint if midTint < -0.003 AND hiTint > 0.002"]
```

Confidence is computed as:

```text
wbConfidence = clamp(0.15, 1.0, min(1, midFrac / 0.22) * 0.70 + min(1, highFrac / 0.05) * 0.30)
```

---

## 3. Multi-Illuminant Color Constancy

File: `Sources/PakonImageAutoGrade/ColorConstancy.swift`

`ColorConstancy.estimate(image:stats:semantic:)` fuses three complementary linear-RGB illuminant estimators, converts the result to gamma-2.2 `log10` scale (`* 1 / 2.2`), optionally blends with reliable neutral `FrameStats`, and computes correlated color temperature (CCT) and Planckian tint (`Duv`).

```mermaid
flowchart TD
    Px["ROI Linear RGB Pixels (mx in 8..253)"] --> Mask["Skin & Sky Exclusion (Vision mask or Oklab skinLocusWeight > 0.45)"]
    Mask --> SoG["Shades of Grey (Minkowski p = 6.0, base w = 0.62)"]
    Mask --> GE["Grey Edge (1st-order grad 0.008 < maxE < 0.75, p = 4.0, base w = 0.20)"]
    Mask --> Spec["Specular Anchor (luma 182..248, relChroma < 0.24, valid >= 0.012, w = 0.18 or 0.40)"]

    SoG --> Fuse["Adaptive Fusion (drop Spec if disagree >= 0.22)"]
    GE --> Fuse
    Spec --> Fuse
    Fuse --> Scale["Convert linear log10 to gamma-2.2 log10 (* 1 / 2.2)"]
    Scale --> StatsBlend{"stats.wbConfidence >= 0.32?"}
    StatsBlend -- "Yes" --> Gate["Strong-illuminant gate: ||sogLog|| >= 0.095 && !hasCoolSky"]
    StatsBlend -- "No" --> Zones["Zone Casts relative to fusedLog"]
    Gate --> Zones
    Zones --> CCT["McCamy CCT (1800..15000K) & 97-pt Krystek (1985) UCS Duv"]
```

### Key Safeguards in Pool Selection

- **Concrete-as-Skin Guard:** When Vision sees no faces (`!hasFaces || skinFraction < 0.005`), `hasNoVisionSkin` forces `isSkin = false` so sunlit concrete/sandstone is never excluded as skin. Without a Vision skin mask, `trustSkinExclusion` is only true when `skinFrac <= 0.35`.
- **NoSky / NoSkyBal Fallbacks:** If heuristic skin over-fires (`> 35%`) or the fully filtered pool falls below `8%`, estimation drops cleanly to non-sky balanced (`sogNoSkyBal`/`geNoSkyBal`) or non-sky (`sogNoSky`/`geNoSky`) pools so blue sky never leaks back into Shades of Grey or Grey Edge.
- **Specular Anchor Boost:** `wSpec` increases from `0.18` to `0.40` only when `neutralMidCount == 0 && (stats?.wbConfidence ?? 0) < 0.32`, preventing false raw-grey anchors on tungsten scenes from overpowering Shades of Grey.
- **`stats` Agreement Ramp:** When `isStrongIlluminant` is true (`||sogLog|| >= 0.095 && !hasCoolSky`), `agree` ramps down linearly from `1.0` at distance `0.025` to `0.0` at `0.070`. `stWeight = min(0.90, max(0, (wbConfidence - 0.18) / 0.48)) * agree`. The magenta-preserving tint override (`stTint < -0.003 && sogTint > 0.001`) is also gated on `!isStrongIlluminant && agree > 0`.
- **Zone Crossover Relative to Global Illuminant:** Shadow (`luma 28..95`, `!isSky`, Gaussian `sigma = 0.050`) and highlight (`luma 160..248`, Gaussian `sigma = 0.060`) candidates are weighted by distance from `fusedLog` rather than raw grey, preventing heavy tungsten casts from reading shifted blue sky as a highlight crossover.

### Orthogonal CCT / Tint Plane & `MoodMode` Adaptation

All zero-sum `log10` casts (`r + g + b == 0`) decompose orthogonally before mood scaling:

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
| `.natural` | `0.72` | `0.85` | Default; removes green/magenta casts decisively while preserving subtle scene warmth. |
| `.preserveMood` | `0.38` | `0.60` | Keeps golden-hour, candlelight, and twilight mood intact while taming tint shifts. |
| `.exactMatch` | `0.00` | `0.00` | Zero adaptation; preserves raw scanned cast. |

---

## 4. Film Physics & Emulsion Aging

Files: `Sources/PakonImageAutoGrade/FilmPhysics.swift`, `Sources/PakonImageCore/ProdTable.swift`

`FilmPhysics.analyze` classifies the emulsion, resolves DX/stock priors, inspects non-sentinel `dmin` for base-fog/orange-mask drift, and bounds shadow lifting based on thin-negative noise risk.

### DX Code Fallback (`ProdTable.swift`)

`ProdTable.lookup` guards `Int(generation) < speeds.count && speeds[Int(generation)] != 0`. Legacy DX table entries with zero speed (such as `#95 KODAK ROYAL GOLD 135`) fall through to `modernGenerationFallbacks`:

| DX Code | Generation | Resolved Stock | Nominal ISO |
| ---: | ---: | --- | ---: |
| `95` | `7` | `Kodak UltraMax 400` | `400` |
| `95` | `11` | `Kodak Ektar 100` | `100` |

### Emulsion & Stock Priors

| Class / Stock Pattern | `contrastPriorScale` | `saturationPriorOffset` | `preferredLabLook` | Notes |
| --- | ---: | ---: | --- | --- |
| `.c41ColorNegative` (default) | `1.00` | `0.00` | `.pakon` | Fresh mask expectation: `R/G in [1.20, 1.85]`, `B/G in [0.52, 0.90]`, `meanNorm >= 0.44`. |
| C-41: `portra` / `400h` / `pro400h` | `0.95` | `0.00` | `.noritsu` | Soft highlight shoulder, restrained pastel chroma. |
| C-41: `ektar` | `1.06` | `+0.60` | `.frontier` | Higher contrast and vivid color prior. |
| C-41: `superia` / `ultramax` | `1.02` | `+0.25` | `.pakon` | Crisp consumer color pop. |
| C-41: `gold` / `colorplus` | `1.00` | `+0.10` | `.pakon` | Mild warm consumer negative prior. |
| `.ecn2CinemaNegative` | `0.86` | `-0.20` | `.ecn2Cinema` | Softer cinema curve; tungsten stocks (`500T`/`800T`) target `3200K`. |
| `.bwNegative` | `1.05` | `0.00` | `.none` | Dispatches to `BWZoneSystem`. |
| `.reversalSlide` | `1.08` | `+0.10` | `.none` | Dispatches to `SlideAutoGrade`. |
| `.experimental` | `0.96` | `0.00` | `.pakon` | Redscale/cross-process/lo-fi tolerance. |

```mermaid
flowchart TD
    Dmin{"Non-sentinel dmin? (not [1, 1, 1] or non-positive)"}
    Dmin -- "Yes" --> Score["agingScore = 0.62 * fogDrop + 0.38 * maskDrift"]
    Dmin -- "No" --> Zero["agingScore = 0.0"]
    Score --> Lift{"agingScore > 0.15 AND y02 > 18 AND span < 175?"}
    Lift -- "Yes" --> Bump["agingScore += 0.12"]
    Lift -- "No" --> Thresh
    Bump --> Thresh{"agingScore >= 0.30?"}
    Thresh -- "Yes" --> Prior["Apply aging highlight/shadow crossover priors"]
    Thresh -- "No" --> Floor
    Zero --> Floor["thinNegativeNoiseFloor = ageTerm + isoTerm + thinTerm"]
    Prior --> Floor
    Floor --> Cap["maxSafeShadowLift = clamp(35, 120, 120 - 80 * floor)"]
```

EV shift estimation (`estimateEVShift`) compares median linear luma to `targetMidLuma` (`136.0` default):

```text
evShift = clamp(-4.0, 4.0, log2(lin(y50 / 255) / lin(targetMid / 255)))
```

---

## 5. Roll Lighting-Session Graph

File: `Sources/PakonImageAutoGrade/RollSessionGraph.swift`

Film rolls contain runs of shots made under the same light mixed with indoor/outdoor transitions. `RollSessionGraph.cluster` groups compatible frames so WB and crossover estimates pool cleanly without smearing tungsten shots into daylight shots.

```mermaid
sequenceDiagram
    participant Frames as FrameNodes (illum, ev, Vision)
    participant Dist as Pairwise Distance
    participant Clust as Greedy Centroid-Medoid
    participant Refine as 1-Pass Median Refinement
    participant Anchor as Anchor & Residual Pool

    Frames->>Dist: Color: illumDist/0.075 + evDist/2.8 + (0.22*visDist/0.50)
    Note over Dist: Hard splits: illumDist > 0.085 OR cctRatio > 1.38 OR evDist > 3.0
    Note over Dist: B&W: evDist/1.35 (hard > 2.4 OR visDist > 0.72)
    Dist->>Clust: Merge if distance <= 1.25 AND mean-cast drift <= 0.10
    Clust->>Refine: Reassign each node to nearest cluster median
    Refine->>Anchor: Score candidates & pool residual crossover
```

### Cluster Merge & Anchor Scoring Illustration

```text
Color Distance Space (2D slice: illuminant delta vs EV delta)

  EV |       x (f05, outdoor +2 EV)      <- hard split if evDist > 3.0
     |
     |   +---[ Session 0 ]---+          +---[ Session 1 ]---+
     |   |  (f01)   (f02)*   |          |  (f08)*   (f09)   |
     |   |     (f03)         |   gap    |     (f10)         |
     |   +-------------------+  >0.085  +-------------------+
     +--------------------------------------------------------> log10 illum
         Daylight (~5500K)              Tungsten (~3000K)
         * = chosen anchor
```

**Anchor Selection Score:**

```text
score = 0.45 * confidence + 0.25 * evTerm + 0.20 * aesthetics + 0.10 * neutral - 0.25 * smudgePenalty
```

- When a user pins an anchor frame, `pooledCast` blends **60% pinned anchor / 40% confidence-weighted session median**.
- Residual highlight and shadow crossover vectors subtract **each frame's own `logCast`** before pooling, preventing a warm-cast frame from corrupting another frame's crossover offset.

---

## 6. Scene Descriptors & Flavor Profiles

Files: `Sources/PakonImageAutoGrade/SceneDescriptors.swift`, `Sources/PakonImageAutoGrade/AutoGradeProfiles.swift`

Rather than hard `if/else` cliffs that jump when a frame crosses a single percentile threshold, `SceneDescriptors` computes four continuous smoothstep weights: `highKeyWeight` (`wHK`), `backlitWeight` (`wBL`), `lowKeyWeight` (`wLK`), and `flatHazyWeight` (`wFH`).

- `wBL` combines Vision subject-surround luma gap, an orientation-invariant 4-quadrant luma gradient, and histogram bimodality.
- `poolSceneProfiles` blends `wHK` and `wLK` **30% toward the session median** so neighboring frames in a bright snow or dark concert sequence share consistent tonal intent.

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

### Complete `FlavorProfile` Table (`AutoGradeProfiles.swift`)

| Flavor | `targetMid` | `targetWhite` | `targetBlack` | `hiCeiling` | `brightGain` | `warmBias` (R/G/B) | `hiBias` / `shBias` | `lights` / `darks` / `whites` / `blacks` | `targetSpan` | `baseContrastBoost` / `maxContrast` | `baseSat` | `vivid` / `muted` |
| --- | ---: | ---: | ---: | ---: | ---: | --- | --- | --- | ---: | --- | ---: | --- |
| `.pakon` | `139` | `235` | `6.0` | `244` | `475` | `(+8, 0, -8)` | `(0,0,0)` / `(0,0,0)` | `-10 / -4 / -8 / -6` | `228` | `+10 / 155` | `2` | `0.44 / 0.27` |
| `.frontier` | `136` | `238` | `5.0` | `247` | `470` | `(+10, 0, -10)` | `(+4,0,-4)` / `(0,0,0)` | `-12 / -12 / 0 / -12` | `236` | `+42 / 175` | `2` | `0.48 / 0.30` |
| `.noritsu` | `144` | `236` | `7.5` | `245` | `485` | `(+8, 0, -8)` | `(0,0,0)` / `(0,0,0)` | `-10 / +4 / -8 / 0` | `224` | `-5 / 130` | `1` | `0.42 / 0.23` |
| `.nlp` | `143` | `231` | `5.0` | `239` | `475` | `(+8, 0, -8)` | `(0,0,0)` / `(0,0,0)` | `-16 / 0 / -18 / -4` | `218` | `-20 / 140` | `1` | `0.45 / 0.26` |
| `.carmencita` | `145` | `236` | `6.0` | `245` | `490` | `(+14, 0, -14)` | `(+6,0,-6)` / `(+2,0,-2)` | `-10 / 0 / -6 / -4` | `228` | `+5 / 145` | `2` | `0.46 / 0.26` |
| `.ecn2` | `135` | `229` | `9.0` | `242` | `465` | `(+8, 0, -8)` | `(+8,0,-8)` / `(-6,0,+6)` | `-14 / +2 / -10 / 0` | `222` | `-5 / 125` | `1` | `0.44 / 0.25` |

---

## 7. Analytical Warm-Start, Daylight Ramp & Magenta-Shadow Guard

File: `Sources/PakonImageAutoGrade/AutoGradeV2.swift`

Before launching the closed-loop solver, `AutoGrade.solveV2` conditions the session-pooled illuminant and builds a safe analytical warm-start:

```mermaid
flowchart TD
    Pool["Session Cast Blend (poolW in 0.28..0.84, relaxed on lighting shifts)"]
    Single["Single-Frame Damp (0.85 * (0.45 + 0.55 * conf))"]
    Tung{"isTungstenBalanced AND warm?"}
    TungYes["Target ~3200K recommendedCCTKelvin (cctScale down to 0.35), full tint"]
    Day["Daylight Ramp (effCCT 4800K to 5400K)"]
    Mag{"hasConfirmedMagentaShadows?"}
    MagGuard["Clamp 0 < cast.y < 0.012 tint projection <= 0"]
    Mood["ColorConstancy.applyMoodAdaptation"]
    WarmBias["flavorWarmFactor (0 when LabLookDNA active, except .noritsu = 0.25)"]
    Split["skipFlavorSplitTone when LabLookDNA matches flavor (.ecn2/.frontier/.carmencita)"]
    ShCap["Shadow Crossover Cap (frameMaxShadowGreen = 5, or 15 on aged magenta roll)"]

    Pool --> Tung
    Single --> Tung
    Tung -- "Yes" --> TungYes --> Mag
    Tung -- "No" --> Day --> Mag
    Mag -- "Yes" --> MagGuard --> Mood
    Mag -- "No" --> Mood
    Mood --> WarmBias --> Split --> ShCap
```

### Daylight Warmth Ramp (`4800K–5400K`)

In `.natural` and `.preserveMood`, `daylightRampT = clamp((effCCT - 4800) / 600, 0, 1)` smoothly preserves golden daylight warmth instead of cooling late-afternoon sun or autumn foliage to sterile D65, while **still neutralizing real magenta/green tint casts at 100%**:

```text
cctScale
 1.00 |----.                               .------  strongWarmT unclamps
      |     '-.                     .-----'         0.018 -> 0.040 warmProj
 0.72 |        '------------------'                 std floorFactor = 0.72
 0.55 |                           (0.55 if warmSubjectFrac >= 0.28)
      +----+----+-----------------+-------+------> effCCT / warmProj
         4800K 5400K        warmProj=0.018  0.040
```

- **Tint Deadzone:** Only dampens tint when `tintProj < 0 && abs(tintProj) < 0.006 && s.warmSubjectFrac >= 0.25` (tiny foliage noise). Larger magenta or green casts keep `tintScale = 1.0`.
- **Confirmed Magenta-Shadow Guard:** Triggered when `illum.shadowCast.y < -0.024 && illum.shadowCast.x > 0.015 && illum.shadowConfidence >= 0.20`, OR `sessionSize >= 3 && sessionShRes.y < -0.008 && sessionShRes.x > 0.005`. Prevents `guardedCast` from drifting green (`G < 0` correction) and floors shadow crossover correction to at least `minMagFloor = (0.012, -0.014, 0.002)` within `frameMaxShadowGreen`.
- **Shadow Lift Bounds:** `colorBlacksUpper = 0`. `colorDarksUpperBase` is `45` (backlit portrait with skin), `5` (dark/backlit/low-key with no faces), `20` (grounded `.pakon` landscape), or `25` (standard), further capped by `FilmPhysics.maxSafeShadowLift`.
- **`hasSkin` Determination:** Vision (`hasFaces && skinFraction >= 0.005`), otherwise `0.10 <= skinExcludedFraction <= 0.42`.

---

## 8. Oklab Color Space & Print-Paper `LabLookDNA`

Files: `Sources/PakonImageAutoGrade/Oklab.swift`, `Sources/PakonImageContracts/LabLookDNA.swift`

`Oklab.applyZoneAdjustRPD` mirrors `PakonImageColour`'s live RPD shader so the closed-loop solver evaluates exact post-adjustment pixels. `LabLookDNA` is shared directly with `ICC.swift`, keeping the solver aware of each lab preset's print-paper tone curve and dye-crossover character.

```mermaid
flowchart LR
    RPD["RPD Value (postPfdRpd or pseudo-RPD exp2(dR/155))"]
    Zone["Oklab.applyZoneAdjustRPD (lights/darks/whites/blacks/hiCol/shCol)"]
    LUT["srgb52.u8 LUT or Linear sRGB"]
    DNA["LabLookDNA.applyLinearSrgb (D50 XYZ -> CIE L*a*b* -> D50 XYZ -> lin sRGB)"]
    Vib["Oklab.applyVibrancePunch (skin guard + subtractive dye darkening)"]
    Eval["ClosedLoopSolver Oklab Target Loss"]

    RPD --> Zone --> LUT --> DNA --> Vib --> Eval
```

### RPD Zone-Weight Masks

```text
Weight
 1.0 |xxxx                 .................                  .xxxxxxxxxxx
     |    xx              .                 .               .'
 0.5 |      xx           .   lights pos      .             .   whites pos
     |        xx        .   (1350..2250)      .           .   (1600..2300)
 0.0 |          xxxxxxxx-----------------------xxxxxxxxxxx----------------> RPD
    450   750  850    1350 1400 1600 1750    2250 2300 2350   3100 3200
     |--shCol--|--blacks--|  |---darks---|       |--hiCol taper--|  ^ knee
     (0 < 450)  (750..1400)  (850..1750)          (2350..3100)    softHighlightStep
```

- Negative `lights` uses a 2-stage mask: `0.40 * (1300..2200) + 0.60 * (1850..3350)`.
- Negative `whites` uses a 2-stage mask: `0.35 * (1600..2350) + 0.65 * (2000..3300)`.

### `LabLookDNA` Tone Curve & Presets (`LabLookDNA.swift`)

Monotonic lightness mapping `t` in `[0, 1]` pinning `0 -> 0` and `1 -> 1`:

```text
applyToneL(t) = t - contrast * sin(2 * pi * t) / (2 * pi) + toe * t * (1 - t)^2 - shoulder * t^2 * (1 - t) + midLift * 4 * t * (1 - t)
```

| Preset | `contrast` | `toe` | `shoulder` | `midLift` | `sh (a, b)` | `mid (a, b)` | `hi (a, b)` | `chromaScale` | `skinPeach (a, b)` | `greenTwist` | `cyanSkyShift` | `redPurityBoost` |
| --- | ---: | ---: | ---: | ---: | --- | --- | --- | ---: | --- | ---: | ---: | ---: |
| `.pakon` | `-0.13` | `+0.04` | `+0.16` | `+0.015` | `(-0.1, 0.0)` | `(-0.1, +0.4)` | `(0.0, +0.4)` | `+0.12` | `(+0.4, +0.5)` | `0.00` | `0.22` | `0.14` |
| `.frontier` | `+0.06` | `-0.02` | `+0.12` | `0.000` | `(-0.7, -0.8)` | `(+0.5, +1.8)` | `(+0.1, +0.5)` | `+0.14` | `(+0.5, +0.8)` | `+0.06` | `0.20` | `0.15` |
| `.noritsu` | `-0.18` | `+0.14` | `+0.14` | `+0.025` | `(+0.3, +0.5)` | `(+0.5, +0.7)` | `(+0.2, +0.3)` | `+0.06` | `(+1.1, +0.9)` | `-0.02` | `0.15` | `0.08` |
| `.nlp` | `-0.14` | `-0.06` | `+0.24` | `+0.020` | `(0.0, 0.0)` | `(-0.2, 0.0)` | `(-0.2, -0.2)` | `+0.08` | `(+0.3, +0.4)` | `+0.01` | `0.16` | `0.10` |
| `.carmencita` | `-0.12` | `+0.08` | `+0.20` | `+0.022` | `(+0.3, +0.8)` | `(+1.1, +2.2)` | `(+0.6, +1.4)` | `+0.09` | `(+0.9, +1.0)` | `+0.01` | `0.14` | `0.10` |
| `.ecn2Cinema` | `-0.16` | `+0.12` | `+0.24` | `+0.010` | `(-2.4, -3.0)` | `(+0.1, +0.3)` | `(+1.4, +2.4)` | `-0.05` | `(+0.6, +0.7)` | `-0.04` | `0.00` | `0.06` |

### `redPurityBoost` vs. Fitzpatrick Skin Hue Separation

```text
CIE a*b* Hue Angle (atan2(b*, a*))

  -14°      -8.5°        0°               +33°       +43°    +50°          +65°
---|---------|-----------|-----------------|----------|--------|-------------|--->
             [==== redPurityBoost ramp ====]          ^        ^
                  ratio = b*/a* in [-0.25..0.93]    zero    Skin Locus center
                                                 overlap    (Fitzpatrick I-VI)
```

`Oklab.applyVibrancePunch` adds neutral protection, highlight roll-off, vibrance roll-off, skin protection (`-32% a`, `-14% b`), and subtractive dye darkening (`L -= dC * 0.24 * lMask`).

---

## 9. Closed-Loop Coordinate-Descent Solver & Stage 6.5

Files: `Sources/PakonImageAutoGrade/ClosedLoopSolver.swift`, `Sources/PakonImageAutoGrade/AutoGradeV2.swift`

`ClosedLoopSolver.solve` optimizes up to **144 ROI sample pixels** (evaluated through the real `rpd.srgb52.u8` LUT when `postPfdRpd` is present, or pseudo-RPD `exp2(dR / 155)` otherwise). Neutral color targets are probed on three pure-achromatic synthetic patches (`mid = 0.465`, `high = 0.80`, `shadow = 0.24`) using **color-only** adjustments so tone and saturation changes never trigger WB seesaws.

```mermaid
stateDiagram-v2
    [*] --> Stage1
    Stage1: Stage 1 — Color & Crossover (WB, hiRGB, shRGB)
    Stage2: Stage 2 — Tone (brightness, contrast, lights, darks, whites, blacks)
    Stage3: Stage 3 — Decoupled Saturation (non-sky gamut clip guard)
    Stage4: Stage 4 — Post-Sat Tone Polish (brightness, lights at steps 10, 5)
    Stage65: Stage 6.5 — Roll-Level Session Tone Consistency

    Stage1 --> Stage2: Steps (40,35,35,25)->(20,20,20,15)->(10,10,10,10)->(5,5,5,5)
    Stage2 --> Stage3: 5 quantiles weighted (2.0, 1.1, 2.6, 1.3, 2.4)
    Stage3 --> Stage4: Gamut clip guard 6%/14% (s=3: 2%/5%)
    Stage4 --> Stage65: Helmholtz-Kohlrausch compensation via labSat.L
    Stage65 --> [*]
```

### Multi-Resolution Step Schedule & Stage Details

```text
Coarse  ----->  Medium  ----->  Fine   ----->  Snap
(40,35,35,25)   (20,20,20,15)   (10,10,10,10)  (5,5,5,5)
   global          zone            detail       grid=5
```

- **Stage 1 (Color & Crossover):**
  - `lowConfGuard` tapers `colorClipSum` from `2.5` at `wbConf <= 0.18` to `0.0` at `>= 0.35`.
  - Skin-hue protection deadzone: `±0.21 rad` around `50°` (`Oklab.preferredSkinHueRadians`).
  - `strongGlobalShift > 0.010` adjusts crossover damping under strong WB shifts.
- **Stage 2 (Tone):**
  - Matches 5 Oklab `L` quantiles: `p02` (`2.0`), `p25` (`1.1`), `p50` (`2.6`), `p95` (`1.3`), `p98` (`2.4`).
  - `subjectMinL`: `0.46` when Vision detects faces; `0.36` on backlit frames with `subjectFraction > 0.08`; `0.0` otherwise.
  - `maxToneDeltaFromInitial`: `nil` (unconstrained) when exact `postPfdRpd` is present; otherwise `75` (B&W) or `95` (color).
- **Stage 3 (Decoupled Saturation):**
  - Non-sky gamut clip guard rejects saturation steps above `6%`/`14%` clipping (`2%`/`5%` at `s = 3`).
  - Fog/overcast frames (`c85 < 0.14 || brightNeutralFrac >= 0.20`) cap `maxSat` at `1`.
- **Stage 4 (Post-Sat Tone Polish):**
  - Two fine passes (`10`, `5`) on `brightness` and `lights` using post-saturation `labSat.L` to compensate the Helmholtz-Kohlrausch brightness shift of saturated colors.
- **Stage 6.5 (Session Tone Consistency):**
  - For non-extreme frames (`max(wBL, wHK, wLK) < 0.55`) in sessions with `>= 2` frames, pulls `contrast` **25%** toward the confidence-weighted session median and `brightness` **20%** toward the EV-adjusted session median.

### Per-Flavor Solver Bounds (`AutoGradeV2.swift`)

| Flavor | `contrastRange` | `preferredContrast` | `baseC85` | `prefSat` | `satRange` |
| --- | --- | --- | ---: | ---: | --- |
| `.pakon` | `-100...135` | `+10` | `0.158` | `2` (`1` if `c85 > 0.34`) | `-1...2` |
| `.frontier` | `-30...160` | `+42` | `0.174` | `2` | `-1...2` |
| `.noritsu` | `-120...110` | `-5` | `0.142` | `1` | `-1...2` |
| `.nlp` | `-140...120` | `nil` (free) | `0.158` | `2` (`1` if `c85 > 0.34`) | `-1...2` |
| `.carmencita` | `-100...125` | `+5` | `0.160` | `2` (`1` if `c85 > 0.34`) | `-1...2` |
| `.ecn2` | `-120...100` | `-5` | `0.125` | `1` | `-1...1` |
| B&W (`effectiveGrey`) | `-60...240` | `nil` (free) | `0.000` | `0` | `0...0` |

---

## 10. Specialized Solvers: B&W Zone System & Reversal Slide

Files: `Sources/PakonImageAutoGrade/BWZoneSystem.swift`, `Sources/PakonImageAutoGrade/SlideAutoGrade.swift`

```mermaid
flowchart LR
    Roll["Detected Film Type"] --> G{"isGrey / .bwNegative"}
    Roll --> S{"isSlide / .reversalSlide"}
    Roll --> C["C-41 / ECN-2 Color Neg"]

    G --> BW["BWZoneSystem (strictly zeroes RGB, sat, hiRGB, shRGB)"]
    S --> SL["SlideAutoGrade (CP filter + Dmax safe, no shoulder)"]
    C --> V2["AutoGrade.solveV2 (closed-loop + LabLookDNA)"]
```

### B&W Zone System (`BWZoneSystem.swift`)

Maps active-ROI luma into Ansel Adams Zone bands:

```text
Luma:  0            63  64         114 115  140 141        198 199         255
       |--- 0..II ---|  |--- III..IV ---| |-V-| |--- VI..VII ---| |-- VIII..X --|
        deep black &     textured shadow   mid   bright values &   delicate hi &
       barely textured   & dark tones      grey  light skin        specular white
```

| `BWGrade` | `baseContrast` | `targetSpan` | `contrast` Range | `Z3 / Z5 / Z8` Targets | `white / black` | `lights / darks / whites / blacks` | Toning Hint |
| --- | ---: | ---: | --- | --- | --- | --- | --- |
| `.soft15` | `-35` | `212` | `-95...90` | `66 / 132 / 216` | `228 / 18` | `-24 / +32 / -22 / +24` | `Tone.none` |
| `.classic25` | `+42` | `238` | `-60...190` | `46 / 128 / 226` | `236 / 6` | `-10 / -8 / 0 / -14` | `Tone.none` |
| `.punch35` | `+130` | `252` | `10...265` | `38 / 124 / 234` | `242 / 5` | `+16 / -36 / +34 / -42` | `Tone.none` |
| `.highKey` | `-12` | `204` | `-80...115` | `80 / 158 / 236` | `244 / 22` | `+30 / +54 / +20 / +36` | `Tone.none` |
| `.seleniumSplit` | `+86` | `248` | `-25...230` | `44 / 130 / 229` | `239 / 7` | `-6 / -18 / +12 / -28` | `Tone.cold` |

- Strictly zeroes all RGB, saturation, highlight crossover, and shadow crossover sliders.

### Reversal Slide Solver (`SlideAutoGrade.swift`)

Because E-6 and Kodachrome positives have no highlight shoulder and already carry projection contrast, `SlideAutoGrade` favors conservative density, highlight-first clipping protection, and `Dmax` preservation (`y02 <= 12`).

- **Kodak Subtractive CP Filtration:** Converts additive correction `(corrR, corrG, corrB)` using `scale = 42.0`, zero-basing the minimum channel and capping each filter at `25`:
  - Excess red (`-corrR`) → `+C`
  - Excess green (`-corrG`) → `+M`
  - Excess blue (`-corrB`) → `+Y`
- **Aging & UV Veil Detection:** Combines `uvCyanCast * 5.2 + magentaDyeShift * 4.5 + crossoverMag * 2.8 + fadedDmax * 0.45` (clamped `[0, 1]`).
- **Orthogonal Mood Adaptation:** Separates `R - B` (`cctScale`) and `G - (R+B)/2` (`tintScale`) so sunset/twilight slides keep atmosphere while UV/magenta shifts are corrected.
- **Highlight & `Dmax` Safety:** `lights` in `[-110, 50]`, `whites` in `[-90, 45]`, `blacks` clamped `-10...35` whenever `y02 <= 12` (only `+15` safety lift if truly crushed at `<= 2`).

---

## 11. Live Integration, Concurrency & Safety Invariants

Caller: `Sources/PakonCore/RollManager+AutoGrade.swift`

```mermaid
sequenceDiagram
    participant UI as SwiftUI / User Action
    participant RM as RollManager+AutoGrade
    participant PQ as previewQueue (2..6 workers)
    participant Vis as Vision TaskGroup (max 4)
    participant AG as PakonImageAutoGrade

    UI->>RM: Run Auto Grade (generation N)
    RM->>PQ: Extract ImageU8 thumbnails & postPfdRpd in parallel
    PQ-->>RM: Check generation == N (cancel stale runs)
    RM->>Vis: Analyze faces, skin/sky/subject masks, FeaturePrint
    Vis-->>RM: SemanticFrameContext array
    RM->>AG: Dispatch isGrey -> BWZoneSystem / isSlide -> SlideAutoGrade / else solveV2
    AG-->>RM: AutoGradeOutputV2 (Result + LabLookKind + Diagnosis)
    RM->>UI: Apply scoped edits & update diagnosis badge
```

### Hard Safety Invariants

1. **Grid & Range Clamps:** Tone and RGB sliders snap to multiples of `5` within `±500`; saturation is clamped to `-5...5` (slides `-2...2`, B&W `0`).
2. **Zero-Sum Chromatic Edits:** `red + green + blue == 0`, `highlightRed + highlightGreen + highlightBlue == 0`, and `shadowRed + shadowGreen + shadowBlue == 0` are preserved even after deadzone snapping and `frameMaxShadowGreen` clamping.
3. **`AutoGradeScope` Gating:** `.colorOnly`, `.toneOnly`, `.crossoverOnly`, `.wbOnly`, and `.all` strictly mask which fields mutate; non-targeted sliders remain untouched.
4. **Monochrome Isolation:** B&W frames (`isGrey || emulsionClass == .bwNegative`) strictly zero all RGB, saturation, and crossover channels and force `labLook = .none`.
5. **Deterministic Outputs:** All math is pure, stateless, and free of randomness or wall-clock dependencies; given the same frame bytes, `dmin`, `VisionHints`, and `SolveOptions`, `solveV2` returns bit-identical results.
