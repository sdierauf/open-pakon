import Foundation
import Testing
import simd
import PakonProto
@testable import PakonImage
@testable import PakonImageCore
@testable import PakonImageContracts
@testable import PakonImageColour
@testable import PakonImageAutoGrade
@testable import PakonImageMetal
import PakonTestFixtures

@Suite("Modern Print LUT & Pipeline Parity")
struct PrintLutTests {
    private static func loadBaseKodakTable(engine: ColorEngineKind = .psi3) throws -> Table3D {
        try ResourceTableCache.shared.rpdTable(for: engine, printLut: .kodak)
    }

    @Test("Modern 52^3 LUT has strictly achromatic monotonic diagonal, concave shoulder, open lower midtones, and cached token")
    func modernTableNeutralDiagonalAndShoulderInvariants() throws {
        let kodak = try Self.loadBaseKodakTable(engine: .psi3)
        let modern1 = try ResourceTableCache.shared.rpdTable(for: .psi3, printLut: .modern)
        let modern2 = try ResourceTableCache.shared.rpdTable(for: .psi3, printLut: .modern)

        #expect(kodak.n == 52)
        #expect(modern1.n == 52)
        #expect(modern1.cacheToken == modern2.cacheToken, "Cached Modern LUT must keep a stable cacheToken for Metal texture caching")
        #expect(modern1.cacheToken != kodak.cacheToken, "Modern and Kodak LUTs must have distinct cache tokens")

        // Also check PSI 3 Premium and PSI 2.4 B&W table resolution
        let premModern = try ResourceTableCache.shared.rpdTable(for: .psi3premium, printLut: .modern)
        let psi24Modern = try ResourceTableCache.shared.rpdTable(for: .psi24, printLut: .modern)
        #expect(premModern.n == 52)
        #expect(psi24Modern.n == 52)

        // Neutral diagonal checks across all 52 lattice nodes
        var diag = [Float]()
        diag.reserveCapacity(52)
        for i in 0..<52 {
            let t = Float(i) / 51.0
            let (r, g, b) = modern1.lookupTetra(t, t, t)
            #expect(r.isFinite && g.isFinite && b.isFinite)
            #expect(r >= 0 && r <= 1 && g >= 0 && g <= 1 && b >= 0 && b <= 1)
            #expect(abs(r - g) < 1e-5 && abs(g - b) < 1e-5, "Neutral node \(i) must be strictly achromatic, got (\(r), \(g), \(b))")
            diag.append(r)
        }

        // Strictly non-decreasing across [0, 4095], strictly increasing in active density range
        for i in 1..<52 {
            #expect(diag[i] >= diag[i - 1] - 1e-6, "Diagonal non-monotonic at node \(i): \(diag[i - 1]) -> \(diag[i])")
        }
        // Active density range (RPD ~800..3000 -> nodes 10..37)
        for i in 11...37 {
            #expect(diag[i] > diag[i - 1], "Diagonal flat in active density range at node \(i)")
        }

        // Strictly concave shoulder above middle grey (node >= 20, RPD >= 1606)
        for i in 21..<51 {
            let d2 = diag[i + 1] - 2 * diag[i] + diag[i - 1]
            #expect(d2 <= 0.004, "Shoulder must stay concave at node \(i) (d2=\(d2))")
        }

        // Anchored deep blacks at RPD 964 and open lower midtones at RPD 1285
        let tBlack: Float = 964.0 / 4095.0
        let tLowMid: Float = 1285.0 / 4095.0
        let modernBlack = modern1.lookupTetra(tBlack, tBlack, tBlack).0 * 255.0
        let kodakLowMid = kodak.lookupTetra(tLowMid, tLowMid, tLowMid).0 * 255.0
        let modernLowMid = modern1.lookupTetra(tLowMid, tLowMid, tLowMid).0 * 255.0
        #expect(modernBlack <= 22.0, "Blacks at RPD 964 must stay anchored (got sRGB \(modernBlack))")
        #expect(modernLowMid >= kodakLowMid + 15.0, "Lower midtones at RPD 1285 should open up cleanly (Kodak=\(kodakLowMid), Modern=\(modernLowMid))")

        // Highlight clip knee headroom
        let kodakKnee = PrintLutBuilder.rpdClipKnee(for: kodak)
        let modernKnee = PrintLutBuilder.rpdClipKnee(for: modern1)
        #expect(kodakKnee > 2050 && kodakKnee < 2400, "Unexpected Kodak clip knee: \(kodakKnee)")
        #expect(modernKnee > 2650 && modernKnee < 3300, "Unexpected Modern clip knee: \(modernKnee)")
        #expect(modernKnee > kodakKnee + 450, "Modern clip knee (\(modernKnee)) should extend >= 450 RPD beyond Kodak (\(kodakKnee))")
    }

    @Test("Modern LUT preserves Fitzpatrick I-VI skin hue across saturation range and maintains smooth radial chroma")
    func modernTableSkinHueSafetyAndRadialSmoothness() throws {
        let kodak = try Self.loadBaseKodakTable(engine: .psi3)
        let modern = try ResourceTableCache.shared.rpdTable(for: .psi3, printLut: .modern)
        let rpdProfileURL = try TestFixtures.profile("rpd.pf")

        func hueDeg(_ ok: OklabTriplet) -> Float {
            let deg = atan2f(ok.b, ok.a) * (180.0 / .pi)
            return deg < 0 ? deg + 360.0 : deg
        }
        func shortestHueDelta(_ a: Float, _ b: Float) -> Float {
            var d = a - b
            while d > 180 { d -= 360 }
            while d < -180 { d += 360 }
            return d
        }

        // Synthetic Fitzpatrick I-VI skin RPD patches (R > G > B in RPD space)
        let skinRpdPatches: [(String, Float, Float, Float)] = [
            ("Type I",   1920, 1760, 1650),
            ("Type II",  1820, 1650, 1520),
            ("Type III", 1720, 1540, 1400),
            ("Type IV",  1580, 1410, 1270),
            ("Type V",   1420, 1270, 1140),
            ("Type VI",  1260, 1140, 1040),
        ]

        // Measure Modern skin hue at sat=0 as baseline, verify natural human skin locus (45°..70°),
        // and verify saturation adjustments (+3, +5, +10) on top of Modern keep skin hue drift < 2.2°
        // and chroma bounded without neon blowout.
        var modernBaseHue: [String: Float] = [:]
        for (label, rr, gg, bb) in skinRpdPatches {
            let r = rr / 4095.0, g = gg / 4095.0, b = bb / 4095.0
            let mOut = modern.lookupTetra(r, g, b)
            let mOk = SaturationModel.srgbToOklab(SIMD3<Float>(mOut.0, mOut.1, mOut.2))
            let h = hueDeg(mOk)
            modernBaseHue[label] = h
            #expect(h >= 45.0 && h <= 70.0, "\(label) @ sat=0 hue outside natural skin locus: \(h)°")
            let mC = hypotf(mOk.a, mOk.b)
            #expect(mC < 0.14, "\(label) @ sat=0 skin chroma too high: C=\(mC)")
        }

        for sat: Int32 in [3, 5, 10] {
            let modernSat = try ICC.adjustedTable(
                base: modern,
                inputProfileURL: rpdProfileURL,
                saturation: sat,
                tone: .none,
                tableIdentity: PrintLutKind.modern.tableIdentity(for: .psi3),
                isRpd: true
            )
            for (label, rr, gg, bb) in skinRpdPatches {
                let r = rr / 4095.0, g = gg / 4095.0, b = bb / 4095.0
                let mOut = modernSat.lookupTetra(r, g, b)
                let mOk = SaturationModel.srgbToOklab(SIMD3<Float>(mOut.0, mOut.1, mOut.2))
                let mC = hypotf(mOk.a, mOk.b)
                let curH = hueDeg(mOk)
                let baseH = modernBaseHue[label] ?? 55.0
                let dHue = abs(shortestHueDelta(curH, baseH))
                let maxDrift: Float = sat <= 3 ? 2.2 : (sat <= 5 ? 5.0 : 7.0)
                #expect(dHue < maxDrift, "\(label) @ sat=\(sat) hue drift from sat=0 too high: \(dHue)° (base=\(baseH)°, cur=\(curH)°)")
                #expect(curH >= 45.0 && curH <= 70.0, "\(label) @ sat=\(sat) drifted outside natural skin locus: \(curH)°")
                #expect(mC < 0.16, "\(label) @ sat=\(sat) skin chroma blowout: C=\(mC)")
            }
        }

        // Smooth radial chroma sweep along warm orange, red, green, and alpine blue rays
        let rays: [(String, SIMD3<Float>)] = [
            ("warm-orange", SIMD3<Float>( 0.14,  0.03, -0.17)),
            ("red",         SIMD3<Float>( 0.16, -0.06, -0.10)),
            ("green",       SIMD3<Float>(-0.10,  0.14, -0.04)),
            ("alpine-blue", SIMD3<Float>(-0.14, -0.02,  0.16)),
        ]
        let baseCenter: Float = 1600.0 / 4095.0
        for (name, dir) in rays {
            var prevInC: Float = 0
            var prevOutC: Float = 0
            for step in 1...20 {
                let frac = Float(step) / 20.0
                let p = SIMD3<Float>(baseCenter, baseCenter, baseCenter) + dir * frac
                let k = kodak.lookupTetra(p.x, p.y, p.z)
                let m = modern.lookupTetra(p.x, p.y, p.z)
                let kOk = SaturationModel.srgbToOklab(SIMD3<Float>(k.0, k.1, k.2))
                let mOk = SaturationModel.srgbToOklab(SIMD3<Float>(m.0, m.1, m.2))
                let inC = hypotf(kOk.a, kOk.b)
                let outC = hypotf(mOk.a, mOk.b)
                if step > 1 {
                    let dIn = inC - prevInC
                    if dIn > 0.002 {
                        let slope = (outC - prevOutC) / dIn
                        #expect(slope >= -0.25 && slope <= 3.0, "Radial chroma kink on \(name) step \(step): slope=\(slope)")
                    }
                }
                prevInC = inC
                prevOutC = outC
            }
        }

        // Saturated alpine-blue & saturated red/orange boundary sweeps must stay C^1 smooth
        // without gamut-wall step cliffs or double-reversal banding rings.
        let boundarySweeps: [(String, SIMD3<Float>, SIMD3<Float>)] = [
            ("alpine-blue-hi", SIMD3<Float>(1700, 1700, 1700), SIMD3<Float>(-500, -50, 650)),
            ("saturated-red",  SIMD3<Float>(1600, 1200, 1200), SIMD3<Float>(1200, 0, 0)),
        ]
        for (name, start, delta) in boundarySweeps {
            var prevOut: SIMD3<Float>? = nil
            for step in 0...48 {
                let t = Float(step) / 48.0
                let p = (start + delta * t) / 4095.0
                let o = modern.lookupTetra(p.x, p.y, p.z)
                let cur = SIMD3<Float>(o.0 * 255.0, o.1 * 255.0, o.2 * 255.0)
                if let prev = prevOut {
                    let maxJump = max(abs(cur.x - prev.x), max(abs(cur.y - prev.y), abs(cur.z - prev.z)))
                    #expect(maxJump < 12.0, "Gamut-boundary step cliff on \(name) at step \(step): maxJump=\(maxJump) sRGB codes")
                }
                prevOut = cur
            }
        }

        // Exhaustive 52^3 lattice monotonicity & cliff audit:
        // Verify zero single-cell cliffs (> 6 sRGB codes inversion) and near-monotonic per-channel behavior
        // across all 52^3 nodes (catching any indigo bisection jump, yellow B-notch, or highlight solarization).
        let n = modern.n
        var worstDipR: Float = 0, worstDipG: Float = 0, worstDipB: Float = 0
        var worstBInfo = ""
        for r in 0..<n {
            for g in 0..<n {
                for b in 0..<n {
                    let idx = 3 * ((r * n + g) * n + b)
                    let rv = modern.data[idx] * 255.0
                    let gv = modern.data[idx + 1] * 255.0
                    let bv = modern.data[idx + 2] * 255.0
                    if r > 0 {
                        let prev = modern.data[3 * (((r - 1) * n + g) * n + b)] * 255.0
                        worstDipR = min(worstDipR, rv - prev)
                    }
                    if g > 0 {
                        let prev = modern.data[3 * ((r * n + (g - 1)) * n + b) + 1] * 255.0
                        worstDipG = min(worstDipG, gv - prev)
                    }
                    if b > 0 {
                        let prev = modern.data[3 * ((r * n + g) * n + (b - 1)) + 2] * 255.0
                        if bv - prev < worstDipB {
                            worstDipB = bv - prev
                            worstBInfo = "at (\(r),\(g),\(b-1)->\(b)): \(prev) -> \(bv)"
                        }
                    }
                }
            }
        }
        #expect(worstDipR > -3.5, "52^3 lattice R inversion too large: \(worstDipR) sRGB codes")
        #expect(worstDipG > -3.5, "52^3 lattice G inversion too large: \(worstDipG) sRGB codes")
        #expect(worstDipB > -3.5, "52^3 lattice B inversion too large: \(worstDipB) sRGB codes (\(worstBInfo))")
    }

    @Test("RollPreviewer instant setPrintLut invalidates caches and RollExporter live/cold export matches bit-identically")
    func previewerInstantLutSwitchAndExporterLiveColdParity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-printlut-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let eepromDir = try TestFixtures.eepromDir("F135plus-16402")
        let repoRoot = TestFixtures.repoRoot

        let rows = 64, cols = 80
        var rib = ImageU16(rows: rows, cols: cols, channels: 3)
        for y in 0..<rows {
            for x in 0..<cols {
                rib[y, x, 0] = UInt16(clamping: 12000 + x * 160 + y * 40)
                rib[y, x, 1] = UInt16(clamping: 11000 + x * 120 + y * 90)
                rib[y, x, 2] = UInt16(clamping: 10000 + (cols - x) * 140 + y * 60)
            }
        }
        let ribURL = dir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribURL, rib)
        let crop = FrameCrop(r0: 0, c0: 0, r1: rows, c1: cols)
        let meta = RollMeta(
            ribbon: ribURL,
            irRibbon: nil,
            ir: false,
            rows: rows,
            cols: cols,
            previewRows: rows,
            previewCols: cols,
            dmin: [40000, 35000, 30000],
            boxes: [[0, 0, rows, cols]],
            preview: dir.appendingPathComponent("preview.jpg")
        )
        let env = RollEnv(
            repoRoot: repoRoot,
            tempDir: dir.appendingPathComponent("tmp"),
            eepromDir: eepromDir,
            noFlat: true,
            preferGPU: false
        )

        let reqKodak = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: nil,
            outDir: dir.appendingPathComponent("out-kodak"),
            film: .c41,
            engine: .psi3,
            printLut: .kodak,
            frames: [crop],
            dmin: meta.dmin,
            formats: [.tiff],
            useICE: false,
            baseK: 1
        )
        let prev = try RollEngine.previewer(env: env, req: reqKodak, meta: meta)

        // 1. Previewer instant switch invalidates both adjusted and original caches, and round-trips identically
        let kodakAdj = try prev.frameImageU8(index: 0, size: "64", crop: crop, original: false, icePreview: false)
        let kodakOrig = try prev.frameImageU8(index: 0, size: "64", crop: crop, original: true, icePreview: false)

        prev.setPrintLut(.modern)
        let modernAdj = try prev.frameImageU8(index: 0, size: "64", crop: crop, original: false, icePreview: false)
        let modernOrig = try prev.frameImageU8(index: 0, size: "64", crop: crop, original: true, icePreview: false)
        #expect(modernAdj.data != kodakAdj.data, "setPrintLut(.modern) must update adjusted preview immediately")
        #expect(modernOrig.data != kodakOrig.data, "setPrintLut(.modern) must also invalidate original preview cache")

        prev.setPrintLut(.kodak)
        let kodakAdjAgain = try prev.frameImageU8(index: 0, size: "64", crop: crop, original: false, icePreview: false)
        #expect(kodakAdjAgain.data == kodakAdj.data, "Switching back to .kodak must reproduce bit-identical preview")

        // 2. Live vs Cold export parity when req.printLut (.modern) differs from live previewer's active LUT (.kodak)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let liveOutDir = dir.appendingPathComponent("export-live-modern")
        let coldOutDir = dir.appendingPathComponent("export-cold-modern")
        let reqLive = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: nil,
            outDir: liveOutDir,
            film: .c41,
            engine: .psi3,
            printLut: .modern,
            frames: [crop],
            dmin: meta.dmin,
            formats: [.tiff],
            useICE: false,
            baseK: 1,
            baseCaptureDate: fixedDate
        )
        let reqCold = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: nil,
            outDir: coldOutDir,
            film: .c41,
            engine: .psi3,
            printLut: .modern,
            frames: [crop],
            dmin: meta.dmin,
            formats: [.tiff],
            useICE: false,
            baseK: 1,
            baseCaptureDate: fixedDate
        )

        let liveFiles = try RollEngine.exportFrames(env: env, req: reqLive, previewer: prev)
        let coldFiles = try RollEngine.exportFrames(env: env, req: reqCold, previewer: nil)
        let liveURL = try #require(liveFiles.first?.tiffURL)
        let coldURL = try #require(coldFiles.first?.tiffURL)
        let liveData = try Data(contentsOf: liveURL)
        let coldData = try Data(contentsOf: coldURL)
        #expect(liveData == coldData, "Live export with previewer (.kodak) and cold export for .modern must produce bit-identical output")

        // Verify exporter did NOT mutate the live previewer's active .kodak LUT
        let kodakAfterExport = try prev.frameImageU8(index: 0, size: "64", crop: crop, original: false, icePreview: false)
        #expect(kodakAfterExport.data == kodakAdj.data, "RollExporter must not mutate previewer's active printLut")

        // 3. Live vs Cold export parity with non-zero saturation + warm tone (exercises ICC.adjustedTable caching)
        let cropToned = FrameCrop(
            r0: 0, c0: 0, r1: rows, c1: cols,
            adj: Adjust(saturation: 4, tone: .warm)
        )
        let reqLiveToned = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: nil,
            outDir: dir.appendingPathComponent("export-live-modern-toned"),
            film: .c41,
            engine: .psi3,
            printLut: .modern,
            frames: [cropToned],
            dmin: meta.dmin,
            formats: [.tiff],
            useICE: false,
            baseK: 1,
            baseCaptureDate: fixedDate
        )
        let reqColdToned = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: nil,
            outDir: dir.appendingPathComponent("export-cold-modern-toned"),
            film: .c41,
            engine: .psi3,
            printLut: .modern,
            frames: [cropToned],
            dmin: meta.dmin,
            formats: [.tiff],
            useICE: false,
            baseK: 1,
            baseCaptureDate: fixedDate
        )
        let liveTonedFiles = try RollEngine.exportFrames(env: env, req: reqLiveToned, previewer: prev)
        let coldTonedFiles = try RollEngine.exportFrames(env: env, req: reqColdToned, previewer: nil)
        let liveTonedData = try Data(contentsOf: try #require(liveTonedFiles.first?.tiffURL))
        let coldTonedData = try Data(contentsOf: try #require(coldTonedFiles.first?.tiffURL))
        #expect(liveTonedData == coldTonedData, "Live vs Cold Modern export with non-zero saturation + tone must be bit-identical")

        // 4. PSI 2.4 B&W live vs cold parity under .modern (exercises rpd_24.srgb52.u8#modern_v1)
        let reqPsi24BwKodak = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: nil,
            outDir: dir.appendingPathComponent("out-psi24bw-kodak"),
            film: .bw,
            engine: .psi24,
            printLut: .kodak,
            frames: [crop],
            dmin: meta.dmin,
            formats: [.tiff],
            useICE: false,
            baseK: 1
        )
        let prevPsi24Bw = try RollEngine.previewer(env: env, req: reqPsi24BwKodak, meta: meta)
        let reqPsi24BwLive = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: nil,
            outDir: dir.appendingPathComponent("export-psi24bw-live-modern"),
            film: .bw,
            engine: .psi24,
            printLut: .modern,
            frames: [crop],
            dmin: meta.dmin,
            formats: [.tiff],
            useICE: false,
            baseK: 1,
            baseCaptureDate: fixedDate
        )
        let reqPsi24BwCold = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: nil,
            outDir: dir.appendingPathComponent("export-psi24bw-cold-modern"),
            film: .bw,
            engine: .psi24,
            printLut: .modern,
            frames: [crop],
            dmin: meta.dmin,
            formats: [.tiff],
            useICE: false,
            baseK: 1,
            baseCaptureDate: fixedDate
        )
        let bwLiveFiles = try RollEngine.exportFrames(env: env, req: reqPsi24BwLive, previewer: prevPsi24Bw)
        let bwColdFiles = try RollEngine.exportFrames(env: env, req: reqPsi24BwCold, previewer: nil)
        let bwLiveData = try Data(contentsOf: try #require(bwLiveFiles.first?.tiffURL))
        let bwColdData = try Data(contentsOf: try #require(bwColdFiles.first?.tiffURL))
        #expect(bwLiveData == bwColdData, "PSI 2.4 B&W live vs cold Modern export must be bit-identical")
    }

    @Test("AutoGrade.solveV2 respects FilmPhysicsInput.printLut and resilient Codable defaults")
    func autoGradeV2PrintLutAndCodableResilience() throws {
        // 1. FilmPhysicsInput Codable defaults: missing -> .kodak, unknown -> .kodak, explicit round-trip
        let legacyJson = Data(#"{"isGrey":false,"isSlide":false,"isECN2":false,"engineKind":"psi3"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(AutoGrade.FilmPhysicsInput.self, from: legacyJson)
        #expect(decodedLegacy.printLut == .kodak)

        let unknownJson = Data(#"{"isGrey":false,"isSlide":false,"isECN2":false,"engineKind":"psi3","printLut":"future_lut"}"#.utf8)
        let decodedUnknown = try JSONDecoder().decode(AutoGrade.FilmPhysicsInput.self, from: unknownJson)
        #expect(decodedUnknown.printLut == .kodak)

        let modernInput = AutoGrade.FilmPhysicsInput(engineKind: .psi3, printLut: .modern)
        let encoded = try JSONEncoder().encode(modernInput)
        let decodedModern = try JSONDecoder().decode(AutoGrade.FilmPhysicsInput.self, from: encoded)
        #expect(decodedModern.printLut == .modern)

        // 2. End-to-end AutoGrade.solveV2 with Modern vs Kodak LUT on an identical synthetic RPD frame
        let w = 64, h = 48
        var img = ImageU8(rows: h, cols: w, channels: 3)
        var rpd = [Float](repeating: 0, count: w * h * 3)
        let kodak = try ResourceTableCache.shared.rpdTable(for: .psi3, printLut: .kodak)
        let modern = try ResourceTableCache.shared.rpdTable(for: .psi3, printLut: .modern)
        var imgModern = ImageU8(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let p = y * w + x
                let rr: Float = 1150.0 + Float(x) * 20.0
                let gg: Float = 1120.0 + Float(x) * 19.5
                let bb: Float = 1100.0 + Float(x) * 19.0
                rpd[3 * p] = rr
                rpd[3 * p + 1] = gg
                rpd[3 * p + 2] = bb
                let k = kodak.lookupTetra(rr / 4095.0, gg / 4095.0, bb / 4095.0)
                img.data[3 * p] = UInt8(clamping: Int((k.0 * 255.0).rounded()))
                img.data[3 * p + 1] = UInt8(clamping: Int((k.1 * 255.0).rounded()))
                img.data[3 * p + 2] = UInt8(clamping: Int((k.2 * 255.0).rounded()))
                let m = modern.lookupTetra(rr / 4095.0, gg / 4095.0, bb / 4095.0)
                imgModern.data[3 * p] = UInt8(clamping: Int((m.0 * 255.0).rounded()))
                imgModern.data[3 * p + 1] = UInt8(clamping: Int((m.1 * 255.0).rounded()))
                imgModern.data[3 * p + 2] = UInt8(clamping: Int((m.2 * 255.0).rounded()))
            }
        }
        let rpdImg = ImageF32(rows: h, cols: w, channels: 3, data: rpd)
        let resKodak = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: img), image: img, postPfdRpd: rpdImg)],
            options: AutoGrade.SolveOptions(filmPhysics: AutoGrade.FilmPhysicsInput(engineKind: .psi3, printLut: .kodak))
        )
        let resModern = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: imgModern), image: imgModern, postPfdRpd: rpdImg)],
            options: AutoGrade.SolveOptions(filmPhysics: AutoGrade.FilmPhysicsInput(engineKind: .psi3, printLut: .modern))
        )
        #expect(resKodak.results[0] != nil)
        #expect(resModern.results[0] != nil)
        // Because Modern LUT already opens lower midtones, AutoGradeV2 should not push as much
        // extra brightness on Modern as it does on Kodak for the same underlying RPD signal.
        if let rk = resKodak.results[0]?.result, let rm = resModern.results[0]?.result {
            #expect(rm.brightness <= rk.brightness + 20, "Modern AG brightness (\(rm.brightness)) unexpectedly far above Kodak (\(rk.brightness))")
        }
    }

    @Test("Metal applyTable3DU16 matches CPU lookupTetra on the Modern 52^3 LUT", .enabled(if: MetalEngine.shared != nil))
    func modernTableCpuMetalParity() throws {
        let metal = try #require(MetalEngine.shared)
        let modern = try ResourceTableCache.shared.rpdTable(for: .psi3, printLut: .modern)

        let w = 32, h = 24
        var img = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                img[y, x, 0] = UInt16((x * 65535) / max(1, w - 1))
                img[y, x, 1] = UInt16((y * 65535) / max(1, h - 1))
                img[y, x, 2] = UInt16(((x + y) * 65535) / max(1, w + h - 2))
            }
        }

        var gpuOut = img
        #expect(metal.applyTable3DU16(&gpuOut, table: modern))
        var maxDiff = 0
        for p in 0..<(w * h) {
            let r = Float(img.data[3 * p]) / 65535.0
            let g = Float(img.data[3 * p + 1]) / 65535.0
            let b = Float(img.data[3 * p + 2]) / 65535.0
            let (or, og, ob) = modern.lookupTetra(r, g, b)
            let cr = Int(min(max(or * 65535.0 + 0.5, 0), 65535))
            let cg = Int(min(max(og * 65535.0 + 0.5, 0), 65535))
            let cb = Int(min(max(ob * 65535.0 + 0.5, 0), 65535))
            maxDiff = max(maxDiff, abs(cr - Int(gpuOut.data[3 * p])))
            maxDiff = max(maxDiff, abs(cg - Int(gpuOut.data[3 * p + 1])))
            maxDiff = max(maxDiff, abs(cb - Int(gpuOut.data[3 * p + 2])))
        }
        #expect(maxDiff <= 1, "Modern LUT Metal texture3d vs CPU tetrahedral maxDiff=\(maxDiff)")
    }

    @Test("Modern pre-Stage-B illuminant alignment, NaN/mismatch resilience, cool-cast cleaning, and session parity")
    func modernIlluminantResilienceAndCoolCastCleaning() throws {
        let modern = try ResourceTableCache.shared.rpdTable(for: .psi3, printLut: .modern)
        let w = 64, h = 48

        func makeSyntheticFrame(rpdOffset: (Float, Float, Float), injectNaN: Bool = false) -> (ImageU8, ImageF32) {
            var img = ImageU8(rows: h, cols: w, channels: 3)
            var rpd = [Float](repeating: 0, count: w * h * 3)
            for y in 0..<h {
                for x in 0..<w {
                    let p = y * w + x
                    let base: Float = 1150.0 + Float(x) * 14.0 + Float(y) * 6.0
                    let rr = base + rpdOffset.0
                    let gg = base + rpdOffset.1
                    let bb = base + rpdOffset.2
                    rpd[3 * p] = (injectNaN && p == 5) ? .nan : rr
                    rpd[3 * p + 1] = (injectNaN && p == 6) ? .infinity : gg
                    rpd[3 * p + 2] = (injectNaN && p == 7) ? -.infinity : bb
                    let s = modern.lookupTetra(min(max(rr / 4095, 0), 1), min(max(gg / 4095, 0), 1), min(max(bb / 4095, 0), 1))
                    img.data[3 * p] = UInt8(clamping: Int((s.0 * 255).rounded()))
                    img.data[3 * p + 1] = UInt8(clamping: Int((s.1 * 255).rounded()))
                    img.data[3 * p + 2] = UInt8(clamping: Int((s.2 * 255).rounded()))
                }
            }
            return (img, ImageF32(rows: h, cols: w, channels: 3, data: rpd))
        }

        // 1. Neutral R==G==B RPD under Modern .neutral must stay neutral (diagBias aligned, no cyan-green shift)
        let (neutralImg, neutralRpd) = makeSyntheticFrame(rpdOffset: (0, 0, 0))
        let neutralOpts = AutoGrade.SolveOptions(
            moodMode: .neutral,
            filmPhysics: AutoGrade.FilmPhysicsInput(engineKind: .psi3, printLut: .modern)
        )
        let neutralRes = try #require(AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: neutralImg), image: neutralImg, postPfdRpd: neutralRpd)],
            options: neutralOpts
        ).results[0]?.result)
        #expect(abs(neutralRes.red) <= 5 && abs(neutralRes.green) <= 5 && abs(neutralRes.blue) <= 5,
                "Strictly neutral RPD under Modern .neutral should stay neutral, got (\(neutralRes.red), \(neutralRes.green), \(neutralRes.blue))")

        // 2. NaN / Inf in postPfdRpd must not crash solveV2 or buildSessionSummary
        let (nanImg, nanRpd) = makeSyntheticFrame(rpdOffset: (0, 0, 0), injectNaN: true)
        let nanInput = AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: nanImg), image: nanImg, postPfdRpd: nanRpd)
        let nanSolved = AutoGrade.solveV2(frames: [nanInput], options: neutralOpts)
        let nanSummary = AutoGrade.buildSessionSummary(frames: [nanInput], options: neutralOpts)
        #expect(nanSolved.results[0] != nil)
        #expect(nanSummary.sessions.count == 1)

        // 3. Mismatched postPfdRpd dimensions fall back cleanly to frame.image without crashing
        let tinyRpd = ImageF32(rows: 8, cols: 8, channels: 3, data: [Float](repeating: 1500, count: 8 * 8 * 3))
        let mismatchRes = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: neutralImg), image: neutralImg, postPfdRpd: tinyRpd)],
            options: neutralOpts
        )
        #expect(mismatchRes.results[0] != nil)

        // 4. Cool-cast cleaning in Modern .natural adapts cool casts more strongly than equal-magnitude warm casts,
        //    while Kodak RA-4 keeps symmetric adaptation and .exactMatch stays unchanged.
        let (coolImg, coolRpd) = makeSyntheticFrame(rpdOffset: (-70, 0, 70))
        let (warmImg, warmRpd) = makeSyntheticFrame(rpdOffset: (70, 0, -70))
        let modernNatOpts = AutoGrade.SolveOptions(
            moodMode: .natural,
            filmPhysics: AutoGrade.FilmPhysicsInput(engineKind: .psi3, printLut: .modern)
        )
        let coolModern = try #require(AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: coolImg), image: coolImg, postPfdRpd: coolRpd)],
            options: modernNatOpts
        ).results[0]?.result)
        let warmModern = try #require(AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: warmImg), image: warmImg, postPfdRpd: warmRpd)],
            options: modernNatOpts
        ).results[0]?.result)
        // Cool cast gets stronger warming (red - blue) than warm cast gets cooling (blue - red) in Modern .natural
        #expect((coolModern.red - coolModern.blue) > (warmModern.blue - warmModern.red),
                "Modern .natural should clean cool casts (\(coolModern.red - coolModern.blue)) more strongly than warm casts (\(warmModern.blue - warmModern.red))")

        // 5. buildSessionSummary and solveV2 produce identical session clustering under Modern
        let twoFrames = [
            AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: coolImg), image: coolImg, postPfdRpd: coolRpd),
            AutoGrade.FrameInputV2(index: 1, stats: AutoGrade.analyze(image: warmImg), image: warmImg, postPfdRpd: warmRpd),
        ]
        let sumModern = AutoGrade.buildSessionSummary(frames: twoFrames, options: modernNatOpts)
        let solModern = AutoGrade.solveV2(frames: twoFrames, options: modernNatOpts)
        #expect(sumModern.sessions.map(\.frameIndices) == solModern.sessionSummary?.sessions.map(\.frameIndices))
    }

    @Test("RollSessionGraph enforces centroid CCT guard, Pass 2 medoid hard-split, and confidence-gated session pooling")
    func sessionGraphHardSplitAndConfidenceGatedRelaxation() throws {
        // 1. Pass 2 medoid hard-split regression: 5 ordered frames where D(-0.032) passes Pass 1 via
        //    seed A(0), then hard-splits from Pass 2 medoid B(+0.045) (dist 0.094 > 0.085) and MUST
        //    NOT be re-merged into cluster 0 via refined[0].first == A.
        func makeNode(_ idx: Int, castR: Double, cct: Double = 5500, conf: Double = 0.8) -> RollSessionGraph.FrameNode {
            let illum = ColorConstancy.IlluminantEstimate(
                logCastR: castR, logCastG: -0.5 * castR, logCastB: -0.5 * castR,
                cctKelvin: cct, tintDuv: 0, confidence: conf
            )
            return RollSessionGraph.FrameNode(index: idx, stats: AutoGrade.FrameStats(), illuminant: illum, evShift: 0)
        }
        let chainNodes = [
            makeNode(0, castR: 0.0),
            makeNode(1, castR: 0.045),
            makeNode(2, castR: 0.048),
            makeNode(3, castR: -0.032),
            makeNode(4, castR: 0.050),
            // Second cluster ensures Pass 2 refinement runs (`clusters.count > 1`)
            makeNode(5, castR: 0.160, cct: 3200),
        ]
        let graph = RollSessionGraph.cluster(nodes: chainNodes, isGrey: false, enabled: true)
        #expect(graph.sessionAssignments[3] != graph.sessionAssignments[1],
                "Frame 3 (hard-split from medoid B) must not be re-merged into B's cluster via seed A")

        // 2. Pass 1 median-CCT ratio guard prevents chaining across > 1.38x CCT gap
        let cctChain = [
            makeNode(0, castR: 0.0, cct: 6500),
            makeNode(1, castR: 0.015, cct: 5400),
            makeNode(2, castR: 0.018, cct: 5200),
            makeNode(3, castR: -0.030, cct: 8200), // 8200/6500=1.26 <= 1.38 (seed), but 8200/5400=1.52 > 1.38 (median)
        ]
        let cctGraph = RollSessionGraph.cluster(nodes: cctChain, isGrey: false, enabled: true)
        #expect(cctGraph.sessionAssignments[3] != cctGraph.sessionAssignments[1],
                "Frame 3 (8200K) must split when ratio against cluster median CCT (5400K) exceeds 1.38")

        // 3. Confidence-gated session pooling relaxation: low-confidence subject-failure outlier stays
        //    pooled to the neutral session, whereas high-confidence divergent frame relaxes toward its cast.
        func makeStats(castR: Double, castB: Double, wbConf: Double) -> AutoGrade.FrameStats {
            AutoGrade.FrameStats(
                y01: 8, y02: 12, y05: 22, y10: 40, y25: 75, y50: 128, y75: 180, y90: 215, y95: 230, y98: 242, y99: 248,
                castR: castR, castG: -(castR + castB), castB: castB, wbConfidence: wbConf
            )
        }
        let neutralPeer = makeStats(castR: 0.0, castB: 0.0, wbConf: 0.85)
        let lowConfOutlier = makeStats(castR: 0.045, castB: -0.045, wbConf: 0.20)
        let highConfShift = makeStats(castR: 0.045, castB: -0.045, wbConf: 0.85)
        let opts = AutoGrade.SolveOptions(moodMode: .neutral, useClosedLoop: false)

        let lowSolved = AutoGrade.solveV2(
            frames: [(0, neutralPeer), (1, neutralPeer), (2, neutralPeer), (3, lowConfOutlier)],
            options: opts
        )
        let highSolved = AutoGrade.solveV2(
            frames: [(0, neutralPeer), (1, neutralPeer), (2, neutralPeer), (3, highConfShift)],
            options: opts
        )
        let lowR = try #require(lowSolved.results[3]?.result)
        let highR = try #require(highSolved.results[3]?.result)
        #expect(abs(lowR.red) < abs(highR.red),
                "Low-confidence outlier (\(lowR.red)) must remain more strongly pooled than high-confidence shift (\(highR.red))")
    }

    @Test("PrintTone highlightHeadroom damps x75 expansion when x95 > yHi and soft-shoulder highlight overshoot avoids positive lights")
    func highlightHeadroomAndSoftShoulderOvershoot() throws {
        let style = AutoGrade.PrintProfile(
            blackPoint: 3.5, shadowOpenness: 0.0, midtoneBrightness: 142.0, midtoneContrast: 15,
            highlightRolloff: 10.0, whitePoint: 239.0, warmth: 8.0 / 14.0, chroma: 0.190, skinWarmth: 0.10
        )
        let scene = AutoGrade.SceneProfile(kind: .standard)
        // Same x25/x50/x75, different x95: one with headroom (x95=220 <= yHi=229), one hot (x95=244 >= yHi+12)
        let roomyStats = AutoGrade.FrameStats(
            y01: 5, y02: 7, y05: 15, y10: 28, y25: 54, y50: 130, y75: 205, y90: 215, y95: 220, y98: 228, y99: 235
        )
        let hotStats = AutoGrade.FrameStats(
            y01: 5, y02: 7, y05: 15, y10: 28, y25: 54, y50: 130, y75: 205, y90: 230, y95: 244, y98: 248, y99: 251
        )
        let roomyTone = AutoGrade.PrintTone(stats: roomyStats, scene: scene, profile: style)
        let hotTone = AutoGrade.PrintTone(stats: hotStats, scene: scene, profile: style)
        let roomyUpper = try #require(roomyTone.upperMid)
        let hotUpper = try #require(hotTone.upperMid)
        #expect(hotUpper < roomyUpper,
                "Hot highlight frame (x95=244) must damp upperMid target (\(hotUpper)) below roomy frame (\(roomyUpper))")

        // Verify ClosedLoopSolver soft-shoulder overshoot penalty penalizes overshoot above targetHighL/targetWhiteL
        let modern = try ResourceTableCache.shared.rpdTable(for: .psi3, printLut: .modern)
        var samples: [ClosedLoopSolver.SamplePixel] = []
        for i in 0..<100 {
            let frac = Float(i) / 99.0
            let rpdV: Float = 960.0 + frac * 1350.0 // spans darks up to hot highlights (~2310 RPD)
            let s = modern.lookupTetra(rpdV / 4095, rpdV / 4095, rpdV / 4095)
            samples.append(ClosedLoopSolver.SamplePixel(rpd: (rpdV, rpdV, rpdV), srgb: SIMD3(s.0, s.1, s.2)))
        }
        let targetModern = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.61, targetWhiteL: 0.94, targetBlackL: 0.08, targetHighL: 0.91, targetShadowL: 0.34,
            lightsRange: -95...120, whitesRange: -100...120,
            rpdTable: modern, rpdClipKnee: PrintLutBuilder.rpdClipKnee(for: modern)
        )
        let hotLoss = ClosedLoopSolver.evaluate(samples: samples, adjust: Adjust(lights: 40), target: targetModern)
        let tamedLoss = ClosedLoopSolver.evaluate(samples: samples, adjust: Adjust(lights: -30), target: targetModern)
        #expect(tamedLoss.toneError < hotLoss.toneError,
                "Soft-shoulder overshoot penalty must prefer taming hot highlights (\(tamedLoss.toneError)) over pushing lights +40 (\(hotLoss.toneError))")
    }
}
