import Foundation

public struct ICCLink {
    public let inp: [[Double]]
    public let clut: Table3D
    public let outp: [[Double]]

    public static func iccTagOffset(in data: Data, signature sig: String) -> Int? {
        let sigBytes = Array(sig.utf8)
        guard sigBytes.count == 4, data.count >= 132 else { return nil }
        func be32(_ p: Int) -> Int? {
            guard p >= 0, p + 4 <= data.count else { return nil }
            return Int(UInt32(data[p]) << 24 | UInt32(data[p + 1]) << 16 | UInt32(data[p + 2]) << 8 | UInt32(data[p + 3]))
        }
        guard let count = be32(128) else { return nil }
        for k in 0..<count {
            let t = 132 + 12 * k
            guard t + 12 <= data.count else { break }
            if data[t] == sigBytes[0] && data[t + 1] == sigBytes[1] && data[t + 2] == sigBytes[2] && data[t + 3] == sigBytes[3] {
                return be32(t + 4)
            }
        }
        return nil
    }

    public static func read(url: URL) throws -> ICCLink {
        let d = try Data(contentsOf: url)
        return try parse(d, source: url.path)
    }

    public static func parse(_ d: Data, source: String = "ICC") throws -> ICCLink {
        func be16(_ p: Int) throws -> UInt16 {
            guard p >= 0, p + 2 <= d.count else { throw PakonImageError.message("\(source): truncated") }
            return (UInt16(d[p]) << 8) | UInt16(d[p + 1])
        }
        guard let off = iccTagOffset(in: d, signature: "A2B0"),
              off + 52 <= d.count,
              Array(d[off..<(off + 4)]) == Array("mft2".utf8) else {
            throw PakonImageError.message("\(source): no lut16 A2B0 tag")
        }
        let ni = d[off + 8]
        let no = d[off + 9]
        let g = Int(d[off + 10])
        guard ni == 3, no == 3 else {
            throw PakonImageError.message("\(source): expected a 3-in, 3-out link")
        }
        let nin = Int(try be16(off + 48))
        let nout = Int(try be16(off + 50))
        var p = off + 52

        func readCurves(_ n: Int) throws -> [[Double]] {
            var out = [[Double]](repeating: [], count: 3)
            for c in 0..<3 {
                out[c].reserveCapacity(n)
                for _ in 0..<n {
                    out[c].append(Double(try be16(p)) / 65535.0)
                    p += 2
                }
            }
            return out
        }

        let inp = try readCurves(nin)
        var grid = [Float]()
        grid.reserveCapacity(g * g * g * 3)
        for _ in 0..<(g * g * g * 3) {
            grid.append(Float(Double(try be16(p)) / 65535.0))
            p += 2
        }
        let outp = try readCurves(nout)
        return ICCLink(inp: inp, clut: Table3D(n: g, data: grid), outp: outp)
    }

    @inline(__always)
    private static func interp(_ x: Double, _ fp: [Double]) -> Double {
        let n = fp.count
        @inline(__always) func xp(_ i: Int) -> Double {
            i == n - 1 ? 1.0 : Double(i) * (1.0 / Double(n - 1))
        }
        if x.isNaN { return x }
        if x < 0.0 { return fp[0] }
        if x > 1.0 { return fp[n - 1] }
        var lo = 0
        var hi = n - 1
        if x >= xp(n - 1) {
            lo = n - 1
        } else {
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if xp(mid) <= x { lo = mid } else { hi = mid }
            }
        }
        let j = lo
        if j == n - 1 || xp(j) == x { return fp[j] }
        let slope = (fp[j + 1] - fp[j]) / (xp(j + 1) - xp(j))
        let r = slope * (x - xp(j)) + fp[j]
        if r.isNaN {
            let r2 = slope * (x - xp(j + 1)) + fp[j + 1]
            if r2.isNaN && fp[j] == fp[j + 1] { return fp[j] }
            return r2
        }
        return r
    }

    @inline(__always)
    public func apply(_ x: (Float, Float, Float)) -> (Float, Float, Float) {
        let i0 = Float(Self.interp(Double(x.0), inp[0]))
        let i1 = Float(Self.interp(Double(x.1), inp[1]))
        let i2 = Float(Self.interp(Double(x.2), inp[2]))
        let m = clut.lookup(i0, i1, i2)
        return (
            Float(Self.interp(Double(m.0), outp[0])),
            Float(Self.interp(Double(m.1), outp[1])),
            Float(Self.interp(Double(m.2), outp[2]))
        )
    }
}

public enum ICCInput {
    case link(ICCLink)
    case matrixTrc(gamma: [Double], m: [[Double]])

    public static func read(url: URL) throws -> ICCInput {
        let d = try Data(contentsOf: url)
        if let link = try? ICCLink.parse(d, source: url.path) {
            return .link(link)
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
        return .matrixTrc(gamma: gamma, m: m)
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

    public static func labToSrgb(_ v: (Float, Float, Float)) -> (Float, Float, Float) {
        let l = v.0 * 65535.0 / 65280.0 * 100.0
        let a = v.1 * 65535.0 / 256.0 - 128.0
        let b = v.2 * 65535.0 / 256.0 - 128.0
        let fy = (l + 16.0) / 116.0
        let fx = fy + a / 500.0
        let fz = fy - b / 200.0
        let k = Float(3.0 * pow(6.0 / 29.0, 2.0))
        let thresh = Float(6.0 / 29.0)
        let off = Float(4.0 / 29.0)
        @inline(__always) func f(_ t: Float) -> Float {
            t > thresh ? pow(t, 3.0) : k * (t - off)
        }
        let x = 0.9642 * f(fx)
        let y = f(fy)
        let z = 0.8249 * f(fz)
        let gamma = Float(1.0 / 2.4)
        @inline(__always) func enc(_ row: Int) -> Float {
            let lin = min(max(d50MF[row][0] * x + d50MF[row][1] * y + d50MF[row][2] * z, 0.0), 1.0)
            return lin <= 0.0031308 ? 12.92 * lin : 1.055 * pow(lin, gamma) - 0.055
        }
        return (enc(0), enc(1), enc(2))
    }

    public static func srgbToLab(_ x: (Float, Float, Float)) -> (Float, Float, Float) {
        let M = d50M
        let det = M[0][0] * (M[1][1] * M[2][2] - M[1][2] * M[2][1])
            - M[0][1] * (M[1][0] * M[2][2] - M[1][2] * M[2][0])
            + M[0][2] * (M[1][0] * M[2][1] - M[1][1] * M[2][0])
        func inv(_ r: Int, _ c: Int) -> Double {
            let (r1, r2) = ((r + 1) % 3, (r + 2) % 3)
            let (c1, c2) = ((c + 1) % 3, (c + 2) % 3)
            return (M[c1][r1] * M[c2][r2] - M[c1][r2] * M[c2][r1]) / det
        }
        @inline(__always) func dec(_ s: Float) -> Double {
            let v = Double(min(max(s, 0.0), 1.0))
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let l0 = dec(x.0), l1 = dec(x.1), l2 = dec(x.2)
        let xyz = (
            inv(0, 0) * l0 + inv(0, 1) * l1 + inv(0, 2) * l2,
            inv(1, 0) * l0 + inv(1, 1) * l1 + inv(1, 2) * l2,
            inv(2, 0) * l0 + inv(2, 1) * l1 + inv(2, 2) * l2
        )
        return xyzToMft2Lab(xyz)
    }

    public static func xyzToMft2Lab(_ xyz: (Double, Double, Double)) -> (Float, Float, Float) {
        let thresh = pow(6.0 / 29.0, 3.0)
        let denom = 3.0 * pow(6.0 / 29.0, 2.0)
        @inline(__always) func f(_ t: Double) -> Double {
            t > thresh ? cbrt(t) : t / denom + 4.0 / 29.0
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

    public static func saturationProfile(_ saturation: Int32) -> String? {
        guard saturation != 0 else { return nil }
        let dir = saturation > 0 ? "plus" : "minus"
        return String(format: "sat%@%02d.pf", dir, 3 * abs(saturation))
    }

    public static func srgbAdjustTable(folder: URL, saturation: Int32, tone: Tone, n: Int = 33) throws -> Table3D {
        var steps: [String] = []
        if let sp = saturationProfile(saturation) { steps.append(sp) }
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
                        var cur = lab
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
        return Table3D(n: n, data: data)
    }

    public static func applySrgbTable(_ img: inout ImageU16, table: Table3D) {
        let w = img.cols
        let h = img.rows
        img.data.withUnsafeMutableBufferPointer { buf in
            parallelRows(h) { y in
                let off = y * w * 3
                for x in 0..<w {
                    let p = off + 3 * x
                    let o = table.lookupTetra(Float(buf[p]) / 65535.0, Float(buf[p + 1]) / 65535.0, Float(buf[p + 2]) / 65535.0)
                    buf[p] = Colour.toU16(o.0)
                    buf[p + 1] = Colour.toU16(o.1)
                    buf[p + 2] = Colour.toU16(o.2)
                }
            }
        }
    }

    public static func adjustedTable(base: Table3D, inputProfileURL input: URL, saturation: Int32, tone: Tone) throws -> Table3D {
        var steps: [String] = []
        if let sp = saturationProfile(saturation) { steps.append(sp) }
        if let tp = tone.profileFilename { steps.append(tp) }
        if steps.isEmpty { return base }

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
                        var cur = lab
                        for l in links { cur = l.apply(cur) }
                        let a = labToSrgb(cur)
                        let b = labToSrgb(lab)
                        let idx = 3 * ((rIdx * n + gIdx) * n + bIdx)
                        buf[idx] = min(max(base.data[idx] + (a.0 - b.0), 0), 1)
                        buf[idx + 1] = min(max(base.data[idx + 1] + (a.1 - b.1), 0), 1)
                        buf[idx + 2] = min(max(base.data[idx + 2] + (a.2 - b.2), 0), 1)
                    }
                }
            }
        }
        return Table3D(n: n, data: data)
    }

    public static func unsharp(_ v: inout ImageF32, amount: Float) {
        let h = v.rows
        let w = v.cols
        if h == 0 || w == 0 { return }
        let src = v.data
        v.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let yUp = max(0, y - 1)
                let yDn = min(h - 1, y + 1)
                let stride = 3 * w
                var blurredRow = [Float](repeating: 0, count: stride)
                for x in 0..<w {
                    for c in 0..<3 {
                        let u = src[(yUp * w + x) * 3 + c]
                        let m = src[(y * w + x) * 3 + c]
                        let d = src[(yDn * w + x) * 3 + c]
                        blurredRow[3 * x + c] = 0.25 * u + 0.5 * m + 0.25 * d
                    }
                }
                for x in 0..<w {
                    let xl = max(0, x - 1)
                    let xr = min(w - 1, x + 1)
                    for c in 0..<3 {
                        let blur = 0.25 * blurredRow[3 * xl + c] + 0.5 * blurredRow[3 * x + c] + 0.25 * blurredRow[3 * xr + c]
                        let s = src[(y * w + x) * 3 + c]
                        dst[(y * w + x) * 3 + c] = min(max(s + amount * (s - blur), 0), 4095)
                    }
                }
            }
        }
    }

    public static func adjust12bit(_ v: inout ImageF32, adj: Adjust) {
        let count = v.rows * v.cols
        if adj.contrast != 0 {
            let k = Float(1000.0 + Double(adj.contrast) / 2.0)
            let p = Colour.contrastPivot
            v.data.withUnsafeMutableBufferPointer { buf in
                parallelRows(v.rows) { y in
                    let off = y * v.cols * 3
                    for i in 0..<(v.cols * 3) {
                        buf[off + i] = min(max((buf[off + i] - p) * k / 1000.0 + p, 0), 4095)
                    }
                }
            }
        }
        let off = adj.offsets
        for i in 0..<count {
            let p = 3 * i
            v.data[p] = min(max(v.data[p] + off.0, 0), 4095)
            v.data[p + 1] = min(max(v.data[p + 1] + off.1, 0), 4095)
            v.data[p + 2] = min(max(v.data[p + 2] + off.2, 0), 4095)
        }
        if adj.sharpness != 0 {
            unsharp(&v, amount: adj.sharpAmount)
        }
    }
}
