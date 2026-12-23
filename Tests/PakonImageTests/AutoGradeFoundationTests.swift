import Foundation
import Testing
@testable import PakonImage
@testable import PakonImageAutoGrade
@testable import PakonImageColour
@testable import PakonImageContracts
@testable import PakonImageCore

@Suite("AutoGrade Foundation: LabLookDNA, Orient.applyF32 & ActiveFrameROI")
struct AutoGradeFoundationTests {
    private static let allActiveLooks: [LabLookKind] = [
        .pakon, .frontier, .noritsu, .nlp, .carmencita, .ecn2Cinema,
    ]

    // MARK: - LabLookDNA.applyLab vs ICC.applyLabLookDNA

    @Test("LabLookDNA.applyLab matches ICC.applyLabLookDNA across all 6 looks on a 5x5x5 sRGB grid")
    func labLookDNAParityWithICC() {
        let n = 5
        let denom = Float(n - 1)
        for kind in Self.allActiveLooks {
            let dna = LabLookDNA.preset(for: kind)!
            var maxErr: Float = 0.0
            for r in 0..<n {
                for g in 0..<n {
                    for b in 0..<n {
                        let mft = ICC.srgbToLab((Float(r) / denom, Float(g) / denom, Float(b) / denom))
                        let iccOut = ICC.applyLabLookDNA(mft, kind: kind)

                        let rawL = mft.0 * (65535.0 / 65280.0 * 100.0)
                        let rawA = mft.1 * (65535.0 / 256.0) - 128.0
                        let rawB = mft.2 * (65535.0 / 256.0) - 128.0
                        let dnaOut = dna.applyLab((L: rawL, a: rawA, b: rawB))

                        let packed0 = min(max(dnaOut.L / 100.0 * 65280.0 / 65535.0, 0.0), 1.0)
                        let packed1 = min(max((dnaOut.a + 128.0) * 256.0 / 65535.0, 0.0), 1.0)
                        let packed2 = min(max((dnaOut.b + 128.0) * 256.0 / 65535.0, 0.0), 1.0)

                        maxErr = max(maxErr, abs(iccOut.0 - packed0))
                        maxErr = max(maxErr, abs(iccOut.1 - packed1))
                        maxErr = max(maxErr, abs(iccOut.2 - packed2))
                    }
                }
            }
            #expect(maxErr < 1e-4, "Parity error for \(kind.rawValue): \(maxErr)")
        }
    }

    // MARK: - LabLookDNA.applyLinearSrgb

    @Test("LabLookDNA.applyLinearSrgb is identity when all parameters are zero and handles non-finite inputs")
    func labLookDNAApplyLinearSrgbIdentityAndNonFinite() {
        let zeroDNA = LabLookDNA(
            contrast: 0, toe: 0, shoulder: 0, midLift: 0,
            shA: 0, shB: 0, midA: 0, midB: 0, hiA: 0, hiB: 0,
            chromaScale: 0, skinPeachA: 0, skinPeachB: 0, greenTwist: 0
        )

        let n = 5
        let denom = Float(n - 1)
        var maxErr: Float = 0.0
        for r in 0..<n {
            for g in 0..<n {
                for b in 0..<n {
                    let inp = SIMD3<Float>(Float(r) / denom, Float(g) / denom, Float(b) / denom)
                    let out = zeroDNA.applyLinearSrgb(inp)
                    maxErr = max(maxErr, abs(out.x - inp.x))
                    maxErr = max(maxErr, abs(out.y - inp.y))
                    maxErr = max(maxErr, abs(out.z - inp.z))
                }
            }
        }
        #expect(maxErr < 1e-4, "Zero DNA linear sRGB round-trip error: \(maxErr)")

        // Active look monotonicity along neutral ramp
        let frontier = LabLookDNA.preset(for: .frontier)!
        var prevLuma: Float = -1.0
        for i in 0...20 {
            let v = Float(i) / 20.0
            let out = frontier.applyLinearSrgb(SIMD3<Float>(v, v, v))
            let luma = 0.2126 * out.x + 0.7152 * out.y + 0.0722 * out.z
            #expect(luma.isFinite && luma >= 0.0 && luma <= 1.0)
            #expect(luma >= prevLuma)
            prevLuma = luma
        }

        // Non-finite inputs are handled gracefully without NaN/Inf propagation
        let nonFiniteInputs: [SIMD3<Float>] = [
            SIMD3<Float>(.nan, 0.5, -0.2),
            SIMD3<Float>(.infinity, -.infinity, 1.5),
        ]
        for bad in nonFiniteInputs {
            let out = frontier.applyLinearSrgb(bad)
            #expect(out.x.isFinite && out.x >= 0.0 && out.x <= 1.0)
            #expect(out.y.isFinite && out.y >= 0.0 && out.y <= 1.0)
            #expect(out.z.isFinite && out.z >= 0.0 && out.z <= 1.0)
        }

        // applyLab returns non-finite input unchanged
        let badLab = frontier.applyLab((L: .nan, a: 1.0, b: 2.0))
        #expect(badLab.L.isNaN && badLab.a == 1.0 && badLab.b == 2.0)
    }

    // MARK: - Orient.applyF32 vs Orient.applyU8

    @Test("Orient.applyF32 matches Orient.applyU8 across all 8 D4 orientations and multiple baseK values")
    func orientApplyF32MatchesU8() {
        let rows = 12
        let cols = 17
        var u8Data = [UInt8](repeating: 0, count: rows * cols * 3)
        var f32Data = [Float](repeating: 0, count: rows * cols * 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let off = (y * cols + x) * 3
                let r = UInt8((y * 19 + x * 7) % 256)
                let g = UInt8((y * 11 + x * 13 + 40) % 256)
                let b = UInt8((y * 3 + x * 29 + 90) % 256)
                u8Data[off] = r
                u8Data[off + 1] = g
                u8Data[off + 2] = b
                f32Data[off] = Float(r)
                f32Data[off + 1] = Float(g)
                f32Data[off + 2] = Float(b)
            }
        }
        let imgU8 = ImageU8(rows: rows, cols: cols, channels: 3, data: u8Data)
        let imgF32 = ImageF32(rows: rows, cols: cols, channels: 3, data: f32Data)

        let rotates: [Int32] = [0, 90, 180, 270]
        let flips: [(Bool, Bool)] = [(false, false), (true, false), (false, true), (true, true)]
        let baseKs = [0, 1, 2, 3]

        for baseK in baseKs {
            for rot in rotates {
                for (fh, fv) in flips {
                    let orient = Orient(rotate: rot, flipH: fh, flipV: fv)
                    let outU8 = orient.applyU8(imgU8, baseK: baseK)
                    let outF32 = orient.applyF32(imgF32, baseK: baseK)
                    #expect(outF32.rows == outU8.rows)
                    #expect(outF32.cols == outU8.cols)
                    #expect(outF32.channels == outU8.channels)
                    #expect(outF32.data.count == outU8.data.count)
                    for i in 0..<outU8.data.count {
                        #expect(outF32.data[i] == Float(outU8.data[i]))
                    }
                }
            }
        }
    }

    // MARK: - ActiveFrameROI

    private static func makeTexturedImage(rows: Int, cols: Int, base: Int = 128, amp: Int = 40) -> ImageU8 {
        var data = [UInt8](repeating: 0, count: rows * cols * 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let wave = ((x * 7 + y * 13) % max(1, amp * 2)) - amp
                let v = UInt8(min(255, max(0, base + wave)))
                let off = (y * cols + x) * 3
                data[off] = v
                data[off + 1] = UInt8(min(255, max(0, Int(v) + ((x % 5) - 2) * 3)))
                data[off + 2] = UInt8(min(255, max(0, Int(v) + ((y % 5) - 2) * 3)))
            }
        }
        return ImageU8(rows: rows, cols: cols, channels: 3, data: data)
    }

    @Test("detectActiveROI handles borderless, black letterbox, white border, and moody dark night scenes")
    func activeROIDetectionCases() {
        let rows = 200
        let cols = 300
        let defX = Int((Double(cols) * 0.06).rounded())
        let defY = Int((Double(rows) * 0.06).rounded())

        // 1. Borderless textured photo stays at exact 6% inset
        let borderless = Self.makeTexturedImage(rows: rows, cols: cols, base: 128, amp: 50)
        let r1 = AutoGrade.detectActiveROI(image: borderless)
        #expect(r1 == AutoGrade.ActiveROI(x0: defX, x1: cols - defX, y0: defY, y1: rows - defY))

        // 2. Black-letterboxed pano (15% pure black bars top & bottom)
        var letterbox = Self.makeTexturedImage(rows: rows, cols: cols, base: 130, amp: 45)
        let barH = Int((Double(rows) * 0.15).rounded()) // 30 px
        for y in 0..<rows {
            if y < barH || y >= rows - barH {
                for x in 0..<cols {
                    let off = (y * cols + x) * 3
                    letterbox.data[off] = 0
                    letterbox.data[off + 1] = 0
                    letterbox.data[off + 2] = 0
                }
            }
        }
        let r2 = AutoGrade.detectActiveROI(image: letterbox)
        #expect(r2.y0 >= barH + 2 && r2.y0 <= barH + 4)
        #expect(r2.y1 <= rows - barH - 2 && r2.y1 >= rows - barH - 4)
        #expect(r2.x0 == defX && r2.x1 == cols - defX)

        // 3. White-bordered scan (14% white border left & right)
        var whiteBorder = Self.makeTexturedImage(rows: rows, cols: cols, base: 120, amp: 40)
        let barW = Int((Double(cols) * 0.14).rounded()) // 42 px
        for y in 0..<rows {
            for x in 0..<cols {
                if x < barW || x >= cols - barW {
                    let off = (y * cols + x) * 3
                    whiteBorder.data[off] = 252
                    whiteBorder.data[off + 1] = 252
                    whiteBorder.data[off + 2] = 252
                }
            }
        }
        let r3 = AutoGrade.detectActiveROI(image: whiteBorder)
        #expect(r3.x0 >= barW + 2 && r3.x0 <= barW + 4)
        #expect(r3.x1 <= cols - barW - 2 && r3.x1 >= cols - barW - 4)
        #expect(r3.y0 == defY && r3.y1 == rows - defY)

        // 4. Moody dark night scene with real texture (stdDev >= 10) is NOT over-trimmed past 6%
        let moody = Self.makeTexturedImage(rows: rows, cols: cols, base: 18, amp: 18)
        let r4 = AutoGrade.detectActiveROI(image: moody)
        #expect(r4 == AutoGrade.ActiveROI(x0: defX, x1: cols - defX, y0: defY, y1: rows - defY))
    }

    @Test("detectActiveROI handles tiny images, single-channel frames, and negative inset fractions")
    func activeROIEdgeCases() {
        let oneByOne = ImageU8(rows: 1, cols: 1, channels: 3, data: [100, 100, 100])
        let r1 = AutoGrade.detectActiveROI(image: oneByOne)
        #expect(r1 == AutoGrade.ActiveROI(x0: 0, x1: 1, y0: 0, y1: 1))

        let twoByTwo = ImageU8(rows: 2, cols: 2, channels: 1, data: [0, 255, 128, 64])
        let r2 = AutoGrade.detectActiveROI(image: twoByTwo)
        #expect(r2.x0 >= 0 && r2.x1 <= 2 && r2.x1 > r2.x0)
        #expect(r2.y0 >= 0 && r2.y1 <= 2 && r2.y1 > r2.y0)

        let rows = 100
        let cols = 120
        var gray = [UInt8](repeating: 120, count: rows * cols)
        let bar = 16
        for y in 0..<rows {
            for x in 0..<cols {
                if y < bar || y >= rows - bar {
                    gray[y * cols + x] = 0
                } else {
                    gray[y * cols + x] = UInt8(80 + ((x * 17 + y * 11) % 90))
                }
            }
        }
        let grayImg = ImageU8(rows: rows, cols: cols, channels: 1, data: gray)
        let rGray = AutoGrade.detectActiveROI(image: grayImg)
        #expect(rGray.y0 >= bar + 2 && rGray.y0 <= bar + 4)
        #expect(rGray.y1 <= rows - bar - 2 && rGray.y1 >= rows - bar - 4)

        let rNeg = AutoGrade.detectActiveROI(image: grayImg, defaultInsetFraction: -0.5, maxTrimFraction: -0.2)
        #expect(rNeg.x0 >= 0 && rNeg.x1 <= cols && rNeg.x1 > rNeg.x0)
        #expect(rNeg.y0 >= 0 && rNeg.y1 <= rows && rNeg.y1 > rNeg.y0)
    }

    // MARK: - RA-4 Cyan-Sky & Red-Purity Lobes + Modern DX Fallback

    @Test("RA-4 cyan-sky and red-purity lobes cause zero shift on Fitzpatrick I-VI skin patches")
    func ra4LobesZeroSkinShift() {
        let base = LabLookDNA(
            contrast: -0.13, toe: 0.09, shoulder: 0.16, midLift: 0.015,
            shA: -0.3, shB: -0.1, midA: -0.1, midB: 0.4, hiA: 0.0, hiB: 0.4,
            chromaScale: 0.12, skinPeachA: 0.4, skinPeachB: 0.5, greenTwist: 0.0,
            cyanSkyShift: 0.0, redPurityBoost: 0.0
        )
        let active = LabLookDNA(
            contrast: -0.13, toe: 0.09, shoulder: 0.16, midLift: 0.015,
            shA: -0.3, shB: -0.1, midA: -0.1, midB: 0.4, hiA: 0.0, hiB: 0.4,
            chromaScale: 0.12, skinPeachA: 0.4, skinPeachB: 0.5, greenTwist: 0.0,
            cyanSkyShift: 0.22, redPurityBoost: 0.14
        )
        let rad = Float(50.0 * Double.pi / 180.0)
        let aSkin = 18.0 * cosf(rad)
        let bSkin = 18.0 * sinf(rad)
        for lVal: Float in [35.0, 55.0, 75.0] {
            let outBase = base.applyLab((L: lVal, a: aSkin, b: bSkin))
            let outActive = active.applyLab((L: lVal, a: aSkin, b: bSkin))
            #expect(abs(outActive.a - outBase.a) < 1e-5, "Skin dA at L=\(lVal): \(outActive.a - outBase.a)")
            #expect(abs(outActive.b - outBase.b) < 1e-5, "Skin dB at L=\(lVal): \(outActive.b - outBase.b)")
        }
    }

    @Test("RA-4 cyan-sky lobe rotates quadrant III sky toward cobalt while leaving foliage and neutral grey untouched")
    func ra4CyanSkyRotation() {
        let base = LabLookDNA(
            contrast: 0, toe: 0, shoulder: 0, midLift: 0,
            shA: 0, shB: 0, midA: 0, midB: 0, hiA: 0, hiB: 0,
            chromaScale: 0, skinPeachA: 0, skinPeachB: 0, greenTwist: 0,
            cyanSkyShift: 0.0, redPurityBoost: 0.0
        )
        let active = LabLookDNA(
            contrast: 0, toe: 0, shoulder: 0, midLift: 0,
            shA: 0, shB: 0, midA: 0, midB: 0, hiA: 0, hiB: 0,
            chromaScale: 0, skinPeachA: 0, skinPeachB: 0, greenTwist: 0,
            cyanSkyShift: 0.22, redPurityBoost: 0.14
        )

        let sky = active.applyLab((L: 72.0, a: -19.0, b: -19.0))
        #expect(sky.a > -19.0 + 2.5, "Expected cobalt rotation outA > -16.5, got \(sky.a)")
        #expect(sky.b < -19.0 - 2.0, "Expected cobalt rotation outB < -21.0, got \(sky.b)")

        let foliageBase = base.applyLab((L: 50.0, a: -15.0, b: 20.0))
        let foliageActive = active.applyLab((L: 50.0, a: -15.0, b: 20.0))
        #expect(abs(foliageActive.a - foliageBase.a) < 1e-5)
        #expect(abs(foliageActive.b - foliageBase.b) < 1e-5)

        let greyBase = base.applyLab((L: 55.0, a: -1.0, b: -2.0))
        let greyActive = active.applyLab((L: 55.0, a: -1.0, b: -2.0))
        #expect(abs(greyActive.a - greyBase.a) < 1e-5)
        #expect(abs(greyActive.b - greyBase.b) < 1e-5)
    }

    @Test("RA-4 red-purity lobe boosts pure crimson/red chroma")
    func ra4RedPurityBoost() {
        let dna = LabLookDNA(
            contrast: 0, toe: 0, shoulder: 0, midLift: 0,
            shA: 0, shB: 0, midA: 0, midB: 0, hiA: 0, hiB: 0,
            chromaScale: 0, skinPeachA: 0, skinPeachB: 0, greenTwist: 0,
            cyanSkyShift: 0.22, redPurityBoost: 0.14
        )
        let red = dna.applyLab((L: 48.0, a: 30.0, b: 10.0))
        #expect(red.a > 30.0 * 1.08, "Expected red outA > 32.4, got \(red.a)")
    }

    @Test("ProdTable modern DX fallback resolves product 95 to Kodak Ektar 100")
    func prodTableModernDXFallback() {
        let info = ProdTable().lookup(product: 95, generation: 11)
        #expect(info == FilmInfo(name: "Kodak Ektar 100", iso: 100, product: 95, generation: 11))
    }

    @Test("NLP preset keeps shadow toe controlled and neutral")
    func nlpPresetShadowToeAndNeutrality() {
        let nlp = LabLookDNA.preset(for: .nlp)!
        #expect(nlp.applyToneL(0.05) <= 0.062)
        #expect(nlp.shA == 0.0)
        #expect(nlp.shB == 0.0)
    }

    @Test("NLP blackPin grounds RA-4 black floor while opening shadow detail and rolling highlights")
    func nlpBlackPinAndOpenShadowCurve() {
        let nlp = LabLookDNA.preset(for: .nlp)!
        #expect(nlp.blackPin > 1.0)
        #expect(nlp.applyToneL(0.02) < 0.015, "Expected true-black pin at t=0.02, got \(nlp.applyToneL(0.02))")
        #expect(nlp.applyToneL(0.20) > 0.24, "Expected open shadow detail at t=0.20, got \(nlp.applyToneL(0.20))")
        #expect(nlp.applyToneL(0.85) < 0.83, "Expected soft highlight roll-off at t=0.85, got \(nlp.applyToneL(0.85))")
        var prev: Float = -1.0
        for i in 0...200 {
            let v = nlp.applyToneL(Float(i) / 200.0)
            #expect(v > prev, "NLP applyToneL must remain strictly monotonic at i=\(i)")
            prev = v
        }
    }

    @Test("redPurityBoost ignores low-chroma pinkish concrete while boosting saturated crimson")
    func redPurityBoostChromaGate() {
        let base = LabLookDNA(
            contrast: 0, toe: 0, shoulder: 0, midLift: 0,
            shA: 0, shB: 0, midA: 0, midB: 0, hiA: 0, hiB: 0,
            chromaScale: 0, skinPeachA: 0, skinPeachB: 0, greenTwist: 0,
            cyanSkyShift: 0.0, redPurityBoost: 0.0
        )
        let active = LabLookDNA(
            contrast: 0, toe: 0, shoulder: 0, midLift: 0,
            shA: 0, shB: 0, midA: 0, midB: 0, hiA: 0, hiB: 0,
            chromaScale: 0, skinPeachA: 0, skinPeachB: 0, greenTwist: 0,
            cyanSkyShift: 0.0, redPurityBoost: 0.14
        )

        let concreteBase = base.applyLab((L: 28.0, a: 13.0, b: 11.0))
        let concreteActive = active.applyLab((L: 28.0, a: 13.0, b: 11.0))
        #expect(concreteActive.L == concreteBase.L)
        #expect(concreteActive.a == concreteBase.a)
        #expect(concreteActive.b == concreteBase.b)

        let crimsonBase = base.applyLab((L: 42.0, a: 55.0, b: 22.0))
        let crimsonActive = active.applyLab((L: 42.0, a: 55.0, b: 22.0))
        #expect(crimsonActive.a > crimsonBase.a)
        #expect(crimsonActive.b > crimsonBase.b)
    }

    @Test("ProdTable per-generation modern DX fallback resolves UltraMax 400 and Ektar 100")
    func prodTablePerGenerationModernDXFallback() {
        let table = ProdTable()
        let ultraMax = table.lookup(product: 95, generation: 7)
        #expect(ultraMax == FilmInfo(name: "Kodak UltraMax 400", iso: 400, product: 95, generation: 7))

        let ektar = table.lookup(product: 95, generation: 11)
        #expect(ektar == FilmInfo(name: "Kodak Ektar 100", iso: 100, product: 95, generation: 11))
    }

    @Test("ProdTable zero-speed legacy entry falls through to modern per-generation fallback")
    func prodTableZeroSpeedEntryFallsThroughToModernFallback() {
        let dpi = """
        # 95 KODAK ROYAL GOLD 135
        0 100 400 1000 0 0 0 0 0 0 0 0 0 0 0 0
        """
        let table = ProdTable.parse(dpi)
        #expect(table.lookup(product: 95, generation: 7) == FilmInfo(name: "Kodak UltraMax 400", iso: 400, product: 95, generation: 7))
        #expect(table.lookup(product: 95, generation: 11) == FilmInfo(name: "Kodak Ektar 100", iso: 100, product: 95, generation: 11))
        #expect(table.lookup(product: 95, generation: 2) == FilmInfo(name: "Kodak Royal Gold 135 400", iso: 400, product: 95, generation: 2))
    }

    @Test("RollEnv defaults useFalloff to false and rpdOutputCurve to kodakRA4")
    func rollEnvDefaultsUseFalloffFalse() {
        let env = RollEnv(
            repoRoot: URL(fileURLWithPath: "/tmp"),
            tempDir: URL(fileURLWithPath: "/tmp")
        )
        #expect(env.useFalloff == false)
        #expect(env.rpdOutputCurve == .kodakRA4)
    }

    @Test("RpdLinearTable preserves exact neutrals, pins true black, opens shadows, and rolls highlights")
    func rpdLinearTableProperties() {
        let tbl = RpdLinearTable.shared
        #expect(tbl.n == 52)
        // Below black floor grid node (i=6 -> rpd=481.8) is pinned at exact true black;
        // at rpd=540 (interpolated between i=6 and i=7) output remains near-zero.
        let blk = tbl.lookup(480.0 / 4095.0, 480.0 / 4095.0, 480.0 / 4095.0)
        #expect(blk.0 == 0.0 && blk.1 == 0.0 && blk.2 == 0.0)
        let blkEdge = tbl.lookup(540.0 / 4095.0, 540.0 / 4095.0, 540.0 / 4095.0)
        #expect(blkEdge.1 < 0.01, "Expected near-zero black floor at rpd=540, got \(blkEdge.1)")
        // Open shadow detail at rpd ~ 1124 (far brighter than Kodak RA-4's ~23/255).
        let sh = tbl.lookup(1124.0 / 4095.0, 1124.0 / 4095.0, 1124.0 / 4095.0)
        #expect(sh.1 > 50.0 / 255.0, "Expected open shadow at rpd=1124, got \(sh.1 * 255.0)/255")
        #expect(abs(sh.0 - sh.1) < 1e-5 && abs(sh.1 - sh.2) < 1e-5)
        // Smooth highlight shoulder keeps rpd ~ 2409 strictly below 1.0.
        let hi = tbl.lookup(2409.0 / 4095.0, 2409.0 / 4095.0, 2409.0 / 4095.0)
        #expect(hi.1 < 1.0 && hi.1 > 0.90, "Expected soft shoulder at rpd=2409, got \(hi.1)")
        // Strict monotonicity along neutral diagonal past black floor.
        var prev: Float = -1.0
        for i in 8..<52 {
            let t = Float(i) / 51.0
            let v = tbl.lookup(t, t, t)
            #expect(abs(v.0 - v.1) < 1e-5 && abs(v.1 - v.2) < 1e-5, "Neutral mismatch at i=\(i)")
            #expect(v.1 >= prev, "Non-monotonic at i=\(i): \(v.1) < \(prev)")
            if i <= 38 {
                #expect(v.1 > prev, "Expected strictly increasing at i=\(i)")
            }
            prev = v.1
        }
    }

    @Test("ICC.adjustedTableFromSrgbBase applies saturation and LabLookDNA without rpd.pf")
    func adjustedTableFromSrgbBaseAppliesLookWithoutRpdPf() throws {
        let base = RpdLinearTable.shared
        let dummyFolder = URL(fileURLWithPath: "/nonexistent-profiles-folder")
        let identity = try ICC.adjustedTableFromSrgbBase(
            base: base, baseTag: "test_lin", folder: dummyFolder, saturation: 0, tone: .none, labLook: .none
        )
        #expect(identity.cacheToken == base.cacheToken)
        let styled = try ICC.adjustedTableFromSrgbBase(
            base: base, baseTag: "test_lin", folder: dummyFolder, saturation: 2, tone: .none, labLook: .nlp
        )
        #expect(styled.n == base.n)
        let sBase = base.lookup(0.45, 0.35, 0.25)
        let sOut = styled.lookup(0.45, 0.35, 0.25)
        #expect(sOut != sBase)
        #expect(sOut.0.isFinite && sOut.1.isFinite && sOut.2.isFinite)
    }

    @Test("AutoGrade.solveV2 supports linearDensity curve with exact postPfdRpd")
    func autoGradeV2LinearDensityRunsCleanly() {
        let w = 64, h = 48
        var img = ImageU8(rows: h, cols: w, channels: 3)
        var rpd = ImageF32(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 3
                let t = Float(x) / Float(w - 1)
                let v = UInt8(min(max(Int((t * 220.0 + 12.0).rounded()), 0), 255))
                img.data[p] = v
                img.data[p + 1] = v
                img.data[p + 2] = v
                let r = 800.0 + t * 1450.0
                rpd.data[p] = r
                rpd.data[p + 1] = r
                rpd.data[p + 2] = r
            }
        }
        let stats = AutoGrade.analyze(image: img)
        let frame = AutoGrade.FrameInputV2(index: 0, stats: stats, image: img, postPfdRpd: rpd)
        let out = AutoGrade.solveV2(
            frames: [frame],
            options: AutoGrade.SolveOptions(
                flavor: .nlp,
                useClosedLoop: true,
                useSessionGraph: false,
                useLabLookDNA: true,
                rpdOutputCurve: .linearDensity
            )
        )
        let res = out.results[0]!.result
        #expect(res.blacks <= 0, "Expected anchored blacks under linearDensity, got \(res.blacks)")
        #expect(res.contrast >= -50 && res.contrast <= 95, "Expected contrast in linear NLP bounds -50...95, got \(res.contrast)")
        #expect(res.brightness > -260 && res.brightness < 260)
    }
}
