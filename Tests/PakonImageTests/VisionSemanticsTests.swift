import Foundation
import CoreGraphics
import Testing
@testable import PakonImageAutoGrade
@testable import PakonImageCore
@testable import PakonImageVision

@Suite("VisionSemanticsTests")
struct VisionSemanticsTests {
    // MARK: - Synthetic Image Helpers

    private func makeSkyGrassImage(width: Int = 160, height: Int = 120) -> ImageU8 {
        var img = ImageU8(rows: height, cols: width, channels: 3)
        let horizon = height / 2
        for y in 0..<height {
            for x in 0..<width {
                if y < horizon {
                    // Clear blue sky gradient
                    let t = Double(y) / Double(max(1, horizon - 1))
                    img[y, x, 0] = UInt8((65.0 + 40.0 * t).rounded())
                    img[y, x, 1] = UInt8((135.0 + 45.0 * t).rounded())
                    img[y, x, 2] = UInt8((225.0 + 20.0 * t).rounded())
                } else {
                    // Green foliage / grass
                    let t = Double(y - horizon) / Double(max(1, height - horizon - 1))
                    img[y, x, 0] = UInt8((48.0 - 12.0 * t).rounded())
                    img[y, x, 1] = UInt8((130.0 - 30.0 * t).rounded())
                    img[y, x, 2] = UInt8((42.0 - 10.0 * t).rounded())
                }
            }
        }
        return img
    }

    private func makePatchImage(
        width: Int = 128,
        height: Int = 128,
        background: (UInt8, UInt8, UInt8),
        patch: (UInt8, UInt8, UInt8),
        patchRect: ClosedRange<Int> = 44...83
    ) -> ImageU8 {
        var img = ImageU8(rows: height, cols: width, channels: 3)
        for y in 0..<height {
            for x in 0..<width {
                let inside = patchRect.contains(x) && patchRect.contains(y)
                let c = inside ? patch : background
                img[y, x, 0] = c.0
                img[y, x, 1] = c.1
                img[y, x, 2] = c.2
            }
        }
        return img
    }

    private func readRGBA(from cgImage: CGImage) -> [UInt8] {
        let w = cgImage.width
        let h = cgImage.height
        let bpr = w * 4
        var out = [UInt8](repeating: 0, count: h * bpr)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        out.withUnsafeMutableBytes { raw in
            let ctx = CGContext(
                data: raw.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: bpr,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )!
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return out
    }

    // MARK: - Owned RGBA CGImage Conversion

    @Test func rgbaCGImageConversionRGBAndGrey() {
        var rgb = ImageU8(rows: 4, cols: 6, channels: 3)
        rgb[0, 0, 0] = 210; rgb[0, 0, 1] = 100; rgb[0, 0, 2] = 40
        rgb[3, 5, 0] = 15;  rgb[3, 5, 1] = 180; rgb[3, 5, 2] = 240

        let cgRGB = VisionSemanticsAnalyzer.makeCGImage(from: rgb)
        #expect(cgRGB != nil)
        if let cg = cgRGB {
            #expect(cg.width == 6)
            #expect(cg.height == 4)
            #expect(cg.bitsPerPixel == 32)
            #expect(cg.bitsPerComponent == 8)
            #expect(cg.alphaInfo == .noneSkipLast)
            #expect(cg.colorSpace?.name == CGColorSpace.sRGB)
            let bytes = readRGBA(from: cg)
            #expect(bytes[0] == 210 && bytes[1] == 100 && bytes[2] == 40)
            let last = (3 * 6 + 5) * 4
            #expect(bytes[last] == 15 && bytes[last + 1] == 180 && bytes[last + 2] == 240)
        }

        // 1-channel grey expands cleanly to R=G=B in owned sRGB RGBA8888
        var grey = ImageU8(rows: 5, cols: 5, channels: 1)
        grey[1, 2, 0] = 137
        let cgGrey = VisionSemanticsAnalyzer.makeCGImage(from: grey)
        #expect(cgGrey != nil)
        if let cg = cgGrey {
            #expect(cg.width == 5 && cg.height == 5 && cg.bitsPerPixel == 32)
            let bytes = readRGBA(from: cg)
            let off = (1 * 5 + 2) * 4
            #expect(bytes[off] == 137 && bytes[off + 1] == 137 && bytes[off + 2] == 137)
        }

        // Empty image returns nil safely
        let empty = ImageU8(rows: 0, cols: 0, channels: 3)
        #expect(VisionSemanticsAnalyzer.makeCGImage(from: empty) == nil)
    }

    // MARK: - VisionSemanticsAnalyzer & SemanticFrameContext

    @Test func visionSemanticsProducesBoundedHintsAndContext() async throws {
        let img = makeSkyGrassImage(width: 160, height: 120)
        let hints = await VisionSemanticsAnalyzer.analyze(image: img, maskSize: 32)

        #expect(hints.foregroundFraction >= 0.0 && hints.foregroundFraction <= 1.0)
        #expect(hints.personFraction >= 0.0 && hints.personFraction <= 1.0)
        #expect(hints.skyFraction > 0.30 && hints.skyFraction <= 1.0)
        #expect(hints.foliageFraction > 0.25 && hints.foliageFraction <= 1.0)
        #expect(hints.snowOrCloudFraction >= 0.0 && hints.snowOrCloudFraction <= 1.0)
        #expect((0...3).contains(hints.suggestedQuarterTurnsCW))
        #expect(hints.orientConfidence >= 0.0 && hints.orientConfidence <= 1.0)

        if let smudge = hints.smudgeConfidence {
            #expect(smudge.isFinite && smudge >= 0.0 && smudge <= 1.0)
        }
        if let score = hints.aestheticsOverallScore {
            #expect(score.isFinite)
        }
        if let angle = hints.horizonAngleDegrees {
            #expect(angle.isFinite)
        }

        // Mask dimensions invariant
        let expectedLen = hints.maskWidth * hints.maskHeight
        if expectedLen > 0 {
            if let m = hints.skinMask { #expect(m.count == expectedLen) }
            if let m = hints.subjectMask { #expect(m.count == expectedLen) }
            if let m = hints.skyMask { #expect(m.count == expectedLen) }
        } else {
            #expect(hints.skinMask == nil && hints.subjectMask == nil && hints.skyMask == nil)
        }

        // SemanticFrameContext mapping
        let ctx = AutoGrade.SemanticFrameContext.from(visionHints: hints)
        #expect(ctx.hasFaces == !hints.faces.isEmpty)
        #expect(ctx.faceCount == hints.faces.count)
        #expect(ctx.skyFraction == hints.skyFraction)
        #expect(ctx.foliageFraction == hints.foliageFraction)
        #expect(ctx.maskWidth == hints.maskWidth && ctx.maskHeight == hints.maskHeight)
        #expect(ctx.featurePrintData == hints.featurePrintData)

        // Codable round-trip
        let encoded = try JSONEncoder().encode(hints)
        let decoded = try JSONDecoder().decode(AutoGrade.VisionHints.self, from: encoded)
        #expect(decoded.skyFraction == hints.skyFraction)
        #expect(decoded.foliageFraction == hints.foliageFraction)
        #expect(decoded.suggestedQuarterTurnsCW == hints.suggestedQuarterTurnsCW)
        #expect(decoded.isUtility == hints.isUtility)
    }

    @Test func visionSemanticsHandlesGreyAndEmptyImages() async {
        var grey = ImageU8(rows: 96, cols: 96, channels: 1)
        for y in 0..<96 {
            let v = UInt8(y < 48 ? 210 : 60)
            for x in 0..<96 { grey[y, x, 0] = v }
        }
        let hints = await VisionSemanticsAnalyzer.analyze(image: grey, maskSize: 32)
        #expect(hints.foliageFraction == 0.0)
        #expect((0...3).contains(hints.suggestedQuarterTurnsCW))
        #expect(hints.orientConfidence >= 0.0 && hints.orientConfidence <= 1.0)

        let emptyHints = await VisionSemanticsAnalyzer.analyze(image: ImageU8(rows: 0, cols: 0, channels: 1))
        #expect(emptyHints.faces.isEmpty)
        #expect(emptyHints.maskWidth == 0 && emptyHints.maskHeight == 0)
    }

    // MARK: - VisionTapSegmenter

    @Test func tapSegmenterIsolatesColoredPatchAndComputesWBOffset() async throws {
        // Dark cool-blue background with a warm-tinted grey card in the center.
        let img = makePatchImage(
            width: 128,
            height: 128,
            background: (30, 60, 120),
            patch: (205, 160, 115),
            patchRect: 44...83
        )

        // 1. Deterministic Tier 3 bilateral Oklab fallback
        let fallback = await VisionTapSegmenter.segment(
            image: img,
            atX: 0.5,
            y: 0.5,
            maskSize: 64,
            allowVision: false
        )
        #expect(fallback.backend == .bilateralOklabFallback)
        #expect(fallback.mask.count == 64 * 64)
        // Patch is ~40/128 side => (40/128)^2 ~= 0.098 coverage
        #expect(fallback.coverageFraction > 0.06 && fallback.coverageFraction < 0.16)
        // Center pixel strongly active, corner background strictly 0
        #expect(fallback.mask[32 * 64 + 32] > 0.9)
        #expect(fallback.mask[2 * 64 + 2] == 0.0)
        #expect(fallback.mask[61 * 64 + 61] == 0.0)
        // Warm patch should produce negative red offset, positive blue offset, exact zero-sum
        #expect(fallback.redOffset < 0)
        #expect(fallback.blueOffset > 0)
        #expect(fallback.redOffset + fallback.greenOffset + fallback.blueOffset == 0)
        #expect(fallback.meanRGB.count == 3)
        #expect(fallback.meanRGB[0] > fallback.meanRGB[2])
        #expect(fallback.meanLuma > 0.5 && fallback.meanLuma < 0.8)
        #expect(!fallback.exposureNote.isEmpty)

        // 2. Full cascade (Tier 1 if asset ready -> Tier 2 -> Tier 3)
        let autoRes = await VisionTapSegmenter.segment(image: img, atX: 0.5, y: 0.5, maskSize: 64)
        #expect(autoRes.mask.count == 64 * 64)
        #expect(autoRes.coverageFraction > 0.04 && autoRes.coverageFraction < 0.50)
        #expect(autoRes.redOffset < 0)
        #expect(autoRes.blueOffset > 0)
        #expect(autoRes.redOffset + autoRes.greenOffset + autoRes.blueOffset == 0)

        // 3. Neutral grey patch -> zero WB offset
        let neutral = makePatchImage(
            width: 96,
            height: 96,
            background: (25, 25, 95),
            patch: (132, 132, 132),
            patchRect: 32...63
        )
        let neutralRes = await VisionTapSegmenter.segment(
            image: neutral,
            atX: 0.5,
            y: 0.5,
            maskSize: 48,
            allowVision: false
        )
        #expect(neutralRes.wbOffset == (0, 0, 0))

        // 4. Codable round-trip
        let data = try JSONEncoder().encode(fallback)
        let decoded = try JSONDecoder().decode(TapSegmentResult.self, from: data)
        #expect(decoded == fallback)
    }

    @Test func tapSegmenterRespectsExcludedPointAndGreyImage() async {
        let img = makePatchImage(
            width: 96,
            height: 96,
            background: (20, 20, 20),
            patch: (180, 150, 120),
            patchRect: 24...71
        )
        let res = await VisionTapSegmenter.segment(
            image: img,
            atX: 0.5,
            y: 0.5,
            excludedPoints: [(x: 0.5, y: 0.5)],
            maskSize: 32,
            allowVision: false
        )
        // Excluded barrier at seed keeps center pixel at 0
        #expect(res.mask[16 * 32 + 16] == 0.0)

        var grey = ImageU8(rows: 64, cols: 64, channels: 1)
        for y in 0..<64 {
            for x in 0..<64 {
                grey[y, x, 0] = (20...43).contains(x) && (20...43).contains(y) ? 200 : 40
            }
        }
        let gRes = await VisionTapSegmenter.segment(
            image: grey,
            atX: 0.5,
            y: 0.5,
            maskSize: 32,
            allowVision: false
        )
        #expect(gRes.wbOffset == (0, 0, 0))
        #expect(gRes.coverageFraction > 0.08 && gRes.coverageFraction < 0.25)
    }

    // MARK: - AutoOrientDetector

    @Test func autoOrientRotateClockwiseAndSkyGroundDetection() async {
        // Verify CW direction explicitly on 2x3 image.
        var tiny = ImageU8(rows: 2, cols: 3, channels: 1)
        tiny[0, 0, 0] = 10 // top-left
        tiny[0, 2, 0] = 20 // top-right
        tiny[1, 0, 0] = 30 // bottom-left
        tiny[1, 2, 0] = 40 // bottom-right

        let cw1 = AutoOrientDetector.rotateClockwise(tiny, quarterTurnsCW: 1)
        #expect(cw1.rows == 3 && cw1.cols == 2)
        #expect(cw1[0, 1, 0] == 10) // top-left -> top-right
        #expect(cw1[2, 1, 0] == 20) // top-right -> bottom-right
        #expect(cw1[0, 0, 0] == 30) // bottom-left -> top-left
        #expect(AutoOrientDetector.rotateClockwise(tiny, quarterTurnsCW: 4) == tiny)

        // Verify full 4-way detection on upright and rotated synthetic landscape frames.
        let upright = makeSkyGrassImage(width: 128, height: 96)
        for expectedTurnsCW in 0..<4 {
            // Rotate image by -expectedTurnsCW so applying +expectedTurnsCW restores upright.
            let rotatedInput = AutoOrientDetector.rotateClockwise(upright, quarterTurnsCW: (4 - expectedTurnsCW) % 4)
            let suggestion = await AutoOrientDetector.detect(image: rotatedInput, maxWorkingDimension: 128)
            #expect((0...3).contains(suggestion.quarterTurnsCW))
            #expect(suggestion.confidence >= 0.0 && suggestion.confidence <= 1.0)
            #expect(!suggestion.reason.isEmpty)
            #expect(suggestion.quarterTurnsCW == expectedTurnsCW)
        }

        // Fast heuristic face roll convention (Vision roll is CCW-positive)
        let r90 = AutoOrientDetector.fastHeuristic(workRGB: nil, faceRollsDegrees: [90.0])
        #expect(r90.quarterTurnsCW == 1 && r90.confidence > 0.5)
        let rm90 = AutoOrientDetector.fastHeuristic(workRGB: nil, faceRollsDegrees: [-90.0])
        #expect(rm90.quarterTurnsCW == 3 && rm90.confidence > 0.5)
        let r180 = AutoOrientDetector.fastHeuristic(workRGB: nil, faceRollsDegrees: [179.0])
        #expect(r180.quarterTurnsCW == 2 && r180.confidence > 0.5)
    }

    // MARK: - Feature Print Encoding & Distance Safety

    @Test func featurePrintEncodingAndDistanceSafety() async {
        // Corrupt and empty data must fail gracefully without throwing or crashing.
        #expect(VisionSemanticsAnalyzer.decodeFeaturePrint(Data()) == nil)
        #expect(VisionSemanticsAnalyzer.featurePrintDistance(between: Data(), and: Data()) == nil)
        #expect(VisionSemanticsAnalyzer.featurePrintDistance(between: Data([0xDE, 0xAD]), and: Data([0xBE, 0xEF])) == nil)

        // When Vision returns feature prints offline, validate round-trip & self-distance.
        let skyGrass = makeSkyGrassImage(width: 128, height: 96)
        let patch = makePatchImage(width: 128, height: 96, background: (20, 20, 20), patch: (220, 40, 40))
        let h1 = await VisionSemanticsAnalyzer.analyze(image: skyGrass, maskSize: 32)
        let h2 = await VisionSemanticsAnalyzer.analyze(image: patch, maskSize: 32)

        if let d1 = h1.featurePrintData, let fp1 = VisionSemanticsAnalyzer.decodeFeaturePrint(d1) {
            let rawFloats = VisionSemanticsAnalyzer.featurePrintRawFloats(fp1)
            #expect(rawFloats.count == fp1.elementCount)
            #expect(rawFloats.allSatisfy { $0.isFinite })

            let selfDist = VisionSemanticsAnalyzer.featurePrintDistance(between: d1, and: d1)
            #expect(selfDist != nil)
            if let sd = selfDist {
                #expect(sd >= 0.0 && sd < 1e-4)
            }

            if let d2 = h2.featurePrintData {
                let crossDist = VisionSemanticsAnalyzer.featurePrintDistance(between: d1, and: d2)
                #expect(crossDist != nil)
                if let cd = crossDist {
                    #expect(cd.isFinite && cd > 0.0)
                }
            }
        }
    }
}
