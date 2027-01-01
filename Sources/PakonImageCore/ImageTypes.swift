import Foundation
import Accelerate
import Synchronization
import PakonFoundation
import PakonProto
@_exported import PakonImageContracts

public struct RowLayout: Equatable, Hashable, Sendable {
    public let rowSamples: Int
    public let irLane: Bool

    public init(rowSamples: Int, irLane: Bool) {
        self.rowSamples = rowSamples
        self.irLane = irLane
    }

    public var width: Int {
        irLane ? rowSamples / 4 : rowSamples / 3
    }
}

public enum FrameFormat: String, Codable, CaseIterable, Sendable, Hashable {
    case full
    case half
    case pano

    public var fractions: (Double, Double) {
        switch self {
        case .full: return (1.0, 1.0)
        case .half: return (0.5, 0.5)
        case .pano: return (5530.0 / 3000.0, 5736.0 / 3206.0)
        }
    }

    public var name: String { rawValue }
}

public enum ExportFormat: String, Codable, CaseIterable, Sendable, Hashable {
    case jpeg
    case tiff
    case raw
    case nlp
    case rawTiff = "raw_tiff"
    case planar
    case contact
}


public struct RollEnv: Sendable {
    public var repoRoot: URL
    public var tempDir: URL
    public var eepromDir: URL?
    public var rowLayout: RowLayout?
    public var noFlat: Bool
    public var useSba: Bool
    public var useFalloff: Bool
    public var useNra: Bool
    public var useCitras: Bool
    public var usePfd: Bool
    public var psi3Ebp: Bool
    public var ebpNoise: Bool
    public var preferGPU: Bool

    public init(
        repoRoot: URL,
        tempDir: URL,
        eepromDir: URL? = nil,
        rowLayout: RowLayout? = nil,
        noFlat: Bool = false,
        useSba: Bool = true,
        useFalloff: Bool = false,
        useNra: Bool = false,
        useCitras: Bool = true,
        usePfd: Bool = true,
        psi3Ebp: Bool = false,
        ebpNoise: Bool = true,
        preferGPU: Bool = true
    ) {
        self.repoRoot = repoRoot
        self.tempDir = tempDir
        self.eepromDir = eepromDir
        self.rowLayout = rowLayout
        self.noFlat = noFlat
        self.useSba = useSba
        self.useFalloff = useFalloff
        self.useNra = useNra
        self.useCitras = useCitras
        self.usePfd = usePfd
        self.psi3Ebp = psi3Ebp
        self.ebpNoise = ebpNoise
        self.preferGPU = preferGPU
    }

    public var profilesDir: URL { repoRoot.appendingPathComponent("profiles") }
    public var anselDir: URL { repoRoot.appendingPathComponent("oem/ansel") }
    public var resourcesDir: URL { repoRoot.appendingPathComponent("resources") }

    public static func archives(in root: URL) -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }
        return entries.filter { u in
            guard !u.lastPathComponent.hasPrefix(".") else { return false }
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { return false }
            return EepromLayout.decode(EepromLayout.loadDir(u)).decodable
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    public static func archiveSerial(of dir: URL) -> UInt64? {
        let data = EepromLayout.loadDir(dir)
        let decoded = EepromLayout.decode(data)
        guard decoded.decodable else { return nil }
        return UInt64(decoded.serial)
    }

    public static func findEepromDir(eepromRoot: URL, connectedSerial: UInt64? = nil) -> URL? {
        let dirs = archives(in: eepromRoot)
        guard !dirs.isEmpty else { return nil }
        if let serial = connectedSerial {
            return dirs.first(where: { archiveSerial(of: $0) == serial })
        }
        return dirs.first
    }
}


package typealias LruCache<Key: Hashable, Value> = PakonFoundation.LruCache<Key, Value>


package enum ImageTransform {
    @inline(__always)
    private static func transformD4Buffer<T>(
        _ src: [T],
        rows h: Int,
        cols w: Int,
        channels c: Int,
        code: Int
    ) -> (rows: Int, cols: Int, data: [T]) {
        let swapDims = (code & 1) != 0
        let outH = swapDims ? w : h
        let outW = swapDims ? h : w
        if code == 0 {
            return (h, w, src)
        }
        let total = outH * outW * c
        guard total > 0 else {
            return (outH, outW, [])
        }

        let out = [T](unsafeUninitializedCapacity: total) { dstBuf, initializedCount in
            src.withUnsafeBufferPointer { srcBuf in
                guard let sp = srcBuf.baseAddress, let dp = dstBuf.baseAddress else { return }
                switch code {
                case 6: // flipVertical: (y, x) -> (h - 1 - y, x)
                    let rowElems = w * c
                    let rowBytes = rowElems * MemoryLayout<T>.stride
                    parallelRowRanges(h) { yRange in
                        for y in yRange {
                            memcpy(
                                dp.advanced(by: (h - 1 - y) * rowElems),
                                sp.advanced(by: y * rowElems),
                                rowBytes
                            )
                        }
                    }

                case 4: // flipHorizontal: (y, x) -> (y, w - 1 - x)
                    let rowElems = w * c
                    if c == 3 {
                        parallelRowRanges(h) { yRange in
                            for y in yRange {
                                let rowOff = y * rowElems
                                let sRow = sp.advanced(by: rowOff)
                                let dRow = dp.advanced(by: rowOff)
                                var dx = (w - 1) * 3
                                var sx = 0
                                while sx < rowElems {
                                    dRow[dx]     = sRow[sx]
                                    dRow[dx + 1] = sRow[sx + 1]
                                    dRow[dx + 2] = sRow[sx + 2]
                                    sx += 3
                                    dx -= 3
                                }
                            }
                        }
                    } else if c == 1 {
                        parallelRowRanges(h) { yRange in
                            for y in yRange {
                                let rowOff = y * w
                                let sRow = sp.advanced(by: rowOff)
                                let dRow = dp.advanced(by: rowOff)
                                for x in 0..<w {
                                    dRow[w - 1 - x] = sRow[x]
                                }
                            }
                        }
                    } else {
                        parallelRowRanges(h) { yRange in
                            for y in yRange {
                                let rowOff = y * rowElems
                                let sRow = sp.advanced(by: rowOff)
                                let dRow = dp.advanced(by: rowOff)
                                for x in 0..<w {
                                    let sx = x * c
                                    let dx = (w - 1 - x) * c
                                    for ch in 0..<c { dRow[dx + ch] = sRow[sx + ch] }
                                }
                            }
                        }
                    }

                case 2: // rot180: (y, x) -> (h - 1 - y, w - 1 - x)
                    let rowElems = w * c
                    if c == 3 {
                        parallelRowRanges(h) { yRange in
                            for y in yRange {
                                let sRow = sp.advanced(by: y * rowElems)
                                let dRow = dp.advanced(by: (h - 1 - y) * rowElems)
                                var dx = (w - 1) * 3
                                var sx = 0
                                while sx < rowElems {
                                    dRow[dx]     = sRow[sx]
                                    dRow[dx + 1] = sRow[sx + 1]
                                    dRow[dx + 2] = sRow[sx + 2]
                                    sx += 3
                                    dx -= 3
                                }
                            }
                        }
                    } else if c == 1 {
                        parallelRowRanges(h) { yRange in
                            for y in yRange {
                                let sRow = sp.advanced(by: y * w)
                                let dRow = dp.advanced(by: (h - 1 - y) * w)
                                for x in 0..<w {
                                    dRow[w - 1 - x] = sRow[x]
                                }
                            }
                        }
                    } else {
                        parallelRowRanges(h) { yRange in
                            for y in yRange {
                                let sRow = sp.advanced(by: y * rowElems)
                                let dRow = dp.advanced(by: (h - 1 - y) * rowElems)
                                for x in 0..<w {
                                    let sx = x * c
                                    let dx = (w - 1 - x) * c
                                    for ch in 0..<c { dRow[dx + ch] = sRow[sx + ch] }
                                }
                            }
                        }
                    }

                default: // 1, 3, 5, 7: 32x32 cache-tiled transpose variants
                    let tile = 32
                    let tyCount = (h + tile - 1) / tile
                    let flipDstRow = (code == 1 || code == 5) // dstRow = w - 1 - x vs x
                    let flipDstCol = (code == 3 || code == 5) // dstCol = h - 1 - y vs y
                    let srcRowStride = w * c
                    let dstRowStride = h * c

                    if c == 3 {
                        parallelRowRanges(tyCount, minChunk: 2) { tyRange in
                            for ty in tyRange {
                                let y0 = ty * tile
                                let y1 = min(y0 + tile, h)
                                var x0 = 0
                                while x0 < w {
                                    let x1 = min(x0 + tile, w)
                                    for y in y0..<y1 {
                                        let sRow = sp.advanced(by: y * srcRowStride)
                                        let dstCol3 = (flipDstCol ? (h - 1 - y) : y) * 3
                                        if flipDstRow {
                                            for x in x0..<x1 {
                                                let s = x * 3
                                                let d = (w - 1 - x) * dstRowStride + dstCol3
                                                dp[d]     = sRow[s]
                                                dp[d + 1] = sRow[s + 1]
                                                dp[d + 2] = sRow[s + 2]
                                            }
                                        } else {
                                            for x in x0..<x1 {
                                                let s = x * 3
                                                let d = x * dstRowStride + dstCol3
                                                dp[d]     = sRow[s]
                                                dp[d + 1] = sRow[s + 1]
                                                dp[d + 2] = sRow[s + 2]
                                            }
                                        }
                                    }
                                    x0 += tile
                                }
                            }
                        }
                    } else if c == 1 {
                        parallelRowRanges(tyCount, minChunk: 2) { tyRange in
                            for ty in tyRange {
                                let y0 = ty * tile
                                let y1 = min(y0 + tile, h)
                                var x0 = 0
                                while x0 < w {
                                    let x1 = min(x0 + tile, w)
                                    for y in y0..<y1 {
                                        let sRow = sp.advanced(by: y * w)
                                        let dstCol = flipDstCol ? (h - 1 - y) : y
                                        if flipDstRow {
                                            for x in x0..<x1 {
                                                dp[(w - 1 - x) * h + dstCol] = sRow[x]
                                            }
                                        } else {
                                            for x in x0..<x1 {
                                                dp[x * h + dstCol] = sRow[x]
                                            }
                                        }
                                    }
                                    x0 += tile
                                }
                            }
                        }
                    } else {
                        parallelRowRanges(tyCount, minChunk: 2) { tyRange in
                            for ty in tyRange {
                                let y0 = ty * tile
                                let y1 = min(y0 + tile, h)
                                var x0 = 0
                                while x0 < w {
                                    let x1 = min(x0 + tile, w)
                                    for y in y0..<y1 {
                                        let sRow = sp.advanced(by: y * srcRowStride)
                                        let dstCol = (flipDstCol ? (h - 1 - y) : y) * c
                                        for x in x0..<x1 {
                                            let dstRow = flipDstRow ? (w - 1 - x) : x
                                            let s = x * c
                                            let d = dstRow * dstRowStride + dstCol
                                            for ch in 0..<c { dp[d + ch] = sRow[s + ch] }
                                        }
                                    }
                                    x0 += tile
                                }
                            }
                        }
                    }
                }
            }
            initializedCount = total
        }
        return (outH, outW, out)
    }

    package static func transformD4(_ a: ImageU16, code: Int) -> ImageU16 {
        let r = transformD4Buffer(a.data, rows: a.rows, cols: a.cols, channels: a.channels, code: code)
        return ImageU16(rows: r.rows, cols: r.cols, channels: a.channels, data: r.data)
    }

    package static func transformD4U8(_ a: ImageU8, code: Int) -> ImageU8 {
        let r = transformD4Buffer(a.data, rows: a.rows, cols: a.cols, channels: a.channels, code: code)
        return ImageU8(rows: r.rows, cols: r.cols, channels: a.channels, data: r.data)
    }

    package static func transformD4F32(_ a: ImageF32, code: Int) -> ImageF32 {
        let r = transformD4Buffer(a.data, rows: a.rows, cols: a.cols, channels: a.channels, code: code)
        return ImageF32(rows: r.rows, cols: r.cols, channels: a.channels, data: r.data)
    }

    package static func transformD4Plane(_ a: PlaneU16, code: Int) -> PlaneU16 {
        let r = transformD4Buffer(a.data, rows: a.rows, cols: a.cols, channels: 1, code: code)
        return PlaneU16(rows: r.rows, cols: r.cols, data: r.data)
    }

    package static func rot90(_ a: ImageU16, k: Int) -> ImageU16 {
        transformD4(a, code: posMod(k, 4))
    }

    package static func rot90U8(_ a: ImageU8, k: Int) -> ImageU8 {
        transformD4U8(a, code: posMod(k, 4))
    }

    package static func flipHorizontal(_ a: ImageU16) -> ImageU16 {
        transformD4(a, code: 4)
    }

    package static func flipVertical(_ a: ImageU16) -> ImageU16 {
        transformD4(a, code: 6)
    }

    package static func flipHorizontalU8(_ a: ImageU8) -> ImageU8 {
        transformD4U8(a, code: 4)
    }

    package static func flipVerticalU8(_ a: ImageU8) -> ImageU8 {
        transformD4U8(a, code: 6)
    }
}


package typealias Matrix3x10 = [[Float]]

package struct Balance: Equatable, Sendable {
    package var gain: [Float]
    package var offset: [Float]

    package init(gain: [Float] = [1, 1, 1], offset: [Float] = [0, 0, 0]) {
        self.gain = gain
        self.offset = offset
    }
}

public struct Table3D: Equatable, Sendable {
    private static let nextToken = Atomic<UInt64>(1)

    private static func allocateCacheToken() -> UInt64 {
        nextToken.wrappingAdd(1, ordering: .relaxed).oldValue
    }

    public let n: Int
    public let data: [Float]
    package let data4: [SIMD4<Float>]
    package let cacheToken: UInt64

    public static func == (lhs: Table3D, rhs: Table3D) -> Bool {
        lhs.n == rhs.n && lhs.data == rhs.data
    }

    public init(n: Int, data: [Float]) {
        self.n = n
        self.data = data
        self.cacheToken = Self.allocateCacheToken()
        let nodes = n * n * n
        let d4 = [SIMD4<Float>](unsafeUninitializedCapacity: nodes) { dst, initializedCount in
            if nodes > 0 && data.count >= nodes * 3 {
                data.withUnsafeBufferPointer { src in
                    guard let sp = src.baseAddress, let dp = dst.baseAddress else { return }
                    for i in 0..<nodes {
                        let s = 3 * i
                        dp[i] = SIMD4<Float>(sp[s], sp[s + 1], sp[s + 2], 0)
                    }
                }
            } else if nodes > 0 {
                dst.initialize(repeating: .zero)
            }
            initializedCount = nodes
        }
        self.data4 = d4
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
    package static func lookup4(
        ptr p: UnsafePointer<SIMD4<Float>>,
        n: Int,
        _ r01: Float,
        _ g01: Float,
        _ b01: Float
    ) -> (Float, Float, Float) {
        let nf = Float(n - 1)
        let n2 = n * n

        let fr = min(max(r01, 0), 1) * nf
        let fg = min(max(g01, 0), 1) * nf
        let fb = min(max(b01, 0), 1) * nf

        let ir = min(Int(fr), n - 2)
        let ig = min(Int(fg), n - 2)
        let ib = min(Int(fb), n - 2)

        let wr1 = fr - Float(ir), wr0: Float = 1.0 - wr1
        let wg1 = fg - Float(ig), wg0: Float = 1.0 - wg1
        let wb1 = fb - Float(ib), wb0: Float = 1.0 - wb1

        let base = (ir * n + ig) * n + ib
        let baseG = base + n
        let baseR = base + n2
        let baseRG = baseR + n

        let c00 = p[base] * wb0 + p[base + 1] * wb1
        let c01 = p[baseG] * wb0 + p[baseG + 1] * wb1
        let c10 = p[baseR] * wb0 + p[baseR + 1] * wb1
        let c11 = p[baseRG] * wb0 + p[baseRG + 1] * wb1
        let c0 = c00 * wg0 + c01 * wg1
        let c1 = c10 * wg0 + c11 * wg1
        let acc = c0 * wr0 + c1 * wr1
        return (acc.x, acc.y, acc.z)
    }

    @inline(__always)
    public func lookup(_ r01: Float, _ g01: Float, _ b01: Float) -> (Float, Float, Float) {
        data4.withUnsafeBufferPointer { buf in
            Self.lookup4(ptr: buf.baseAddress!, n: n, r01, g01, b01)
        }
    }

    @inline(__always)
    package static func lookupTetra4(
        ptr p: UnsafePointer<SIMD4<Float>>,
        n: Int,
        _ r01: Float,
        _ g01: Float,
        _ b01: Float
    ) -> (Float, Float, Float) {
        let nf = Float(n - 1)
        let fr0 = min(max(r01, 0), 1) * nf
        let fg0 = min(max(g01, 0), 1) * nf
        let fb0 = min(max(b01, 0), 1) * nf

        let ir = min(Int(fr0), n - 2)
        let ig = min(Int(fg0), n - 2)
        let ib = min(Int(fb0), n - 2)

        let fr = fr0 - Float(ir)
        let fg = fg0 - Float(ig)
        let fb = fb0 - Float(ib)

        let sR = n * n
        let sG = n
        let e0 = (ir * n + ig) * n + ib

        let e1: Int, e2: Int, e3: Int
        let w0: Float, w1: Float, w2: Float
        if fr >= fg {
            if fg >= fb {
                e1 = e0 + sR; e2 = e1 + sG; e3 = e2 + 1
                w0 = fr; w1 = fg; w2 = fb
            } else if fr >= fb {
                e1 = e0 + sR; e2 = e1 + 1; e3 = e2 + sG
                w0 = fr; w1 = fb; w2 = fg
            } else {
                e1 = e0 + 1; e2 = e1 + sR; e3 = e2 + sG
                w0 = fb; w1 = fr; w2 = fg
            }
        } else {
            if fr >= fb {
                e1 = e0 + sG; e2 = e1 + sR; e3 = e2 + 1
                w0 = fg; w1 = fr; w2 = fb
            } else if fg >= fb {
                e1 = e0 + sG; e2 = e1 + 1; e3 = e2 + sR
                w0 = fg; w1 = fb; w2 = fr
            } else {
                e1 = e0 + 1; e2 = e1 + sG; e3 = e2 + sR
                w0 = fb; w1 = fg; w2 = fr
            }
        }

        let p0 = p[e0]
        let p1 = p[e1]
        let p2 = p[e2]
        let p3 = p[e3]
        let d0: SIMD4<Float> = (p1 - p0) * w0
        let d1: SIMD4<Float> = (p2 - p1) * w1
        let d2: SIMD4<Float> = (p3 - p2) * w2
        let v: SIMD4<Float> = p0 + d0 + d1 + d2
        return (v.x, v.y, v.z)
    }

    @inline(__always)
    public func lookupTetra(_ r01: Float, _ g01: Float, _ b01: Float) -> (Float, Float, Float) {
        data4.withUnsafeBufferPointer { buf in
            Self.lookupTetra4(ptr: buf.baseAddress!, n: n, r01, g01, b01)
        }
    }
}

package struct Falloff: Equatable, Sendable {
    package let scale: Float
    package let maxVal: Float
    package let stops: Float

    package init(scale: Float, max: Float, stops: Float) {
        self.scale = scale
        self.maxVal = max
        self.stops = stops
    }

    package func field(width: Int, height: Int) -> FalloffField {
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

package struct FalloffField: Sendable {
    package let byRadius: [Float]
    package let maxVal: Float
    package let cx: Int
    package let cy: Int

    package init(byRadius: [Float], max: Float, cx: Int, cy: Int) {
        self.byRadius = byRadius
        self.maxVal = max
        self.cx = cx
        self.cy = cy
    }

    @inline(__always)
    package func at(x: Int, y: Int) -> Float {
        let dx = Float(x - cx)
        let dy = Float(y - cy)
        let r = Int(sqrtf(dx * dx + dy * dy))
        return byRadius[min(r, byRadius.count - 1)]
    }

    @inline(__always)
    package func atFast(ptr: UnsafePointer<Float>, maxIdx: Int, dx: Float, dy2: Float) -> Float {
        let r = Int(sqrtf(dx * dx + dy2))
        return ptr[min(r, maxIdx)]
    }
}

package enum ToneScale: Sendable {
    case point([Float])
    case citras([Float])
    case ast([Float])
    case pfd([Float])

    package var isDeferred: Bool {
        switch self {
        case .citras, .ast, .pfd: return true
        case .point: return false
        }
    }

    package var pointCurve: [Float]? {
        if case .point(let curve) = self { return curve }
        return nil
    }
}

package enum Colour {
    package static let contrastPivot: Float = 1550.0

    package static let cachedC41Lut: [Float] = makeC41Lut()

    package static func makeC41Lut() -> [Float] {
        (0..<16384).map { i in
            if i < 1 { return 16383.0 }
            let v = 3500.0 * log10(16383.0 / max(1.0, Double(i)))
            return Float(min(max(v, 0.0), 16383.0))
        }
    }

    package static func posMatrixDefault() -> Matrix3x10 {
        var m = [[Float]](repeating: [Float](repeating: 0, count: 10), count: 3)
        for c in 0..<3 { m[c][c] = 0.25 }
        return m
    }

    package static func psi24NegMatrixDefault() -> Matrix3x10 {
        [
            [1.11882 / 4.0, -0.10130 / 4.0, -0.01161 / 4.0, 0, 0, 0, 0, 0, 0, 164.0],
            [-0.20096 / 4.0, 1.10082 / 4.0, 0.11698 / 4.0, 0, 0, 0, 0, 0, 0, 435.0],
            [-0.11657 / 4.0, 0.04834 / 4.0, 1.08274 / 4.0, 0, 0, 0, 0, 0, 0, 645.0],
        ]
    }

    @inline(__always)
    package static func poly(_ k: [Float], _ r: Float, _ g: Float, _ b: Float) -> Float {
        k[0] * r + k[1] * g + k[2] * b
            + k[3] * r * r + k[4] * g * g + k[5] * b * b
            + k[6] * r * g + k[7] * b * r + k[8] * g * b
            + k[9]
    }

    @inline(__always)
    package static func densityLut(_ v: Float, _ lut: [Float]) -> Float {
        let x = min(max((v - rawBlack) / 4.0, 1.0), 16383.0)
        return lut[Int(UInt16(x))]
    }

    @inline(__always)
    package static func densityExact(_ v: Float) -> Float {
        let x = min(max((v - rawBlack) / 4.0, 0.25), 16383.0)
        return 3500.0 * log10(16383.0 / x)
    }
}


package struct EbpPlanes: Sendable {
    package var w: Int
    package var h: Int
    package var p: [[UInt16]]

    package init(w: Int, h: Int) {
        self.w = w
        self.h = h
        self.p = (0..<3).map { _ in [UInt16](repeating: 0, count: w * h) }
    }

    package init(w: Int, h: Int, p: [[UInt16]]) {
        self.w = w
        self.h = h
        self.p = p
    }
}

package struct EbpFPlanes: Sendable {
    package var w: Int
    package var h: Int
    package var p: [[Float]]

    package init(w: Int, h: Int) {
        self.w = w
        self.h = h
        self.p = (0..<3).map { _ in [Float](repeating: 0, count: w * h) }
    }

    package init(w: Int, h: Int, p: [[Float]]) {
        self.w = w
        self.h = h
        self.p = p
    }
}

package struct GainInfo: Equatable, Sendable {
    package var lo: [Int32]
    package var hi: [Int32]
    package var lo2: Int32
    package var hi2: Int32
    package var k1: Double
    package var p: Double
    package var off: [Int32]
    package var s: [Double]
    package var knee: [Double]?

    package init(lo: [Int32], hi: [Int32], lo2: Int32, hi2: Int32, k1: Double, p: Double, off: [Int32], s: [Double], knee: [Double]? = nil) {
        self.lo = lo
        self.hi = hi
        self.lo2 = lo2
        self.hi2 = hi2
        self.k1 = k1
        self.p = p
        self.off = off
        self.s = s
        self.knee = knee
    }
}

package enum EbpGamma: Sendable {
    case auto(cap: Double)
    case fixed(Double)
}

package struct GammaEstimate: Sendable {
    package var gamma: Double
    package var mean: Double
    package var median: Int32

    package init(gamma: Double, mean: Double, median: Int32) {
        self.gamma = gamma
        self.mean = mean
        self.median = median
    }
}

package struct HqParams: Sendable {
    package var gain: GainInfo
    package var gamma: Double
    package var nv: Double
    package var bpMean: Double

    package init(gain: GainInfo, gamma: Double, nv: Double, bpMean: Double) {
        self.gain = gain
        self.gamma = gamma
        self.nv = nv
        self.bpMean = bpMean
    }
}

package struct HqOptions: Sendable {
    package var lossModel: Bool
    package var noiseFilter: Bool

    package init(lossModel: Bool = true, noiseFilter: Bool = true) {
        self.lossModel = lossModel
        self.noiseFilter = noiseFilter
    }
}


package struct ICCLink: Sendable {
    package let inp: [[Double]]
    package let clut: Table3D
    package let outp: [[Double]]

    package let inpFlat: [Double]
    package let inpOffsets: (Int, Int, Int)
    package let inpNm1: (Int, Int, Int)
    package let outpFlat: [Double]
    package let outpOffsets: (Int, Int, Int)
    package let outpNm1: (Int, Int, Int)

    package struct ContiguousPointers {
        package let in0: UnsafePointer<Double>
        package let in1: UnsafePointer<Double>
        package let in2: UnsafePointer<Double>
        package let inpNm1: (Int, Int, Int)
        package let clut: UnsafePointer<SIMD4<Float>>
        package let clutN: Int
        package let out0: UnsafePointer<Double>
        package let out1: UnsafePointer<Double>
        package let out2: UnsafePointer<Double>
        package let outpNm1: (Int, Int, Int)

        @inline(__always)
        package func apply(_ x0: Float, _ x1: Float, _ x2: Float) -> (Float, Float, Float) {
            let i0 = ICCLink.interpPtr(x0, in0, inpNm1.0)
            let i1 = ICCLink.interpPtr(x1, in1, inpNm1.1)
            let i2 = ICCLink.interpPtr(x2, in2, inpNm1.2)
            let m = Table3D.lookup4(ptr: clut, n: clutN, i0, i1, i2)
            return (
                ICCLink.interpPtr(m.0, out0, outpNm1.0),
                ICCLink.interpPtr(m.1, out1, outpNm1.1),
                ICCLink.interpPtr(m.2, out2, outpNm1.2)
            )
        }
    }

    package init(inp: [[Double]], clut: Table3D, outp: [[Double]]) {
        self.inp = inp
        self.clut = clut
        self.outp = outp
        let (iFlat, iOff, iNm1) = Self.flattenCurves(inp)
        let (oFlat, oOff, oNm1) = Self.flattenCurves(outp)
        self.inpFlat = iFlat
        self.inpOffsets = iOff
        self.inpNm1 = iNm1
        self.outpFlat = oFlat
        self.outpOffsets = oOff
        self.outpNm1 = oNm1
    }

    private static func flattenCurves(_ curves: [[Double]]) -> ([Double], (Int, Int, Int), (Int, Int, Int)) {
        let c0 = curves.count > 0 ? curves[0] : []
        let c1 = curves.count > 1 ? curves[1] : []
        let c2 = curves.count > 2 ? curves[2] : []
        var flat = [Double]()
        flat.reserveCapacity(c0.count + c1.count + c2.count)
        let o0 = 0
        flat.append(contentsOf: c0)
        let o1 = flat.count
        flat.append(contentsOf: c1)
        let o2 = flat.count
        flat.append(contentsOf: c2)
        return (flat, (o0, o1, o2), (c0.count - 1, c1.count - 1, c2.count - 1))
    }

    @inline(__always)
    package func withContiguousPointers<R>(_ body: (ContiguousPointers) -> R) -> R? {
        inpFlat.withUnsafeBufferPointer { inB in
            clut.data4.withUnsafeBufferPointer { clutB in
                outpFlat.withUnsafeBufferPointer { outB in
                    guard let inBase = inB.baseAddress,
                          let clutPtr = clutB.baseAddress,
                          let outBase = outB.baseAddress,
                          inpNm1.0 >= 0, inpNm1.1 >= 0, inpNm1.2 >= 0,
                          outpNm1.0 >= 0, outpNm1.1 >= 0, outpNm1.2 >= 0 else {
                        return nil
                    }
                    return body(ContiguousPointers(
                        in0: inBase.advanced(by: inpOffsets.0),
                        in1: inBase.advanced(by: inpOffsets.1),
                        in2: inBase.advanced(by: inpOffsets.2),
                        inpNm1: inpNm1,
                        clut: clutPtr,
                        clutN: clut.n,
                        out0: outBase.advanced(by: outpOffsets.0),
                        out1: outBase.advanced(by: outpOffsets.1),
                        out2: outBase.advanced(by: outpOffsets.2),
                        outpNm1: outpNm1
                    ))
                }
            }
        }
    }

    package static func iccTagOffset(in data: Data, signature sig: String) -> Int? {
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

    private struct CachedLink: Sendable {
        let mtime: Date?
        let link: ICCLink
    }

    private static let linkCache = Mutex<[String: CachedLink]>([:])

    package static func read(url: URL) throws -> ICCLink {
        let key = url.standardizedFileURL.path
        let mtime = (try? FileManager.default.attributesOfItem(atPath: key)[.modificationDate]) as? Date
        if let hit = linkCache.withLock({ cache -> ICCLink? in
            guard let entry = cache[key], entry.mtime == mtime else { return nil }
            return entry.link
        }) {
            return hit
        }
        let d = try Data(contentsOf: url)
        let parsed = try parse(d, source: url.path)
        linkCache.withLock { cache in
            if cache.count >= 24 { cache.removeAll() }
            cache[key] = CachedLink(mtime: mtime, link: parsed)
        }
        return parsed
    }

    package static func parse(_ d: Data, source: String = "ICC") throws -> ICCLink {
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
        guard g >= 2, nin >= 1, nout >= 1 else {
            throw PakonImageError.message("\(source): invalid lut16 dimensions (grid=\(g), in=\(nin), out=\(nout))")
        }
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
        if x.isNaN { return x }
        if n <= 1 || x <= 0.0 { return fp[0] }
        if x >= 1.0 { return fp[n - 1] }
        let nm1 = n - 1
        let pos = x * Double(nm1)
        let j = min(Int(pos), nm1 - 1)
        let frac = pos - Double(j)
        let lo = fp[j]
        let hi = fp[j + 1]
        return lo + frac * (hi - lo)
    }

    @inline(__always)
    package static func interpPtr(_ x: Float, _ fp: UnsafePointer<Double>, _ nm1: Int) -> Float {
        if x.isNaN { return x }
        if nm1 <= 0 || x <= 0.0 { return Float(fp[0]) }
        if x >= 1.0 { return Float(fp[nm1]) }
        let pos = Double(x) * Double(nm1)
        let j = min(Int(pos), nm1 - 1)
        let frac = pos - Double(j)
        let lo = fp[j]
        return Float(lo + frac * (fp[j + 1] - lo))
    }

    @inline(__always)
    package func apply(_ x: (Float, Float, Float)) -> (Float, Float, Float) {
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


package struct SlidePath: Sendable {
    package let posMatrix: Matrix3x10
    package let lut: [Float]
    package let link: ICCLink
    package let romm: Table3D

    package init(posMatrix: Matrix3x10, lut: [Float], link: ICCLink, romm: Table3D) {
        self.posMatrix = posMatrix
        self.lut = lut
        self.link = link
        self.romm = romm
    }

    package static func load(posMatrix: Matrix3x10, profilesDir: URL) throws -> SlidePath {
        let link = try ICCLink.read(url: profilesDir.appendingPathComponent("ColRevLut1.pf"))
        let romm = try ResourceTableCache.shared.table(named: "romm.srgb52.u8", n: 52)
        return SlidePath(posMatrix: posMatrix, lut: Colour.cachedC41Lut, link: link, romm: romm)
    }
}


package enum ICE {
    package static let m: Double = 65535.0
    package static let mf: Float = 65535.0
    private static let tau: Float = 8847.23
    private static let slopeLimit: Float = 0.2
    private static let wFloor: Float = 0.02
    private static let bAnchor: Double = 0.98
    private static let phiAnchor: Double = 0.065
    private static let min3Dpi: UInt32 = 550
    package static let alpha: [Double] = [0.015, 0.015, 0.025]
    package static let pakonMetering: Double = 0.985

    package static let theta: Double = 1.0
    package static let gamma: Float = 1.1
    private static let ditherBand: (Double, Double) = (0.01, 0.99)
    private static let contrastDpi: UInt32 = 1600
    private static let ramp: Double = -960.42
    package static let coeffA: [[(Double, Double)]] = [
        [(1.210, 1.090), (1.170, 1.080), (1.040, 0.960)],
        [(1.230, 1.130), (1.140, 1.050), (0.930, 0.840)],
        [(1.130, 1.040), (1.080, 1.020), (0.970, 0.890)],
    ]
    package static let detailGain: Float = 1.25

    package static let level0: [(Int, Int, Int)] = [(-4, -2, 2), (-3, -3, 3), (-2, -4, 4), (-1, -4, 4), (0, -4, 4), (1, -4, 4), (2, -4, 4), (3, -3, 3), (4, -2, 2)]
    package static let level1: [(Int, Int, Int)] = [(-2, -1, 1), (-1, -2, 2), (0, -2, 2), (1, -2, 2), (2, -1, 1)]

    package static func pakonDpi(width: Int) -> UInt32 {
        UInt32(roundTiesEven(Double(width) / (24.0 / 25.4)))
    }

    @inline(__always)
    package static func density(_ v: Float) -> Float {
        log2(v + 1.0) * (mf / 16.0)
    }

    @inline(__always)
    package static func fromDensity(_ d: Float) -> Float {
        min(max(exp2(d * Float(16.0 / m)) - 1.0, 0.0), mf)
    }

    private static func anchor(_ fraction: Double) -> Double {
        Double(Int64(m * fraction))
    }

    private static func densityF(_ v: Double) -> Double {
        Double(density(Float(v)))
    }

    package static func reduce4(_ a: PlaneF32) -> PlaneF32 {
        let h = a.rows / 4, w = a.cols / 4
        var out = PlaneF32(rows: h, cols: w)
        for i in 0..<h {
            for j in 0..<w {
                var sum: Float = 0
                for r in 0..<4 {
                    var s: Float = 0
                    for c in 0..<4 { s += a[4 * i + r, 4 * j + c] }
                    sum += s
                }
                out[i, j] = sum / 16.0
            }
        }
        return out
    }

    @inline(__always)
    private static func blockSum(_ a: PlaneF32, y0: Int, x0: Int, rows: Int, cols: Int) -> Float {
        let w = a.cols
        return a.data.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return 0 }
            var out: Float = 0
            if cols == 8 {
                for r in 0..<rows {
                    let p = base.advanced(by: (y0 + r) * w + x0)
                    out += ((p[0] + p[1]) + (p[2] + p[3])) + ((p[4] + p[5]) + (p[6] + p[7]))
                }
            } else if cols == 4 {
                for r in 0..<rows {
                    let p = base.advanced(by: (y0 + r) * w + x0)
                    out += ((p[0] + p[1]) + p[2]) + p[3]
                }
            } else {
                for r in 0..<rows {
                    let slice = UnsafeBufferPointer(start: base.advanced(by: (y0 + r) * w + x0), count: cols)
                    out += Stats.pairwiseSum(slice)
                }
            }
            return out
        }
    }

    package static func calibrate(red: PlaneF32, ir: PlaneF32) -> (Double, Double)? {
        let dR = PlaneF32(rows: red.rows, cols: red.cols, data: red.data.map(density))
        let dIr = PlaneF32(rows: ir.rows, cols: ir.cols, data: ir.data.map(density))
        var w: [Double] = [], wr: [Double] = [], wi: [Double] = []
        for i in 0..<ir.data.count {
            let v = ir.data[i]
            if v > tau {
                let ww = Double(v) * Double(v)
                w.append(ww)
                wr.append(ww * Double(dR.data[i]))
                wi.append(ww * Double(dIr.data[i]))
            }
        }
        if w.isEmpty { return nil }
        let ws = Stats.pairwiseSumF64(w)
        let rRef = Stats.pairwiseSumF64(wr) / ws
        let irRaw = Stats.pairwiseSumF64(wi) / ws

        let th = red.rows / 8, tw = red.cols / 8
        var c = 0.0
        if th > 0 && tw > 0 {
            var ok: [Bool] = [], tr: [Float] = [], ti: [Float] = [], traw: [Float] = []
            ok.reserveCapacity(th * tw); tr.reserveCapacity(th * tw); ti.reserveCapacity(th * tw); traw.reserveCapacity(th * tw)
            for i in 0..<th {
                for j in 0..<tw {
                    var clear = true
                    for r in 0..<8 where clear {
                        for q in 0..<8 where ir[8 * i + r, 8 * j + q] <= tau { clear = false; break }
                    }
                    ok.append(clear)
                    tr.append(blockSum(dR, y0: 8 * i, x0: 8 * j, rows: 8, cols: 8) / 64.0)
                    ti.append(blockSum(dIr, y0: 8 * i, x0: 8 * j, rows: 8, cols: 8) / 64.0)
                    traw.append(blockSum(ir, y0: 8 * i, x0: 8 * j, rows: 8, cols: 8))
                }
            }
            var num = 0.0, den = 0.0
            for dy0 in [0, 4] {
                for dx0 in [0, 4] {
                    var sw: [Double] = [], ww: [Double] = []
                    for i in 0..<th {
                        for j in 0..<tw {
                            let k = i * tw + j
                            let qr = blockSum(dR, y0: 8 * i + dy0, x0: 8 * j + dx0, rows: 4, cols: 4) / 16.0 - tr[k]
                            let qi = blockSum(dIr, y0: 8 * i + dy0, x0: 8 * j + dx0, rows: 4, cols: 4) / 16.0 - ti[k]
                            let slope = qi / qr
                            if ok[k] && slope.isFinite && abs(slope) <= slopeLimit {
                                let wt = Double(qr * qr * traw[k] * traw[k])
                                sw.append(Double(slope) * wt)
                                ww.append(wt)
                            }
                        }
                    }
                    num += Stats.pairwiseSumF64(sw)
                    den += Stats.pairwiseSumF64(ww)
                }
            }
            c = den > 0.0 ? (num / den) : 0.0
        }
        return (c, (irRaw - c * rRef) / (1.0 - c))
    }

    package struct IceParams: Sendable {
        package let c: Double
        package let irRef: Double
        package let theta: Double
        package let rampBias: Double
        package let rampS: Double
        package let phi: Double
        package let eta: (Double, Double)
        package let min3: Bool
        package let crossBeta: Bool
        package let colExtra: [Float]

        package init(cal: (Double, Double), dpi: UInt32, metering: Double, colNoise: [Float]) {
            self.c = cal.0
            self.irRef = cal.1
            let met = ICE.densityF(ICE.anchor(min(max(metering, 0.0), 1.0)))
            let b = ICE.densityF(ICE.anchor(ICE.bAnchor))
            let margin = Float((ICE.m - b) + (ICE.m - met))
            self.theta = ICE.theta + met - ICE.m
            self.rampBias = cal.1 + b - ICE.m
            self.rampS = 1.0 / ICE.ramp
            self.phi = ICE.densityF(ICE.anchor(ICE.phiAnchor))
            self.eta = (ICE.densityF(ICE.anchor(ICE.ditherBand.0)), ICE.densityF(ICE.anchor(ICE.ditherBand.1)))
            self.min3 = dpi > ICE.min3Dpi
            self.crossBeta = dpi > ICE.contrastDpi
            self.colExtra = colNoise.map { (min(max($0, 1.0), 4.0) - 1.0) * margin }
        }

        @inline(__always)
        package func weight(_ g: Float) -> Float {
            min(max(1.0 + (Float(rampBias) - g) * Float(rampS), ICE.wFloor), 1.0)
        }
    }
}

