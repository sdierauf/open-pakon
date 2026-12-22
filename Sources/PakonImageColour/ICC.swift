import Foundation
import PakonImageCore
import PakonImageMetal

public enum ICCInput {
    case link(ICCLink)
    case matrixTrc(gamma: [Double], m: [[Double]])

    private static let cacheLock = NSLock()
    private static var inputCache: [String: (mtime: Date?, input: ICCInput)] = [:]

    public static func read(url: URL) throws -> ICCInput {
        let key = url.standardizedFileURL.path
        let mtime = (try? FileManager.default.attributesOfItem(atPath: key)[.modificationDate]) as? Date
        cacheLock.lock()
        if let hit = inputCache[key], hit.mtime == mtime {
            cacheLock.unlock()
            return hit.input
        }
        cacheLock.unlock()
        let d = try Data(contentsOf: url)
        if let link = try? ICCLink.parse(d, source: url.path) {
            let res = ICCInput.link(link)
            cacheLock.lock()
            if inputCache.count >= 16 { inputCache.removeAll() }
            inputCache[key] = (mtime: mtime, input: res)
            cacheLock.unlock()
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
        cacheLock.lock()
        if inputCache.count >= 16 { inputCache.removeAll() }
        inputCache[key] = (mtime: mtime, input: parsed)
        cacheLock.unlock()
        return parsed
    }

    public func toLab(_ x: (Float, Float, Float)) -> (Float, Float, Float) {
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

public enum ICC {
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

    public static func labToSrgb(_ v: (Float, Float, Float)) -> (Float, Float, Float) {
        let lin = labToLinearSrgbUnclamped(v)
        return (linearToSrgb(lin.0), linearToSrgb(lin.1), linearToSrgb(lin.2))
    }

    public static func srgbToLab(_ x: (Float, Float, Float)) -> (Float, Float, Float) {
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

    public static func xyzToMft2Lab(_ xyz: (Double, Double, Double)) -> (Float, Float, Float) {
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
    private static func smoothstepRange(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    public static func applyLabColorPunch(_ lab: (Float, Float, Float), saturation rawSat: Int32) -> (Float, Float, Float) {
        let s = min(max(rawSat, -5), 5)
        guard s != 0 else { return lab }
        var L = lab.0 * (65535.0 / 65280.0 * 100.0)
        var a = lab.1 * (65535.0 / 256.0) - 128.0
        var b = lab.2 * (65535.0 / 256.0) - 128.0
        let C = hypotf(a, b)
        guard C > 0.2 else { return lab }

        if s > 0 {
            let step = Float(s)
            // Keep near-neutral greys and bright paper-white highlights clean while giving full vibrance to real colors.
            let neutralGate = 0.12 + 0.88 * smoothstepRange(2.5, 10.0, C)
            let hiRoll = 1.0 - smoothstepRange(74.0, 94.0, L) * (1.0 - smoothstepRange(8.0, 24.0, C))
            let vibWeight = 1.0 / (1.0 + (C / 44.0) * (C / 44.0))
            let boost = step * (0.105 + 0.085 * vibWeight) * neutralGate * hiRoll

            // Fitzpatrick I–VI skin-tone protection around hue ~50 deg (cos 50 = 0.6427876, sin 50 = 0.7660444)
            let skinW: Float
            if a > 0.0 && b > 0.0 {
                let cosSim = (a * 0.6427876 + b * 0.7660444) / C
                skinW = smoothstepRange(0.86, 0.98, cosSim)
                    * smoothstepRange(15.0, 32.0, L)
                    * smoothstepRange(95.0, 78.0, L)
            } else {
                skinW = 0.0
            }

            // Equalized a*/b* damping preserves skin hue angle without yellowing under saturation boost.
            let satGain = 1.0 + boost * (1.0 - 0.28 * skinW)
            let aNew = a * satGain
            let bNew = b * satGain
            let dC = max(0.0, hypotf(aNew, bNew) - C)
            // Helmholtz-Kohlrausch / RA-4 subtractive dye-density darkening
            let lMask = smoothstepRange(18.0, 52.0, L) * smoothstepRange(97.0, 68.0, L)
            L = min(max(L - dC * 0.11 * lMask, 0.0), 100.0)
            a = min(max(aNew, -128.0), 127.0)
            b = min(max(bNew, -128.0), 127.0)
        } else {
            let scale = max(0.0, 1.0 + Float(s) * 0.16)
            a *= scale
            b *= scale
        }

        return (
            min(max(L / 100.0 * 65280.0 / 65535.0, 0.0), 1.0),
            min(max((a + 128.0) * 256.0 / 65535.0, 0.0), 1.0),
            min(max((b + 128.0) * 256.0 / 65535.0, 0.0), 1.0)
        )
    }

    private struct LabLookDNA {
        let contrast: Float
        let toe: Float
        let shoulder: Float
        let midLift: Float
        let shA: Float
        let shB: Float
        let midA: Float
        let midB: Float
        let hiA: Float
        let hiB: Float
        let chromaScale: Float
        let skinPeachA: Float
        let skinPeachB: Float
        let greenTwist: Float
    }

    private static func labLookDNA(for kind: LabLookKind) -> LabLookDNA? {
        switch kind {
        case .none:
            return nil
        case .pakon:
            return LabLookDNA(
                contrast: 0.11, toe: 0.00, shoulder: 0.12, midLift: 0.010,
                shA: -0.3, shB: 0.2, midA: 0.3, midB: 0.9, hiA: 0.5, hiB: 1.4,
                chromaScale: 0.05, skinPeachA: 0.4, skinPeachB: 0.5, greenTwist: 0.0
            )
        case .frontier:
            return LabLookDNA(
                contrast: 0.24, toe: -0.07, shoulder: 0.10, midLift: -0.015,
                shA: -0.8, shB: -0.9, midA: 0.8, midB: 2.8, hiA: 0.3, hiB: 1.0,
                chromaScale: 0.10, skinPeachA: 0.5, skinPeachB: 0.8, greenTwist: 0.06
            )
        case .noritsu:
            return LabLookDNA(
                contrast: 0.07, toe: 0.06, shoulder: 0.10, midLift: 0.015,
                shA: 0.4, shB: 0.7, midA: 0.9, midB: 1.2, hiA: 0.4, hiB: 0.5,
                chromaScale: 0.03, skinPeachA: 1.3, skinPeachB: 1.1, greenTwist: -0.02
            )
        case .nlp:
            return LabLookDNA(
                contrast: 0.19, toe: -0.05, shoulder: 0.08, midLift: 0.005,
                shA: -0.6, shB: -0.4, midA: 0.5, midB: 1.6, hiA: 0.0, hiB: 0.4,
                chromaScale: 0.07, skinPeachA: 0.4, skinPeachB: 0.6, greenTwist: 0.02
            )
        case .carmencita:
            return LabLookDNA(
                contrast: 0.10, toe: 0.03, shoulder: 0.18, midLift: 0.020,
                shA: 0.5, shB: 1.2, midA: 1.8, midB: 3.2, hiA: 1.2, hiB: 2.4,
                chromaScale: 0.06, skinPeachA: 0.9, skinPeachB: 1.1, greenTwist: 0.01
            )
        case .ecn2Cinema:
            return LabLookDNA(
                contrast: 0.08, toe: 0.07, shoulder: 0.20, midLift: 0.005,
                shA: -2.6, shB: -3.2, midA: 0.2, midB: 0.4, hiA: 1.6, hiB: 2.8,
                chromaScale: -0.05, skinPeachA: 0.6, skinPeachB: 0.7, greenTwist: -0.04
            )
        }
    }

    public static func applyLabLookDNA(_ lab: (Float, Float, Float), kind: LabLookKind) -> (Float, Float, Float) {
        guard let dna = labLookDNA(for: kind) else { return lab }
        let rawL = lab.0 * (65535.0 / 65280.0 * 100.0)
        let rawA = lab.1 * (65535.0 / 256.0) - 128.0
        let rawB = lab.2 * (65535.0 / 256.0) - 128.0
        guard rawL.isFinite && rawA.isFinite && rawB.isFinite else { return lab }

        let t = min(max(rawL * 0.01, 0.0), 1.0)
        let omT = 1.0 - t

        // Strictly monotonic print-paper density curve pinning L=0 -> 0 and L=100 -> 100.
        let sCurve = -dna.contrast * sinf(2.0 * Float.pi * t) / (2.0 * Float.pi)
        let toeCurve = dna.toe * t * omT * omT
        let shoulderCurve = -dna.shoulder * t * t * omT
        let midCurve = dna.midLift * 4.0 * t * omT
        let tOut = min(max(t + sCurve + toeCurve + shoulderCurve + midCurve, 0.0), 1.0)
        let outL = tOut * 100.0

        // Zoned dye-crossover masks that taper cleanly to zero at pure black and paper white.
        let blackSafe = smoothstepRange(0.005, 0.06, t)
        let paperSafe = smoothstepRange(0.995, 0.92, t)
        let shMask = smoothstepRange(0.02, 0.16, t) * smoothstepRange(0.54, 0.18, t)
        let midMask = smoothstepRange(0.08, 0.34, t) * smoothstepRange(0.92, 0.62, t)
        let hiMask = smoothstepRange(0.46, 0.78, t) * smoothstepRange(0.99, 0.88, t)

        let c = hypotf(rawA, rawB)
        let vibWeight = 1.0 / (1.0 + (c / 48.0) * (c / 48.0))
        let chromaEdge = blackSafe * paperSafe
        let scale = 1.0 + dna.chromaScale * vibWeight * (0.35 + 0.65 * midMask) * chromaEdge

        var outA = rawA * scale
        var outB = rawB * scale

        // Subtle dye crossover shifts (preserving pure black and pure paper white).
        outA += (dna.shA * shMask + dna.midA * midMask + dna.hiA * hiMask) * chromaEdge
        outB += (dna.shB * shMask + dna.midB * midMask + dna.hiB * hiMask) * chromaEdge

        // Skin-hue refinement around ~50 degrees (cos 50 = 0.6427876, sin 50 = 0.7660444), Fitzpatrick I–VI.
        if c > 4.0 && rawA > 0.0 && rawB > 0.0 {
            let cosSkin = (rawA * 0.6427876 + rawB * 0.7660444) / c
            let skinW = smoothstepRange(0.84, 0.97, cosSkin)
                * smoothstepRange(15.0, 32.0, rawL)
                * smoothstepRange(95.0, 78.0, rawL)
                * smoothstepRange(4.0, 14.0, c)
                * smoothstepRange(62.0, 38.0, c)
            outA += dna.skinPeachA * skinW
            outB += dna.skinPeachB * skinW
        }

        // Subtle green-yellow print-paper dye twist (e.g., Frontier golden-green foliage).
        if dna.greenTwist != 0.0 && c > 4.0 && rawA < 0.0 && rawB > 0.0 {
            let gFrac = (-rawA / c) * (rawB / c) * 2.0
            let gW = min(max(gFrac, 0.0), 1.0) * midMask * smoothstepRange(4.0, 18.0, c)
            outB += c * dna.greenTwist * gW
            outA -= c * (dna.greenTwist * 0.35) * gW
        }

        let clampedA = min(max(outA, -128.0), 127.0)
        let clampedB = min(max(outB, -128.0), 127.0)
        return (
            min(max(outL / 100.0 * 65280.0 / 65535.0, 0.0), 1.0),
            min(max((clampedA + 128.0) * 256.0 / 65535.0, 0.0), 1.0),
            min(max((clampedB + 128.0) * 256.0 / 65535.0, 0.0), 1.0)
        )
    }

    public static func srgbAdjustTable(folder: URL, saturation: Int32, tone: Tone, n: Int = 33, labLook: LabLookKind = .none) throws -> Table3D {
        guard n >= 2 else {
            throw PakonImageError.message("srgbAdjustTable: grid size must be >= 2, got \(n)")
        }
        let s = min(max(saturation, -5), 5)
        let cacheKey = "srgb_v3|\(folder.standardizedFileURL.path)|\(n)|\(s)|\(tone.rawValue)|\(labLook.rawValue)"
        tableCacheLock.lock()
        if let hit = adjustedTableCache.get(cacheKey) {
            tableCacheLock.unlock()
            return hit
        }
        tableCacheLock.unlock()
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
                        let lab = srgbToLab((x0, x1, x2))
                        var cur = s != 0 ? applyLabColorPunch(lab, saturation: s) : lab
                        if labLook != .none { cur = applyLabLookDNA(cur, kind: labLook) }
                        for l in links { cur = l.apply(cur) }
                        let a = labToSrgb(cur)
                        let b = labToSrgb(lab)
                        let baseIdx = 3 * ((rIdx * n + gIdx) * n + bIdx)
                        buf[baseIdx] = min(max(x0 + (a.0 - b.0), 0), 1)
                        buf[baseIdx + 1] = min(max(x1 + (a.1 - b.1), 0), 1)
                        buf[baseIdx + 2] = min(max(x2 + (a.2 - b.2), 0), 1)
                    }
                }
            }
        }
        let built = Table3D(n: n, data: data)
        tableCacheLock.lock()
        adjustedTableCache.put(cacheKey, built)
        tableCacheLock.unlock()
        return built
    }

    public static func applySrgbTable(_ img: inout ImageU16, table: Table3D, preferGPU: Bool = true) {
        let w = img.cols
        let h = img.rows
        if w == 0 || h == 0 { return }
        if preferGPU, w * h >= 500_000, MetalEngine.shared?.applyTable3DU16(&img, table: table) == true {
            return
        }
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

    private static let tableCacheLock = NSLock()
    private static let adjustedTableCache = LruCache<String, Table3D>(capacity: 24)

    public static func adjustedTable(base: Table3D, inputProfileURL input: URL, saturation: Int32, tone: Tone, labLook: LabLookKind = .none) throws -> Table3D {
        let s = min(max(saturation, -5), 5)
        var steps: [String] = []
        if let tp = tone.profileFilename { steps.append(tp) }
        if s == 0 && steps.isEmpty && labLook == .none { return base }

        let cacheKey = "adj_v4|\(input.standardizedFileURL.path)|\(base.n)|\(s)|\(tone.rawValue)|\(labLook.rawValue)"
        tableCacheLock.lock()
        if let hit = adjustedTableCache.get(cacheKey) {
            tableCacheLock.unlock()
            return hit
        }
        tableCacheLock.unlock()

        let folder = input.deletingLastPathComponent()
        let src = try ICCInput.read(url: input)
        let links = try steps.map { try ICCLink.read(url: folder.appendingPathComponent($0)) }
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
                        let lab = src.toLab((x0, x1, x2))
                        var cur = s != 0 ? applyLabColorPunch(lab, saturation: s) : lab
                        if labLook != .none { cur = applyLabLookDNA(cur, kind: labLook) }
                        for l in links { cur = l.apply(cur) }
                        let linA = labToLinearSrgbUnclamped(cur)
                        let linB = labToLinearSrgbUnclamped(lab)
                        let idx = 3 * ((rIdx * n + gIdx) * n + bIdx)
                        // Apply unclamped linear-space delta before final gamut clamp to avoid zeroing wide-gamut nodes.
                        buf[idx] = linearToSrgb(srgbToLinear(base.data[idx]) + (linA.0 - linB.0))
                        buf[idx + 1] = linearToSrgb(srgbToLinear(base.data[idx + 1]) + (linA.1 - linB.1))
                        buf[idx + 2] = linearToSrgb(srgbToLinear(base.data[idx + 2]) + (linA.2 - linB.2))
                    }
                }
            }
        }
        let built = Table3D(n: n, data: data)
        tableCacheLock.lock()
        adjustedTableCache.put(cacheKey, built)
        tableCacheLock.unlock()
        return built
    }

    public static func unsharp(_ v: inout ImageF32, amount: Float) {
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

    public static func adjust12bit(_ v: inout ImageF32, adj: Adjust) {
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
