import Foundation
import Metal

public final class MetalEngine {
    public static let shared: MetalEngine? = MetalEngine()

    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let flatFieldPSO: MTLComputePipelineState
    private let renderOemPSO: MTLComputePipelineState
    private let ebpGainGammaPSO: MTLComputePipelineState
    private let iceDensityGatePSO: MTLComputePipelineState
    private let iceOctagonPSO: MTLComputePipelineState
    private let iceTent3PSO: MTLComputePipelineState
    private let iceRebuildPSO: MTLComputePipelineState

    private init?() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue() else {
            return nil
        }
        do {
            let lib = try dev.makeLibrary(source: Self.mslSource, options: nil)
            func pso(_ name: String) throws -> MTLComputePipelineState {
                guard let fn = lib.makeFunction(name: name) else {
                    throw PakonImageError.message("missing MSL function: \(name)")
                }
                return try dev.makeComputePipelineState(function: fn)
            }
            self.device = dev
            self.queue = q
            self.flatFieldPSO = try pso("decodeFlatFieldKernel")
            self.renderOemPSO = try pso("renderOemKernel")
            self.ebpGainGammaPSO = try pso("ebpGainGammaKernel")
            self.iceDensityGatePSO = try pso("iceDensityGateKernel")
            self.iceOctagonPSO = try pso("iceOctagonKernel")
            self.iceTent3PSO = try pso("iceTent3Kernel")
            self.iceRebuildPSO = try pso("iceRebuildKernel")
        } catch {
            fputs("MetalEngine disabled (fallback to CPU): \(error.localizedDescription)\n", stderr)
            return nil
        }
    }

    private func makeBuffer<T>(_ array: [T]) -> MTLBuffer? {
        guard !array.isEmpty else { return nil }
        return array.withUnsafeBytes { raw in
            device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
        }
    }

    private func dispatch1D(_ pso: MTLComputePipelineState, count: Int, encode: (MTLComputeCommandEncoder) -> Void) -> Bool {
        guard count > 0,
              let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else { return false }
        enc.setComputePipelineState(pso)
        encode(enc)
        let tg = min(pso.maxTotalThreadsPerThreadgroup, 256)
        let grid = MTLSize(width: count, height: 1, depth: 1)
        let group = MTLSize(width: tg, height: 1, depth: 1)
        enc.dispatchThreads(grid, threadsPerThreadgroup: group)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return cb.status == .completed
    }

    public func applyFlatField(_ rgb: inout ImageU16, flat: FlatField) -> Bool {
        let pixelCount = rgb.rows * rgb.cols
        guard pixelCount > 0, rgb.cols == flat.width,
              let imgBuf = device.makeBuffer(bytes: rgb.data, length: rgb.data.count * 2, options: .storageModeShared),
              let darkBuf = makeBuffer(flat.dark),
              let gainBuf = makeBuffer(flat.gain) else { return false }

        var w = UInt32(rgb.cols)
        var count = UInt32(pixelCount)
        guard dispatch1D(flatFieldPSO, count: pixelCount, encode: { enc in
            enc.setBuffer(imgBuf, offset: 0, index: 0)
            enc.setBuffer(darkBuf, offset: 0, index: 1)
            enc.setBuffer(gainBuf, offset: 0, index: 2)
            enc.setBytes(&w, length: 4, index: 3)
            enc.setBytes(&count, length: 4, index: 4)
        }) else { return false }

        let byteCount = rgb.data.count * 2
        let ptr = imgBuf.contents().bindMemory(to: UInt16.self, capacity: rgb.data.count)
        rgb.data.withUnsafeMutableBufferPointer { dst in
            _ = memcpy(dst.baseAddress!, ptr, byteCount)
        }
        return true
    }

    public func renderOemSimple(
        rgb: ImageU16,
        matrix: Matrix3x10,
        c41Lut: [Float],
        table: Table3D,
        bal: Balance?,
        adj: Adjust?,
        grey: Bool
    ) -> ImageU16? {
        let count = rgb.rows * rgb.cols
        guard count > 0,
              let inBuf = makeBuffer(rgb.data),
              let lutBuf = makeBuffer(c41Lut),
              let tblBuf = makeBuffer(table.data),
              let outBuf = device.makeBuffer(length: count * 3 * 2, options: .storageModeShared) else {
            return nil
        }
        var flatMat = [Float](repeating: 0, count: 30)
        for c in 0..<3 {
            for k in 0..<10 { flatMat[c * 10 + k] = matrix[c][k] }
        }
        struct RenderUniforms {
            var count: UInt32
            var tableN: UInt32
            var grey: UInt32
            var contrast: Float
            var gain0: Float, gain1: Float, gain2: Float
            var off0: Float, off1: Float, off2: Float
            var user0: Float, user1: Float, user2: Float
            var pivot: Float
        }
        let b = bal ?? Balance()
        let uOff = adj?.offsets ?? (0, 0, 0)
        var uni = RenderUniforms(
            count: UInt32(count),
            tableN: UInt32(table.n),
            grey: grey ? 1 : 0,
            contrast: adj?.contrastSlope ?? 0,
            gain0: b.gain[0], gain1: b.gain[1], gain2: b.gain[2],
            off0: b.offset[0], off1: b.offset[1], off2: b.offset[2],
            user0: uOff.0, user1: uOff.1, user2: uOff.2,
            pivot: Colour.contrastPivot
        )
        guard let matBuf = makeBuffer(flatMat) else { return nil }
        guard dispatch1D(renderOemPSO, count: count, encode: { enc in
            enc.setBuffer(inBuf, offset: 0, index: 0)
            enc.setBuffer(outBuf, offset: 0, index: 1)
            enc.setBuffer(matBuf, offset: 0, index: 2)
            enc.setBuffer(lutBuf, offset: 0, index: 3)
            enc.setBuffer(tblBuf, offset: 0, index: 4)
            enc.setBytes(&uni, length: MemoryLayout<RenderUniforms>.stride, index: 5)
        }) else { return nil }

        var out = ImageU16(rows: rgb.rows, cols: rgb.cols, channels: 3)
        let ptr = outBuf.contents().bindMemory(to: UInt16.self, capacity: count * 3)
        out.data.withUnsafeMutableBufferPointer { dst in
            _ = memcpy(dst.baseAddress!, ptr, count * 3 * 2)
        }
        return out
    }

    public func applyEbpGainGamma(f: inout EbpFPlanes, params p: HqParams, lossModel: Bool) -> Bool {
        let count = f.w * f.h
        guard count > 0,
              let rBuf = device.makeBuffer(bytes: f.p[0], length: count * 4, options: .storageModeShared),
              let gBuf = device.makeBuffer(bytes: f.p[1], length: count * 4, options: .storageModeShared),
              let bBuf = device.makeBuffer(bytes: f.p[2], length: count * 4, options: .storageModeShared) else {
            return false
        }
        struct EbpUniforms {
            var count: UInt32
            var hasKnee: UInt32
            var shrink: UInt32
            var off0: Float, off1: Float, off2: Float
            var s0: Float, s1: Float, s2: Float
            var l2: Float, h2: Float, tl: Float, th: Float, k1: Float, k2: Float
            var p: Float
            var gamma: Float
        }
        let kn = p.gain.knee ?? [0, 0, 0, 0, 1, 1]
        var uni = EbpUniforms(
            count: UInt32(count),
            hasKnee: p.gain.knee != nil ? 1 : 0,
            shrink: lossModel ? 1 : 0,
            off0: Float(p.gain.off[0]), off1: Float(p.gain.off[1]), off2: Float(p.gain.off[2]),
            s0: Float(p.gain.s[0]), s1: Float(p.gain.s[1]), s2: Float(p.gain.s[2]),
            l2: Float(kn[0]), h2: Float(kn[1]), tl: Float(kn[2]), th: Float(kn[3]), k1: Float(kn[4]), k2: Float(kn[5]),
            p: Float(p.gain.p),
            gamma: Float(p.gamma)
        )
        guard dispatch1D(ebpGainGammaPSO, count: count, encode: { enc in
            enc.setBuffer(rBuf, offset: 0, index: 0)
            enc.setBuffer(gBuf, offset: 0, index: 1)
            enc.setBuffer(bBuf, offset: 0, index: 2)
            enc.setBytes(&uni, length: MemoryLayout<EbpUniforms>.stride, index: 3)
        }) else { return false }

        for (c, buf) in [rBuf, gBuf, bBuf].enumerated() {
            let ptr = buf.contents().bindMemory(to: Float.self, capacity: count)
            f.p[c].withUnsafeMutableBufferPointer { dst in
                _ = memcpy(dst.baseAddress!, ptr, count * 4)
            }
        }
        return true
    }

    public func cleanICE(rgb: ImageF32, ir: PlaneF32, dpi: UInt32, metering: Double, colNoise: [Float]) -> (ImageF32, [Bool])? {
        let h = ir.rows, w = ir.cols, n = w * h
        guard h > 0, w > 0 else { return (rgb, [Bool](repeating: false, count: n)) }

        var red = PlaneF32(rows: h, cols: w)
        for i in 0..<n { red.data[i] = rgb.data[3 * i] }

        // Reduced calibration
        let rh = h / 4, rw = w / 4
        var red4 = PlaneF32(rows: rh, cols: rw), ir4 = PlaneF32(rows: rh, cols: rw)
        for i in 0..<rh {
            for j in 0..<rw {
                var sr: Float = 0, si: Float = 0
                for dy in 0..<4 {
                    for dx in 0..<4 {
                        sr += red[4 * i + dy, 4 * j + dx]
                        si += ir[4 * i + dy, 4 * j + dx]
                    }
                }
                red4[i, j] = sr / 16.0
                ir4[i, j] = si / 16.0
            }
        }
        guard let cal = ICE.calibrate(red: red4, ir: ir4) else {
            return (rgb, [Bool](repeating: false, count: n))
        }
        let p = ICE.IceParams(cal: cal, dpi: dpi, metering: metering, colNoise: colNoise)

        // GPU compute pass for density + gate
        guard let rgbBuf = makeBuffer(rgb.data),
              let irBuf = makeBuffer(ir.data),
              let gBuf = device.makeBuffer(length: n * 4, options: .storageModeShared),
              let d0Buf = device.makeBuffer(length: n * 4, options: .storageModeShared),
              let d1Buf = device.makeBuffer(length: n * 4, options: .storageModeShared),
              let d2Buf = device.makeBuffer(length: n * 4, options: .storageModeShared) else {
            return nil
        }

        struct GateUniforms {
            var count: UInt32
            var c: Float
            var den: Float
            var theta: Float
        }
        var gUni = GateUniforms(count: UInt32(n), c: Float(p.c), den: Float(1.0 - p.c), theta: Float(p.theta))
        guard dispatch1D(iceDensityGatePSO, count: n, encode: { enc in
            enc.setBuffer(rgbBuf, offset: 0, index: 0)
            enc.setBuffer(irBuf, offset: 0, index: 1)
            enc.setBuffer(gBuf, offset: 0, index: 2)
            enc.setBuffer(d0Buf, offset: 0, index: 3)
            enc.setBuffer(d1Buf, offset: 0, index: 4)
            enc.setBuffer(d2Buf, offset: 0, index: 5)
            enc.setBytes(&gUni, length: MemoryLayout<GateUniforms>.stride, index: 6)
        }) else { return nil }

        let gPtr = gBuf.contents().bindMemory(to: Float.self, capacity: n)
        let gPlane = PlaneF32(rows: h, cols: w, data: Array(UnsafeBufferPointer(start: gPtr, count: n)))
        let wPlane = ICE.computeConfidence(g: gPlane, params: p)
        let mask = ICE.decideMask(g: gPlane, wPlane: wPlane, params: p)

        let anyMasked = mask.contains(true)
        if !anyMasked {
            return (rgb, mask)
        }

        // Prepare density planes from GPU buffers & run octagon/tent blurs via GPU
        guard let wBuf = makeBuffer(wPlane.data) else { return nil }
        let wgData = (0..<n).map { wPlane.data[$0] * gPlane.data[$0] }
        let d0Ptr = d0Buf.contents().bindMemory(to: Float.self, capacity: n)
        let d1Ptr = d1Buf.contents().bindMemory(to: Float.self, capacity: n)
        let d2Ptr = d2Buf.contents().bindMemory(to: Float.self, capacity: n)
        let densArr = [
            Array(UnsafeBufferPointer(start: d0Ptr, count: n)),
            Array(UnsafeBufferPointer(start: d1Ptr, count: n)),
            Array(UnsafeBufferPointer(start: d2Ptr, count: n)),
        ]
        guard let wgBuf = makeBuffer(wgData),
              let wd0Buf = makeBuffer((0..<n).map { wPlane.data[$0] * densArr[0][$0] }),
              let wd1Buf = makeBuffer((0..<n).map { wPlane.data[$0] * densArr[1][$0] }),
              let wd2Buf = makeBuffer((0..<n).map { wPlane.data[$0] * densArr[2][$0] }) else {
            return nil
        }

        func blurGpuOctagon(_ inBuf: MTLBuffer, spans: [(Int, Int, Int)], scale: Float) -> [Float]? {
            guard let outB = device.makeBuffer(length: n * 4, options: .storageModeShared),
                  let cb = queue.makeCommandBuffer(),
                  let enc = cb.makeComputeCommandEncoder() else { return nil }
            struct OctU {
                var w: UInt32
                var h: UInt32
                var nSpans: UInt32
                var scale: Float
            }
            var flatSpans: [Int32] = []
            for (dy, lo, hi) in spans {
                flatSpans.append(Int32(dy)); flatSpans.append(Int32(lo)); flatSpans.append(Int32(hi))
            }
            guard let spBuf = makeBuffer(flatSpans) else { return nil }
            var u = OctU(w: UInt32(w), h: UInt32(h), nSpans: UInt32(spans.count), scale: scale)
            enc.setComputePipelineState(iceOctagonPSO)
            enc.setBuffer(inBuf, offset: 0, index: 0)
            enc.setBuffer(outB, offset: 0, index: 1)
            enc.setBuffer(spBuf, offset: 0, index: 2)
            enc.setBytes(&u, length: MemoryLayout<OctU>.stride, index: 3)
            let tg = min(iceOctagonPSO.maxTotalThreadsPerThreadgroup, 256)
            enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: tg, height: 1, depth: 1))
            enc.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            guard cb.status == .completed else { return nil }
            let ptr = outB.contents().bindMemory(to: Float.self, capacity: n)
            return Array(UnsafeBufferPointer(start: ptr, count: n))
        }

        func blurGpuTent(_ inBuf: MTLBuffer) -> [Float]? {
            guard let outB = device.makeBuffer(length: n * 4, options: .storageModeShared) else { return nil }
            struct TentU { var w: UInt32; var h: UInt32 }
            var u = TentU(w: UInt32(w), h: UInt32(h))
            guard dispatch1D(iceTent3PSO, count: n, encode: { enc in
                enc.setBuffer(inBuf, offset: 0, index: 0)
                enc.setBuffer(outB, offset: 0, index: 1)
                enc.setBytes(&u, length: MemoryLayout<TentU>.stride, index: 2)
            }) else { return nil }
            let ptr = outB.contents().bindMemory(to: Float.self, capacity: n)
            return Array(UnsafeBufferPointer(start: ptr, count: n))
        }

        var lvC: [[Float]] = [], lvP: [[Float]] = [], lvL: [[[Float]]] = []
        for level in 0..<3 {
            func runBlur(_ buf: MTLBuffer) -> [Float]? {
                switch level {
                case 0: return blurGpuOctagon(buf, spans: ICE.level0, scale: 1.0 / 69.0)
                case 1: return blurGpuOctagon(buf, spans: ICE.level1, scale: 1.0 / 21.0)
                default: return blurGpuTent(buf)
                }
            }
            guard let cw = runBlur(wBuf),
                  let swg = runBlur(wgBuf),
                  let swd0 = runBlur(wd0Buf),
                  let swd1 = runBlur(wd1Buf),
                  let swd2 = runBlur(wd2Buf) else { return nil }
            let inv = cw.map { $0 > 0 ? 1.0 / max($0, 1e-30) : 0.0 }
            lvC.append(cw)
            lvP.append((0..<n).map { swg[$0] * inv[$0] })
            lvL.append([
                (0..<n).map { swd0[$0] * inv[$0] },
                (0..<n).map { swd1[$0] * inv[$0] },
                (0..<n).map { swd2[$0] * inv[$0] },
            ])
        }
        lvC.append(wPlane.data)
        lvP.append(gPlane.data)
        lvL.append(densArr)

        let bands = (1..<4).map { l in
            PlaneF32(rows: h, cols: w, data: (0..<n).map { lvP[l][$0] - lvP[l - 1][$0] })
        }
        var los = [[Float]](), his = [[Float]]()
        if p.crossBeta {
            for b in bands {
                var lo = b.data, hi = b.data
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y * w + x
                        var lv = lo[i], hv = hi[i]
                        if x > 0 { let v = b.data[i - 1]; lv = min(lv, v); hv = max(hv, v) }
                        if x + 1 < w { let v = b.data[i + 1]; lv = min(lv, v); hv = max(hv, v) }
                        if y > 0 { let v = b.data[i - w]; lv = min(lv, v); hv = max(hv, v) }
                        if y + 1 < h { let v = b.data[i + w]; lv = min(lv, v); hv = max(hv, v) }
                        lo[i] = lv; hi[i] = hv
                    }
                }
                los.append(lo); his.append(hi)
            }
        } else {
            los = bands.map(\.data)
            his = bands.map(\.data)
        }

        // Pack per-level arrays and run `iceRebuildKernel` across all pixels on GPU
        guard let maskBuf = makeBuffer(mask.map { UInt8($0 ? 1 : 0) }),
              let c1Buf = makeBuffer(lvC[1]),
              let c2Buf = makeBuffer(lvC[2]),
              let c3Buf = makeBuffer(lvC[3]),
              let p0Buf = makeBuffer(lvP[0]),
              let l00 = makeBuffer(lvL[0][0]), let l01 = makeBuffer(lvL[0][1]), let l02 = makeBuffer(lvL[0][2]),
              let l10 = makeBuffer(lvL[1][0]), let l11 = makeBuffer(lvL[1][1]), let l12 = makeBuffer(lvL[1][2]),
              let l20 = makeBuffer(lvL[2][0]), let l21 = makeBuffer(lvL[2][1]), let l22 = makeBuffer(lvL[2][2]),
              let l30 = makeBuffer(lvL[3][0]), let l31 = makeBuffer(lvL[3][1]), let l32 = makeBuffer(lvL[3][2]),
              let lo0 = makeBuffer(los[0]), let lo1 = makeBuffer(los[1]), let lo2 = makeBuffer(los[2]),
              let hi0 = makeBuffer(his[0]), let hi1 = makeBuffer(his[1]), let hi2 = makeBuffer(his[2]),
              let outRgbBuf = device.makeBuffer(bytes: rgb.data, length: rgb.data.count * 4, options: .storageModeShared),
              let doneBuf = device.makeBuffer(length: n, options: .storageModeShared) else {
            return nil
        }

        struct RebuildU {
            var count: UInt32
            var irRef: Float
            var etaLo: Float
            var etaHi: Float
        }
        var rU = RebuildU(count: UInt32(n), irRef: Float(p.irRef), etaLo: Float(p.eta.0), etaHi: Float(p.eta.1))
        guard dispatch1D(iceRebuildPSO, count: n, encode: { enc in
            enc.setBuffer(outRgbBuf, offset: 0, index: 0)
            enc.setBuffer(doneBuf, offset: 0, index: 1)
            enc.setBuffer(maskBuf, offset: 0, index: 2)
            enc.setBuffer(c1Buf, offset: 0, index: 3)
            enc.setBuffer(c2Buf, offset: 0, index: 4)
            enc.setBuffer(c3Buf, offset: 0, index: 5)
            enc.setBuffer(p0Buf, offset: 0, index: 6)
            enc.setBuffer(l00, offset: 0, index: 7); enc.setBuffer(l01, offset: 0, index: 8); enc.setBuffer(l02, offset: 0, index: 9)
            enc.setBuffer(l10, offset: 0, index: 10); enc.setBuffer(l11, offset: 0, index: 11); enc.setBuffer(l12, offset: 0, index: 12)
            enc.setBuffer(l20, offset: 0, index: 13); enc.setBuffer(l21, offset: 0, index: 14); enc.setBuffer(l22, offset: 0, index: 15)
            enc.setBuffer(l30, offset: 0, index: 16); enc.setBuffer(l31, offset: 0, index: 17); enc.setBuffer(l32, offset: 0, index: 18)
            enc.setBuffer(lo0, offset: 0, index: 19); enc.setBuffer(lo1, offset: 0, index: 20); enc.setBuffer(lo2, offset: 0, index: 21)
            enc.setBuffer(hi0, offset: 0, index: 22); enc.setBuffer(hi1, offset: 0, index: 23); enc.setBuffer(hi2, offset: 0, index: 24)
            enc.setBytes(&rU, length: MemoryLayout<RebuildU>.stride, index: 25)
        }) else { return nil }

        let outPtr = outRgbBuf.contents().bindMemory(to: Float.self, capacity: n * 3)
        let donePtr = doneBuf.contents().bindMemory(to: UInt8.self, capacity: n)
        let outImg = ImageF32(rows: h, cols: w, channels: 3, data: Array(UnsafeBufferPointer(start: outPtr, count: n * 3)))
        let outDone = Array(UnsafeBufferPointer(start: donePtr, count: n)).map { $0 != 0 }
        return (outImg, outDone)
    }

    private static let mslSource: String = #"""
    #include <metal_stdlib>
    using namespace metal;

    kernel void decodeFlatFieldKernel(
        device ushort* rgb [[buffer(0)]],
        device const float* dark [[buffer(1)]],
        device const float* gain [[buffer(2)]],
        constant uint& width [[buffer(3)]],
        constant uint& count [[buffer(4)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= count) return;
        uint px = gid % width;
        uint p = gid * 3;
        uint colOff = px * 3;
        for (uint c = 0; c < 3; ++c) {
            float x = float(rgb[p + c]);
            x -= dark[colOff + c];
            x *= gain[colOff + c];
            x += 300.0f;
            x = clamp(x, 0.0f, 65535.0f);
            rgb[p + c] = ushort(x + 0.5f);
        }
    }

    struct RenderUniforms {
        uint count;
        uint tableN;
        uint grey;
        float contrast;
        float gain0; float gain1; float gain2;
        float off0; float off1; float off2;
        float user0; float user1; float user2;
        float pivot;
    };

    inline float poly3x10(device const float* k, float r, float g, float b) {
        return k[0]*r + k[1]*g + k[2]*b + k[3]*r*r + k[4]*g*g + k[5]*b*b + k[6]*r*g + k[7]*b*r + k[8]*g*b + k[9];
    }

    inline float densityLutSample(float v, device const float* lut) {
        float x = clamp((v - 300.0f) * 0.25f, 1.0f, 16383.0f);
        return lut[uint(ushort(x))];
    }

    kernel void renderOemKernel(
        device const ushort* rgbIn [[buffer(0)]],
        device ushort* rgbOut [[buffer(1)]],
        device const float* mat [[buffer(2)]],
        device const float* c41Lut [[buffer(3)]],
        device const float* tbl [[buffer(4)]],
        constant RenderUniforms& u [[buffer(5)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= u.count) return;
        uint p = gid * 3;
        float d0 = densityLutSample(float(rgbIn[p]), c41Lut);
        float d1 = densityLutSample(float(rgbIn[p + 1]), c41Lut);
        float d2 = densityLutSample(float(rgbIn[p + 2]), c41Lut);

        float r0 = clamp(poly3x10(mat,      d0, d1, d2), 0.0f, 4095.0f);
        float r1 = clamp(poly3x10(mat + 10, d0, d1, d2), 0.0f, 4095.0f);
        float r2 = clamp(poly3x10(mat + 20, d0, d1, d2), 0.0f, 4095.0f);

        r0 = clamp(r0 * u.gain0 + u.off0, 0.0f, 4095.0f);
        r1 = clamp(r1 * u.gain1 + u.off1, 0.0f, 4095.0f);
        r2 = clamp(r2 * u.gain2 + u.off2, 0.0f, 4095.0f);

        if (u.contrast != 0.0f) {
            r0 = clamp((r0 - u.pivot) * u.contrast / 1000.0f + u.pivot, 0.0f, 4095.0f);
            r1 = clamp((r1 - u.pivot) * u.contrast / 1000.0f + u.pivot, 0.0f, 4095.0f);
            r2 = clamp((r2 - u.pivot) * u.contrast / 1000.0f + u.pivot, 0.0f, 4095.0f);
        }
        r0 = clamp(r0 + u.user0, 0.0f, 4095.0f);
        r1 = clamp(r1 + u.user1, 0.0f, 4095.0f);
        r2 = clamp(r2 + u.user2, 0.0f, 4095.0f);

        if (u.grey != 0) {
            float m = (r0 + r1 + r2) / 3.0f;
            r0 = m; r1 = m; r2 = m;
        }

        uint n = u.tableN;
        float nf = float(n - 1);
        float fr = clamp(r0 / 4095.0f, 0.0f, 1.0f) * nf;
        float fg = clamp(r1 / 4095.0f, 0.0f, 1.0f) * nf;
        float fb = clamp(r2 / 4095.0f, 0.0f, 1.0f) * nf;

        uint ir = min(uint(int(fr)), n - 2);
        uint ig = min(uint(int(fg)), n - 2);
        uint ib = min(uint(int(fb)), n - 2);

        float wr1 = fr - float(ir), wr0 = 1.0f - wr1;
        float wg1 = fg - float(ig), wg0 = 1.0f - wg1;
        float wb1 = fb - float(ib), wb0 = 1.0f - wb1;

        uint base = 3 * ((ir * n + ig) * n + ib);
        uint sn = 3 * n;
        uint sn2 = 3 * n * n;
        float acc0 = 0.0f, acc1 = 0.0f, acc2 = 0.0f;
        for (uint dr = 0; dr < 2; ++dr) {
            float wr = (dr == 0) ? wr0 : wr1;
            uint oR = base + (dr == 0 ? 0 : sn2);
            for (uint dg = 0; dg < 2; ++dg) {
                float wrg = wr * ((dg == 0) ? wg0 : wg1);
                uint oRG = oR + (dg == 0 ? 0 : sn);
                for (uint db = 0; db < 2; ++db) {
                    float ww = wrg * ((db == 0) ? wb0 : wb1);
                    uint e = oRG + db * 3;
                    acc0 += ww * tbl[e];
                    acc1 += ww * tbl[e + 1];
                    acc2 += ww * tbl[e + 2];
                }
            }
        }
        rgbOut[p]     = ushort(clamp(acc0 * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgbOut[p + 1] = ushort(clamp(acc1 * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgbOut[p + 2] = ushort(clamp(acc2 * 65535.0f + 0.5f, 0.0f, 65535.0f));
    }

    struct EbpUniforms {
        uint count;
        uint hasKnee;
        uint shrink;
        float off0; float off1; float off2;
        float s0; float s1; float s2;
        float l2; float h2; float tl; float th; float k1; float k2;
        float p;
        float gamma;
    };

    inline float goStep(float v, float off, float s, constant EbpUniforms& u) {
        float y1 = (v - off) * s * 16.0f;
        float y = y1;
        if (u.hasKnee != 0) {
            if (y1 < u.l2) y = y1 * (u.l2 != 0.0f ? u.tl / u.l2 : 1.0f);
            else if (y1 <= u.h2) y = u.tl + (y1 - u.l2) * u.k1;
            else y = u.th + (y1 - u.h2) * u.k2;
        }
        return clamp(y / 16.0f, 0.0f, 255.0f);
    }

    kernel void ebpGainGammaKernel(
        device float* pr [[buffer(0)]],
        device float* pg [[buffer(1)]],
        device float* pb [[buffer(2)]],
        constant EbpUniforms& u [[buffer(3)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= u.count) return;
        float r = goStep(pr[gid], u.off0, u.s0, u);
        float g = goStep(pg[gid], u.off1, u.s1, u);
        float b = goStep(pb[gid], u.off2, u.s2, u);
        float l = max((r + g + b) / 3.0f, 0.0f);
        float ln = 255.0f * pow(l / 255.0f, u.gamma);
        float slope = pow(max(l, 1.0f) / (255.0f * u.p), u.gamma - 1.0f) * pow(u.p, u.gamma) * u.gamma;
        if (!isfinite(slope)) slope = 1.0f;
        float gk = ((slope - 1.0f) * 0.5f + 1.0f) / u.p;
        float ch0 = (r - l) * gk, ch1 = (g - l) * gk, ch2 = (b - l) * gk;
        if (u.shrink != 0) {
            ch0 -= 0.5f * clamp(ch0, -1.0f, 1.0f);
            ch1 -= 0.5f * clamp(ch1, -1.0f, 1.0f);
            ch2 -= 0.5f * clamp(ch2, -1.0f, 1.0f);
        }
        pr[gid] = clamp(ln + ch0, 0.0f, 255.0f);
        pg[gid] = clamp(ln + ch1, 0.0f, 255.0f);
        pb[gid] = clamp(ln + ch2, 0.0f, 255.0f);
    }

    inline float iceDensity(float v) {
        return log2(v + 1.0f) * (65535.0f / 16.0f);
    }
    inline float iceFromDensity(float d) {
        return clamp(exp2(d * (16.0f / 65535.0f)) - 1.0f, 0.0f, 65535.0f);
    }

    struct GateUniforms {
        uint count;
        float c;
        float den;
        float theta;
    };

    kernel void iceDensityGateKernel(
        device const float* rgb [[buffer(0)]],
        device const float* ir [[buffer(1)]],
        device float* gOut [[buffer(2)]],
        device float* d0Out [[buffer(3)]],
        device float* d1Out [[buffer(4)]],
        device float* d2Out [[buffer(5)]],
        constant GateUniforms& u [[buffer(6)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= u.count) return;
        float dr = iceDensity(rgb[3 * gid]);
        float dg = iceDensity(rgb[3 * gid + 1]);
        float db = iceDensity(rgb[3 * gid + 2]);
        float di = iceDensity(ir[gid]);
        d0Out[gid] = dr; d1Out[gid] = dg; d2Out[gid] = db;
        gOut[gid] = (di - u.c * dr) / u.den - u.theta;
    }

    struct OctUniforms {
        uint w;
        uint h;
        uint nSpans;
        float scale;
    };

    kernel void iceOctagonKernel(
        device const float* src [[buffer(0)]],
        device float* dst [[buffer(1)]],
        device const int* spans [[buffer(2)]],
        constant OctUniforms& u [[buffer(3)]],
        uint gid [[thread_position_in_grid]])
    {
        uint total = u.w * u.h;
        if (gid >= total) return;
        int y = int(gid / u.w);
        int x = int(gid % u.w);
        float acc = 0.0f;
        for (uint s = 0; s < u.nSpans; ++s) {
            int dy = spans[3 * s];
            int lo = spans[3 * s + 1];
            int hi = spans[3 * s + 2];
            int sy = y + dy;
            if (sy < 0 || sy >= int(u.h)) continue;
            uint rowOff = uint(sy) * u.w;
            for (int dx = lo; dx <= hi; ++dx) {
                int sx = clamp(x + dx, 0, int(u.w) - 1);
                acc += src[rowOff + uint(sx)];
            }
        }
        dst[gid] = acc * u.scale;
    }

    struct TentUniforms { uint w; uint h; };

    kernel void iceTent3Kernel(
        device const float* src [[buffer(0)]],
        device float* dst [[buffer(1)]],
        constant TentUniforms& u [[buffer(2)]],
        uint gid [[thread_position_in_grid]])
    {
        uint total = u.w * u.h;
        if (gid >= total) return;
        int y = int(gid / u.w);
        int x = int(gid % u.w);
        float acc = 0.0f;
        for (int dy = -1; dy <= 1; ++dy) {
            int sy = y + dy;
            if (sy < 0 || sy >= int(u.h)) continue;
            float wy = (dy == 0) ? 2.0f : 1.0f;
            for (int dx = -1; dx <= 1; ++dx) {
                int sx = x + dx;
                if (sx < 0 || sx >= int(u.w)) continue;
                float wx = (dx == 0) ? 2.0f : 1.0f;
                acc += (wx * wy) * src[uint(sy) * u.w + uint(sx)];
            }
        }
        dst[gid] = acc * (1.0f / 16.0f);
    }

    struct RebuildUniforms {
        uint count;
        float irRef;
        float etaLo;
        float etaHi;
    };

    inline float mix13Uniform(ulong idx, uint ch) {
        ulong x = (idx << 2) | ulong(ch);
        x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9UL;
        x = (x ^ (x >> 27)) * 0x94D049BB133111EBUL;
        return float((x ^ (x >> 31)) & 0xFFFFFFUL) / float(1u << 24);
    }

    kernel void iceRebuildKernel(
        device float* outRgb [[buffer(0)]],
        device uchar* outDone [[buffer(1)]],
        device const uchar* mask [[buffer(2)]],
        device const float* c1 [[buffer(3)]], device const float* c2 [[buffer(4)]], device const float* c3 [[buffer(5)]],
        device const float* p0 [[buffer(6)]],
        device const float* l00 [[buffer(7)]], device const float* l01 [[buffer(8)]], device const float* l02 [[buffer(9)]],
        device const float* l10 [[buffer(10)]], device const float* l11 [[buffer(11)]], device const float* l12 [[buffer(12)]],
        device const float* l20 [[buffer(13)]], device const float* l21 [[buffer(14)]], device const float* l22 [[buffer(15)]],
        device const float* l30 [[buffer(16)]], device const float* l31 [[buffer(17)]], device const float* l32 [[buffer(18)]],
        device const float* lo0 [[buffer(19)]], device const float* lo1 [[buffer(20)]], device const float* lo2 [[buffer(21)]],
        device const float* hi0 [[buffer(22)]], device const float* hi1 [[buffer(23)]], device const float* hi2 [[buffer(24)]],
        constant RebuildUniforms& u [[buffer(25)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= u.count) return;
        if (mask[gid] == 0) {
            outDone[gid] = 0;
            return;
        }
        const float A_hi[3][3] = { {1.210f, 1.170f, 1.040f}, {1.230f, 1.140f, 0.930f}, {1.130f, 1.080f, 0.970f} };
        const float A_lo[3][3] = { {1.090f, 1.080f, 0.960f}, {1.130f, 1.050f, 0.840f}, {1.040f, 1.020f, 0.890f} };
        const float ALPHA[3] = { 0.015f, 0.015f, 0.025f };
        float conf[3] = { min(2.0f * c1[gid], 1.0f), c2[gid], c3[gid] * c3[gid] };
        float losv[3] = { lo0[gid], lo1[gid], lo2[gid] };
        float hisv[3] = { hi0[gid], hi1[gid], hi2[gid] };
        float L0[3] = { l00[gid], l01[gid], l02[gid] };
        float L1[3] = { l10[gid], l11[gid], l12[gid] };
        float L2[3] = { l20[gid], l21[gid], l22[gid] };
        float L3[3] = { l30[gid], l31[gid], l32[gid] };

        float rebuilt[3];
        for (uint ch = 0; ch < 3; ++ch) {
            float a = L0[ch] + 1.1f * (u.irRef - p0[gid]);
            float diffs[3] = {
                (L1[ch] - L0[ch]) * 1.25f,
                (L2[ch] - L1[ch]) * 1.25f,
                (L3[ch] - L2[ch]) * 1.25f
            };
            for (uint l = 0; l < 3; ++l) {
                float hv = hisv[l];
                float lv = losv[l];
                float alo = (hv < 0.0f) ? A_hi[ch][l] : A_lo[ch][l];
                float ahi = (hv < 0.0f) ? A_lo[ch][l] : A_hi[ch][l];
                float loT = alo * lv;
                float hiT = ahi * hv;
                float dd = diffs[l];
                float r = (dd < loT) ? (dd - loT) : ((dd > hiT) ? (dd - hiT) : 0.0f);
                a += r * conf[l];
            }
            float dith = 0.0f;
            if (a > u.etaLo && a < u.etaHi) {
                float span = u.etaHi - u.etaLo;
                float env = 4.0f / (span * span) * (a - u.etaLo) * (u.etaHi - a);
                float d = env * (mix13Uniform(ulong(gid), ch) - 0.5f) * ALPHA[ch] * a;
                if (a + d > u.etaLo && a + d < u.etaHi) dith = d;
            }
            rebuilt[ch] = a + dith;
        }
        if (rebuilt[0] > 0.0f && rebuilt[1] > 0.0f && rebuilt[2] > 0.0f) {
            for (uint c = 0; c < 3; ++c) {
                float dFinal = max(rebuilt[c], L3[c]);
                float v = iceFromDensity(dFinal);
                outRgb[3 * gid + c] = max(v, outRgb[3 * gid + c]);
            }
            outDone[gid] = 1;
        } else {
            outDone[gid] = 0;
        }
    }
    """#
}
