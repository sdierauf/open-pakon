import Foundation
import CoreGraphics
import CoreVideo
import Vision
import PakonImageCore
import PakonImageContracts
import PakonImageAutoGrade

/// Which segmentation backend satisfied an interactive Tap-to-Segment request.
public enum TapSegmentBackend: String, Codable, Equatable, Hashable, Sendable {
    case iterativeSegmentation
    case foregroundInstanceMask
    case bilateralOklabFallback
}

/// Output of `VisionTapSegmenter.segment(...)`, containing the downsampled soft mask,
/// color statistics, suggested zero-centered neutral white-balance offset, exposure note,
/// and the backend used.
///
/// // INTEGRATION_HOOK: `meanRGB` is normalized `[0, 1]` sRGB `[r, g, b]`.
/// // INTEGRATION_HOOK: `redOffset` / `greenOffset` / `blueOffset` match `AutoGrade.Result`
/// // and `Adjust` WB scale (zero-centered, snapped to 5, clamped to `[-400, 400]`).
public struct TapSegmentResult: Codable, Equatable, Sendable {
    public var mask: [Float]
    public var maskWidth: Int
    public var maskHeight: Int
    public var coverageFraction: Double
    public var meanRGB: [Double]
    public var redOffset: Int32
    public var greenOffset: Int32
    public var blueOffset: Int32
    public var meanLuma: Double
    public var exposureNote: String
    public var backend: TapSegmentBackend

    public var wbOffset: (red: Int32, green: Int32, blue: Int32) {
        (redOffset, greenOffset, blueOffset)
    }

    public init(
        mask: [Float],
        maskWidth: Int,
        maskHeight: Int,
        coverageFraction: Double,
        meanRGB: [Double],
        redOffset: Int32,
        greenOffset: Int32,
        blueOffset: Int32,
        meanLuma: Double,
        exposureNote: String,
        backend: TapSegmentBackend
    ) {
        self.mask = mask
        self.maskWidth = maskWidth
        self.maskHeight = maskHeight
        self.coverageFraction = coverageFraction
        self.meanRGB = meanRGB
        self.redOffset = redOffset
        self.greenOffset = greenOffset
        self.blueOffset = blueOffset
        self.meanLuma = meanLuma
        self.exposureNote = exposureNote
        self.backend = backend
    }
}

/// Interactive Tap-to-Segment engine at a normalized top-left origin point `(x, y)` in `[0, 1]^2`.
///
/// Tier cascade:
/// 1. macOS 27 `GenerateIterativeSegmentationRequest` — ONLY when `await req.assetStatus == .ready`.
/// 2. `GenerateForegroundInstanceMaskRequest` — exact instance ID lookup in `allInstancesMask`.
/// 3. Deterministic bilateral Oklab region growing fallback (fast, zero external assets).
public enum VisionTapSegmenter {
    public static let defaultMaskSize: Int = 64

    /// Queries whether macOS 27's downloadable iterative segmentation asset is ready locally.
    /// Never triggers a network download.
    ///
    /// // INTEGRATION_HOOK: UI may inspect this before offering an explicit download prompt.
    public static var isIterativeSegmentationAssetReady: Bool {
        get async {
            if #available(macOS 27.0, *) {
                let req = GenerateIterativeSegmentationRequest(seedPoint: NormalizedPoint(x: 0.5, y: 0.5))
                if case .ready = await req.assetStatus {
                    return true
                }
            }
            return false
        }
    }

    /// Segments the region around normalized top-left point `normalizedPoint` in `[0, 1]^2`.
    public static func segment(
        image: ImageU8,
        normalizedPoint: CGPoint,
        includedPoints: [CGPoint] = [],
        excludedPoints: [CGPoint] = [],
        maskSize: Int = defaultMaskSize,
        allowVision: Bool = true
    ) async -> TapSegmentResult {
        await segment(
            image: image,
            atX: Double(normalizedPoint.x),
            y: Double(normalizedPoint.y),
            includedPoints: includedPoints.map { (x: Double($0.x), y: Double($0.y)) },
            excludedPoints: excludedPoints.map { (x: Double($0.x), y: Double($0.y)) },
            maskSize: maskSize,
            allowVision: allowVision
        )
    }

    /// Segments the region around normalized top-left point `(x, y)` in `[0, 1]^2`.
    public static func segment(
        image: ImageU8,
        atX x: Double,
        y: Double,
        includedPoints: [(x: Double, y: Double)] = [],
        excludedPoints: [(x: Double, y: Double)] = [],
        maskSize: Int = defaultMaskSize,
        allowVision: Bool = true
    ) async -> TapSegmentResult {
        let size = max(8, min(maskSize, 256))
        let cx = VisionPixelUtils.clamp01(x)
        let cy = VisionPixelUtils.clamp01(y)
        guard image.rows > 0, image.cols > 0, image.channels > 0,
              image.data.count >= image.rows * image.cols * image.channels else {
            return TapSegmentResult(
                mask: [Float](repeating: 0, count: size * size),
                maskWidth: size,
                maskHeight: size,
                coverageFraction: 0,
                meanRGB: [0, 0, 0],
                redOffset: 0,
                greenOffset: 0,
                blueOffset: 0,
                meanLuma: 0,
                exposureNote: "Empty image",
                backend: .bilateralOklabFallback
            )
        }

        let workRGB = VisionPixelUtils.resizeRGB(image, outWidth: size, outHeight: size)
        let isGrey = (image.channels == 1)

        if allowVision, let cgImage = VisionPixelUtils.makeOwnedRGBACGImage(from: image) {
            // Tier 1: macOS 27 iterative segmentation ONLY if asset is already local/ready.
            if #available(macOS 27.0, *) {
                let req = GenerateIterativeSegmentationRequest(
                    seedPoint: NormalizedPoint(x: cx, y: 1.0 - cy)
                )
                req.qualityLevel = .balanced
                for pt in includedPoints {
                    try? req.addIncludedPoint(
                        NormalizedPoint(
                            x: VisionPixelUtils.clamp01(pt.x),
                            y: 1.0 - VisionPixelUtils.clamp01(pt.y)
                        )
                    )
                }
                for pt in excludedPoints {
                    try? req.addExcludedPoint(
                        NormalizedPoint(
                            x: VisionPixelUtils.clamp01(pt.x),
                            y: 1.0 - VisionPixelUtils.clamp01(pt.y)
                        )
                    )
                }
                if case .ready = await req.assetStatus,
                   let obs = try? await req.perform(on: cgImage),
                   let mask = VisionPixelUtils.extractFloatMask(from: obs.pixelBuffer, outWidth: size, outHeight: size),
                   VisionPixelUtils.mean(mask) > 0.0005 {
                    return finalizeResult(
                        mask: mask,
                        workRGB: workRGB,
                        isGrey: isGrey,
                        width: size,
                        height: size,
                        backend: .iterativeSegmentation
                    )
                }
            }

            // Tier 2: Foreground instance mask lookup at tap point.
            let handler = ImageRequestHandler(cgImage)
            if let obs = try? await handler.perform(GenerateForegroundInstanceMaskRequest()),
               let mask = VisionPixelUtils.extractSingleInstanceMask(
                   from: obs,
                   atNormalizedX: cx,
                   y: cy,
                   outWidth: size,
                   outHeight: size
               ),
               VisionPixelUtils.mean(mask) > 0.0005 {
                return finalizeResult(
                    mask: mask,
                    workRGB: workRGB,
                    isGrey: isGrey,
                    width: size,
                    height: size,
                    backend: .foregroundInstanceMask
                )
            }
        }

        // Tier 3: Deterministic bilateral Oklab region-growing fallback.
        let mask = bilateralOklabRegionGrow(
            workRGB: workRGB,
            isGrey: isGrey,
            width: size,
            height: size,
            seedX: cx,
            seedY: cy,
            includedPoints: includedPoints,
            excludedPoints: excludedPoints
        )
        return finalizeResult(
            mask: mask,
            workRGB: workRGB,
            isGrey: isGrey,
            width: size,
            height: size,
            backend: .bilateralOklabFallback
        )
    }

    // MARK: - Tier 3: Deterministic Bilateral Oklab Region Growing

    private static func bilateralOklabRegionGrow(
        workRGB: ImageU8,
        isGrey: Bool,
        width: Int,
        height: Int,
        seedX: Double,
        seedY: Double,
        includedPoints: [(x: Double, y: Double)],
        excludedPoints: [(x: Double, y: Double)],
        seedThreshold: Float = 0.11,
        edgeThreshold: Float = 0.065
    ) -> [Float] {
        let count = width * height
        guard count > 0, workRGB.rows == height, workRGB.cols == width else {
            return [Float](repeating: 0, count: max(0, count))
        }

        let inv255: Float = 1.0 / 255.0
        var labL = [Float](repeating: 0, count: count)
        var labA = [Float](repeating: 0, count: count)
        var labB = [Float](repeating: 0, count: count)

        for i in 0..<count {
            let off = i * workRGB.channels
            let r: Float
            let g: Float
            let b: Float
            if workRGB.channels >= 3 && !isGrey {
                r = Float(workRGB.data[off]) * inv255
                g = Float(workRGB.data[off + 1]) * inv255
                b = Float(workRGB.data[off + 2]) * inv255
            } else {
                let v = Float(workRGB.data[off]) * inv255
                r = v; g = v; b = v
            }
            let lab = VisionPixelUtils.srgbToOklab(r, g, b)
            labL[i] = lab.L
            labA[i] = lab.a
            labB[i] = lab.b
        }

        @inline(__always)
        func toGridCoord(_ nx: Double, _ ny: Double) -> (Int, Int) {
            let px = min(width - 1, max(0, Int((VisionPixelUtils.clamp01(nx) * Double(width - 1)).rounded())))
            let py = min(height - 1, max(0, Int((VisionPixelUtils.clamp01(ny) * Double(height - 1)).rounded())))
            return (px, py)
        }

        @inline(__always)
        func oklabDist(_ i: Int, _ L2: Float, _ a2: Float, _ b2: Float) -> Float {
            let dL = labL[i] - L2
            let dA = labA[i] - a2
            let dB = labB[i] - b2
            return sqrtf(dL * dL + dA * dA + dB * dB)
        }

        func robustSeedColor(cx: Int, cy: Int) -> (L: Float, a: Float, b: Float) {
            let cIdx = cy * width + cx
            let cL = labL[cIdx]
            let cA = labA[cIdx]
            let cB = labB[cIdx]
            var sL: Float = 0, sA: Float = 0, sB: Float = 0
            var cnt: Float = 0
            for dy in -1...1 {
                let ny = cy + dy
                guard ny >= 0 && ny < height else { continue }
                for dx in -1...1 {
                    let nx = cx + dx
                    guard nx >= 0 && nx < width else { continue }
                    let idx = ny * width + nx
                    if oklabDist(idx, cL, cA, cB) < 0.055 {
                        sL += labL[idx]
                        sA += labA[idx]
                        sB += labB[idx]
                        cnt += 1
                    }
                }
            }
            if cnt > 0 {
                return (sL / cnt, sA / cnt, sB / cnt)
            }
            return (cL, cA, cB)
        }

        // Precompute excluded pixel barriers & colors.
        var excludedBarrier = [Bool](repeating: false, count: count)
        var excludedColors = [(L: Float, a: Float, b: Float)]()
        for pt in excludedPoints {
            let (ex, ey) = toGridCoord(pt.x, pt.y)
            excludedColors.append(robustSeedColor(cx: ex, cy: ey))
            for dy in -1...1 {
                let ny = ey + dy
                guard ny >= 0 && ny < height else { continue }
                for dx in -1...1 {
                    let nx = ex + dx
                    guard nx >= 0 && nx < width else { continue }
                    excludedBarrier[ny * width + nx] = true
                }
            }
        }

        let seedCoords: [(Int, Int)] = [toGridCoord(seedX, seedY)] + includedPoints.map { toGridCoord($0.x, $0.y) }
        var mask = [Float](repeating: 0.0, count: count)
        var visited = [Bool](repeating: false, count: count)
        var queue = [Int]()
        queue.reserveCapacity(count / 4 + 16)

        let sigmaSeed = max(0.02, seedThreshold * 0.90)
        let sigmaEdge = max(0.015, edgeThreshold * 0.95)
        let invTwoSigmaSeedSq = 1.0 / (2.0 * sigmaSeed * sigmaSeed)
        let invTwoSigmaEdgeSq = 1.0 / (2.0 * sigmaEdge * sigmaEdge)

        // Seed each region around primary tap point + optional included points.
        for (sx, sy) in seedCoords {
            let sIdx = sy * width + sx
            if excludedBarrier[sIdx] { continue }
            let seedColor = robustSeedColor(cx: sx, cy: sy)

            var localVisited = [Bool](repeating: false, count: count)
            queue.removeAll(keepingCapacity: true)
            queue.append(sIdx)
            localVisited[sIdx] = true
            visited[sIdx] = true
            mask[sIdx] = 1.0

            var head = 0
            while head < queue.count {
                let cur = queue[head]
                head += 1
                let curX = cur % width
                let curY = cur / width
                let pL = labL[cur]
                let pA = labA[cur]
                let pB = labB[cur]

                // 4-connected bilateral growth prevents diagonal leaks through thin borders.
                let neighbors = [
                    (curX - 1, curY),
                    (curX + 1, curY),
                    (curX, curY - 1),
                    (curX, curY + 1),
                ]
                for (nx, ny) in neighbors {
                    guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                    let nIdx = ny * width + nx
                    if localVisited[nIdx] || excludedBarrier[nIdx] { continue }

                    let dSeed = oklabDist(nIdx, seedColor.L, seedColor.a, seedColor.b)
                    guard dSeed <= seedThreshold else { continue }

                    let dStep = oklabDist(nIdx, pL, pA, pB)
                    guard dStep <= edgeThreshold else { continue }

                    // If user provided excluded points, reject pixels notably closer to excluded color.
                    if !excludedColors.isEmpty {
                        var blockedByColor = false
                        for exCol in excludedColors {
                            let dEx = oklabDist(nIdx, exCol.L, exCol.a, exCol.b)
                            if dEx + 0.015 < dSeed {
                                blockedByColor = true
                                break
                            }
                        }
                        if blockedByColor { continue }
                    }

                    let wSeed = expf(-(dSeed * dSeed) * invTwoSigmaSeedSq)
                    let wEdge = expf(-(dStep * dStep) * invTwoSigmaEdgeSq)
                    let weight = VisionPixelUtils.clamp01(wSeed * wEdge)
                    guard weight > 0.08 else { continue }

                    localVisited[nIdx] = true
                    visited[nIdx] = true
                    mask[nIdx] = max(mask[nIdx], weight)
                    queue.append(nIdx)
                }
            }
        }

        // Guarantee tapped pixel stays active even if surrounded by barriers.
        let (sx, sy) = toGridCoord(seedX, seedY)
        if !visited[sy * width + sx] && !excludedBarrier[sy * width + sx] {
            mask[sy * width + sx] = 1.0
        }
        return mask
    }

    // MARK: - Statistics & WB Offset Calculation

    private static func finalizeResult(
        mask: [Float],
        workRGB: ImageU8,
        isGrey: Bool,
        width: Int,
        height: Int,
        backend: TapSegmentBackend
    ) -> TapSegmentResult {
        let count = width * height
        var sumW = 0.0
        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        let inv255 = 1.0 / 255.0

        for i in 0..<min(count, mask.count) {
            let w = Double(VisionPixelUtils.clamp01(mask[i]))
            guard w > 0.0 else { continue }
            let off = i * workRGB.channels
            let r: Double
            let g: Double
            let b: Double
            if workRGB.channels >= 3 && !isGrey {
                r = Double(workRGB.data[off]) * inv255
                g = Double(workRGB.data[off + 1]) * inv255
                b = Double(workRGB.data[off + 2]) * inv255
            } else {
                let v = Double(workRGB.data[off]) * inv255
                r = v; g = v; b = v
            }
            sumW += w
            sumR += r * w
            sumG += g * w
            sumB += b * w
        }

        let coverage = count > 0 ? VisionPixelUtils.clamp01(sumW / Double(count)) : 0.0
        let meanR = sumW > 0 ? VisionPixelUtils.clamp01(sumR / sumW) : 0.0
        let meanG = sumW > 0 ? VisionPixelUtils.clamp01(sumG / sumW) : 0.0
        let meanB = sumW > 0 ? VisionPixelUtils.clamp01(sumB / sumW) : 0.0

        let redOffset: Int32
        let greenOffset: Int32
        let blueOffset: Int32
        if isGrey || sumW <= 0.0 {
            redOffset = 0
            greenOffset = 0
            blueOffset = 0
        } else {
            let lr = log10(max(meanR, 2.0 * inv255))
            let lg = log10(max(meanG, 2.0 * inv255))
            let lb = log10(max(meanB, 2.0 * inv255))
            let meanLog = (lr + lg + lb) / 3.0
            let castR = lr - meanLog
            let castG = lg - meanLog
            let castB = lb - meanLog
            let snapped = VisionPixelUtils.snapZeroCenteredRGB(
                -castR * 1100.0,
                -castG * 1100.0,
                -castB * 1100.0,
                limit: 400,
                deadzone: 3.0,
                stepSize: 5
            )
            redOffset = snapped.0
            greenOffset = snapped.1
            blueOffset = snapped.2
        }

        let meanLuma = VisionPixelUtils.clamp01(0.2126 * meanR + 0.7152 * meanG + 0.0722 * meanB)
        let linLuma = 0.2126 * VisionPixelUtils.srgbToLinear(meanR)
            + 0.7152 * VisionPixelUtils.srgbToLinear(meanG)
            + 0.0722 * VisionPixelUtils.srgbToLinear(meanB)
        let evVsMidGrey = log2(max(linLuma, 1e-4) / 0.18)
        let pct = Int((meanLuma * 100.0).rounded())
        let evStr = String(format: "%+.1f EV", evVsMidGrey)

        let exposureNote: String
        if sumW <= 0.0 {
            exposureNote = "No matching region found"
        } else if meanLuma < 0.12 {
            exposureNote = "Shadow zone (Y \(pct)%, \(evStr) vs mid-grey)"
        } else if meanLuma < 0.35 {
            exposureNote = "Lower midtone (Y \(pct)%, \(evStr) vs mid-grey)"
        } else if meanLuma <= 0.65 {
            exposureNote = "Midtone / neutral card range (Y \(pct)%, \(evStr) vs mid-grey)"
        } else if meanLuma <= 0.85 {
            exposureNote = "Upper midtone / highlight (Y \(pct)%, \(evStr) vs mid-grey)"
        } else {
            exposureNote = "Bright highlight (Y \(pct)%, \(evStr) vs mid-grey)"
        }

        return TapSegmentResult(
            mask: mask,
            maskWidth: width,
            maskHeight: height,
            coverageFraction: coverage,
            meanRGB: [meanR, meanG, meanB],
            redOffset: redOffset,
            greenOffset: greenOffset,
            blueOffset: blueOffset,
            meanLuma: meanLuma,
            exposureNote: exposureNote,
            backend: backend
        )
    }
}
