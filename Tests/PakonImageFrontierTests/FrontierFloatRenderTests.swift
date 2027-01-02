import Darwin
import Foundation
import Testing
@testable import PakonImageFrontier

@Suite("Frontier Float Render & Sharpness", .frontierEnvReader)
struct FrontierFloatRenderTests {

    // MARK: - float_tables.rs (2)

    @Test("float_tables: median like numpy")
    func floatTablesMedianLikeNumpy() {
        #expect(FrontierFloatTables.median([3.0, 1.0, 2.0]) == 2.0)
        #expect(FrontierFloatTables.median([4.0, 1.0, 2.0, 3.0]) == 2.5)
        #expect(FrontierFloatTables.median([1.0, .nan]).isNaN)
    }

    @Test("float_tables: identity tables")
    func floatTablesIdentityTables() throws {
        let id = (0..<Int64(4096)).map { $0 }
        let p = FrontierFloatTables.Params(
            tab: [id, id, id],
            res: [(0.0, 1.0), (0.0, 1.0), (0.0, 1.0)],
            units: FrontierFloatTables.unitsOf(off: 0.0, coff: 0.0, g: 1.0),
            uo: nil,
            bint: nil,
            smooth: true,
            analytic: false
        )
        let (a, b) = try FrontierFloatTables.floatTables(p)
        #expect(abs(a[0][100] - 100.0) < 1e-9)
        #expect(b[0][0] == 64.0)
        #expect(b[2][4095] == 1023.0)
    }

    // MARK: - smooth.rs (4)

    @Test("smooth: constant table is unchanged")
    func smoothConstantTableIsUnchanged() throws {
        let t = [Double](repeating: 7.0, count: 20)
        for v in try FrontierSmooth.dequantize(t, n: 9) {
            #expect(abs(v - 7.0) < 1e-12)
        }
    }

    @Test("smooth: single entry and short tables")
    func smoothSingleEntryAndShortTables() throws {
        #expect(try FrontierSmooth.dequantize([3.25], n: 9) == [3.25])
        #expect(try FrontierSmooth.dequantize([1.0, 2.0], n: 9).count == 2)
    }

    @Test("smooth: even n and empty are errors")
    func smoothEvenNAndEmptyAreErrors() {
        #expect(throws: Error.self) { _ = try FrontierSmooth.dequantize([1.0, 2.0, 3.0], n: 4) }
        #expect(throws: Error.self) { _ = try FrontierSmooth.dequantize([], n: 9) }
    }

    @Test("smooth: stays within half of each entry")
    func smoothStaysWithinHalfOfEachEntry() throws {
        let t = (0..<300).map { Double(($0 * 37) % 101) }
        for (a, b) in zip(try FrontierSmooth.dequantize(t, n: 9), t) {
            #expect(abs(a - b) <= 0.5)
        }
    }

    // MARK: - ht_block.rs (3)

    @Test("ht_block: monotone identity")
    func htBlockMonotoneIdentity() throws {
        let zero = [Int64](repeating: 0, count: 1024)
        #expect(try FrontierHtBlock.monotonePost(zero) == zero)
    }

    @Test("ht_block: tails none when empty")
    func htBlockTailsNoneWhenEmpty() {
        #expect(FrontierHtBlock.tails([Int64](repeating: 0, count: 256)) == nil)
    }

    @Test("ht_block: histogram wraps")
    func htBlockHistogramWraps() throws {
        let x = [Int32](repeating: 0, count: 3 * 65536)
        #expect(try FrontierHtBlock.histogram(x)[0] == 0)
    }

    // MARK: - ht_flags.rs (1)

    @Test("ht_flags: rule is strict")
    func htFlagsRuleIsStrict() {
        let i = FrontierHtBlock.Info(hi: 0, lo: 0, d1: 10.0, e: 5.0, t: [0, 0, 5, 10], hlSh: nil)
        #expect(!FrontierHtFlags.rule(i, p: 0.0))
        #expect(FrontierHtFlags.rule(i, p: 0.5))
        #expect(FrontierHtFlags.rule(i, p: -0.5))
    }

    // MARK: - tone_float.rs (2)

    @Test("tone_float: zero table adds nothing")
    func toneFloatZeroTableAddsNothing() throws {
        let l = [Double](repeating: 0.0, count: 1024)
        let x: [Float] = [0.0, 0.5, 1023.0, 1023.0, 1022.75, 3.25]
        #expect(try FrontierToneFloat.toneFloatCodes(x, l) == x)
    }

    @Test("tone_float: clips to range")
    func toneFloatClipsToRange() throws {
        var l = [Double](repeating: 0.0, count: 1024)
        l[1023] = 4000.0
        #expect(try FrontierToneFloat.toneFloatCodes([1023.0, 1023.0, 1023.0], l) == [1023.0, 1023.0, 1023.0])
        l[0] = -4000.0
        #expect(try FrontierToneFloat.toneFloatCodes([0.0, 0.0, 0.0], l) == [0.0, 0.0, 0.0])
        #expect(throws: Error.self) {
            _ = try FrontierToneFloat.toneFloatCodes([0.0, 0.0, 0.0], [Double](repeating: 0.0, count: 1023))
        }
    }

    // MARK: - regamma.rs (2)

    @Test("regamma: identity ramp when slopes are one")
    func regammaIdentityRampWhenSlopesAreOne() throws {
        let st = (0..<(3 * 1024)).map { Int64($0 % 1024) }
        let out = try FrontierRegamma.regamma(st: st, ps: 0.0, pm: 0.0, ph: 0.0, bs: [0.0, 0.0, 0.0], bh: [0.0, 0.0, 0.0])
        #expect(out.count == 3 * 1024)
        #expect(out[450] == min(max(450, 0x20), 0x3C0))
    }

    @Test("regamma: wrong length is an error")
    func regammaWrongLengthIsAnError() {
        #expect(throws: Error.self) {
            _ = try FrontierRegamma.gammaLut(
                src: [Int64](repeating: 0, count: 5),
                a: [1.0, 1.0, 1.0],
                b: [1.0, 1.0, 1.0],
                c: [1.0, 1.0, 1.0]
            )
        }
    }

    // MARK: - render16.rs (1)

    @Test("render16: toUInt16 rounds half even and clips")
    func render16ToUInt16RoundsHalfEvenAndClips() {
        #expect(FrontierRender16.toUInt16([-1.0, 0.0, 255.0, 300.0, 1.0]) == [0, 0, 65535, 65535, 257])
        let v = Float(2.5 / 257.0)
        #expect(FrontierRender16.toUInt16([v])[0] == UInt16((Double(v) * 257.0).rounded(.toNearestOrEven)))
    }

    // MARK: - Upstream-untested module: chain_float

    @Test("chain_float: odd-row non-FMA parity vs even-row Darwin.fma parity")
    func chainFloatOddVsEvenFmaParity() {
        // Choose values where Darwin.fma(x1, m1, x0 * m0) and plain (x0 * m0 + x1 * m1) diverge:
        // x1 * m1 = (1 + 2^-52)*(1 - 2^-52) = 1 - 2^-104; plain rounds x1*m1 to 1.0 before adding -1.0 -> 0.0,
        // whereas Darwin.fma retains -2^-104!
        let x0 = -1.0
        let m0 = 1.0
        let x1 = 1.0 + Double(sign: .plus, exponent: -52, significand: 1.0)
        let m1 = 1.0 - Double(sign: .plus, exponent: -52, significand: 1.0)
        let x2 = 0.0
        let m2 = 0.0
        let mat = [m0, m1, m2, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]

        let fmaExpected = Darwin.fma(x2, m2, Darwin.fma(x1, m1, x0 * m0))
        let plainExpected = (x0 * m0 + x1 * m1) + x2 * m2
        // Confirm our test vector actually separates FMA and plain arithmetic
        #expect(fmaExpected.bitPattern != plainExpected.bitPattern)

        // Odd row count (n = 3): rows 0 & 1 use Darwin.fma, last odd row (r = 2) uses plain arithmetic
        var odd = [x0, x1, x2, x0, x1, x2, x0, x1, x2]
        FrontierChainFloat.matmul(&odd, mat)
        #expect(odd[0].bitPattern == fmaExpected.bitPattern)
        #expect(odd[3].bitPattern == fmaExpected.bitPattern)
        #expect(odd[6].bitPattern == plainExpected.bitPattern)

        // Even row count (n = 2): both rows use Darwin.fma
        var even = [x0, x1, x2, x0, x1, x2]
        FrontierChainFloat.matmul(&even, mat)
        #expect(even[0].bitPattern == fmaExpected.bitPattern)
        #expect(even[3].bitPattern == fmaExpected.bitPattern)
    }

    @Test("chain_float: postInputF32 and chainF32 round-trip and validation")
    func chainFloatPostInputAndChain() throws {
        let eye = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
        let post = try FrontierChainFloat.postInputF32([-5.0, 100.0, 5000.0], k: eye, gain: [1.0, 0.5, 2.0])
        #expect(post == [0.0, 50.0, 4095.0])

        let ramp4096 = (0..<4096).map { Double($0) }
        let ch = FrontierChainFloat.Chain(
            a: [ramp4096, ramp4096, ramp4096],
            b: [ramp4096, ramp4096, ramp4096],
            mid: [100.0, 100.0, 100.0],
            x23: 1.5,
            fe: (m: eye, g: [1.0, 1.0, 1.0]),
            m: eye
        )
        let out = try FrontierChainFloat.chainF32([100.0, 200.0, 50.0], ch)
        #expect(out == [100.0, 250.0, 25.0])

        #expect(throws: Error.self) {
            _ = try FrontierChainFloat.postInputF32([1.0, 2.0], k: eye, gain: [1.0, 1.0, 1.0])
        }
        #expect(throws: Error.self) {
            _ = try FrontierChainFloat.chainF32([1.0, 2.0], ch)
        }
    }

    // MARK: - Upstream-untested module: cube_float

    @Test("cube_float: interpolation, cross-terms, non-zero cell idx, clamping, and byte decoding")
    func cubeFloatInterpolationAndBytes() throws {
        // Test 1: 2x2x2 cube (n1 = 2) with b0, linear terms (b1..b3), and cross-terms (b4..b7)
        let n1 = 2
        let idx = [Int32](repeating: 0, count: 3072)
        let base = [Float](repeating: 0.0, count: 3072)
        let inv = [Float](repeating: 1.0 / 1023.0, count: 3072)
        var k = [Float](repeating: 0.0, count: n1 * n1 * n1 * 24)
        k[0] = 10.0        // b0 = 1 -> ch 0
        k[3 + 0] = 100.0   // b1 = w0 -> ch 0
        k[6 + 1] = 200.0   // b2 = w1 -> ch 1
        k[9 + 2] = 300.0   // b3 = w2 -> ch 2
        k[12 + 0] = 40.0   // b4 = w0*w1 -> ch 0
        k[15 + 1] = 20.0   // b5 = w1*w2 -> ch 1
        k[21 + 2] = 8.0    // b7 = w0*w1*w2 -> ch 2

        let cube = try FrontierFloatCube(k: k, idx: idx, base: base, inv: inv, n1: n1, outmax: 255.0)
        // At (511.5, 511.5, 511.5): w0=w1=w2=0.5 -> ch0 = 10 + 50 + 10 = 70, ch1 = 100 + 5 = 105, ch2 = 150 + 1 = 151
        let mid = cube.px(511.5, 511.5, 511.5)
        #expect(abs(mid.0 - 70.0) < 1e-4)
        #expect(abs(mid.1 - 105.0) < 1e-4)
        #expect(abs(mid.2 - 151.0) < 1e-4)

        // Clamping on out-of-range inputs and NaN parity with Rust f32::min(NaN, 1.0) == 1.0
        let clampedPx = cube.px(-200.0, 0.0, 5000.0)
        #expect(clampedPx.0 == 0.0)
        #expect(clampedPx.1 == 0.0)
        #expect(clampedPx.2 == 255.0)
        let nanPx = cube.px(.nan, 0.0, 0.0)
        #expect(nanPx.0 == 110.0) // b0(10) + b1(100*1.0)

        // Test 2: n1 = 3 with non-zero cell index (idx = 1 on upper half 512..1023)
        let n3 = 3
        var idx3 = [Int32](repeating: 0, count: 3072)
        var base3 = [Float](repeating: 0.0, count: 3072)
        var inv3 = [Float](repeating: 1.0 / 512.0, count: 3072)
        for ch in 0..<3 {
            for v in 512..<1024 {
                idx3[ch * 1024 + v] = 1
                base3[ch * 1024 + v] = 512.0
                inv3[ch * 1024 + v] = 1.0 / 511.0
            }
        }
        var k3 = [Float](repeating: 0.0, count: n3 * n3 * n3 * 24)
        let cell111 = ((1 * n3 + 1) * n3 + 1) * 24
        k3[cell111 + 0] = 50.0
        k3[cell111 + 3 + 0] = 100.0
        let cube3 = try FrontierFloatCube(k: k3, idx: idx3, base: base3, inv: inv3, n1: n3, outmax: 255.0)
        let hiPx = cube3.px(767.5, 512.0, 512.0)
        #expect(abs(hiPx.0 - 100.0) < 1e-4)

        // Round-trip from little-endian bytes
        func toLE<T>(_ arr: [T]) -> Data {
            arr.withUnsafeBytes { Data($0) }
        }
        let decoded = try FrontierFloatCube.fromBytes(
            k: toLE(k), idx: toLE(idx), base: toLE(base), inv: toLE(inv), n1: n1, outmax: 255.0
        )
        #expect(decoded.px([255.75, 511.5, 767.25]) == cube.px([255.75, 511.5, 767.25]))
    }

    // MARK: - Upstream-untested module: finish_float

    @Test("finish_float: deterministic synthetic STDTONE + cubes and real asset check")
    func finishFloatWithAssetsAndErrors() throws {
        // 1. Asset-free deterministic test with linear STDTONE and identity/scaling cubes
        let ramp = (0..<1024).map { Double($0) }
        let stSyn = [ramp, ramp, ramp]
        let n1 = 2
        let idx = [Int32](repeating: 0, count: 3072)
        let base = [Float](repeating: 0.0, count: 3072)
        let inv = [Float](repeating: 1.0 / 1023.0, count: 3072)
        var kc3d = [Float](repeating: 0.0, count: n1 * n1 * n1 * 24)
        kc3d[3 + 0] = 1023.0; kc3d[6 + 1] = 1023.0; kc3d[9 + 2] = 1023.0
        var kout = [Float](repeating: 0.0, count: n1 * n1 * n1 * 24)
        kout[3 + 0] = 255.0; kout[6 + 1] = 255.0; kout[9 + 2] = 255.0
        let c3dId = try FrontierFloatCube(k: kc3d, idx: idx, base: base, inv: inv, n1: n1, outmax: 1023.0)
        let outId = try FrontierFloatCube(k: kout, idx: idx, base: base, inv: inv, n1: n1, outmax: 255.0)

        let synIn: [Float] = [511.5, 255.75, 767.25]
        let synOut = try FrontierFinishFloat.applyF32(synIn, st: stSyn, cm: nil, c3d: c3dId, out: outId)
        #expect(abs(synOut[0] - 127.5) < 1e-3)
        #expect(abs(synOut[1] - 63.75) < 1e-3)
        #expect(abs(synOut[2] - 191.25) < 1e-3)

        let cmScale = [2.0, 0.0, 0.0, 0.0, 0.5, 0.0, 0.0, 0.0, 1.0]
        let synCmOut = try FrontierFinishFloat.applyF32(synIn, st: stSyn, cm: cmScale, c3d: c3dId, out: outId)
        #expect(abs(synCmOut[0] - 255.0) < 1e-3)
        #expect(abs(synCmOut[1] - 31.875) < 1e-3)

        // 2. Real asset check when oem/fdia is available
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let st = assets.stdtone.map { $0.map(Double.init) }
        let input: [Float] = [128.0, 256.0, 384.0, 512.0, 512.0, 512.0, 768.0, 640.0, 512.0]
        let outNoCm = try FrontierFinishFloat.applyF32(input, st: st, cm: nil, c3d: assets.c3dF, out: assets.outF)
        let cm = FrontierUnits.chromaMatrix(3).flatMap { $0 }
        let outCm = try FrontierFinishFloat.applyF32(input, st: st, cm: cm, c3d: assets.c3dF, out: assets.outF)

        #expect(outNoCm.count == input.count)
        #expect(outNoCm.allSatisfy { $0.isFinite && $0 >= 0.0 && $0 <= 255.0 })
        #expect(outNoCm[0..<3] != outCm[0..<3])

        #expect(throws: Error.self) {
            _ = try FrontierFinishFloat.applyF32([1.0, 2.0], st: st, cm: nil, c3d: assets.c3dF, out: assets.outF)
        }
        #expect(throws: Error.self) {
            _ = try FrontierFinishFloat.applyF32(input, st: [[0.0]], cm: nil, c3d: assets.c3dF, out: assets.outF)
        }
    }

    // MARK: - Upstream-untested module: ci_float

    @Test("ci_float: zero dsat identity and modulation around 128")
    func ciFloatApplyAndBounds() throws {
        let n1 = 2
        let idx = [Int32](repeating: 0, count: 3072)
        let base = [Float](repeating: 0.0, count: 3072)
        let inv = [Float](repeating: 1.0 / 255.0, count: 3072)
        var k = [Float](repeating: 0.0, count: n1 * n1 * n1 * 24)
        // Constant AZA output = (228, 28, 128) -> (a - 128) = (+100, -100, 0)
        k[0] = 228.0
        k[1] = 28.0
        k[2] = 128.0
        let aza = try FrontierFloatCube(k: k, idx: idx, base: base, inv: inv, n1: n1, outmax: 255.0)

        let px: [Float] = [100.0, 100.0, 100.0, 250.0, 10.0, 128.0]
        #expect(try FrontierCiFloat.apply(px, aza: aza, dsat: 0.0) == px)

        let boosted = try FrontierCiFloat.apply(px, aza: aza, dsat: 0.5)
        // +50 on ch0, -50 on ch1, 0 on ch2; clipped to [0, 255]
        #expect(boosted == [150.0, 50.0, 100.0, 255.0, 0.0, 128.0])

        #expect(throws: Error.self) {
            _ = try FrontierCiFloat.apply([1.0, 2.0], aza: aza, dsat: 0.5)
        }
    }

    // MARK: - Upstream-untested module: hypertone_float

    @Test("hypertone_float: zero-phase IIR blur, ta application, and clipping")
    func hypertoneFloatZeroPhaseAndClip() throws {
        let h = 16
        let w = 16
        var x = [Float](repeating: 0.0, count: h * w * 3)
        for r in 0..<h {
            for c in 0..<w {
                let b = (r * w + c) * 3
                let v = Float((r + c) * 32)
                x[b] = v
                x[b + 1] = v
                x[b + 2] = v
            }
        }
        let tb = (0..<1024).map { Double($0) }
        let p = FrontierHypertoneFloat.Params(w: [40, 48, 40], n: 3, f1: (0, 0), f2: (96, 512), tb: tb)

        let zeroTa = [Double](repeating: 0.0, count: 1024)
        let unchanged = try FrontierHypertoneFloat.hypertoneFloat(x, h: h, w: w, params: p, ta: zeroTa)
        #expect(unchanged == x.map { min(max($0, 0.0), 1023.0) })

        // Positive shadow boost ta (+400 -> +100 per channel) lifts dark pixels and clips bright pixels to 1023
        let liftTa = [Double](repeating: 400.0, count: 1024)
        let lifted = try FrontierHypertoneFloat.hypertoneFloat(x, h: h, w: w, params: p, ta: liftTa)
        #expect(abs(lifted[0] - 100.0) < 1e-4)
        #expect(lifted.last == 1023.0)

        // Non-constant ta ramp on spatially varying image exercises zero-phase IIR blur & tb difference
        let rampTa = (0..<1024).map { Double($0) - 512.0 }
        let ramped = try FrontierHypertoneFloat.hypertoneFloat(x, h: h, w: w, params: p, ta: rampTa)
        #expect(ramped != unchanged)
        // Diagonal symmetry of x[r, c] == x[c, r] is preserved by separable zero-phase forward-backward IIR blur
        for r in 0..<h {
            for c in 0..<w {
                #expect(abs(ramped[(r * w + c) * 3] - ramped[(c * w + r) * 3]) < 1e-4)
            }
        }
        // Direct iirAxis0F32 constant-input fixed point and symmetry check
        let extConst = [Float](repeating: 100.0, count: 10 * 2)
        let iirConst = try FrontierFloatMisc.iirAxis0F32(ext: extConst, rows: 10, cols: 2, l: 7, p: 0.75, initS: 4.0, g: 0.25)
        #expect(iirConst.count == 14)
        for v in iirConst { #expect(abs(v - 100.0) < 1e-3) }

        #expect(throws: Error.self) {
            _ = try FrontierHypertoneFloat.hypertoneFloat([0.0, 0.0], h: h, w: w, params: p, ta: zeroTa)
        }
        #expect(throws: Error.self) {
            _ = try FrontierHypertoneFloat.hypertoneFloat(x, h: h, w: w, params: p, ta: [])
        }
    }

    // MARK: - Upstream-untested module: sharp_float (edge classification + BAND_HALO=16 multi-band parity)

    @Test("sharp_float: edge classification and BAND_HALO=16 multi-band vs 1-worker parity")
    func sharpFloatClassificationAndBandHaloParity() throws {
        guard FrontierTestHelpers.assetsAvailable else { return }
        let assets = try FrontierTestHelpers.loadSharedAssets()
        let p = try FrontierSharp.paramFor(code: 2, tables: FrontierSharp.Tables(stat: assets.sharpStatic, fuji: nil))
        let qLut = p[0..<0x800]
        let dirLut = p[0x7ff..<(0x7ff + 55 * 55)]

        // Build horizontal step edge vs vertical step edge planes -> distinct orientation classes at center
        let hSmall = 15
        let wSmall = 15
        var hEdge = [Int32](repeating: 0, count: hSmall * wSmall)
        var vEdge = [Int32](repeating: 0, count: hSmall * wSmall)
        for r in 0..<hSmall {
            for c in 0..<wSmall {
                hEdge[r * wSmall + c] = (r >= hSmall / 2) ? 400 : 0
                vEdge[r * wSmall + c] = (c >= wSmall / 2) ? 400 : 0
            }
        }
        let oriH = FrontierSharp.classify(FrontierSharp.Plane(h: hSmall, w: wSmall, d: hEdge), qLut: qLut, dirLut: dirLut)
        let oriV = FrontierSharp.classify(FrontierSharp.Plane(h: hSmall, w: wSmall, d: vEdge), qLut: qLut, dirLut: dirLut)
        let center = (hSmall / 2) * wSmall + (wSmall / 2)
        #expect(oriH[center] != oriV[center])

        // Small image bypass (h <= 12 || w <= 12) returns input unchanged
        let tiny = [Float](repeating: 500.0, count: 12 * 16 * 3)
        let tabs = FrontierSharp.Tables(stat: assets.sharpStatic, fuji: nil)
        #expect(try FrontierSharpFloat.ymixFloat(tiny, h: 12, w: 16, level: 3, tables: tabs) == tiny)

        // BAND_HALO = 16 multi-band vs single-band ymixFloat bit-exact parity across h = 600, w = 64
        // (sharpens across bands of 256 rows with halo=16, exercising overlap >= 9-tap + 5x5 classify + 10-tap directional)
        let h = 600
        let w = 64
        var x10 = [Float](repeating: 0.0, count: h * w * 3)
        var seed: UInt64 = 0x51a7_beef
        for i in 0..<x10.count {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            x10[i] = Float(100 + ((seed >> 48) % 800))
        }
        let singleBand = try FrontierSharpFloat.ymixFloat(x10, h: h, w: w, level: 3, tables: tabs)

        let rowsPerBand = 256
        var bs = [(Int, Int)]()
        var a = 0
        while a < h {
            bs.append((a, min(a + rowsPerBand, h)))
            a += rowsPerBand
        }
        #expect(bs.count == 3)
        let halo = FrontierBanding.bandHalo
        #expect(halo == 16)
        let parts = try FrontierBanding.parMap(bands: bs, workers: 4) { bandStart, bandEnd in
            let a0 = max(0, bandStart - halo)
            let b0 = min(bandEnd + halo, h)
            let o = try FrontierSharpFloat.ymixFloat(
                Array(x10[(a0 * w * 3)..<(b0 * w * 3)]),
                h: b0 - a0,
                w: w,
                level: 3,
                tables: tabs
            )
            let start = (bandStart - a0) * w * 3
            let len = (bandEnd - bandStart) * w * 3
            return Array(o[start..<(start + len)])
        }
        let multiBand = parts.flatMap { $0 }
        #expect(multiBand.map(\.bitPattern) == singleBand.map(\.bitPattern))
    }
}
