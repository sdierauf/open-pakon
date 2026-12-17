import Foundation

public typealias Matrix3x10 = [[Float]]

public enum Tone: String, Codable, Hashable, Sendable, CaseIterable {
    case none
    case warm
    case cold
    case sepia

    public var profileFilename: String? {
        switch self {
        case .none: return nil
        case .warm: return "warm_bw_ld0_1_4-5.pf"
        case .cold: return "cold_bw.pf"
        case .sepia: return "sepia_ld0_9_22.pf"
        }
    }
}

public struct Adjust: Codable, Hashable, Sendable {
    public var red: Int32
    public var green: Int32
    public var blue: Int32
    public var brightness: Int32
    public var contrast: Int32
    public var sharpness: Int32
    public var saturation: Int32
    public var tone: Tone

    public init(
        red: Int32 = 0,
        green: Int32 = 0,
        blue: Int32 = 0,
        brightness: Int32 = 0,
        contrast: Int32 = 0,
        sharpness: Int32 = 0,
        saturation: Int32 = 0,
        tone: Tone = .none
    ) {
        self.red = red
        self.green = green
        self.blue = blue
        self.brightness = brightness
        self.contrast = contrast
        self.sharpness = sharpness
        self.saturation = saturation
        self.tone = tone
    }

    public var cleaned: Adjust? {
        func c(_ v: Int32) -> Int32 { min(max(v, -1000), 1000) }
        let a = Adjust(
            red: c(red),
            green: c(green),
            blue: c(blue),
            brightness: c(brightness),
            contrast: c(contrast),
            sharpness: c(sharpness),
            saturation: min(max(saturation, -5), 5),
            tone: tone
        )
        return a == Adjust() ? nil : a
    }

    public var contrastSlope: Float {
        contrast != 0 ? Float(1000.0 + Double(contrast) / 2.0) : 0.0
    }

    public var offsets: (Float, Float, Float) {
        let k: Float = 4096.0 / 4000.0
        return (
            Float(red + brightness) * k,
            Float(green + brightness) * k,
            Float(blue + brightness) * k
        )
    }

    public var sharpAmount: Float {
        sharpness != 0 ? Float(Double(sharpness) * 0.01) : 0.0
    }
}

public struct Balance: Equatable, Sendable {
    public var gain: [Float]
    public var offset: [Float]

    public init(gain: [Float] = [1, 1, 1], offset: [Float] = [0, 0, 0]) {
        self.gain = gain
        self.offset = offset
    }
}

public struct Table3D: Equatable {
    public let n: Int
    public let data: [Float]

    public init(n: Int, data: [Float]) {
        self.n = n
        self.data = data
    }

    public static func fromU8(n: Int, bytes: Data) throws -> Table3D {
        let want = n * n * n * 3
        guard bytes.count == want else {
            throw PakonImageError.message("table: \(bytes.count) bytes, want \(want)")
        }
        var data = [Float](repeating: 0, count: want)
        bytes.withUnsafeBytes { raw in
            for i in 0..<want {
                data[i] = Float(raw[i]) / 255.0
            }
        }
        return Table3D(n: n, data: data)
    }

    public static func fromU16LE(n: Int, bytes: Data) throws -> Table3D {
        let want = n * n * n * 6
        guard bytes.count == want else {
            throw PakonImageError.message("table: \(bytes.count) bytes, want \(want)")
        }
        let samples = n * n * n * 3
        var data = [Float](repeating: 0, count: samples)
        bytes.withUnsafeBytes { raw in
            for i in 0..<samples {
                let v = UInt16(raw[2 * i]) | (UInt16(raw[2 * i + 1]) << 8)
                data[i] = Float(v) / 65535.0
            }
        }
        return Table3D(n: n, data: data)
    }

    @inline(__always)
    public func lookup(_ r01: Float, _ g01: Float, _ b01: Float) -> (Float, Float, Float) {
        let nf = Float(n - 1)
        let n2 = n * n

        let fr = min(max(r01, 0), 1) * nf
        let fg = min(max(g01, 0), 1) * nf
        let fb = min(max(b01, 0), 1) * nf

        let ir = min(Int(fr), n - 2)
        let ig = min(Int(fg), n - 2)
        let ib = min(Int(fb), n - 2)

        let wr1 = Double(fr) - Double(ir), wr0 = 1.0 - wr1
        let wg1 = Double(fg) - Double(ig), wg0 = 1.0 - wg1
        let wb1 = Double(fb) - Double(ib), wb0 = 1.0 - wb1

        let base = 3 * ((ir * n + ig) * n + ib)
        let sn = 3 * n
        let sn2 = 3 * n2

        var acc0 = 0.0, acc1 = 0.0, acc2 = 0.0
        for dr in 0...1 {
            let wr = dr == 0 ? wr0 : wr1
            let offR = base + (dr == 0 ? 0 : sn2)
            for dg in 0...1 {
                let wrg = wr * (dg == 0 ? wg0 : wg1)
                let offRG = offR + (dg == 0 ? 0 : sn)
                for db in 0...1 {
                    let ww = wrg * (db == 0 ? wb0 : wb1)
                    let e = offRG + db * 3
                    acc0 += ww * Double(data[e])
                    acc1 += ww * Double(data[e + 1])
                    acc2 += ww * Double(data[e + 2])
                }
            }
        }
        return (Float(acc0), Float(acc1), Float(acc2))
    }

    @inline(__always)
    public func lookupTetra(_ r01: Float, _ g01: Float, _ b01: Float) -> (Float, Float, Float) {
        let nf = Float(n - 1)
        let fr0 = min(max(r01, 0), 1) * nf
        let fg0 = min(max(g01, 0), 1) * nf
        let fb0 = min(max(b01, 0), 1) * nf

        let ir = min(Int(fr0), n - 2)
        let ig = min(Int(fg0), n - 2)
        let ib = min(Int(fb0), n - 2)

        let fr = Double(fr0) - Double(ir)
        let fg = Double(fg0) - Double(ig)
        let fb = Double(fb0) - Double(ib)

        let strides = [n * n, n, 1]
        let f = [fr, fg, fb]
        var ord0 = 0, ord1 = 1, ord2 = 2
        if !(f[ord0] >= f[ord1]) { swap(&ord0, &ord1) }
        if !(f[ord1] >= f[ord2]) { swap(&ord1, &ord2) }
        if !(f[ord0] >= f[ord1]) { swap(&ord0, &ord1) }

        let e0 = ((ir * n + ig) * n + ib)
        let e1 = e0 + strides[ord0]
        let e2 = e1 + strides[ord1]
        let e3 = e2 + strides[ord2]
        let w0 = f[ord0], w1 = f[ord1], w2 = f[ord2]

        @inline(__always) func interpCh(_ c: Int) -> Float {
            let p0 = Double(data[3 * e0 + c])
            let p1 = Double(data[3 * e1 + c])
            let p2 = Double(data[3 * e2 + c])
            let p3 = Double(data[3 * e3 + c])
            let v = p0 + w0 * (p1 - p0) + w1 * (p2 - p1) + w2 * (p3 - p2)
            return Float(v)
        }
        return (interpCh(0), interpCh(1), interpCh(2))
    }
}

public struct Falloff: Equatable, Sendable {
    public let scale: Float
    public let maxVal: Float
    public let stops: Float

    public init(scale: Float, max: Float, stops: Float) {
        self.scale = scale
        self.maxVal = max
        self.stops = stops
    }

    public func field(width: Int, height: Int) -> FalloffField {
        let w = width
        let h = height
        let cx = w / 2
        let cy = h / 2
        let diag = sqrt(Double(w * w + h * h))
        let theta = acos(pow(0.5, Double(stops) * 0.25))
        let f = max(1.0, trunc(diag / (2.0 * tan(theta))))
        let n = Int(sqrt(Double(cx * cx + cy * cy)) + 1.0)
        let byRadius = (0..<n).map { i -> Float in
            let i2 = Double(i * i)
            return Float(trunc(Double(scale) * log10((f * f + i2) / (f * f))))
        }
        return FalloffField(byRadius: byRadius, max: maxVal, cx: cx, cy: cy)
    }
}

public struct FalloffField {
    public let byRadius: [Float]
    public let maxVal: Float
    public let cx: Int
    public let cy: Int

    public init(byRadius: [Float], max: Float, cx: Int, cy: Int) {
        self.byRadius = byRadius
        self.maxVal = max
        self.cx = cx
        self.cy = cy
    }

    @inline(__always)
    public func at(x: Int, y: Int) -> Float {
        let dx = x - cx
        let dy = y - cy
        let r = Int(sqrt(Double(dx * dx + dy * dy)))
        return byRadius[min(r, byRadius.count - 1)]
    }
}

public enum ToneScale {
    case point([Float])
    case citras([Float])
    case ast([Float])
    case pfd([Float])
}

public enum Colour {
    public static let contrastPivot: Float = 1550.0

    public static let cachedC41Lut: [Float] = makeC41Lut()

    public static func makeC41Lut() -> [Float] {
        (0..<16384).map { i in
            if i < 1 { return 16383.0 }
            let v = 3500.0 * log10(16383.0 / max(1.0, Double(i)))
            return Float(min(max(v, 0.0), 16383.0))
        }
    }

    public static func posMatrixDefault() -> Matrix3x10 {
        var m = [[Float]](repeating: [Float](repeating: 0, count: 10), count: 3)
        for c in 0..<3 { m[c][c] = 0.25 }
        return m
    }

    public static func psi24NegMatrixDefault() -> Matrix3x10 {
        [
            [1.11882 / 4.0, -0.10130 / 4.0, -0.01161 / 4.0, 0, 0, 0, 0, 0, 0, 164.0],
            [-0.20096 / 4.0, 1.10082 / 4.0, 0.11698 / 4.0, 0, 0, 0, 0, 0, 0, 435.0],
            [-0.11657 / 4.0, 0.04834 / 4.0, 1.08274 / 4.0, 0, 0, 0, 0, 0, 0, 645.0],
        ]
    }

    @inline(__always)
    public static func poly(_ k: [Float], _ r: Float, _ g: Float, _ b: Float) -> Float {
        k[0] * r + k[1] * g + k[2] * b
            + k[3] * r * r + k[4] * g * g + k[5] * b * b
            + k[6] * r * g + k[7] * b * r + k[8] * g * b
            + k[9]
    }

    @inline(__always)
    public static func densityLut(_ v: Float, _ lut: [Float]) -> Float {
        let x = min(max((v - rawBlack) / 4.0, 1.0), 16383.0)
        return lut[Int(UInt16(x))]
    }

    @inline(__always)
    public static func densityExact(_ v: Float) -> Float {
        let x = min(max((v - rawBlack) / 4.0, 0.25), 16383.0)
        return 3500.0 * log10(16383.0 / x)
    }

    @inline(__always)
    public static func rpd(_ px: (Float, Float, Float), _ m: Matrix3x10, _ lut: [Float], exact: Bool = false) -> (Float, Float, Float) {
        let d0 = exact ? densityExact(px.0) : densityLut(px.0, lut)
        let d1 = exact ? densityExact(px.1) : densityLut(px.1, lut)
        let d2 = exact ? densityExact(px.2) : densityLut(px.2, lut)
        return (
            min(max(poly(m[0], d0, d1, d2), 0), 4095),
            min(max(poly(m[1], d0, d1, d2), 0), 4095),
            min(max(poly(m[2], d0, d1, d2), 0), 4095)
        )
    }

    public static func rpdImage(_ rgb: ImageU16, _ m: Matrix3x10, _ lut: [Float]) -> ImageF32 {
        var out = ImageF32(rows: rgb.rows, cols: rgb.cols, channels: 3)
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(rgb.rows) { y in
                let rowOff = y * rgb.cols * 3
                for x in 0..<rgb.cols {
                    let p = rowOff + x * 3
                    let v = rpd((Float(rgb.data[p]), Float(rgb.data[p + 1]), Float(rgb.data[p + 2])), m, lut)
                    dst[p] = v.0
                    dst[p + 1] = v.1
                    dst[p + 2] = v.2
                }
            }
        }
        return out
    }

    public static func smoothScp(_ luts: [[UInt16]], width: Int) -> [[Float]] {
        let r = width / 2
        var out = [[Float]](repeating: [Float](repeating: 0, count: 4096), count: 3)
        for c in 0..<3 {
            for i in 0..<4096 {
                let lo = max(0, i - r)
                let hi = min(4095, i + r)
                var sum = 0.0
                for j in lo...hi { sum += Double(luts[c][j]) }
                let avg = sum / Double(hi - lo + 1)
                let v = Double(luts[c][i])
                out[c][i] = Float(min(max(avg, v - 0.5), v + 0.5))
            }
        }
        return out
    }

    @inline(__always)
    public static func rpdBase(_ r: UInt16, _ g: UInt16, _ b: UInt16, _ m: Matrix3x10, _ lut: [Float]) -> (Float, Float, Float) {
        let d0 = densityLut(Float(r), lut)
        let d1 = densityLut(Float(g), lut)
        let d2 = densityLut(Float(b), lut)
        return (
            min(max(poly(m[0], d0, d1, d2), 0), 4095),
            min(max(poly(m[1], d0, d1, d2), 0), 4095),
            min(max(poly(m[2], d0, d1, d2), 0), 4095)
        )
    }

    @inline(__always)
    public static func rpdAfter(
        _ base: (Float, Float, Float),
        contrast: Float,
        scpF: [[Float]]? = nil,
        scpU: [[UInt16]]? = nil,
        bal: Balance?,
        fall: (Float, Float),
        tone: [Float]?,
        off: (Float, Float, Float)?
    ) -> (Float, Float, Float) {
        @inline(__always)
        func step(_ v: Float, _ c: Int) -> Float {
            var o = v
            if let scp = scpF {
                let i0 = min(max(Int(o), 0), 4094)
                let frac = o - Float(i0)
                o = min(max(scp[c][i0] + frac * (scp[c][i0 + 1] - scp[c][i0]), 0), 4095)
            } else if let scp = scpU {
                let i0 = min(max(Int(o), 0), 4094)
                let frac = o - Float(i0)
                let a = Float(scp[c][i0])
                let b = Float(scp[c][i0 + 1])
                o = min(max(a + frac * (b - a), 0), 4095)
            }
            if let b = bal {
                o = min(max(o * b.gain[c] + b.offset[c], 0), 4095)
            }
            return min(o + fall.0, fall.1)
        }

        var o0 = step(base.0, 0)
        var o1 = step(base.1, 1)
        var o2 = step(base.2, 2)

        if let t = tone {
            let n = (o0 + o1 + o2) / 3.0
            let i0 = min(max(Int(n), 0), 4094)
            let frac = n - Float(i0)
            let dn = t[i0] + frac * (t[i0 + 1] - t[i0]) - n
            o0 = min(max(o0 + dn, 0), 4095)
            o1 = min(max(o1 + dn, 0), 4095)
            o2 = min(max(o2 + dn, 0), 4095)
        }
        return rpdUser((o0, o1, o2), contrast: contrast, off: off)
    }

    @inline(__always)
    public static func rpdUser(_ o: (Float, Float, Float), contrast: Float, off: (Float, Float, Float)?) -> (Float, Float, Float) {
        @inline(__always) func adj(_ v: Float, _ ov: Float) -> Float {
            var x = v
            if contrast != 0 {
                x = min(max((x - contrastPivot) * contrast / 1000.0 + contrastPivot, 0), 4095)
            }
            return min(max(x + ov, 0), 4095)
        }
        if let off = off {
            return (adj(o.0, off.0), adj(o.1, off.1), adj(o.2, off.2))
        } else if contrast != 0 {
            return (
                min(max((o.0 - contrastPivot) * contrast / 1000.0 + contrastPivot, 0), 4095),
                min(max((o.1 - contrastPivot) * contrast / 1000.0 + contrastPivot, 0), 4095),
                min(max((o.2 - contrastPivot) * contrast / 1000.0 + contrastPivot, 0), 4095)
            )
        }
        return o
    }

    @inline(__always)
    public static func toU16(_ v: Float) -> UInt16 {
        let x = v * 65535.0 + 0.5
        if x <= 0 { return 0 }
        if x >= 65535 { return 65535 }
        return UInt16(x)
    }

    public static func unsharpRow(rpd: [Float], w: Int, h: Int, y: Int, sharp: Float) -> [Float] {
        let yUp = max(0, y - 1)
        let yDn = min(h - 1, y + 1)
        let stride = 3 * w
        let vOff = y * stride
        let uOff = yUp * stride
        let dOff = yDn * stride
        var rows = [Float](repeating: 0, count: stride)
        for k in 0..<stride {
            rows[k] = 0.25 * rpd[uOff + k] + 0.5 * rpd[vOff + k] + 0.25 * rpd[dOff + k]
        }
        var out = [Float](repeating: 0, count: stride)
        for x in 0..<w {
            let xl = max(0, x - 1)
            let xr = min(w - 1, x + 1)
            for c in 0..<3 {
                let blur = 0.25 * rows[3 * xl + c] + 0.5 * rows[3 * x + c] + 0.25 * rows[3 * xr + c]
                let s = rpd[vOff + 3 * x + c]
                out[3 * x + c] = min(max(s + sharp * (s - blur), 0), 4095)
            }
        }
        return out
    }

    public static func renderOem(
        rgb: ImageU16,
        matrix: Matrix3x10,
        lut: [Float],
        table: Table3D,
        bal: Balance? = nil,
        adj: Adjust? = nil,
        grey: Bool = false
    ) -> ImageU16 {
        renderOemScp(rgb: rgb, matrix: matrix, lut: lut, table: table, bal: bal, adj: adj, grey: grey)
    }

    public static func renderOemScp(
        rgb: ImageU16,
        matrix: Matrix3x10,
        lut: [Float],
        table: Table3D,
        scpF: [[Float]]? = nil,
        scpU: [[UInt16]]? = nil,
        bal: Balance? = nil,
        falloff: Falloff? = nil,
        tone: ToneScale? = nil,
        nra: Nra? = nil,
        adj: Adjust? = nil,
        grey: Bool = false
    ) -> ImageU16 {
        let h = rgb.rows
        let w = rgb.cols
        if h == 0 || w == 0 { return ImageU16(rows: h, cols: w, channels: 3) }

        let fallField = falloff?.field(width: w, height: h)
        let contrast = adj?.contrastSlope ?? 0
        let off = adj?.offsets
        let sharp = adj?.sharpAmount ?? 0

        var filtered: [UInt16]?
        if let nra = nra {
            var base = [UInt16](repeating: 0, count: h * w * 3)
            base.withUnsafeMutableBufferPointer { dst in
                parallelRows(h) { y in
                    let rOff = y * w * 3
                    for x in 0..<w {
                        let p = rOff + x * 3
                        let o = rpdBase(rgb.data[p], rgb.data[p + 1], rgb.data[p + 2], matrix, lut)
                        dst[p] = UInt16(o.0 + 0.5)
                        dst[p + 1] = UInt16(o.1 + 0.5)
                        dst[p + 2] = UInt16(o.2 + 0.5)
                    }
                }
            }
            nra.apply(&base, width: w, height: h)
            filtered = base
        }

        let pointTone: [Float]? = if case .point(let t) = tone { t } else { nil }
        let deferTone: Bool
        switch tone {
        case .citras, .ast, .pfd: deferTone = true
        default: deferTone = false
        }

        var rpdBuf = [Float](repeating: 0, count: h * w * 3)
        rpdBuf.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let rOff = y * w * 3
                for x in 0..<w {
                    let p = rOff + x * 3
                    let base: (Float, Float, Float)
                    if let f = filtered {
                        base = (Float(f[p]), Float(f[p + 1]), Float(f[p + 2]))
                    } else {
                        base = rpdBase(rgb.data[p], rgb.data[p + 1], rgb.data[p + 2], matrix, lut)
                    }
                    let fv: (Float, Float) = fallField.map { ($0.at(x: x, y: y), $0.maxVal) } ?? (0, 4095)
                    let v = deferTone
                        ? rpdAfter(base, contrast: 0, scpF: scpF, scpU: scpU, bal: bal, fall: fv, tone: nil, off: nil)
                        : rpdAfter(base, contrast: contrast, scpF: scpF, scpU: scpU, bal: bal, fall: fv, tone: pointTone, off: off)
                    dst[p] = v.0
                    dst[p + 1] = v.1
                    dst[p + 2] = v.2
                }
            }
        }

        if deferTone {
            switch tone {
            case .citras(let t): citrasTone(&rpdBuf, width: w, height: h, tone: t)
            case .ast(let t): astTone(&rpdBuf, width: w, height: h, tone: t)
            case .pfd(let t): pfdTone(&rpdBuf, width: w, height: h, tone: t)
            default: break
            }
            if contrast != 0 || off != nil {
                rpdBuf.withUnsafeMutableBufferPointer { buf in
                    parallelRows(h) { y in
                        let rOff = y * w * 3
                        for x in 0..<w {
                            let p = rOff + x * 3
                            let v = rpdUser((buf[p], buf[p + 1], buf[p + 2]), contrast: contrast, off: off)
                            buf[p] = v.0
                            buf[p + 1] = v.1
                            buf[p + 2] = v.2
                        }
                    }
                }
            }
        }

        var out = ImageU16(rows: h, cols: w, channels: 3)
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let rowSlice: [Float]
                let useRow: Bool
                if sharp != 0 {
                    rowSlice = unsharpRow(rpd: rpdBuf, w: w, h: h, y: y, sharp: sharp)
                    useRow = true
                } else {
                    rowSlice = []
                    useRow = false
                }
                let rOff = y * w * 3
                for x in 0..<w {
                    let baseIdx = useRow ? 3 * x : rOff + 3 * x
                    var p0 = useRow ? rowSlice[baseIdx] : rpdBuf[baseIdx]
                    var p1 = useRow ? rowSlice[baseIdx + 1] : rpdBuf[baseIdx + 1]
                    var p2 = useRow ? rowSlice[baseIdx + 2] : rpdBuf[baseIdx + 2]
                    if grey {
                        let mean = (p0 + p1 + p2) / 3.0
                        p0 = mean; p1 = mean; p2 = mean
                    }
                    let s = table.lookup(p0 / 4095.0, p1 / 4095.0, p2 / 4095.0)
                    let outIdx = rOff + 3 * x
                    dst[outIdx] = toU16(s.0)
                    dst[outIdx + 1] = toU16(s.1)
                    dst[outIdx + 2] = toU16(s.2)
                }
            }
        }
        return out
    }

    public static func rpdField(
        rgb: ImageU16,
        matrix: Matrix3x10,
        lut: [Float],
        scpF: [[Float]]? = nil,
        scpU: [[UInt16]]? = nil,
        bal: Balance? = nil,
        adj: Adjust? = nil
    ) -> [Float] {
        let h = rgb.rows
        let w = rgb.cols
        if h == 0 || w == 0 { return [] }
        let contrast = adj?.contrastSlope ?? 0
        let off = adj?.offsets
        let sharp = adj?.sharpAmount ?? 0

        var rpd = [Float](repeating: 0, count: h * w * 3)
        rpd.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let rOff = y * w * 3
                for x in 0..<w {
                    let p = rOff + 3 * x
                    let b = rpdBase(rgb.data[p], rgb.data[p + 1], rgb.data[p + 2], matrix, lut)
                    let v = rpdAfter(b, contrast: contrast, scpF: scpF, scpU: scpU, bal: bal, fall: (0, 4095), tone: nil, off: off)
                    dst[p] = v.0
                    dst[p + 1] = v.1
                    dst[p + 2] = v.2
                }
            }
        }
        if sharp == 0 { return rpd }

        var sharpOut = [Float](repeating: 0, count: h * w * 3)
        sharpOut.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let row = unsharpRow(rpd: rpd, w: w, h: h, y: y, sharp: sharp)
                let rOff = y * w * 3
                for k in 0..<(3 * w) {
                    dst[rOff + k] = row[k]
                }
            }
        }
        return sharpOut
    }

    public static func toGrey(_ rgb: ImageU16) -> PlaneU16 {
        var out = PlaneU16(rows: rgb.rows, cols: rgb.cols)
        let n = rgb.rows * rgb.cols
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(rgb.rows) { y in
                let pOff = y * rgb.cols
                for x in 0..<rgb.cols {
                    let i = pOff + x
                    let s = i * 3
                    let luma = Float(rgb.data[s]) * 0.2126 + Float(rgb.data[s + 1]) * 0.7152 + Float(rgb.data[s + 2]) * 0.0722
                    dst[i] = UInt16(min(max(luma + 0.5, 0), 65535))
                }
            }
        }
        _ = n
        return out
    }

    private static func pfdTone(_ rpd: inout [Float], width w: Int, height h: Int, tone t: [Float]) {
        guard w > 0, h > 0 else { return }
        let lut = t.prefix(4096).map { Int16(min(max(floor($0 + 0.5), 0), 4095)) }
        var px = rpd.map { Int32(min(max($0 + 0.5, 0), 4095)) }
        Pfd.defaultConfig.apply(&px, width: w, height: h, lut: lut)
        for i in 0..<rpd.count { rpd[i] = Float(px[i]) }
    }

    private static func astTone(_ rpd: inout [Float], width w: Int, height h: Int, tone t: [Float]) {
        guard w > 0, h > 0 else { return }
        let lut = t.prefix(4096).map { Int16(min(max(floor($0 + 0.5), 0), 4095)) }
        let gains = Ast.defaultConfig.gains(lut: lut)
        rpd.withUnsafeMutableBufferPointer { buf in
            parallelRows(h) { y in
                let off = y * w * 3
                for x in 0..<w {
                    let p = off + 3 * x
                    let o = Ast.apply(
                        (Int32(buf[p] + 0.5), Int32(buf[p + 1] + 0.5), Int32(buf[p + 2] + 0.5)),
                        lut: lut,
                        gains: gains
                    )
                    buf[p] = min(max(Float(o.0), 0), 4095)
                    buf[p + 1] = min(max(Float(o.1), 0), 4095)
                    buf[p + 2] = min(max(Float(o.2), 0), 4095)
                }
            }
        }
    }

    private static func citrasTone(_ rpd: inout [Float], width w: Int, height h: Int, tone t: [Float]) {
        guard w > 0, h > 0 else { return }
        let pxCount = w * h
        var n = [Int16](repeating: 0, count: pxCount)
        for i in 0..<pxCount {
            let p = i * 3
            let s = Int32(rpd[p] + 0.5) + Int32(rpd[p + 1] + 0.5) + Int32(rpd[p + 2] + 0.5)
            n[i] = Int16((s + 1) / 3)
        }
        let lut = t.prefix(4096).map { Int16(min(max(floor($0 + 0.5), 0), 4095)) }
        let delta = Citras.defaultConfig.delta(neutral: n, width: w, height: h, lut: lut)
        rpd.withUnsafeMutableBufferPointer { buf in
            parallelRows(h) { y in
                for x in 0..<w {
                    let idx = y * w + x
                    let dv = Float(delta[idx])
                    let p = idx * 3
                    buf[p] = min(max(buf[p] + dv, 0), 4095)
                    buf[p + 1] = min(max(buf[p + 1] + dv, 0), 4095)
                    buf[p + 2] = min(max(buf[p + 2] + dv, 0), 4095)
                }
            }
        }
    }
}
