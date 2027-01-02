import Foundation
import Testing
@testable import PakonImageFrontier
import PakonImageCore
import PakonImageContracts
import PakonTestFixtures

@Suite("Frontier Film Channels & Auto-Detection")
struct FrontierFilmChannelTests {
    private static func makeSyntheticFrame(
        rows: Int = 96,
        cols: Int = 144,
        rRange: (Double, Double),
        gRange: (Double, Double),
        bRange: (Double, Double)
    ) -> ImageU16 {
        var img = ImageU16(rows: rows, cols: cols, channels: 3)
        for y in 0..<rows {
            let fy = Double(y) / Double(max(rows - 1, 1))
            for x in 0..<cols {
                let fx = Double(x) / Double(max(cols - 1, 1))
                let tR = 0.7 * fy + 0.3 * fx
                let tG = 0.7 * (1.0 - fy) + 0.3 * fx
                let tB = 0.5 * fy + 0.5 * (1.0 - fx)
                img[y, x, 0] = UInt16(rRange.0 + tR * (rRange.1 - rRange.0))
                img[y, x, 1] = UInt16(gRange.0 + tG * (gRange.1 - gRange.0))
                img[y, x, 2] = UInt16(bRange.0 + tB * (bRange.1 - bRange.0))
            }
        }
        return img
    }

    @Test("Calibration descriptors preserve neutral row sums, invertibility, and Frontier tone parameters")
    func calibrationDescriptorInvariants() throws {
        let assets = try FrontierAssets.shared(repoRoot: TestFixtures.repoRoot)
        let baseFit = try assets.fit(tag: "pconi_base")
        let unitMatrix = assets.profileMatrix(.pakonPcOni)

        // Standard channel is exact identity
        let stdCal = FrontierChannelCalibration.forChannel(.standard)
        #expect(stdCal.effectiveMatrix(unitMatrix: unitMatrix) == unitMatrix)
        #expect(stdCal.apply(to: baseFit).x == baseFit.x)

        for channel in FrontierFilmChannel.allCases where channel.isConcrete {
            let cal = FrontierChannelCalibration.forChannel(channel)
            #expect(cal.channel == channel)
            #expect(cal.channelMatrix.count == 9)
            let allFinite = cal.channelMatrix.allSatisfy(\.isFinite)
            #expect(allFinite)

            // Determinant well-conditioned and positive
            let m = cal.channelMatrix
            let det = m[0] * (m[4] * m[8] - m[5] * m[7])
                - m[1] * (m[3] * m[8] - m[5] * m[6])
                + m[2] * (m[3] * m[7] - m[4] * m[6])
            #expect(det > 0.5 && det < 2.5, "Channel \(channel) matrix determinant \(det) out of physical range")

            // Applied fit keeps Frontier tone/exposure/HT/UO parameters untouched
            let applied = cal.apply(to: baseFit)
            #expect(applied.x.count == FrontierFit.nx)
            #expect(applied.x[0..<9] == baseFit.x[0..<9])
            #expect(applied.x[9] == baseFit.x[9])
            #expect(applied.x[20..<24] == baseFit.x[20..<24])
            #expect(applied.cap == baseFit.cap)
            #expect(applied.onePass == baseFit.onePass)
            #expect(applied.sDark == baseFit.sDark)

            // postMatrix rows sum to exactly 1.0 (neutral axis preservation)
            let pm = try FrontierFit.postMatrix(applied.x)
            for r in 0..<3 {
                let rowSum = pm[r * 3] + pm[r * 3 + 1] + pm[r * 3 + 2]
                #expect(abs(rowSum - 1.0) < 1e-12, "Channel \(channel) postMatrix row \(r) sum \(rowSum) != 1.0")
            }
        }
    }

    @Test("Auto-detector classifies real-world Opticolor, Ektar, Lomo 800, CineStill 800T, UltraMax, and edge cases")
    func autoDetectorMatrix() throws {
        let dutyRatio = [1.3937, 2.5084, 5.1882]

        func sigFromLeader(_ raw: [Double]) -> FrontierChannelAutoDetector.OpenGateBaseSignature? {
            let lvl = FrontierRoll.leaderBaseLevel(raw, enabled: true)
            return FrontierChannelAutoDetector.OpenGateBaseSignature(validatedLeaderLevel: lvl, dutyRatio: dutyRatio)
        }

        // 1. Opticolor 200 (PDX 21mm, no DX, clean leader + compressed R/G span)
        let optSig = try #require(sigFromLeader([42032, 29817, 37152]))
        let optDensity = FrontierChannelAutoDetector.RollDensitySummary(validFrameCount: 35, medianSpanR: 0.64, medianSpanG: 1.14, medianSpanB: 1.09)
        #expect(FrontierChannelAutoDetector.detect(dxName: nil, openGateBase: optSig, density: optDensity) == .opticolorNC200)

        // 2. Opticolor 200 with fogged leader (nil openGateBase) — still detected via multi-frame span ratio
        #expect(FrontierChannelAutoDetector.detect(dxName: nil, openGateBase: nil, density: optDensity) == .opticolorNC200)

        // 3. Bulk-loaded / respooled Opticolor 200 inside a reused Kodak UltraMax DX cassette
        #expect(FrontierChannelAutoDetector.detect(dxName: "Kodak UltraMax 400", openGateBase: optSig, density: optDensity) == .opticolorNC200)

        // 4. Kodak Ektar 100 with fogged leader + DX barcode
        let ektarDensity = FrontierChannelAutoDetector.RollDensitySummary(validFrameCount: 20, medianSpanR: 1.32, medianSpanG: 1.29, medianSpanB: 1.44)
        #expect(FrontierChannelAutoDetector.detect(dxName: "Kodak Ektar 100", openGateBase: nil, density: ektarDensity) == .ektar100)

        // 5. Kodak Ektar 100 with clean leader and NO DX barcode (must NOT confuse with Opticolor despite similar B-G ≈ 0.20!)
        let ektarSig = try #require(sigFromLeader([37190, 30820, 41429]))
        #expect(FrontierChannelAutoDetector.detect(dxName: nil, openGateBase: ektarSig, density: ektarDensity) == .ektar100)

        // 6. Kodak 800 / Lomo 800 with fogged leader + DX barcode (including ProdTable "Max/Supra 800")
        let lomoDensity = FrontierChannelAutoDetector.RollDensitySummary(validFrameCount: 36, medianSpanR: 1.09, medianSpanG: 0.96, medianSpanB: 0.99)
        #expect(FrontierChannelAutoDetector.detect(dxName: "Kodak 800", openGateBase: nil, density: lomoDensity) == .lomo800)
        #expect(FrontierChannelAutoDetector.detect(dxName: "Kodak Max/Supra 800", openGateBase: nil, density: lomoDensity) == .lomo800)
        #expect(FrontierChannelAutoDetector.detect(dxName: "Lomography Color Negative 800", openGateBase: nil, density: lomoDensity) == .lomo800)
        #expect(FrontierChannelAutoDetector.detect(dxName: "Kodak Portra 800", openGateBase: nil, density: lomoDensity) == .standard)

        // 7. CineStill 800T vs daylight CineStill/Vision3 and non-NC200 ORWO/Wolfen
        let csSig = try #require(sigFromLeader([45689, 31585, 28895]))
        let csDensity = FrontierChannelAutoDetector.RollDensitySummary(validFrameCount: 35, medianSpanR: 1.20, medianSpanG: 1.23, medianSpanB: 1.08)
        #expect(FrontierChannelAutoDetector.detect(dxName: nil, openGateBase: csSig, density: csDensity) == .cinestill800T)
        #expect(FrontierChannelAutoDetector.detect(dxName: "CineStill 800T", openGateBase: nil, density: lomoDensity) == .cinestill800T)
        #expect(FrontierChannelAutoDetector.detect(dxName: "Kodak Vision3 500T", openGateBase: nil, density: lomoDensity) == .cinestill800T)
        #expect(FrontierChannelAutoDetector.detect(dxName: "CineStill 50D", openGateBase: nil, density: lomoDensity) == .standard)
        #expect(FrontierChannelAutoDetector.detect(dxName: "CineStill 400D", openGateBase: nil, density: lomoDensity) == .standard)
        #expect(FrontierChannelAutoDetector.detect(dxName: "Kodak Vision3 250D", openGateBase: nil, density: lomoDensity) == .standard)
        #expect(FrontierChannelAutoDetector.detect(dxName: "ORWO Wolfen NC500", openGateBase: nil, density: lomoDensity) == .standard)
        #expect(FrontierChannelAutoDetector.detect(dxName: "Orwo 400", openGateBase: nil, density: lomoDensity) == .standard)

        // 8. Kodak UltraMax 400 (standard C-41)
        let umaxSig = try #require(sigFromLeader([48296, 32244, 29934]))
        let umaxDensity = FrontierChannelAutoDetector.RollDensitySummary(validFrameCount: 20, medianSpanR: 1.07, medianSpanG: 1.10, medianSpanB: 1.15)
        #expect(FrontierChannelAutoDetector.detect(dxName: "Kodak UltraMax 400", openGateBase: umaxSig, density: umaxDensity) == .standard)
        #expect(FrontierChannelAutoDetector.detect(dxName: nil, openGateBase: umaxSig, density: umaxDensity) == .standard)

        // 9. Edge cases:
        //    - Short 2-frame blue/underwater roll must not trigger Opticolor
        let shortLowRed = FrontierChannelAutoDetector.RollDensitySummary(validFrameCount: 2, medianSpanR: 0.55, medianSpanG: 1.05, medianSpanB: 1.05)
        #expect(FrontierChannelAutoDetector.detect(dxName: nil, openGateBase: umaxSig, density: shortLowRed) == .standard)
        //    - Clean standard Kodak orange leader (bMinusG ≈ 0.35) must NOT be overridden to Opticolor even under cyan/blue lighting
        let cyanRollDensity = FrontierChannelAutoDetector.RollDensitySummary(validFrameCount: 10, medianSpanR: 0.60, medianSpanG: 1.05, medianSpanB: 1.05)
        #expect(FrontierChannelAutoDetector.detect(dxName: nil, openGateBase: umaxSig, density: cyanRollDensity) == .standard)
        //    - Explicit Ektar DX match must NOT be overridden to Opticolor under cyan lighting
        #expect(FrontierChannelAutoDetector.detect(dxName: "Kodak Ektar 100", openGateBase: nil, density: cyanRollDensity) == .ektar100)
        //    - Base-fogged / clear-mask expired film (D_R=0.55, G-R=0.10, B-G=0.10) must NOT falsely match Ektar
        let expiredBase = FrontierChannelAutoDetector.OpenGateBaseSignature(
            validatedLeaderLevel: [0.35, 0.50, 0.82],
            dutyRatio: dutyRatio
        )
        #expect(FrontierChannelAutoDetector.detect(dxName: nil, openGateBase: expiredBase, density: umaxDensity) == .standard)

        // 10. Edge case: fogged/invalid leader produces nil OpenGateBaseSignature
        let foggedLvl = FrontierRoll.leaderBaseLevel([50, 50, 50], enabled: true) // <= rawBlack -> nil
        #expect(FrontierChannelAutoDetector.OpenGateBaseSignature(validatedLeaderLevel: foggedLvl, dutyRatio: dutyRatio) == nil)
    }

    @Test("FrontierRollSettings Codable fallback and measureDensitySummary edge cases")
    func settingsCodableAndDensitySummaryEdgeCases() throws {
        // Missing fields -> defaults
        let empty = try JSONDecoder().decode(FrontierRollSettings.self, from: Data("{}".utf8))
        #expect(empty == FrontierRollSettings())

        // Unknown / wrong-type fields fall back cleanly without throwing
        let unknown = try JSONDecoder().decode(
            FrontierRollSettings.self,
            from: Data(#"{"faceDetector":false,"underOver":"future","look":"future","filmChannel":"future"}"#.utf8)
        )
        #expect(unknown == FrontierRollSettings(faceDetector: false, underOver: .normal, look: .standard, filmChannel: .auto))

        // measureDensitySummary ignores flat frames and gate-clipped frames
        let flatImg = [Double](repeating: 0.4, count: 40 * 40 * 3)
        let gateImg = [Double](repeating: 0.99, count: 40 * 40 * 3)
        let emptySummary = FrontierChannelAutoDetector.measureDensitySummary(smallFrames: [(flatImg, 40, 40), (gateImg, 40, 40)])
        #expect(emptySummary.validFrameCount == 0)
    }

    @Test("FrontierRoll applies film channels, keeps openGateBaseDensity on unitMatrix, and maintains CPU/GPU parity")
    func frontierRollChannelApplicationAndParity() throws {
        let assets = try FrontierAssets.shared(repoRoot: TestFixtures.repoRoot)
        let unitMatrix = assets.profileMatrix(.pakonPcOni)
        let dutyRatio = [1.3937, 2.5084, 5.1882]
        let leader = [42032.0, 29817.0, 37152.0]
        let baseLevel = FrontierRoll.leaderBaseLevel(leader, enabled: true)

        // 3 frames mimicking compressed Wolfen NC200 red density span (R span ~0.55 D, G/B ~1.1 D)
        let frames = (0..<3).map { _ in
            Self.makeSyntheticFrame(
                rRange: (11000, 39000),
                gRange: (2200, 28000),
                bRange: (2800, 35000)
            )
        }

        let rollStd = try FrontierRoll(
            assets: assets,
            frames: frames,
            baseK: 0,
            matrix: unitMatrix,
            baseLevel: baseLevel,
            dutyRatio: dutyRatio,
            base: FrontierRoll.BaseOpts.fromEnv(assets, filmChannel: .standard)
        )
        let rollOpt = try FrontierRoll(
            assets: assets,
            frames: frames,
            baseK: 0,
            matrix: unitMatrix,
            baseLevel: baseLevel,
            dutyRatio: dutyRatio,
            base: FrontierRoll.BaseOpts.fromEnv(assets, filmChannel: .opticolorNC200)
        )
        let rollAuto = try FrontierRoll(
            assets: assets,
            frames: frames,
            baseK: 0,
            matrix: unitMatrix,
            baseLevel: baseLevel,
            dutyRatio: nil,
            detectionDutyRatio: dutyRatio,
            base: FrontierRoll.BaseOpts.fromEnv(assets, filmChannel: .auto, dxFilmName: nil)
        )

        // Auto resolves to Opticolor NC200 from leader + compressed R/G span
        #expect(rollAuto.requestedChannel == .auto)
        #expect(rollAuto.resolvedChannel == .opticolorNC200)
        #expect(rollOpt.resolvedChannel == .opticolorNC200)
        #expect(rollStd.resolvedChannel == .standard)

        // openGateBaseDensity must use unitMatrix, NOT effectiveMatrix (M_channel * M_unit),
        // so light.baseD is identical between Standard and Opticolor when dutyRatio is passed.
        #expect(rollStd.unitMatrix == unitMatrix)
        #expect(rollOpt.unitMatrix == unitMatrix)
        #expect(rollOpt.matrix != unitMatrix)
        #expect(rollStd.light.baseD == rollOpt.light.baseD)

        // Rendered output differs meaningfully between Standard and Opticolor NC200
        let controls = FrontierControls(adjust: nil, settings: FrontierRollSettings(faceDetector: false, underOver: .normal, look: .standard, filmChannel: .opticolorNC200))
        let cpuStd = try rollStd.renderPreviewU8(frameIndex: 0, orientedPart: frames[0], partHash: 1, controls: controls, preferGPU: false)
        let cpuOpt = try rollOpt.renderPreviewU8(frameIndex: 0, orientedPart: frames[0], partHash: 1, controls: controls, preferGPU: false)
        let gpuOpt = try rollOpt.renderPreviewU8(frameIndex: 0, orientedPart: frames[0], partHash: 2, controls: controls, preferGPU: true)

        var maxStdOptDiff = 0
        var maxCpuGpuDiff = 0
        for i in 0..<cpuOpt.data.count {
            maxStdOptDiff = max(maxStdOptDiff, abs(Int(cpuStd.data[i]) - Int(cpuOpt.data[i])))
            maxCpuGpuDiff = max(maxCpuGpuDiff, abs(Int(cpuOpt.data[i]) - Int(gpuOpt.data[i])))
        }
        #expect(maxStdOptDiff >= 10, "Opticolor NC200 channel should visibly alter output vs Standard")
        #expect(maxCpuGpuDiff <= 2, "Opticolor NC200 CPU vs Metal GPU max diff was \(maxCpuGpuDiff)")
    }
}
