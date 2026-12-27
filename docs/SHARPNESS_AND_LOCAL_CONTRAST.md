# Film Sharpness & Local Contrast (Method F)

This document records the research, comparative A/B evaluation, and production architecture behind OpenPakon's post-LUT sharpening and local contrast pipeline (`FilmSharpness`, `LocalLaplacian`, and `RollEnv.useNra = false`).

---

## 1. Background: Legacy Pipeline & Lab Scanner Comparison

Prior to this change, OpenPakon's default rendering path combined three legacy stages:

1. **Pre-LUT Kodak 11×11 Star NRA (`Nra`):** 40-tap per-channel bilateral smoothing in 12-bit RPD density space (`RollEnv.useNra = true` by default).
2. **Pre-LUT 3×3 RGB Density Unsharp Mask (`sharpness = 67`):** Separable `[1/4, 1/2, 1/4]` 3×3 unsharp mask applied per-channel in RPD/ROMM space without step-edge halo protection.
3. **Post-LUT 8×8 Tile CLAHE (`clahe = 20`):** `L*`-only contrast-limited adaptive histogram equalization on 16-bit sRGB.

### Comparison vs. Commercial Film Scanners

| Characteristic | Legacy OpenPakon | Noritsu HS-1800 | Fuji Frontier SP-3000 |
|---|---|---|---|
| **Optical MTF recovery** | Single-tap 3×3 RGB USM (unmasked) | Clean optical deconvolution / restrained fine acutance | Multi-band acutance (fine grain bite + medium micro-contrast) |
| **Color grain character** | Per-channel RGB USM kept dye clouds lively, but 11×11 NRA smeared low-contrast shadow texture | Natural dye-cloud grain with minimal chroma smudging | Crisp, punchy grain with gentle high-frequency edge roll-off |
| **Edge halos** | Visible light/dark ringing on high-contrast boundaries | Tightly controlled | Controlled via dual-band / edge-stopped kernels |
| **Local contrast** | 8×8 tile CLAHE (can lift flat skies and create coarse halo transitions around dark/bright architectural boundaries) | Subtle, halo-free tonal separation | Punchy, edge-aware mid-scale micro-contrast |

---

## 2. Iterative A/B Evaluation (14 Prototypes)

To find an approach that delivered sharper, cleaner film grain *without* stripping away C-41 film character, we built a side-by-side 100%-crop evaluation lab across 5 real Pakon F135+ scans (Kodak Portra 400, Kodak Ultramax 400, high-contrast architectural shadows, foliage/sky transitions, and portraits) and evaluated 14 progressive methods (archived interactively at `https://share.stefan.town/pakon-sharpness-lab/`):

| ID | Prototype | Key Takeaway |
|---|---|---|
| `1` | Clean Baseline (no NRA, no sharp, no LC) | Reference native Pakon F135+ optical MTF & raw grain. |
| `2` | Current OpenPakon (NRA + RGB 3×3 USM 67 + CLAHE 20) | Lively dye-cloud texture from per-channel RGB USM, but halos on hard edges, coarse CLAHE lift, and NRA shadow mush. |
| `3` | Crisp RL (`0` ChromaDN, luma-only) | Clean optical deconvolution with zero halos, but luma-only sharpening felt slightly flatter in grain texture than `2`. |
| `4` | Frontier Dual-Band (`0.55` ChromaDN) | Clean edges, but chroma denoising visibly softened/mushed organic C-41 grain. |
| `5` | Noritsu RL Deconv (`0.35` ChromaDN) | Clean optical bite, still slightly smoothed grain due to chroma denoising. |
| `6` | Dual-Band + Local Laplacian (`0.55` ChromaDN) | Halo-free local contrast clearly beat CLAHE, but `0.55` ChromaDN lost grain character. |
| `7` | Crisp RL + Local Laplacian (`0` ChromaDN, `fineW = 0.15`) | Much better grain preservation, though still luma-only. |
| `8` | Crisp RL + Local Laplacian (`0.15` ChromaDN, `fineW = 0.15`) | Even whisper-light `0.15` chroma denoising slightly dulled dye-cloud crispness. |
| `9` | RL + Local Laplacian (`0.45` ChromaDN, `fineW = 0.0`) | Smooth and digital-clean, too mushy for authentic 35mm grain. |
| `A` | Per-Channel Linear RGB RL + Local Laplacian | Restored dye-cloud pop, but per-channel RL was harder to guard against subtle color fringing on step edges. |
| `S` | Current+ (NRA + halo-guarded RGB 3×3 USM 75 + Local Laplacian `0.28`) | Kept classic Kodak density grain and fixed CLAHE/halos, **but Kodak's 11×11 NRA still made fine shadow detail noticeably mushy** (e.g., dark architectural window frames). |
| `D` | Crisp RL (`0` NRA, `0` CDN) + Edge-Masked Oklab Dye-Cloud Chroma (`0.75`) + Local Laplacian (`0.28`, `fineW = 0.75`) | **Breakthrough:** decoupled luma optical deconvolution from edge-masked Oklab dye-cloud micro-chroma sharpening—zero color fringe on hard edges, crisp shadows, and authentic C-41 grain. Slightly punchy at default. |
| `F` | **Balanced D↔S (zero NRA):** 3-iter RL (`sigma 0.65`, `damp 0.72`, `over 0.015`) + Edge-Masked Dye-Cloud Chroma (`0.50`) + Local Laplacian (`0.24`, `fineW = 0.55`) | **Chosen production method.** Combines `D`'s crisp shadow detail and halo-free deconvolution with `S`'s organic, restrained dye-cloud grain and smooth tonal density. |
| `G` | Current+ without NRA (halo-guarded RGB 3×3 USM 70 + Local Laplacian `0.26`) | Confirmed NRA was the culprit for shadow mush, while `F`'s RL deconvolution still resolved finer micro-detail cleanly without USM overshoot. |

### Three Core Discoveries That Shaped Method F

1. **Why luma-only sharpening felt "flat" compared to legacy OpenPakon:** Real C-41 color negative film consists of coupled cyan/magenta/yellow dye clouds, so fine film grain carries genuine micro-scale *chromatic* texture. Any chroma denoising (`0.15`–`0.55`) or strictly luminance-only sharpening leaves dye-cloud chroma behind while boosting luma, making grain look slightly "painted" or mushy. Adding a gentle, **edge-masked** 3×3 high-pass boost to Oklab `(a, b)` restores organic dye-cloud sparkle in midtones while clamping strictly to zero along hard luma or chroma step edges (preventing chromatic fringing) and tapering off in deep shadows (`L ∈ [0.18, 0.35]`).
2. **Why shadows looked mushy in `Current` and `S`:** Kodak's legacy 11×11 40-tap star bilateral NRA (`negative35-0100.tbl`) averages across up to ±5 pixels in low-contrast shadow regions, smearing real architectural and foliage detail. Disabling NRA by default (`RollEnv.useNra = false`) immediately restored crisp shadow definition while preserving natural grain structure.
3. **Why Fast Local Laplacian beat 8×8 CLAHE:** Aubry et al.'s Fast Local Laplacian operating strictly on Oklab `L` with gamut-safe chroma projection delivers smooth, halo-free tonal separation without CLAHE's tile-boundary lifts or sky-noise pumping. Setting `fineLevelWeight = 0.55` keeps the finest pyramid band contributing moderately so 1-px grain isn't recessed or over-cooked.

---

## 3. Production Architecture & Exact Parameters

### 3.1 `FilmSharpness` ([FilmSharpness.swift](file:///Users/sdierauf/git/open-pakon/Sources/PakonImageColour/FilmSharpness.swift))

Operates in-place on post-LUT 16-bit sRGB `ImageU16`:

1. **Linear Rec.709 luminance & perceptual activity mask:**
   - Converts 16-bit sRGB → linear RGB → $Y = 0.2126729 R + 0.7151522 G + 0.0721750 B$.
   - Computes perceptual $\sqrt{Y}$, blurs with Gaussian $\sigma = 1.5$, measures $| \sqrt{Y} - G_{1.5}(\sqrt{Y}) |$, and smooths with $\sigma = 1.2$ to form `smoothEnergy`.
   - Smoothstep contrast mask ramps from `0` to `1` over `[contrastThreshold, 3.5 * contrastThreshold]` (`contrastThreshold = 0.004`), preventing amplification of dead-flat skies.
2. **5×5 step-edge anti-halo guard & 3×3 overshoot bounds:**
   - Computes 5×5 perceptual span `span5 = max5(sqrtY) - min5(sqrtY)` and maps `edgeFrac = smoothstep(0.06, 0.14, span5)`.
   - On textured grain (`edgeFrac = 0`), allows tight micro-overshoot `maxPerceptualOvershoot = 0.015` around the 3×3 neighborhood `[min3, max3]`; on hard step edges (`edgeFrac = 1`), clamps overshoot strictly to `0` (`hiBound = max(loBound, ...)`).
3. **Damped Richardson-Lucy deconvolution:**
   - Runs `iterations = 3` iterations with PSF Gaussian `sigma = 0.65`, `damping = 0.72`:
     $$u_{k+1} = \operatorname{clamp}\!\Big(u_k \cdot \operatorname{clamp}\big(1 + \text{damping} \cdot \text{mask} \cdot (G_\sigma(Y / \max(G_\sigma(u_k), 10^{-4})) - 1),\; 0.5,\; 1.8\big),\; \text{loBound},\; \text{hiBound}\Big)$$
   - Highlight-safe luminance scaling reconstructs linear RGB from $u / Y$ while compressing gain smoothly above `max(R, G, B) > 0.99` so highlights never clip or hue-shift.
4. **Edge-masked Oklab dye-cloud chroma sharpening (`isGrey == false`):**
   - Converts RL-sharpened linear RGB → Oklab `(L, a, b)`.
   - Applies a 3×3 binomial (`[1/4, 1/2, 1/4]`) unsharp high-pass to `(a, b)` scaled by `chromaAmount = 0.50`, masked by `lumaEdgeKeep = 1 - smoothstep(0.05, 0.12, span5L)`, `chromaEdgeKeep = 1 - smoothstep(0.035, 0.09, span5C)`, and shadow taper `smoothstep(0.18, 0.35, L)`, clamped within `[min3 - 0.014 * edgeKeep, max3 + 0.014 * edgeKeep]`.
   - Writes back via gamut-safe Oklab → linear sRGB projection (`OklabMath.oklabToLinearSrgbGamutSafe`).
   - Skipped automatically (`chromaAmount = 0`) for B&W film (`grey == true`) and monochrome-toned renders (`tone != .none`).

### 3.2 `LocalLaplacian` ([LocalLaplacian.swift](file:///Users/sdierauf/git/open-pakon/Sources/PakonImageColour/LocalLaplacian.swift))

Operates in-place on post-LUT 16-bit sRGB `ImageU16` after `FilmSharpness`:

- **Default parameters (`LocalLaplacian.Params.balancedDefault`):** `strength = 0.24`, `sigmaR = 0.13`, `numLevels = 12`, `fineLevelWeight = 0.55`.
- **Algorithm:** Extracts Oklab `(L, a, b)`, builds a 5-tap Burt-Adelson (`[1, 4, 6, 4, 1] / 16`) Gaussian pyramid of `L`, evaluates `K = 12` remapping curves $r(I) = I + \text{strength} \cdot (I - g_k) \cdot e^{-(I - g_k)^2 / (2 \sigma_R^2)}$, accumulates piecewise-linearly interpolated Laplacian bands, blends band 0 with `fineLevelWeight = 0.55`, collapses back to `L'`, and re-encodes via gamut-safe Oklab → linear sRGB.
- **Scale-invariant pyramid depth (`resolvedMaxDepth`):** Scales pyramid depth to image short edge (`round(log2(minDim / 62.5)) + 1`, clamped `2...6`) so 640 px thumbnails (`depth 3–4`) match the spatial support fraction (~1.6% of short edge) of full-res 2000 px exports (`depth 6`).

### 3.3 Slider Mapping & Backwards Compatibility

Existing sidecar schemas and `FrameEdit` defaults (`sharpness = 67`, `clahe = 20`) require **zero migration**:

- **Sharpness slider (`Adjust.sharpAmount = sharpness / 100.0`):**
  - `0` → exact bit-for-bit no-op.
  - `67` (`0.67`, shipping default) → exact `FilmSharpness.Params.balancedDefault`.
  - `1...66` → smooth linear ramp below Method F (`damping`, `maxPerceptualOvershoot`, `chromaAmount`, `maxChromaOvershoot`).
  - `68...200` → controlled ramp above Method F (4th RL iteration engages at `s >= 1.35`, with conservative overshoot caps).
- **Local Contrast slider (`Adjust.claheStrength = clahe / 100.0`):**
  - `0` → exact bit-for-bit no-op.
  - `20` (`0.20`, shipping default) → `0.20 * 1.2 = 0.24` (`LocalLaplacian.Params.balancedDefault.strength`).
  - `1...100` → `min(sliderStrength * 1.2, 0.96)`.
- **Legacy low-level APIs retained:** `Colour.unsharpRawLinear` (raw DNG sharpening), `Colour.renderOemScp`, `Slide.renderSlideAdjusted`, and `CLAHE` remain intact for unit tests and raw exports.

### 3.4 Metal GPU Acceleration & Parity

- **Files:** [MetalShaders.swift](file:///Users/sdierauf/git/open-pakon/Sources/PakonImageMetal/MetalShaders.swift), [MetalFilmPost.swift](file:///Users/sdierauf/git/open-pakon/Sources/PakonImageMetal/MetalFilmPost.swift), [MetalEngine.swift](file:///Users/sdierauf/git/open-pakon/Sources/PakonImageMetal/MetalEngine.swift).
- **Dispatch threshold:** Engages Metal GPU automatically for images `>= 16,384` pixels (covers both 640 px previews and full-res 3030×2000 exports), falling back atomically to CPU if Metal is unavailable.
- **20 compute kernels** registered in `MetalEngine.allKernelNames`, running in single command buffers with 256-byte-aligned packed pyramid buffers, `filmPostSemaphore` (2 concurrent post-process passes), and `privatePool` capacity `12`.
- **Parity & safety invariants:** CPU and Metal GPU match within `≤ 4` 16-bit codes across even/odd sizes and extreme black/white step edges (verified by [FilmPostProcessTests.swift](file:///Users/sdierauf/git/open-pakon/Tests/PakonImageTests/FilmPostProcessTests.swift) and [MetalParityTests.swift](file:///Users/sdierauf/git/open-pakon/Tests/PakonImageTests/MetalParityTests.swift)).

### 3.5 Pipeline Wiring ([RollRenderer.swift](file:///Users/sdierauf/git/open-pakon/Sources/PakonImage/RollRenderer.swift), [RollPreviewer.swift](file:///Users/sdierauf/git/open-pakon/Sources/PakonImage/RollPreviewer.swift), [Colour.swift](file:///Users/sdierauf/git/open-pakon/Sources/PakonImageColour/Colour.swift))

- `RollRenderer.preLutAdjust(_:)` clears `sharpness`, `clahe`, and `shadowToe` before OEM/Slide/PSI24 LUT stages, preventing double-sharpening and allowing default edits (`sharpness: 67, clahe: 20`) to stay on fast `adj == nil` pre-LUT paths. `RollRenderer.field(...)` also defensively forces `a.sharpness = 0`.
- `RollRenderer.applyFilmPostProcess` runs `FilmSharpness` then `LocalLaplacian` once post-LUT across all 5 render paths (Slide, Fallback, PSI24, PSI3+EBP, PSI3/3P/B&W) as well as cached `renderFromPostPfdBase` and `renderFromPostNraBase`.
- `Colour.computePostPfdBase(rgb:...)` evaluates `FastMatrix3x10` in unrounded `Float` when `nra == nil`, preserving bit-for-bit parity between `RollPreviewer` cached previews and direct `RollRenderer.render` exports.
