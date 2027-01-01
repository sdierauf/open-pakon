import Foundation
import Synchronization
import PakonImageCore
import PakonImageMetal

package enum ICCInput: Sendable {
    case link(ICCLink)
    case matrixTrc(gamma: [Double], m: [[Double]])

    private struct CachedInput: Sendable {
        let mtime: Date?
        let input: ICCInput
    }

    private static let inputCache = Mutex<[String: CachedInput]>([:])

    package static func read(url: URL) throws -> ICCInput {
        let key = url.standardizedFileURL.path
        let mtime = (try? FileManager.default.attributesOfItem(atPath: key)[.modificationDate]) as? Date
        if let hit = inputCache.withLock({ cache -> ICCInput? in
            guard let entry = cache[key], entry.mtime == mtime else { return nil }
            return entry.input
        }) {
            return hit
        }
        let d = try Data(contentsOf: url)
        if let link = try? ICCLink.parse(d, source: url.path) {
            let res = ICCInput.link(link)
            inputCache.withLock { cache in
                if cache.count >= 16 { cache.removeAll() }
                cache[key] = CachedInput(mtime: mtime, input: res)
            }
            return res
        }
        func be32(_ p: Int) -> UInt32? {
            guard p >= 0, p + 4 <= d.count else { return nil }
            return (UInt32(d[p]) << 24) | (UInt32(d[p + 1]) << 16) | (UInt32(d[p + 2]) << 8) | UInt32(d[p + 3])
        }
        let err = PakonImageError.message("\(url.path): neither a lut16 nor a matrix/TRC profile")
        var gamma = [0.0, 0.0, 0.0]
        var m = [[Double]](repeating: [0.0, 0.0, 0.0], count: 3)
        let pairs = [("rTRC", "rXYZ"), ("gTRC", "gXYZ"), ("bTRC", "bXYZ")]
        for (c, (trc, xyz)) in pairs.enumerated() {
            guard let t = ICCLink.iccTagOffset(in: d, signature: trc),
                  t + 14 <= d.count,
                  Array(d[t..<(t + 4)]) == Array("curv".utf8),
                  be32(t + 8) == 1 else {
                throw err
            }
            gamma[c] = Double((UInt16(d[t + 12]) << 8) | UInt16(d[t + 13])) / 256.0
            guard let xOff = ICCLink.iccTagOffset(in: d, signature: xyz) else { throw err }
            for r in 0..<3 {
                guard let v = be32(xOff + 8 + 4 * r) else { throw err }
                m[r][c] = Double(Int32(bitPattern: v)) / 65536.0
            }
        }
        let parsed = ICCInput.matrixTrc(gamma: gamma, m: m)
        inputCache.withLock { cache in
            if cache.count >= 16 { cache.removeAll() }
            cache[key] = CachedInput(mtime: mtime, input: parsed)
        }
        return parsed
    }

    package func toLab(_ x: (Float, Float, Float)) -> (Float, Float, Float) {
        switch self {
        case .link(let l):
            return l.apply(x)
        case .matrixTrc(let gamma, let m):
            let l0 = pow(Double(min(max(x.0, 0), 1)), gamma[0])
            let l1 = pow(Double(min(max(x.1, 0), 1)), gamma[1])
            let l2 = pow(Double(min(max(x.2, 0), 1)), gamma[2])
            let xyz = (
                m[0][0] * l0 + m[0][1] * l1 + m[0][2] * l2,
                m[1][0] * l0 + m[1][1] * l1 + m[1][2] * l2,
                m[2][0] * l0 + m[2][1] * l1 + m[2][2] * l2
            )
            return ICC.xyzToMft2Lab(xyz)
        }
    }
}

package enum ICC {
    private static let d50M: [[Double]] = [
        [3.1338561, -1.6168667, -0.4906146],
        [-0.9787684, 1.9161415, 0.0334540],
        [0.0719453, -0.2289914, 1.4052427],
    ]
    private static let d50MF: [[Float]] = d50M.map { $0.map { Float($0) } }
    private static let d50Inv: (
        Double, Double, Double,
        Double, Double, Double,
        Double, Double, Double
    ) = {
        let M = d50M
        let det = M[0][0] * (M[1][1] * M[2][2] - M[1][2] * M[2][1])
            - M[0][1] * (M[1][0] * M[2][2] - M[1][2] * M[2][0])
            + M[0][2] * (M[1][0] * M[2][1] - M[1][1] * M[2][0])
        func inv(_ r: Int, _ c: Int) -> Double {
            let (r1, r2) = ((r + 1) % 3, (r + 2) % 3)
            let (c1, c2) = ((c + 1) % 3, (c + 2) % 3)
            return (M[c1][r1] * M[c2][r2] - M[c1][r2] * M[c2][r1]) / det
        }
        return (
            inv(0, 0), inv(0, 1), inv(0, 2),
            inv(1, 0), inv(1, 1), inv(1, 2),
            inv(2, 0), inv(2, 1), inv(2, 2)
        )
    }()
    private static let labKF: Float = Float(3.0 * (6.0 / 29.0) * (6.0 / 29.0))
    private static let labThreshF: Float = Float(6.0 / 29.0)
    private static let labOffF: Float = Float(4.0 / 29.0)
    private static let srgbInvGammaF: Float = Float(1.0 / 2.4)
    private static let xyzThreshD: Double = (6.0 / 29.0) * (6.0 / 29.0) * (6.0 / 29.0)
    private static let xyzDenomD: Double = 3.0 * (6.0 / 29.0) * (6.0 / 29.0)

    @inline(__always)
    private static func labToLinearSrgbUnclamped(_ v: (Float, Float, Float)) -> (Float, Float, Float) {
        let l = v.0 * (65535.0 / 65280.0 * 100.0)
        let a = v.1 * (65535.0 / 256.0) - 128.0
        let b = v.2 * (65535.0 / 256.0) - 128.0
        let fy = (l + 16.0) * (1.0 / 116.0)
        let fx = fy + a * (1.0 / 500.0)
        let fz = fy - b * (1.0 / 200.0)
        @inline(__always) func f(_ t: Float) -> Float {
            t > labThreshF ? (t * t * t) : labKF * (t - labOffF)
        }
        let x = 0.9642 * f(fx)
        let y = f(fy)
        let z = 0.8249 * f(fz)
        return (
            d50MF[0][0] * x + d50MF[0][1] * y + d50MF[0][2] * z,
            d50MF[1][0] * x + d50MF[1][1] * y + d50MF[1][2] * z,
            d50MF[2][0] * x + d50MF[2][1] * y + d50MF[2][2] * z
        )
    }

    @inline(__always)
    private static func linearToSrgb(_ lin: Float) -> Float {
        let c = min(max(lin, 0.0), 1.0)
        return c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, srgbInvGammaF) - 0.055
    }

    @inline(__always)
    private static func srgbToLinear(_ s: Float) -> Float {
        let v = min(max(s, 0.0), 1.0)
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    package static func labToSrgb(_ v: (Float, Float, Float)) -> (Float, Float, Float) {
        let lin = labToLinearSrgbUnclamped(v)
        return (linearToSrgb(lin.0), linearToSrgb(lin.1), linearToSrgb(lin.2))
    }

    package static func srgbToLab(_ x: (Float, Float, Float)) -> (Float, Float, Float) {
        let inv = d50Inv
        @inline(__always) func dec(_ s: Float) -> Double {
            let v = Double(min(max(s, 0.0), 1.0))
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let l0 = dec(x.0), l1 = dec(x.1), l2 = dec(x.2)
        let xyz = (
            inv.0 * l0 + inv.1 * l1 + inv.2 * l2,
            inv.3 * l0 + inv.4 * l1 + inv.5 * l2,
            inv.6 * l0 + inv.7 * l1 + inv.8 * l2
        )
        return xyzToMft2Lab(xyz)
    }

    package static func xyzToMft2Lab(_ xyz: (Double, Double, Double)) -> (Float, Float, Float) {
        @inline(__always) func f(_ t: Double) -> Double {
            t > xyzThreshD ? cbrt(t) : t / xyzDenomD + 4.0 / 29.0
        }
        let fx = f(xyz.0 / 0.9642)
        let fy = f(xyz.1)
        let fz = f(xyz.2 / 0.8249)
        let l = 116.0 * fy - 16.0
        let a = 500.0 * (fx - fy)
        let b = 200.0 * (fy - fz)
        return (
            Float(l / 100.0 * 65280.0 / 65535.0),
            Float((a + 128.0) * 256.0 / 65535.0),
            Float((b + 128.0) * 256.0 / 65535.0)
        )
    }

    @inline(__always)
    private static func linearSrgbToMft2Lab(_ lin: SIMD3<Float>) -> (Float, Float, Float) {
        let inv = d50Inv
        let l0 = Double(lin.x), l1 = Double(lin.y), l2 = Double(lin.z)
        let xyz = (
            inv.0 * l0 + inv.1 * l1 + inv.2 * l2,
            inv.3 * l0 + inv.4 * l1 + inv.5 * l2,
            inv.6 * l0 + inv.7 * l1 + inv.8 * l2
        )
        return xyzToMft2Lab(xyz)
    }

    /// Applies Oklab vibrance/punch with neutral/highlight gating, equalized Fitzpatrick I–VI skin
    /// protection + soft chroma rein, RA-4 subtractive darkening, and NegPy-style 10-step gamut-headroom
    /// soft knee in MFT2 CIELAB coordinates.
    package static func applyLabColorPunch(_ lab: (Float, Float, Float), saturation rawSat: Int32) -> (Float, Float, Float) {
        let s = min(max(rawSat, Adjust.saturationRange.lowerBound), Adjust.saturationRange.upperBound)
        guard s != 0 else { return lab }
        let lin = labToLinearSrgbUnclamped(lab)
        let linVec = SIMD3<Float>(lin.0, lin.1, lin.2)
        let inSrgb = SaturationModel.isInSrgbGamut(linVec, epsilon: 1e-3)
        let ok = SaturationModel.linearToOklab(linVec)
        let punched = SaturationModel.applyOklabPunch(ok, saturation: s, applyGamutKnee: inSrgb)
        let outLin = SaturationModel.oklabToLinear(punched)
        return linearSrgbToMft2Lab(outLin)
    }

    package static func srgbAdjustTable(folder: URL, saturation: Int32, tone: Tone, n: Int = 33) throws -> Table3D {
        guard n >= 2 else {
            throw PakonImageError.message("srgbAdjustTable: grid size must be >= 2, got \(n)")
        }
        let s = min(max(saturation, Adjust.saturationRange.lowerBound), Adjust.saturationRange.upperBound)
        let cacheKey = "srgb_v10|\(folder.standardizedFileURL.path)|\(n)|\(s)|\(tone.rawValue)"
        if let hit = adjustedTableCache.withLock({ $0.get(cacheKey) }) {
            return hit
        }
        var steps: [String] = []
        if let tp = tone.profileFilename { steps.append(tp) }
        let links = try steps.map { try ICCLink.read(url: folder.appendingPathComponent($0)) }
        var data = [Float](repeating: 0, count: n * n * n * 3)
        let denom = Float(n - 1)
        data.withUnsafeMutableBufferPointer { buf in
            parallelRows(n) { rIdx in
                let x0 = Float(rIdx) / denom
                for gIdx in 0..<n {
                    let x1 = Float(gIdx) / denom
                    for bIdx in 0..<n {
                        let x2 = Float(bIdx) / denom
                        let baseIdx = 3 * ((rIdx * n + gIdx) * n + bIdx)
                        if s == 0 && links.isEmpty {
                            buf[baseIdx] = x0
                            buf[baseIdx + 1] = x1
                            buf[baseIdx + 2] = x2
                            continue
                        }
                        var srgb = SIMD3<Float>(x0, x1, x2)
                        if s != 0 {
                            let ok = SaturationModel.srgbToOklab(srgb)
                            let punched = SaturationModel.applyOklabPunch(ok, saturation: s, applyGamutKnee: true)
                            srgb = SaturationModel.linearToSrgb(SaturationModel.oklabToLinear(punched))
                        }
                        if !links.isEmpty {
                            let labIn = srgbToLab((srgb.x, srgb.y, srgb.z))
                            var cur = labIn
                            for l in links { cur = l.apply(cur) }
                            let a = labToSrgb(cur)
                            let b = labToSrgb(labIn)
                            srgb = SIMD3<Float>(
                                min(max(srgb.x + (a.0 - b.0), 0), 1),
                                min(max(srgb.y + (a.1 - b.1), 0), 1),
                                min(max(srgb.z + (a.2 - b.2), 0), 1)
                            )
                        }
                        buf[baseIdx] = srgb.x
                        buf[baseIdx + 1] = srgb.y
                        buf[baseIdx + 2] = srgb.z
                    }
                }
            }
        }
        let built = Table3D(n: n, data: data)
        adjustedTableCache.withLock { $0.put(cacheKey, built) }
        return built
    }

    private struct SrgbTableStage: AcceleratableImageStage {
        typealias Input = ImageU16
        typealias Output = Void
        typealias Accelerator = MetalEngine

        static let minGPUPixels = 500_000
        let table: Table3D
        let preferGPU: Bool

        func runGPU(_ img: inout ImageU16, using metal: MetalEngine) -> Void? {
            metal.applyTable3DU16(&img, table: table) ? () : nil
        }

        func runCPU(_ img: inout ImageU16) {
            let w = img.cols
            let h = img.rows
            let tblN = table.n
            let inv65535: Float = 1.0 / 65535.0
            img.data.withUnsafeMutableBufferPointer { buf in
                table.data4.withUnsafeBufferPointer { tblBuf in
                    guard let ptr = buf.baseAddress, let tblPtr = tblBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let off = y * w * 3
                        for x in 0..<w {
                            let p = off + 3 * x
                            let o = Table3D.lookupTetra4(
                                ptr: tblPtr,
                                n: tblN,
                                Float(ptr[p]) * inv65535,
                                Float(ptr[p + 1]) * inv65535,
                                Float(ptr[p + 2]) * inv65535
                            )
                            ptr[p] = Colour.toU16(o.0)
                            ptr[p + 1] = Colour.toU16(o.1)
                            ptr[p + 2] = Colour.toU16(o.2)
                        }
                    }
                }
            }
        }
    }

    package static func applySrgbTable(_ img: inout ImageU16, table: Table3D, preferGPU: Bool = true) {
        if img.cols == 0 || img.rows == 0 { return }
        SrgbTableStage(table: table, preferGPU: preferGPU).execute(&img)
    }

    private static let adjustedTableCache = Mutex<LruCache<String, Table3D>>(LruCache(capacity: 24))

    package static func adjustedTable(
        base: Table3D,
        inputProfileURL input: URL,
        saturation: Int32,
        tone: Tone,
        tableIdentity: String? = nil,
        isRpd: Bool? = nil
    ) throws -> Table3D {
        let s = min(max(saturation, Adjust.saturationRange.lowerBound), Adjust.saturationRange.upperBound)
        var steps: [String] = []
        if let tp = tone.profileFilename { steps.append(tp) }
        if s == 0 && steps.isEmpty { return base }

        let profileName = input.lastPathComponent.lowercased()
        let isRpdProfile = isRpd ?? (profileName == "rpd.pf" || profileName == "rpd_24.pf")
        let identity = tableIdentity ?? "tok:\(base.cacheToken)"
        let cacheKey = "adj_v11|\(identity)|\(isRpdProfile ? 1 : 0)|\(input.standardizedFileURL.path)|\(base.n)|\(s)|\(tone.rawValue)"
        if let hit = adjustedTableCache.withLock({ $0.get(cacheKey) }) {
            return hit
        }

        let folder = input.deletingLastPathComponent()
        let links = try steps.map { try ICCLink.read(url: folder.appendingPathComponent($0)) }
        let src: ICCInput? = !isRpdProfile ? try ICCInput.read(url: input) : nil
        let n = base.n
        @inline(__always) func node(_ i: Int) -> Float {
            i == n - 1 ? 1.0 : Float(Double(i) * (1.0 / Double(n - 1)))
        }
        var data = [Float](repeating: 0, count: n * n * n * 3)
        data.withUnsafeMutableBufferPointer { buf in
            parallelRows(n) { rIdx in
                let x0 = node(rIdx)
                for gIdx in 0..<n {
                    let x1 = node(gIdx)
                    for bIdx in 0..<n {
                        let x2 = node(bIdx)
                        let idx = 3 * ((rIdx * n + gIdx) * n + bIdx)
                        let baseSrgb = (base.data[idx], base.data[idx + 1], base.data[idx + 2])

                        if isRpdProfile {
                            // Hybrid pre-LUT RPD dye separation + Oklab gamut soft knee + skin chroma rein.
                            var outSrgb = s != 0
                                ? SaturationModel.applyHybridRpdNode(
                                    rpd01: (x0, x1, x2),
                                    baseSrgb: baseSrgb,
                                    baseTable: base,
                                    saturation: s
                                )
                                : SIMD3<Float>(baseSrgb.0, baseSrgb.1, baseSrgb.2)

                            if !links.isEmpty {
                                let labIn = srgbToLab((outSrgb.x, outSrgb.y, outSrgb.z))
                                var cur = labIn
                                for l in links { cur = l.apply(cur) }
                                let linA = labToLinearSrgbUnclamped(cur)
                                let linB = labToLinearSrgbUnclamped(labIn)
                                outSrgb = SIMD3<Float>(
                                    linearToSrgb(srgbToLinear(outSrgb.x) + (linA.0 - linB.0)),
                                    linearToSrgb(srgbToLinear(outSrgb.y) + (linA.1 - linB.1)),
                                    linearToSrgb(srgbToLinear(outSrgb.z) + (linA.2 - linB.2))
                                )
                            }
                            buf[idx] = outSrgb.x
                            buf[idx + 1] = outSrgb.y
                            buf[idx + 2] = outSrgb.z
                        } else if let src {
                            // Non-RPD profile (e.g., romm.pf for E-6 slides): Oklab delta with soft gamut headroom.
                            let lab = src.toLab((x0, x1, x2))
                            let linB = labToLinearSrgbUnclamped(lab)
                            let linBVec = SIMD3<Float>(linB.0, linB.1, linB.2)
                            var linAVec = linBVec
                            if s != 0 {
                                let ok = SaturationModel.linearToOklab(linBVec)
                                let inGamut = SaturationModel.isInSrgbGamut(linBVec, epsilon: 1e-3)
                                let punched = SaturationModel.applyOklabPunch(ok, saturation: s, applyGamutKnee: inGamut)
                                linAVec = SaturationModel.oklabToLinear(punched)
                            }
                            if !links.isEmpty {
                                var cur = linearSrgbToMft2Lab(linAVec)
                                for l in links { cur = l.apply(cur) }
                                let linked = labToLinearSrgbUnclamped(cur)
                                linAVec = SIMD3<Float>(linked.0, linked.1, linked.2)
                            }
                            let combined = SIMD3<Float>(
                                srgbToLinear(baseSrgb.0) + (linAVec.x - linBVec.x),
                                srgbToLinear(baseSrgb.1) + (linAVec.y - linBVec.y),
                                srgbToLinear(baseSrgb.2) + (linAVec.z - linBVec.z)
                            )
                            let outLin: SIMD3<Float>
                            if SaturationModel.isInSrgbGamut(combined, epsilon: 0.0) {
                                outLin = combined
                            } else {
                                let cOk = SaturationModel.linearToOklab(combined)
                                let mapped = SaturationModel.softGamutClipOklab(cOk)
                                outLin = SaturationModel.oklabToLinear(mapped)
                            }
                            buf[idx] = linearToSrgb(outLin.x)
                            buf[idx + 1] = linearToSrgb(outLin.y)
                            buf[idx + 2] = linearToSrgb(outLin.z)
                        }
                    }
                }
            }
        }
        let built = Table3D(n: n, data: data)
        adjustedTableCache.withLock { $0.put(cacheKey, built) }
        return built
    }

    package static func unsharp(_ v: inout ImageF32, amount: Float) {
        let h = v.rows
        let w = v.cols
        if h == 0 || w == 0 { return }
        let stride = 3 * w
        let src = v.data
        v.data.withUnsafeMutableBufferPointer { dstBuf in
            src.withUnsafeBufferPointer { srcBuf in
                guard let sPtr = srcBuf.baseAddress, let dPtr = dstBuf.baseAddress else { return }
                parallelRows(h) { y in
                    let rOff = y * stride
                    let uBase = sPtr.advanced(by: max(0, y - 1) * stride)
                    let vBase = sPtr.advanced(by: rOff)
                    let dBase = sPtr.advanced(by: min(h - 1, y + 1) * stride)
                    let outRow = dPtr.advanced(by: rOff)
                    @inline(__always) func vBlur(_ x: Int) -> SIMD4<Float> {
                        let k = 3 * x
                        let u = SIMD4<Float>(uBase[k], uBase[k + 1], uBase[k + 2], 0)
                        let m = SIMD4<Float>(vBase[k], vBase[k + 1], vBase[k + 2], 0)
                        let d = SIMD4<Float>(dBase[k], dBase[k + 1], dBase[k + 2], 0)
                        return 0.25 * u + 0.5 * m + 0.25 * d
                    }
                    var prev = vBlur(0)
                    var cur = prev
                    for x in 0..<w {
                        let next = (x + 1 < w) ? vBlur(x + 1) : cur
                        let blur = 0.25 * prev + 0.5 * cur + 0.25 * next
                        let k = 3 * x
                        let s0 = vBase[k], s1 = vBase[k + 1], s2 = vBase[k + 2]
                        outRow[k] = min(max(s0 + amount * (s0 - blur.x), 0), 4095)
                        outRow[k + 1] = min(max(s1 + amount * (s1 - blur.y), 0), 4095)
                        outRow[k + 2] = min(max(s2 + amount * (s2 - blur.z), 0), 4095)
                        prev = cur
                        cur = next
                    }
                }
            }
        }
    }

    package static func adjust12bit(_ v: inout ImageF32, adj: Adjust) {
        let h = v.rows
        let w = v.cols
        if h == 0 || w == 0 { return }
        let hasContrast = adj.contrast != 0
        let ck = Float(1000.0 + Double(adj.contrast) / 2.0) * 0.001
        let p = Colour.contrastPivot
        let off = adj.offsets
        let hasOff = off.0 != 0 || off.1 != 0 || off.2 != 0
        let zone = adj.zoneAdjust
        let hasZone = zone.isActive
        if hasContrast || hasOff || hasZone {
            v.data.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                parallelRows(h) { y in
                    let rOff = y * w * 3
                    for x in 0..<w {
                        let idx = rOff + 3 * x
                        var v0 = ptr[idx], v1 = ptr[idx + 1], v2 = ptr[idx + 2]
                        if hasContrast {
                            v0 = min(max((v0 - p) * ck + p, 0), 4095)
                            v1 = min(max((v1 - p) * ck + p, 0), 4095)
                            v2 = min(max((v2 - p) * ck + p, 0), 4095)
                        }
                        if hasOff {
                            v0 = min(max(v0 + off.0, 0), 4095)
                            v1 = min(max(v1 + off.1, 0), 4095)
                            v2 = min(max(v2 + off.2, 0), 4095)
                        }
                        if hasZone {
                            let z = Colour.applyZoneAdjust((v0, v1, v2), zone: zone)
                            v0 = z.0; v1 = z.1; v2 = z.2
                        }
                        ptr[idx] = v0
                        ptr[idx + 1] = v1
                        ptr[idx + 2] = v2
                    }
                }
            }
        }
        if adj.sharpness != 0 {
            unsharp(&v, amount: adj.sharpAmount)
        }
    }
}
