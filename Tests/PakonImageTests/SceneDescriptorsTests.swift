import Foundation
import Testing
@testable import PakonImageCore
@testable import PakonImageAutoGrade

@Suite("SceneDescriptors")
struct SceneDescriptorsTests {
    private static func makeImage(width: Int = 100, height: Int = 100, pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) -> ImageU8 {
        var data = [UInt8](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = pixel(x, y)
                let idx = (y * width + x) * 3
                data[idx] = r
                data[idx + 1] = g
                data[idx + 2] = b
            }
        }
        return ImageU8(rows: height, cols: width, channels: 3, data: data)
    }

    private static func rotate90CW(_ img: ImageU8) -> ImageU8 {
        var out = ImageU8(rows: img.cols, cols: img.rows, channels: img.channels)
        for y in 0..<img.rows {
            for x in 0..<img.cols {
                for c in 0..<img.channels {
                    out[x, img.rows - 1 - y, c] = img[y, x, c]
                }
            }
        }
        return out
    }

    private static func rotate90CCW(_ img: ImageU8) -> ImageU8 {
        var out = ImageU8(rows: img.cols, cols: img.rows, channels: img.channels)
        for y in 0..<img.rows {
            for x in 0..<img.cols {
                for c in 0..<img.channels {
                    out[img.cols - 1 - x, y, c] = img[y, x, c]
                }
            }
        }
        return out
    }

    @Test func continuityNoStepCliffs() {
        let baseHK = AutoGrade.FrameStats(
            y02: 14, y25: 100, y50: 155, y75: 185, y95: 220, y98: 235, y99: 242,
            brightNeutralFrac: 0.29, darkFrac: 0.06
        )
        var perturbedHK = baseHK
        perturbedHK.brightNeutralFrac = 0.31
        let pHK1 = AutoGrade.analyzeScene(baseHK)
        let pHK2 = AutoGrade.analyzeScene(perturbedHK)
        #expect(abs(pHK2.targetMidOffset - pHK1.targetMidOffset) < 8.0)

        let baseLK = AutoGrade.FrameStats(
            y02: 4, y25: 24, y50: 81, y75: 120, y95: 180, y98: 195, y99: 210,
            darkFrac: 0.38
        )
        var perturbedLK = baseLK
        perturbedLK.y50 = 83
        let pLK1 = AutoGrade.analyzeScene(baseLK)
        let pLK2 = AutoGrade.analyzeScene(perturbedLK)
        #expect(abs(pLK2.targetMidOffset - pLK1.targetMidOffset) < 8.0)
    }

    @Test func backlitOrientationInvariance() {
        let upright = Self.makeImage(width: 120, height: 120) { _, y in
            if y < 60 {
                return (230, 230, 230)
            } else {
                return (18, 18, 18)
            }
        }
        let cw = Self.rotate90CW(upright)
        let ccw = Self.rotate90CCW(upright)

        let sUpright = AutoGrade.analyze(image: upright)
        let sCW = AutoGrade.analyze(image: cw)
        let sCCW = AutoGrade.analyze(image: ccw)

        let pUpright = AutoGrade.analyzeScene(sUpright, image: upright)
        let pCW = AutoGrade.analyzeScene(sCW, image: cw)
        let pCCW = AutoGrade.analyzeScene(sCCW, image: ccw)

        #expect(pUpright.backlitWeight > 0.6)
        #expect(abs(pCW.backlitWeight - pUpright.backlitWeight) < 0.05)
        #expect(abs(pCCW.backlitWeight - pUpright.backlitWeight) < 0.05)
    }

    @Test func visionSubjectMaskBacklitDetection() {
        let width = 100
        let height = 100
        let img = Self.makeImage(width: width, height: height) { x, y in
            if x >= 30 && x < 70 && y >= 30 && y < 70 {
                return (45, 45, 45)
            } else {
                return (235, 235, 235)
            }
        }
        let maskW = 50
        let maskH = 50
        var subjectMask = [Float](repeating: 0.0, count: maskW * maskH)
        for my in 0..<maskH {
            for mx in 0..<maskW {
                if mx >= 15 && mx < 35 && my >= 15 && my < 35 {
                    subjectMask[my * maskW + mx] = 1.0
                }
            }
        }
        let semantic = AutoGrade.SemanticFrameContext(
            hasFaces: true,
            faceCount: 1,
            subjectFraction: 0.16,
            subjectMask: subjectMask,
            maskWidth: maskW,
            maskHeight: maskH
        )
        let stats = AutoGrade.analyze(image: img)
        let profile = AutoGrade.analyzeScene(stats, semantic: semantic, image: img)

        #expect(profile.backlitWeight > 0.65)
        #expect(profile.subjectLumaGap > 100.0)
    }

    @Test func highKeySnowWithDarkSubjectStaysBrightCloudOrSnow() {
        let width = 100
        let height = 100
        let img = Self.makeImage(width: width, height: height) { x, y in
            if x >= 35 && x < 65 && y >= 30 && y < 70 {
                return (65, 65, 65) // dark-clothed skier
            } else {
                return (220, 220, 220) // bright snowfield
            }
        }
        let maskW = 50
        let maskH = 50
        var subjectMask = [Float](repeating: 0.0, count: maskW * maskH)
        for my in 0..<maskH {
            for mx in 0..<maskW {
                if mx >= 17 && mx < 33 && my >= 15 && my < 35 {
                    subjectMask[my * maskW + mx] = 1.0
                }
            }
        }
        let semantic = AutoGrade.SemanticFrameContext(
            hasFaces: true,
            faceCount: 1,
            subjectFraction: 0.12,
            snowOrCloudFraction: 0.78,
            subjectMask: subjectMask,
            maskWidth: maskW,
            maskHeight: maskH
        )
        let stats = AutoGrade.analyze(image: img)
        #expect(stats.brightNeutralFrac >= 0.60)
        #expect(stats.y50 >= 180.0)

        let profile = AutoGrade.analyzeScene(stats, semantic: semantic, image: img)
        #expect(profile.kind == .brightCloudOrSnow)
        #expect(profile.highKeyWeight > profile.backlitWeight)
    }

    @Test func sessionPoolingPullsOutlierTowardMedian() {
        let high0 = AutoGrade.analyzeScene(AutoGrade.FrameStats(
            y02: 12, y25: 110, y50: 180, y75: 205, y95: 228, y98: 234, y99: 240,
            brightNeutralFrac: 0.55, darkFrac: 0.05
        ))
        let high1 = AutoGrade.analyzeScene(AutoGrade.FrameStats(
            y02: 14, y25: 108, y50: 175, y75: 202, y95: 226, y98: 232, y99: 238,
            brightNeutralFrac: 0.50, darkFrac: 0.06
        ))
        let outlier = AutoGrade.analyzeScene(AutoGrade.FrameStats(
            y02: 4, y25: 18, y50: 50, y75: 90, y95: 160, y98: 185, y99: 200,
            brightNeutralFrac: 0.05, darkFrac: 0.52
        ))

        let profiles = [high0, high1, outlier]
        let pooled = AutoGrade.poolSceneProfiles(
            profiles,
            sessionAssignments: [10: 1, 11: 1, 12: 1],
            frameIndices: [10, 11, 12]
        )

        #expect(pooled.count == 3)
        #expect(pooled[2].highKeyWeight > outlier.highKeyWeight)
        #expect(pooled[2].lowKeyWeight < outlier.lowKeyWeight)
        #expect(pooled[2].backlitWeight == outlier.backlitWeight)
        #expect(pooled[2].flatHazyWeight == outlier.flatHazyWeight)
    }

    @Test func backwardCompatibleSceneKinds() {
        // 1. Bright cloud + blue sky + dark tree silhouette (Saastal Frame 12 archetype)
        let cloudImg = Self.makeImage(width: 120, height: 120) { x, y in
            if y < 38 && x < 70 {
                return (62, 108, 148)
            } else if y > 90 && (x % 9 < 5) {
                return (18, 16, 15)
            } else {
                let v = UInt8(min(210, 150 + ((x + y) % 52)))
                return (v, v, v)
            }
        }
        let cloudStats = AutoGrade.analyze(image: cloudImg)
        #expect(AutoGrade.analyzeScene(cloudStats).kind == .brightCloudOrSnow)

        // 2. High-key snow scene
        let snowStats = AutoGrade.FrameStats(
            y02: 12, y25: 110, y50: 180, y75: 205, y95: 228, y98: 234, y99: 240,
            brightNeutralFrac: 0.55, darkFrac: 0.05
        )
        #expect(AutoGrade.analyzeScene(snowStats).kind == .brightCloudOrSnow)

        // 3. Low-key shadow scene
        let lowKeyStats = AutoGrade.FrameStats(
            y02: 2, y25: 15, y50: 45, y75: 85, y95: 155, y98: 180, y99: 195,
            darkFrac: 0.52
        )
        #expect(AutoGrade.analyzeScene(lowKeyStats).kind == .lowKeyShadow)

        // 4. Backlit silhouette scene
        let backlitStats = AutoGrade.FrameStats(
            y02: 2, y25: 18, y50: 88, y75: 165, y95: 228, y98: 238, y99: 245,
            darkFrac: 0.34, upperHalfMeanY: 170, lowerHalfMeanY: 55
        )
        #expect(AutoGrade.analyzeScene(backlitStats).kind == .backlitSilhouette)

        // 5. Warm sunlit golden foliage
        let foliageImg = Self.makeImage(width: 120, height: 120) { x, y in
            let t = Double(x + y) / 238.0
            if y >= 96 {
                return (24, 22, 18)
            } else if y < 22 && x < 65 {
                return (252, 250, 245)
            } else if t < 0.25 {
                return (120, 106, 88)
            } else {
                return (186, 166, 144)
            }
        }
        let foliageStats = AutoGrade.analyze(image: foliageImg)
        #expect(AutoGrade.analyzeScene(foliageStats).kind == .standard)

        // 6. Outdoor sky-over-ground landscape
        let landscapeStats = AutoGrade.FrameStats(
            y02: 8, y05: 14, y10: 22, y25: 44, y50: 118, y75: 168, y90: 205, y95: 224, y98: 238, y99: 244,
            darkFrac: 0.25, upperHalfMeanY: 158, lowerHalfMeanY: 98
        )
        #expect(AutoGrade.analyzeScene(landscapeStats).kind == .standard)

        // 7. Dust speck standard frame
        let dustSpeckStandard = AutoGrade.FrameStats(
            y01: 0, y02: 0.5, y05: 12, y10: 24, y25: 48, y50: 128, y75: 178, y90: 215, y95: 230, y98: 242, y99: 248,
            darkFrac: 0.14
        )
        #expect(AutoGrade.analyzeScene(dustSpeckStandard).kind == .standard)
    }

    @Test func thinNegativeMaxSafeShadowLift() {
        let freshStats = AutoGrade.FrameStats(y05: 28, y50: 128, y95: 230)
        let freshInput = AutoGrade.FilmPhysicsInput(
            filmStockName: "Kodak Portra 160",
            nominalISO: 100,
            dmin: [0.65, 0.43, 0.30]
        )
        let freshProfile = FilmPhysics.analyze(input: freshInput, stats: freshStats)
        #expect(freshProfile.maxSafeShadowLift >= 100)

        let thinStats = AutoGrade.FrameStats(y05: 4, y50: 50, y95: 190)
        let agedInput = AutoGrade.FilmPhysicsInput(
            filmStockName: "Kodak Portra 1600",
            nominalISO: 1600,
            dmin: [0.16, 0.18, 0.08]
        )
        let agedProfile = FilmPhysics.analyze(input: agedInput, stats: thinStats)
        #expect(agedProfile.thinNegativeNoiseFloor > 0.65)
        #expect(agedProfile.maxSafeShadowLift <= 65)
    }
}
