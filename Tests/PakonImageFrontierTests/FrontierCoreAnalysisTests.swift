import Testing
@testable import PakonImageFrontier

@Suite("Frontier Core Analysis (Upstream fdia-core)", .frontierEnvReader)
struct FrontierCoreAnalysisTests {

    // MARK: - light.rs (3)

    @Test("light: percentile basics")
    func lightPercentileBasics() throws {
        var v1 = [3.0, 1.0, 2.0, 4.0]
        #expect(try FrontierLight.percentile(&v1, pct: 50.0) == 2.5)
        var v2 = [7.0]
        #expect(try FrontierLight.percentile(&v2, pct: 99.9) == 7.0)
        var v3 = [1.0, 2.0]
        #expect(try FrontierLight.percentile(&v3, pct: 100.0) == 2.0)
        var empty: [Double] = []
        #expect(throws: Error.self) { _ = try FrontierLight.percentile(&empty, pct: 50.0) }
    }

    @Test("light: identity matrix")
    func lightIdentityMatrix() {
        #expect(
            FrontierLight.calibrationMatrix(scale: [1.0, 1.0, 1.0], mix: 0.0, cross: nil)
                == [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
        )
    }

    @Test("light: white from base")
    func lightWhiteFromBase() throws {
        let l = try FrontierLight.rollLight(
            bases: [[0.5, 0.2, 0.1], [0.4, 0.3, 0.05]],
            white: nil,
            baseDensity: [0.0, 0.0, 0.0],
            baseLevel: nil,
            picture: nil
        )
        #expect(l.white == [0.5, 0.3, 0.1])
        #expect(l.baseD == [-0.0, -0.0, -0.0])
        #expect(l.filmBase == nil)
    }

    // MARK: - input_codes.rs (4)

    @Test("input_codes: prescan factor and crop")
    func inputCodesPrescanFactorAndCrop() throws {
        // 5x7, long side 3: f = ceil(7/3) = 3 -> 1x2
        let img = (0..<(5 * 7 * 3)).map { Double($0) }
        let (p, h2, w2) = try FrontierInputCodes.prescan(img: img, h: 5, w: 7, longSide: 3)
        #expect(h2 == 1 && w2 == 2)
        var s = 0.0
        for i in 0..<3 {
            for j in 0..<3 {
                s += img[(i * 7 + j) * 3]
            }
        }
        #expect(p[0] == s / 9.0)
    }

    @Test("input_codes: white is zero density")
    func inputCodesWhiteIsZeroDensity() throws {
        let c1 = try FrontierInputCodes.densityCodes(
            lin: [2.0, 4.0, 8.0],
            w: 1,
            white: [2.0, 4.0, 8.0],
            codesPerD: 512.0,
            matrix: nil,
            base: nil
        )
        #expect(c1 == [0, 0, 0])
        let c2 = try FrontierInputCodes.densityCodes(
            lin: [0.2, 0.0, 8.0],
            w: 1,
            white: [2.0, 4.0, 8.0],
            codesPerD: 512.0,
            matrix: nil,
            base: nil
        )
        #expect(c2 == [512, 4095, 0])
    }

    @Test("input_codes: bad sizes are errors")
    func inputCodesBadSizesAreErrors() {
        #expect(throws: Error.self) {
            _ = try FrontierInputCodes.prescan(img: [Double](repeating: 0.0, count: 5), h: 1, w: 2, longSide: 480)
        }
        #expect(throws: Error.self) {
            _ = try FrontierInputCodes.densityCodes(
                lin: [Double](repeating: 0.0, count: 6),
                w: 4,
                white: [1.0, 1.0, 1.0],
                codesPerD: 512.0,
                matrix: nil,
                base: nil
            )
        }
    }

    @Test("input_codes: density_lut matches f64 bit for bit")
    func inputCodesDensityLutMatchesF64BitForBit() throws {
        let toLin: (UInt16) -> Double = { v in
            let x14 = min(max((Double(v) - 300.0) / 4.0, 1.0), 16383.0)
            return max(x14 * 4.0 / 65535.0, 1e-6)
        }
        let white = [0.42, 0.31, 0.24]
        let base = [0.15, 0.45, 0.72]
        let mat = [1.05, -0.03, -0.02, -0.04, 1.08, -0.04, -0.01, -0.05, 1.06]
        let lut = FrontierInputCodes.densityLut(white: white, toLin: toLin)
        let raw: [UInt16] = [0, 299, 300, 301, 1000, 12345, 32768, 60000, 65535, 400, 8192, 50000]
        let lin = raw.map(toLin)

        for (m, b): ([Double]?, [Double]?) in [(nil, nil), (mat, base)] {
            let wantU16 = try FrontierInputCodes.densityCodes(lin: lin, w: 2, white: white, codesPerD: 512.0, matrix: m, base: b)
            let gotU16 = try FrontierInputCodes.densityCodesFromU16(raw: raw, w: 2, lut: lut, codesPerD: 512.0, matrix: m, base: b)
            #expect(gotU16 == wantU16)

            let wantF32 = try FrontierInputCodes.densityCodesExact(lin: lin, w: 2, white: white, codesPerD: 512.0, matrix: m, base: b)
            let gotF32 = try FrontierInputCodes.densityCodesExactFromU16(raw: raw, w: 2, lut: lut, codesPerD: 512.0, matrix: m, base: b)
            #expect(gotF32.map(\.bitPattern) == wantF32.map(\.bitPattern))
        }
    }

    // MARK: - post_input.rs (3)

    @Test("post_input: identity matrix unit gain passes codes")
    func postInputIdentityPassesCodes() throws {
        let k: [Int64] = [8192, 0, 0, 0, 8192, 0, 0, 0, 8192]
        let x: [UInt16] = [0, 1, 4095, 2048, 7, 4094]
        #expect(try FrontierPostInput.postInput(x: x, k: k, gain: [1.0, 1.0, 1.0]) == x)
    }

    @Test("post_input: half gain ties round up")
    func postInputHalfGainTiesRoundUp() throws {
        let k: [Int64] = [8192, 0, 0, 0, 8192, 0, 0, 0, 8192]
        #expect(try FrontierPostInput.postInput(x: [3, 3, 3], k: k, gain: [0.5, 0.5, 0.5]) == [2, 2, 2])
    }

    @Test("post_input: size mismatch is an error")
    func postInputSizeMismatch() {
        #expect(throws: Error.self) {
            _ = try FrontierPostInput.postInput(x: [1, 2], k: [Int64](repeating: 0, count: 9), gain: [1.0, 1.0, 1.0])
        }
    }

    // MARK: - units.rs (3)

    @Test("units: trunc division on negatives")
    func unitsTruncDivisionOnNegatives() {
        #expect((-7 / 2) == -3)
        #expect(FrontierUnits.dcmyOffsets(d: 0.0, c: 0.0, m: 0.0, y: 0.0) == [-0.0, -0.0, -0.0])
    }

    @Test("units: chroma identity and average")
    func unitsChromaIdentityAndAverage() {
        let m = FrontierUnits.chromaMatrix(0)
        #expect(m[0][0] == 1.0)
        #expect(m[0][1] == 0.0)
        #expect(FrontierUnits.chromaMatrix(-9)[2][0] == 1.0 / 3.0)
    }

    @Test("units: lattice small image")
    func unitsLatticeSmallImage() throws {
        #expect(throws: Error.self) {
            _ = try FrontierUnits.lattice(h: 1, w: 1, pct: 5)
        }
        let l = try FrontierUnits.lattice(h: 100, w: 100, pct: 5)
        #expect(l.par == (5, 5, 1, 1))
        #expect(l.shape.0 % 2 == 0)
    }

    // MARK: - fit.rs (1)

    @Test("fit: identity")
    func fitIdentity() throws {
        var x: [Double] = [
            1.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0,
            0.0, 1.0, 0.0, 1.0, 0.0, 1.0, 0.0, 0.0,
            0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0,
        ]
        let r0 = try FrontierFit.renderFit(x)
        #expect(r0.res.count == 3)
        #expect(r0.res[0] == (0.0, 1.0) && r0.res[1] == (0.0, 1.0) && r0.res[2] == (0.0, 1.0))
        #expect(r0.x23 == 1.0 && r0.fe == nil && r0.postM == nil)

        x[3] = 1e-8
        #expect(try FrontierFit.renderFit(x).fe == nil)
        x[3] = 2e-8
        #expect(try FrontierFit.renderFit(x).fe != nil)
        x[3] = 0.0
        x[0] = 1.0 + 1.001e-5
        #expect(try FrontierFit.renderFit(x).fe != nil)
        x[0] = .nan
        #expect(try FrontierFit.renderFit(x).fe != nil)
        #expect(throws: Error.self) {
            _ = try FrontierFit.renderFit(Array(x[..<23]))
        }
    }

    // MARK: - pivot.rs (4)

    @Test("pivot: small exact")
    func pivotSmallExact() throws {
        let post = [UInt16](repeating: 7, count: 10 * 10 * 3)
        #expect(try FrontierPivot.pivot(post: post, h: 10, w: 10) == [7.0, 7.0, 7.0])
    }

    @Test("pivot: pairwise matches sequential on integers")
    func pivotPairwiseMatchesSequential() {
        for n in [1, 7, 8, 9, 127, 128, 129, 1000] {
            let get: (Int) -> Double = { i in Double((i * 37) % 65536) }
            let seq = (0..<n).map(get).reduce(0.0, +)
            #expect(FrontierPivot.pairwiseSum(get, lo: 0, n: n) == seq)
        }
    }

    @Test("pivot: f32 matches sequential numpy order")
    func pivotF32MatchesSequential() throws {
        let post: [Float] = (0..<27).map { Float($0) * 0.1 }
        let m = try FrontierPivot.pivotF32(post: post, h: 3, w: 3)
        var want = [0.0, 0.0, 0.0]
        for r in 0..<2 {
            for c in 0..<2 {
                for ch in 0..<3 {
                    want[ch] += Double(post[(r * 3 + c) * 3 + ch])
                }
            }
        }
        for ch in 0..<3 {
            #expect(m[ch] == want[ch] / 4.0)
        }
    }

    @Test("pivot: size mismatch is an error")
    func pivotSizeMismatch() {
        #expect(throws: Error.self) {
            _ = try FrontierPivot.pivot(post: [UInt16](repeating: 0, count: 5), h: 1, w: 2)
        }
    }

    // MARK: - analysis.rs (4)

    @Test("analysis: integer helpers")
    func analysisIntegerHelpers() throws {
        #expect(try FrontierAnalysis.cdiv(-7, 2) == -3)
        #expect(try FrontierAnalysis.fdiv(-7, 2) == -4)
        #expect(try FrontierAnalysis.fdiv(7, -2) == -4)
        #expect(throws: Error.self) { _ = try FrontierAnalysis.cdiv(1, 0) }
        #expect(FrontierAnalysis.s16(0x8000) == -0x8000)
        #expect(throws: Error.self) { _ = try FrontierAnalysis.ftol(.nan) }
    }

    @Test("analysis: fe identity returns input")
    func analysisFeIdentityReturnsInput() {
        let v: [FrontierPx] = [FrontierPx(1, 2, 3), FrontierPx(4095, 0, 7)]
        #expect(FrontierAnalysis.feApply(v: v, m: FrontierFit.eye, g: [1.0, 1.0, 1.0]) == v)
    }

    @Test("analysis: percentile repair")
    func analysisPercentileRepair() throws {
        var h = [Int64](repeating: 0, count: 3 * 4096)
        for c in 0..<3 {
            h[c * 4096 + 4095] = 10
        }
        let (hi, lo) = try FrontierAnalysis.percentilePts(h: h, n: 10, a: 99, b: 1)
        #expect(hi == FrontierPx(4095, 4095, 4095))
        #expect(lo == FrontierPx(0, 0, 0))
    }

    @Test("analysis: frame final cap and beta")
    func analysisFrameFinalCapAndBeta() throws {
        let a = FrontierAnalysisResult(
            tab: [[Int64]](repeating: [Int64](repeating: 0, count: 3 * 4096), count: 3),
            off0: [1.0, 2.0, 4.0],
            ml: [300.0, 310.0, 290.0],
            g: [1.0, 1.3, 0.9]
        )
        var x = [Double](repeating: 0.0, count: 24)
        x[9] = 0.5
        x[20] = 0.25
        x[21] = 1.0
        x[22] = 10.0
        let r = try FrontierAnalysis.frameFinal(a, x: x, cap: 1.15)
        #expect(r[1].g == 1.15)
        #expect(r[1].coff == (1.0 - 1.15) * 522.0)
        #expect(throws: Error.self) {
            _ = try FrontierAnalysis.frameFinal(a, x: Array(x[..<20]), cap: nil)
        }
    }

    // MARK: - tables.rs (1)

    @Test("tables: defaults shape")
    func tablesDefaultsShape() throws {
        let id = (0..<Int64(4096)).map { $0 }
        let p = FrontierTablesParams(
            tab: [id, id, id],
            res: [(0.0, 1.0), (0.0, 1.0), (0.0, 1.0)],
            units: [([-512.0, -512.0, -512.0], [1.0, 1.0, 1.0])],
            uo: nil,
            stat: false
        )
        let (a, b) = try FrontierTables.tables(p)
        #expect(a[1][100] == 100.0)
        #expect(b[0][0] == 0)
        #expect(b[0][600] == 88)
        #expect(b[0][4095] == 1023)
    }

    // MARK: - chain.rs (1)

    @Test("chain: identity tables pass codes through")
    func chainIdentityTablesPassCodesThrough() throws {
        let id = (0..<4096).map { Double($0) }
        let idb = (0..<4096).map { Int32($0) }
        let p = FrontierChainParams(a: [id, id, id], b: [idb, idb, idb], mid: nil, fe: nil, m: nil)
        #expect(try FrontierChain.chainCodes([0, 1, 4095, 7, 2048, 3], params: p) == [0, 1, 4095, 7, 2048, 3])
        #expect(throws: Error.self) {
            _ = try FrontierChain.chainCodes([0, 0, 4096], params: p)
        }
    }
}
