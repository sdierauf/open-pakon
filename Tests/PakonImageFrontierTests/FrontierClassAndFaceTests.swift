import Foundation
import Testing
@testable import PakonImageFrontier
import PakonTestFixtures

@Suite("Frontier Class Stage, Face Detector, and Under/Over", .frontierEnvReader)
struct FrontierClassAndFaceTests {

    // MARK: - class_own/class_map.rs (4)

    @Test("class_map: alloc_image initializes zeroed buffer")
    func classMapAllocInitializesZeroedBuffer() {
        var img = FrontierClassMap.ClassImage()
        #expect(FrontierClassMap.allocClassImage(&img, height: 3, width: 4) == 0)
        #expect(img.width == 4 && img.height == 3)
        #expect(img.data == [UInt8](repeating: 0, count: 12))
    }

    @Test("class_map: alloc_image negative size returns 0x11")
    func classMapAllocNegativeSizeReturns0x11() {
        var img = FrontierClassMap.ClassImage()
        #expect(FrontierClassMap.allocClassImage(&img, height: -2, width: 4) == 0x11)
        #expect(img.data.isEmpty)
    }

    @Test("class_map: rebuild_class_map crops and samples staggered grid")
    func classMapRebuildStaggeredGrid() {
        var srcData = [UInt8]()
        srcData.reserveCapacity(48)
        for y in 0..<6 {
            for x in 0..<8 {
                srcData.append(UInt8(y * 10 + x))
            }
        }
        let src = FrontierClassMap.ClassImage(data: srcData, width: 8, height: 6)
        let grid = FrontierClassMap.ClassMapGrid(startX: 0, startY: 0, stepX: 2, stepY: 1)
        var dst = FrontierClassMap.ClassImage()
        #expect(FrontierClassMap.allocClassImage(&dst, height: 4, width: 2) == 0)
        #expect(FrontierClassMap.rebuildClassMap(src: src, cropWidth: 6, cropHeight: 4, grid: grid, dst: &dst) == 0)
        #expect(dst.data == [11, 13, 22, 24, 31, 33, 42, 44])
    }

    @Test("class_map: rebuild_class_map width >= 6 matches scalar loop")
    func classMapRebuildWidthGe6MatchesScalarLoop() {
        var srcData = [UInt8]()
        srcData.reserveCapacity(20 * 4)
        for y in 0..<4 {
            for x in 0..<20 {
                srcData.append(UInt8(y * 20 + x))
            }
        }
        let src = FrontierClassMap.ClassImage(data: srcData, width: 20, height: 4)
        let grid = FrontierClassMap.ClassMapGrid(startX: 1, startY: 0, stepX: 2, stepY: 1)
        var dst = FrontierClassMap.ClassImage()
        #expect(FrontierClassMap.allocClassImage(&dst, height: 2, width: 7) == 0)
        #expect(FrontierClassMap.rebuildClassMap(src: src, cropWidth: 18, cropHeight: 2, grid: grid, dst: &dst) == 0)

        var expected = [UInt8]()
        for col in 0..<7 { expected.append(UInt8(22 + 2 * col)) }
        for col in 0..<7 { expected.append(UInt8(43 + 2 * col)) }
        #expect(dst.data == expected)
    }

    // MARK: - class_own/mod.rs (3 Unicorn fixture tests; skip gracefully if local gitignored fixtures absent)

    private static var unicornFixturesDir: URL {
        TestFixtures.repoRoot.appendingPathComponent("archive/class_port_own/fixtures")
    }

    private static func rdI16(_ b: [UInt8], _ o: Int) -> Int16 {
        Int16(bitPattern: UInt16(b[o]) | (UInt16(b[o + 1]) << 8))
    }

    private static func rdU16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    private static func rdI32(_ b: [UInt8], _ o: Int) -> Int32 {
        Int32(bitPattern: rdU32(b, o))
    }

    private static func rdU32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }

    @Test("class_own: 2e8b8 against unicorn fixtures (if present)")
    func classOwn2e8b8AgainstUnicorn() throws {
        let dir = Self.unicornFixturesDir.appendingPathComponent("2e8b8")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return }

        var count = 0
        for idx in 0..<20 {
            let hdrURL = dir.appendingPathComponent(String(format: "call_%02d.hdr", idx))
            guard FileManager.default.fileExists(atPath: hdrURL.path) else { break }
            let hdr = [UInt8](try Data(contentsOf: hdrURL))
            let srcW = Self.rdI16(hdr, 0)
            let srcH = Self.rdI16(hdr, 2)
            let cropW = Self.rdI16(hdr, 4)
            let cropH = Self.rdI16(hdr, 6)
            let grid = FrontierClassMap.ClassMapGrid(
                startX: Self.rdI32(hdr, 8),
                startY: Self.rdI32(hdr, 12),
                stepX: Self.rdI32(hdr, 16),
                stepY: Self.rdI32(hdr, 20)
            )
            let dstW = Int16(truncatingIfNeeded: Self.rdI32(hdr, 24))
            let dstH = Int16(truncatingIfNeeded: Self.rdI32(hdr, 28))
            let expRet = Int32(bitPattern: Self.rdU32(hdr, 32))

            let srcData = [UInt8](try Data(contentsOf: dir.appendingPathComponent(String(format: "call_%02d.src", idx))))
            let expDst = [UInt8](try Data(contentsOf: dir.appendingPathComponent(String(format: "call_%02d.dst", idx))))

            let src = FrontierClassMap.ClassImage(data: srcData, width: srcW, height: srcH)
            var dst = FrontierClassMap.ClassImage(data: [UInt8](repeating: 0, count: Int(dstW) * Int(dstH)), width: dstW, height: dstH)
            let ret = FrontierClassMap.rebuildClassMap(src: src, cropWidth: cropW, cropHeight: cropH, grid: grid, dst: &dst)
            #expect(ret == expRet)
            #expect(dst.data == expDst)
            count += 1
        }
        #expect(count > 0)
    }

    @Test("class_own: 3bea0 against unicorn fixtures (if present)")
    func classOwn3bea0AgainstUnicorn() throws {
        let dir = Self.unicornFixturesDir.appendingPathComponent("3bea0")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return }

        func readI16Array(_ url: URL) throws -> [Int16] {
            let b = [UInt8](try Data(contentsOf: url))
            return stride(from: 0, to: b.count, by: 2).map { Self.rdI16(b, $0) }
        }

        var count = 0
        for idx in 0..<20 {
            let hdrURL = dir.appendingPathComponent(String(format: "call_%02d.hdr", idx))
            guard FileManager.default.fileExists(atPath: hdrURL.path) else { break }
            let hdr = [UInt8](try Data(contentsOf: hdrURL))
            let srcW = Self.rdI16(hdr, 0)
            let srcH = Self.rdI16(hdr, 2)
            let dstW = Self.rdI16(hdr, 4)
            let dstH = Self.rdI16(hdr, 6)
            let expCnt = hdr[8]
            let expRet = Int32(bitPattern: Self.rdU32(hdr, 9))

            let face = try readI16Array(dir.appendingPathComponent(String(format: "call_%02d.face", idx)))
            let lut = try readI16Array(dir.appendingPathComponent(String(format: "call_%02d.lut", idx)))
            let srcRgb = try readI16Array(dir.appendingPathComponent(String(format: "call_%02d.src", idx)))
            let expMask = [UInt8](try Data(contentsOf: dir.appendingPathComponent(String(format: "call_%02d.mask", idx))))
            let expBoxesB = [UInt8](try Data(contentsOf: dir.appendingPathComponent(String(format: "call_%02d.boxes", idx))))
            let expBoxes: [FrontierSubject.SubjectBox] = stride(from: 0, to: expBoxesB.count, by: 12).map { o in
                FrontierSubject.SubjectBox(
                    x0: Self.rdI16(expBoxesB, o),
                    y0: Self.rdI16(expBoxesB, o + 2),
                    x1: Self.rdI16(expBoxesB, o + 4),
                    y1: Self.rdI16(expBoxesB, o + 6),
                    classId: Self.rdI16(expBoxesB, o + 8),
                    label: Self.rdI16(expBoxesB, o + 10)
                )
            }

            var dstMask = [UInt8](repeating: 0, count: Int(dstW) * Int(dstH))
            var outBoxes = [FrontierSubject.SubjectBox](repeating: FrontierSubject.SubjectBox(), count: 256)
            var outCount: UInt8 = 0
            let ret = FrontierSubject.fun1003bea0(face, lut, srcRgb, srcW, srcH, &dstMask, dstW, dstH, &outBoxes, &outCount)
            #expect(ret == expRet)
            #expect(outCount == expCnt)
            #expect(Array(outBoxes[..<Int(outCount)]) == expBoxes)
            #expect(dstMask == expMask)
            count += 1
        }
        #expect(count > 0)
    }

    @Test("class_own: 397c8 against unicorn fixtures (if present)")
    func classOwn397c8AgainstUnicorn() throws {
        let dir = Self.unicornFixturesDir.appendingPathComponent("397c8")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return }

        var count = 0
        for idx in 0..<20 {
            let hdrURL = dir.appendingPathComponent(String(format: "call_%02d.hdr", idx))
            guard FileManager.default.fileExists(atPath: hdrURL.path) else { break }
            let hdr = [UInt8](try Data(contentsOf: hdrURL))
            let w = Self.rdI16(hdr, 0)
            let h = Self.rdI16(hdr, 2)
            let bw = Self.rdI16(hdr, 4)
            let bh = Self.rdI16(hdr, 6)
            let cx = Self.rdI16(hdr, 8)
            let cy = Self.rdI16(hdr, 10)
            let numCand = Int8(bitPattern: hdr[12])
            let expRet = Self.rdU32(hdr, 13)

            let imgB = [UInt8](try Data(contentsOf: dir.appendingPathComponent(String(format: "call_%02d.img", idx))))
            let dictB = [UInt8](try Data(contentsOf: dir.appendingPathComponent(String(format: "call_%02d.dict", idx))))
            let cinB = [UInt8](try Data(contentsOf: dir.appendingPathComponent(String(format: "call_%02d.cin", idx))))
            let coutB = [UInt8](try Data(contentsOf: dir.appendingPathComponent(String(format: "call_%02d.cout", idx))))
            let imgU16 = stride(from: 0, to: imgB.count, by: 2).map { Self.rdU16(imgB, $0) }
            let parseCands: ([UInt8]) -> [FrontierKao.KaoCandidate] = { b in
                stride(from: 0, to: b.count, by: 12).map { o in
                    FrontierKao.KaoCandidate(
                        x0: Self.rdU16(b, o),
                        y0: Self.rdU16(b, o + 2),
                        x1: Self.rdU16(b, o + 4),
                        y1: Self.rdU16(b, o + 6),
                        score: Self.rdU16(b, o + 8),
                        pad: Self.rdU16(b, o + 10)
                    )
                }
            }
            var cands = parseCands(cinB)
            let expCands = parseCands(coutB)
            let img = FrontierKao.KaoImage(data: imgU16, width: w, height: h, boxW: bw, boxH: bh, centerX: cx, centerY: cy)
            let ret = FrontierKao.fun100397c8FromDict(img, dictB, numCand, &cands)
            #expect(ret == expRet)
            #expect(cands == expCands)
            count += 1
        }
        #expect(count > 0)
    }

    // MARK: - img8.rs (2)

    @Test("img8: arg4 small")
    func img8Arg4Small() throws {
        let emptyRes = try FrontierImg8.arg4(pix: [])
        #expect(emptyRes.0 == 0.0 && emptyRes.1 == 0)
        var p = [FrontierPx](repeating: FrontierPx(10, 20, 30), count: 33)
        p.append(FrontierPx(4095, 0, 0))
        let res = try FrontierImg8.arg4(pix: p)
        #expect(res.0 == 4095.0 && res.1 == 1)
        #expect(throws: Error.self) { _ = try FrontierImg8.arg4(pix: [FrontierPx(-1, 0, 0)]) }
        #expect(throws: Error.self) { _ = try FrontierImg8.arg4(pix: [FrontierPx(4096, 0, 0)]) }
    }

    @Test("img8: conv clip")
    func img8ConvClip() throws {
        let lut = (0..<4096).map { UInt8($0 % 251) }
        let got = try FrontierImg8.conv(img: [65535, 0, 0], white: FrontierImg8.white, a4: 0.0, lut: lut)
        #expect(got == [lut[0], lut[Int(350.0 * 10.0 / 6.0)], lut[Int(423.0 * 10.0 / 6.0)]])
    }

    // MARK: - skin.rs (1)

    @Test("skin: rank border")
    func skinRankBorder() {
        let m = FrontierSkin.Mask(m: [0, 1, 1, 1, 1, 1], rows: 1, cols: 6)
        #expect(FrontierSkin.erode(m, mode: 1).m == [0, 0, 1, 1, 1, 1])
        #expect(FrontierSkin.dilate(FrontierSkin.Mask(m: [0, 0, 0, 0, 1], rows: 5, cols: 1), mode: 2).m == [0, 0, 1, 1, 1])
        #expect(FrontierSkin.stepOf(w: 375, h: 250) == 4)
    }

    // MARK: - detector_input.rs (1)

    @Test("detector_input: tables sum to 1024ish")
    func detectorInputTablesSumTo1024ish() throws {
        let (w, ix) = try FrontierDetectorInput.resizeTables(n: 400, sc: 384.0 / 250.0)
        #expect(w.count == 400 * 4)
        for r in 0..<400 {
            let s = Int32(w[r * 4]) + Int32(w[r * 4 + 1]) + Int32(w[r * 4 + 2]) + Int32(w[r * 4 + 3])
            #expect((1020...1028).contains(s))
        }
        #expect(ix[0] == -1)
        let ws = try FrontierDetectorInput.workingSize(h: 250, w: 375)
        #expect(ws.oh == 384 && ws.ow == 576 && ws.scale == 384.0 / 250.0)
    }

    // MARK: - verify.rs (2)

    @Test("verify: rot centre")
    func verifyRotCentre() {
        #expect(FrontierVerify.rot(b: false, r: 22, c: 22) == (0, 0))
        #expect(FrontierVerify.rot(b: true, r: 22, c: 22) == (0, 0))
    }

    @Test("verify: descriptor shapes")
    func verifyDescriptorShapes() {
        let img = (0..<(33 * 40)).map { UInt8(($0 * 37) % 251) }
        let l = FrontierVerify.descriptors(img: img, h0: 33, w0: 40, levels: 3)
        #expect(l[1].h == 17 && l[1].w == 20 && l[2].h == 9 && l[2].w == 10)
    }

    // MARK: - search.rs (2)

    @Test("search: helpers")
    func searchHelpers() {
        #expect(FrontierSearch.round16(-17) == -1)
        #expect(FrontierSearch.round16(17) == 1)
        #expect(FrontierSearch.round16(-16) == -1)
    }

    @Test("search: list chain, verified count, and merge")
    func searchListCountAndMerge() throws {
        var l = FrontierSearch.List()
        let a = l.newNode()
        let b = l.newNode()
        let c = l.newNode()
        l.n[a].next = b; l.n[b].prev = a
        l.n[b].next = c; l.n[c].prev = b
        l.n[a].flag = 0; l.n[b].flag = 0; l.n[c].flag = 0
        l.n[a].size = 512; l.n[b].size = 512
        l.n[a].score = 100; l.n[b].score = 200
        #expect(l.countVerified(c) == 2)
        #expect(l.headOf(c) == a)
        // Overlapping nodes at (0,0) with flag=0 merge, dropping lower score `a` and leaving `b` as head
        let mergedHead = try FrontierSearch.merge(l: &l, head: a)
        #expect(mergedHead == b)
        #expect(l.countVerified(c) == 1)
    }

    // MARK: - face_path.rs (2)

    @Test("face_path: paint clips and overwrites")
    func facePathPaintClipsAndOverwrites() throws {
        let m = try FrontierFacePath.paint(
            recs: [[1, 1, 3, 3, 50], [3, 3, 2, 2, 7], [-5, 0, 1, 1, 1]],
            w: 4,
            h: 4
        )
        #expect(Array(m[0..<4]) == [3, 1, 1, 0])
        #expect(m[2 * 4 + 2] == 2)
        #expect(m[3 * 4 + 3] == 2)
        #expect(throws: Error.self) {
            _ = try FrontierFacePath.paint(recs: [[Int64]](repeating: [Int64](repeating: 0, count: 5), count: 256), w: 4, h: 4)
        }
    }

    @Test("face_path: class weights single and many")
    func facePathClassWeightsSingleAndMany() throws {
        let cls: [UInt8] = [0, 1, 1, 1, 1, 2, 2, 2, 2, 2]
        let lum: [Int64] = [10, 20, 22, 24, 26, 30, 30, 30, 30, 31]
        let r = try FrontierFacePath.classWeights(cls: cls, n: 2, scores: [90, 300], lum: lum, ninv: 0)
        #expect(r.a5[0] == [1, 4, 90, 30, 400])
        #expect(r.a5[1][3] == 100)
        #expect(r.b == 1)
        let r1 = try FrontierFacePath.classWeights(cls: cls, n: 1, scores: [2], lum: lum, ninv: 0)
        #expect(r1.a5[0][3] == 0 && r1.s740 == 0 && r1.b == 0)
    }

    // MARK: - underover.rs (1)

    @Test("underover: nop and quantile")
    func underoverNopAndQuantile() throws {
        let s = FrontierUnderOver.Static(k: (0..<Int64(4096)).map { $0 }, w: 10, h: 128)
        let t0 = try FrontierUnderOver.table(s: s, words: SIMD3<Int64>(1, 0, 1), under: (true, 0), over: (true, 0), level: 0)
        #expect(t0[0].allSatisfy { $0 == 0 })
        let t1 = try FrontierUnderOver.table(s: s, words: SIMD3<Int64>(1, 2, 1), under: (true, 0), over: (true, 0), level: 1)
        #expect(t1[0].allSatisfy { $0 == 0 })
        let px = (0..<Int64(200)).map { SIMD3<Int64>($0, $0, $0) }
        #expect(try FrontierUnderOver.quantile1Pct(px: px, w: 200, h: 1) == SIMD3<Int64>(1, 1, 1))
        #expect(try FrontierUnderOver.quantile1Pct(px: px, w: 10, h: 1) == SIMD3<Int64>(0, 0, 0))
    }

    // MARK: - uo_prior.rs (1)

    @Test("uo_prior: sector axes and baseCodes")
    func uoPriorSectorAxesAndBaseCodes() {
        #expect(FrontierUoPrior.sector(1000, 0, 0) == 2)
        #expect(FrontierUoPrior.baseCodes(bd: [0.25, 0.65, 0.95], codesPerD: 512.0, windows: [(0, 4095), (0, 4095), (0, 4095)]) == [128, 333, 486])
        #expect(FrontierUoPrior.baseCodes(bd: [2.0, 0.65, 0.95], codesPerD: 512.0, windows: FrontierLight.baseWindows) == nil)
    }

    // MARK: - uo_comp.rs (1)

    @Test("uo_comp: onePassOffs matches engine")
    func uoCompOnePassOffsMatchesEngine() throws {
        let op = FrontierOnePass(sBright: 0.6, sDark: 1.0, beta: 0.0, densBias: 0.0)
        #expect(try FrontierUoComp.onePassOffs(ml1: [500.0, 500.0, 500.0], b1: [38.0, 138.0, -62.0], op: op) == [-26.0, -126.0, 34.0])
        let sym = FrontierOnePass(sBright: 0.6, sDark: 0.6, beta: 0.0, densBias: 0.0)
        #expect(try FrontierUoComp.onePassOffs(ml1: [500.0, 500.0, 500.0], b1: [38.0, 138.0, -62.0], op: sym) == [-26.0, -86.0, 34.0])
        let fuji = FrontierOnePass(sBright: 1.0, sDark: 1.0, beta: 0.0, densBias: 0.0)
        #expect(try FrontierUoComp.onePassOffs(ml1: [500.0, 420.0], b1: [138.0, -62.0], op: fuji) == [512.0 - 500.0 - 138.0, 512.0 - 420.0 + 62.0])
    }

    // MARK: - Upstream-untested module: pyramid

    @Test("pyramid: halve, luma, levelDims, bilinearQ10, and nodesFromLuma")
    func pyramidOperations() throws {
        let src = FrontierPyramid.Grey(p: [10, 20, 30, 40, 50, 60, 70, 80], h: 2, w: 4)
        let h = FrontierPyramid.halve(src)
        #expect(h.h == 1 && h.w == 2)
        // ((10+20+50+60)>>2 = 35, (30+40+70+80)>>2 = 55)
        #expect(h.p == [35, 55])

        let rgb: [UInt8] = [100, 100, 100, 200, 50, 0]
        let y = try FrontierPyramid.luma(rgb: rgb, w: 2, h: 1, cols: 2)
        // (77*100 + 151*100 + 28*100) >> 8 == 100; (77*200 + 151*50 + 28*0) >> 8 == 89
        #expect(y.p[0] == 100)
        #expect(y.p[1] == 89)

        let (dims, scales) = try FrontierPyramid.levelDims(rows: 384, cols: 576, short0: 384)
        #expect(scales[0] == 384)
        #expect(dims[0] == (384, 576))
        #expect(dims[1].0 < dims[0].0 && dims[2].0 < dims[1].0)

        let uniform = FrontierPyramid.Grey(p: [UInt8](repeating: 200, count: 8 * 8), h: 8, w: 8)
        let bil = try FrontierPyramid.bilinearQ10(src: uniform, dstw: 6, dsth: 6, scale: 1024, cx16: 8 * 7, cy16: 8 * 7)
        #expect(bil.h == 6 && bil.w == 6)
        #expect(bil.p[2 * 6 + 2] == 200)

        let fullY = FrontierPyramid.Grey(p: [UInt8](repeating: 128, count: 384 * 576), h: 384, w: 576)
        let nodes = try FrontierPyramid.nodesFromLuma(fullY, nlev: 4)
        #expect(nodes.count == 3)
        #expect(nodes.allSatisfy { $0.count == 4 })
        #expect(nodes[0][0].h == 384 && nodes[0][1].h == 192 && nodes[0][2].h == 96)
    }

    // MARK: - Upstream-untested module: cascade (VM wrapping arithmetic & bounds)

    private static func makeFcirProgram(funcs: [(kind: Int32, va: UInt32, initArgs: [Int32], ops: [[Int32]])]) -> [UInt8] {
        var words: [Int32] = [0x5249_4346, 1, Int32(funcs.count)]
        for f in funcs {
            words.append(f.kind)
            words.append(Int32(bitPattern: f.va))
            words.append(Int32(f.initArgs.count))
            words.append(contentsOf: f.initArgs)
            words.append(Int32(f.ops.count))
            for op in f.ops {
                precondition(op.count == 24)
                words.append(contentsOf: op)
            }
        }
        var bytes = [UInt8]()
        bytes.reserveCapacity(words.count * 4)
        for w in words {
            let u = UInt32(bitPattern: w)
            bytes.append(UInt8(u & 0xff))
            bytes.append(UInt8((u >> 8) & 0xff))
            bytes.append(UInt8((u >> 16) & 0xff))
            bytes.append(UInt8((u >> 24) & 0xff))
        }
        return bytes
    }

    private static func fcirOp(
        opc: Int32,
        aux: Int32 = 0,
        tgt: Int32 = 0,
        d: [Int32] = [0, 0, 0, 0, 0, 0, 0],
        a: [Int32] = [0, 0, 0, 0, 0, 0, 0],
        b: [Int32] = [0, 0, 0, 0, 0, 0, 0]
    ) -> [Int32] {
        var out = [opc, aux, tgt]
        out.append(contentsOf: d)
        out.append(contentsOf: a)
        out.append(contentsOf: b)
        return out
    }

    @Test("cascade: VM wrapping arithmetic, memory bounds, and real cascade dispatch")
    func cascadeVmWrappingBoundsAndRealDispatch() throws {
        // Test 1: 32-bit wrapping arithmetic in VM (INT32_MAX + 1 -> INT32_MIN; mul wraps mod 2^32)
        let reg0: [Int32] = [1, 0, 0, 0, 0, 0, 0]
        let reg1: [Int32] = [1, 1, 0, 0, 0, 0, 0]
        let immMax: [Int32] = [3, 0x7fff_ffff, 0, 0, 0, 0, 0]
        let immOne: [Int32] = [3, 1, 0, 0, 0, 0, 0]
        let immMul: [Int32] = [3, 0x1_0003, 0, 0, 0, 0, 0]
        let wrapOps: [[Int32]] = [
            Self.fcirOp(opc: 0, d: reg0, a: immMax),               // mov r0, 0x7fffffff
            Self.fcirOp(opc: 2, aux: 0, d: reg0, a: reg0, b: immOne), // add r0, r0, 1 -> INT32_MIN
            Self.fcirOp(opc: 0, d: reg1, a: immMul),               // mov r1, 0x10003
            Self.fcirOp(opc: 5, d: reg0, a: reg0, b: reg1),        // mul r0, r0, r1 -> wrapping
            Self.fcirOp(opc: 10),                                  // ret
        ]
        // Test 2: Out-of-bounds memory read throws instead of crashing
        let badMem: [Int32] = [8, 4, -1, 1, -1, 1, 0x2000_0000]
        let oobOps: [[Int32]] = [
            Self.fcirOp(opc: 0, d: reg0, a: badMem),
            Self.fcirOp(opc: 10),
        ]
        let progBytes = Self.makeFcirProgram(funcs: [
            (kind: 0, va: 0x1000, initArgs: [], ops: wrapOps),
            (kind: 0, va: 0x2000, initArgs: [], ops: oobOps),
        ])
        let prog = try FrontierCascadeProgram.decode(progBytes)
        var regs: [FrontierCascade.Region] = []
        let args = [Int32](repeating: 0, count: 11)
        let got = try FrontierCascade.run(p: prog, image: [], va: 0x1000, args: args, regs: &regs)
        let want = Int32.min &* Int32(0x1_0003)
        #expect(got == want)

        #expect(throws: Error.self) {
            var r2: [FrontierCascade.Region] = []
            _ = try FrontierCascade.run(p: prog, image: [], va: 0x2000, args: args, regs: &r2)
        }

        // Truncated program & bad magic rejected
        #expect(throws: Error.self) { _ = try FrontierCascadeProgram.decode([0, 1, 2, 3]) }
        #expect(throws: Error.self) { _ = try FrontierCascadeProgram.decode(Array(progBytes.dropLast())) }

        // Real cascade_program.bin + cascade_image.bin dispatch on a uniform level
        guard FrontierTestHelpers.assetsAvailable, let uo = try FrontierTestHelpers.loadSharedAssets().uo else { return }
        #expect(!uo.cascadeProgram.kernelVAs().isEmpty)
        let levels = [
            FrontierCascade.Level(p: [UInt8](repeating: 128, count: 64 * 64), rows: 64, stride: 64),
            FrontierCascade.Level(p: [UInt8](repeating: 128, count: 32 * 32), rows: 32, stride: 32),
            FrontierCascade.Level(p: [UInt8](repeating: 128, count: 16 * 16), rows: 16, stride: 16),
        ]
        let out = try FrontierCascade.dispatch(
            p: uo.cascadeProgram,
            image: uo.cascadeImage,
            levels: levels,
            first: 0,
            n: 0,
            lst: [[10, 20], [10, 20], [0, 0]],
            variant: 0,
            pose: 0,
            kind: 0
        )
        #expect(out.count == 3)
        #expect(out[0].count == out[1].count && out[1].count == out[2].count)
    }

    // MARK: - Upstream-untested modules: class_own/subject, kao, and class_stage

    @Test("class_own/subject, kao, and class_stage: synthetic end-to-end classification")
    func classOwnSubjectKaoAndClassStage() throws {
        guard FrontierTestHelpers.assetsAvailable, let uo = try FrontierTestHelpers.loadSharedAssets().uo else { return }
        let w = 128
        let h = 96
        var imgS = [UInt16](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 3
                if (32..<96).contains(x) && (20..<76).contains(y) {
                    // c1 = (R-G)/4 + 25 = 45 (R-G=+80), c2 = (B-G)/4 + 31 = 23 (B-G=-32) -> tbl >= 4
                    let dy = UInt16(y % 8)
                    imgS[o] = 560 + dy * 4
                    imgS[o + 1] = 480 + dy * 4
                    imgS[o + 2] = 448 + dy * 4
                } else {
                    let bg = UInt16(200 + ((x + y) % 16) * 10)
                    imgS[o] = bg; imgS[o + 1] = bg; imgS[o + 2] = bg
                }
            }
        }
        let post = imgS.map { min(UInt16(Int($0) + 120), 4095) }

        // Direct Subject 0x3bea0 + Kao 0x397c8
        let face: [Int16] = [0, 0, Int16(w), Int16(h), Int16(w), Int16(h), Int16(w / 2), Int16(h / 2)]
        var dstMask = [UInt8](repeating: 0, count: w * h)
        var outBoxes = [FrontierSubject.SubjectBox](repeating: FrontierSubject.SubjectBox(), count: 256)
        var outCount: UInt8 = 0
        let retS = FrontierSubject.fun1003bea0(
            face, uo.clsData.tbl, imgS.map { Int16(bitPattern: $0) }, Int16(w), Int16(h),
            &dstMask, Int16(w), Int16(h), &outBoxes, &outCount
        )
        #expect(retS == 0)
        #expect(outCount > 0)

        let kimg = FrontierKao.KaoImage(
            data: post, width: Int16(w), height: Int16(h), boxW: Int16(w), boxH: Int16(h),
            centerX: Int16(w / 2), centerY: Int16(h / 2)
        )
        var cands = (0..<Int(outCount)).map { i in
            let b = outBoxes[i]
            return FrontierKao.KaoCandidate(
                x0: UInt16(bitPattern: b.x0), y0: UInt16(bitPattern: b.y0),
                x1: UInt16(bitPattern: b.x1), y1: UInt16(bitPattern: b.y1),
                score: UInt16(bitPattern: b.classId), pad: UInt16(bitPattern: b.label)
            )
        }
        let retK = FrontierKao.fun100397c8FromDict(kimg, uo.clsData.par, Int8(truncatingIfNeeded: outCount), &cands)
        #expect(retK == 0)

        // End-to-end FrontierClassStage.upstreamForFrame + classStage2ec88
        let (pxS, lw, lh) = try FrontierUoComp.postLattice(FrontierPost(img: post, w: w, h: h))
        let (u, cm) = try FrontierClassStage.upstreamForFrame(
            imgS: imgS, w: w, h: h, post: post, pw: w, ph: h,
            pixS: pxS, lw: lw, lh: lh, pixLum: nil, tbl: uo.clsData.tbl, par: uo.clsData.par
        )
        #expect(u.valid.count == pxS.count)
        #expect(cm.cls.count == pxS.count)
        #expect(cm.n > 0)
        #expect(cm.scores.count == Int(cm.n))

        // classStage2ec88: n == 0 -> nil; score < 20 -> w == 0
        #expect(try FrontierClassStage.classStage2ec88(cls: [0, 1], n: 0, scores: [], lum: [10, 20], ninv: 0) == nil)
        let c2 = try FrontierClassStage.classStage2ec88(
            cls: [1, 1, 1, 1, 2, 2, 2, 2],
            n: 2,
            scores: [10, 80],
            lum: [100, 120, 140, 160, 200, 220, 240, 260],
            ninv: 0
        )
        #expect(c2?.a5[0][3] == 0)
        #expect((c2?.a5[1][3] ?? 0) > 0)
        #expect(c2?.flag == 1)
    }

    // MARK: - Upstream-untested module: face_roll (including synthetic skin-patch face detection)

    @Test("face_roll: non-skin frame, synthetic skin-patch frame, and known face exposure shift")
    func faceRollSyntheticAndKnownFaces() throws {
        guard FrontierTestHelpers.assetsAvailable, let uo = try FrontierTestHelpers.loadSharedAssets().uo else { return }

        // 1. Non-skin uniform frame (250x375): skin mask empty -> zero detections, delta == 0
        let w = 375
        let h = 250
        let nonSkin = FrontierPost(img: [UInt16](repeating: 300, count: w * h * 3), w: w, h: h)
        let frEmpty = try FrontierFaceRoll.detectRoll(
            d: uo.clsData, lut: uo.convLut, f: uo.faces(), posts: [nonSkin], known: nil, workers: 1
        )
        #expect(frEmpty.records == [[]])
        #expect(frEmpty.delta == [0.0])
        #expect(frEmpty.detected == [true])

        // 2. Synthetic skin-patch frame: neutral background with gradient + brighter skin patch (r-130 > g-350 > b-423)
        //    so both FrontierSkin (via descending conv_lut) and FrontierFacePath.labelFilter (tbl[c2<<6+c1] >= 2) trigger.
        var skinPost = [UInt16](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 3
                if (16..<30).contains(y) && (20..<100).contains(x) {
                    // Small bright neutral patch inside the 5% lattice (~1.5%) sets arg4 near 1500 so skin falls in conv_lut's midtone range
                    let v: UInt16 = 1100
                    skinPost[o] = 130 + v
                    skinPost[o + 1] = 350 + v
                    skinPost[o + 2] = 423 + v
                } else if (40..<200).contains(y) && (100..<260).contains(x) {
                    var v: UInt16 = 500
                    let isLeftEye = (y >= 90 && y <= 105 && x >= 145 && x <= 165)
                    let isRightEye = (y >= 90 && y <= 105 && x >= 195 && x <= 215)
                    let isMouth = (y >= 150 && y <= 162 && x >= 155 && x <= 205)
                    if isLeftEye || isRightEye || isMouth {
                        v -= 120
                    }
                    skinPost[o] = 130 + v + 100
                    skinPost[o + 1] = 350 + v
                    skinPost[o + 2] = 423 + v - 40
                } else {
                    let v = UInt16(200 + y)
                    skinPost[o] = 130 + v
                    skinPost[o + 1] = 350 + v
                    skinPost[o + 2] = 423 + v
                }
            }
        }
        let img8 = try FrontierImg8.makeImg8(post: FrontierPost(img: skinPost, w: w, h: h), lut: uo.convLut)
        let (_, _, dilatedMask) = try FrontierSkin.prestage(img8: img8, w: w, h: h, flag: 0)
        // Confirm our synthetic patch actually triggers the skin detector prestage
        #expect(dilatedMask.m.contains(where: { $0 != 0 }))

        let skinFrame = FrontierPost(img: skinPost, w: w, h: h)
        let frSkin = try FrontierFaceRoll.detectRoll(
            d: uo.clsData, lut: uo.convLut, f: uo.faces(), posts: [skinFrame], known: nil, workers: 1
        )
        #expect(frSkin.detected == [true])
        #expect(frSkin.on.count == 1 && frSkin.off.count == 1)

        // 3. Inject a known face rectangle over the skin patch to exercise face_path on/off exposure computation
        let knownRect: FrontierRect = [180, 120, 100, 100, 300]
        let frKnown = try FrontierFaceRoll.detectRoll(
            d: uo.clsData, lut: uo.convLut, f: uo.faces(), posts: [skinFrame], known: [[knownRect]], workers: 1
        )
        #expect(frKnown.detected == [false])
        #expect(frKnown.records == [[knownRect]])
        #expect(frKnown.on[0].isFinite && frKnown.off[0].isFinite)
        #expect(frKnown.on[0] != frKnown.off[0])
        #expect(frKnown.delta[0] != 0.0)
    }
}
