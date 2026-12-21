import Foundation
import Accelerate
import PakonProto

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

public enum ColorEngineKind: String, Codable, CaseIterable, Sendable, Hashable {
    case psi3
    case psi3premium
    case psi24

    public var displayName: String {
        switch self {
        case .psi3: return "PSI 3"
        case .psi3premium: return "PSI 3 Premium"
        case .psi24: return "PSI 2.4"
        }
    }

    public var about: String {
        switch self {
        case .psi3: return "Scene balance per frame. Same as TLX with Color Correction and Scene Balance on."
        case .psi3premium: return "Contrast and range fitted to each frame."
        case .psi24: return "Better for non traditional rolls like Phoenix or expired film."
        }
    }

    public var rpdProfileFilename: String {
        switch self {
        case .psi3, .psi3premium: return "rpd.pf"
        case .psi24: return "rpd_24.pf"
        }
    }

    public var rpdTableResource: String {
        switch self {
        case .psi3, .psi3premium: return "rpd.srgb52.u8"
        case .psi24: return "rpd_24.srgb52.u8"
        }
    }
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
        useFalloff: Bool = true,
        useNra: Bool = true,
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
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { return false }
            let fm = FileManager.default
            return fm.fileExists(atPath: u.appendingPathComponent("eeprom_0x52_sectionA_primary.bin").path)
                || fm.fileExists(atPath: u.appendingPathComponent("eeprom_0x52_sectionA_backup.bin").path)
                || fm.fileExists(atPath: u.appendingPathComponent("0.bin").path)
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
        if let serial = connectedSerial,
           let matched = dirs.first(where: { archiveSerial(of: $0) == serial }) {
            return matched
        }
        return dirs.first
    }
}


public final class LruCache<Key: Hashable, Value> {
    private let capacity: Int
    private var dict: [Key: Value] = [:]
    private var order: [Key] = []

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    public func get(_ key: Key) -> Value? {
        guard let v = dict[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return v
    }

    public func put(_ key: Key, _ value: Value) {
        if dict[key] != nil {
            order.removeAll { $0 == key }
        } else if order.count >= capacity, let oldest = order.first {
            order.removeFirst()
            dict.removeValue(forKey: oldest)
        }
        dict[key] = value
        order.append(key)
    }
}


public enum ImageTransform {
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

    public static func transformD4(_ a: ImageU16, code: Int) -> ImageU16 {
        let r = transformD4Buffer(a.data, rows: a.rows, cols: a.cols, channels: a.channels, code: code)
        return ImageU16(rows: r.rows, cols: r.cols, channels: a.channels, data: r.data)
    }

    public static func transformD4U8(_ a: ImageU8, code: Int) -> ImageU8 {
        let r = transformD4Buffer(a.data, rows: a.rows, cols: a.cols, channels: a.channels, code: code)
        return ImageU8(rows: r.rows, cols: r.cols, channels: a.channels, data: r.data)
    }

    public static func transformD4Plane(_ a: PlaneU16, code: Int) -> PlaneU16 {
        let r = transformD4Buffer(a.data, rows: a.rows, cols: a.cols, channels: 1, code: code)
        return PlaneU16(rows: r.rows, cols: r.cols, data: r.data)
    }

    public static func rot90(_ a: ImageU16, k: Int) -> ImageU16 {
        transformD4(a, code: posMod(k, 4))
    }

    public static func rot90U8(_ a: ImageU8, k: Int) -> ImageU8 {
        transformD4U8(a, code: posMod(k, 4))
    }

    public static func flipHorizontal(_ a: ImageU16) -> ImageU16 {
        transformD4(a, code: 4)
    }

    public static func flipVertical(_ a: ImageU16) -> ImageU16 {
        transformD4(a, code: 6)
    }

    public static func flipHorizontalU8(_ a: ImageU8) -> ImageU8 {
        transformD4U8(a, code: 4)
    }

    public static func flipVerticalU8(_ a: ImageU8) -> ImageU8 {
        transformD4U8(a, code: 6)
    }
}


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

public struct ZoneAdjust: Equatable, Sendable {
    public var lights: Float
    public var darks: Float
    public var whites: Float
    public var blacks: Float
    public var hi0: Float
    public var hi1: Float
    public var hi2: Float
    public var sh0: Float
    public var sh1: Float
    public var sh2: Float

    public static let zero = ZoneAdjust()

    public init(
        lights: Float = 0,
        darks: Float = 0,
        whites: Float = 0,
        blacks: Float = 0,
        hi0: Float = 0,
        hi1: Float = 0,
        hi2: Float = 0,
        sh0: Float = 0,
        sh1: Float = 0,
        sh2: Float = 0
    ) {
        self.lights = lights
        self.darks = darks
        self.whites = whites
        self.blacks = blacks
        self.hi0 = hi0
        self.hi1 = hi1
        self.hi2 = hi2
        self.sh0 = sh0
        self.sh1 = sh1
        self.sh2 = sh2
    }

    public var hasColor: Bool {
        hi0 != 0 || hi1 != 0 || hi2 != 0 || sh0 != 0 || sh1 != 0 || sh2 != 0
    }

    public var isActive: Bool {
        lights != 0 || darks != 0 || whites != 0 || blacks != 0 || hasColor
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
    public var labLook: LabLookKind
    public var lights: Int32
    public var darks: Int32
    public var whites: Int32
    public var blacks: Int32
    public var highlightRed: Int32
    public var highlightGreen: Int32
    public var highlightBlue: Int32
    public var shadowRed: Int32
    public var shadowGreen: Int32
    public var shadowBlue: Int32

    public init(
        red: Int32 = 0,
        green: Int32 = 0,
        blue: Int32 = 0,
        brightness: Int32 = 0,
        contrast: Int32 = 0,
        sharpness: Int32 = 0,
        saturation: Int32 = 0,
        tone: Tone = .none,
        labLook: LabLookKind = .none,
        lights: Int32 = 0,
        darks: Int32 = 0,
        whites: Int32 = 0,
        blacks: Int32 = 0,
        highlightRed: Int32 = 0,
        highlightGreen: Int32 = 0,
        highlightBlue: Int32 = 0,
        shadowRed: Int32 = 0,
        shadowGreen: Int32 = 0,
        shadowBlue: Int32 = 0
    ) {
        self.red = red
        self.green = green
        self.blue = blue
        self.brightness = brightness
        self.contrast = contrast
        self.sharpness = sharpness
        self.saturation = saturation
        self.tone = tone
        self.labLook = labLook
        self.lights = lights
        self.darks = darks
        self.whites = whites
        self.blacks = blacks
        self.highlightRed = highlightRed
        self.highlightGreen = highlightGreen
        self.highlightBlue = highlightBlue
        self.shadowRed = shadowRed
        self.shadowGreen = shadowGreen
        self.shadowBlue = shadowBlue
    }

    private enum CodingKeys: String, CodingKey {
        case red, green, blue, brightness, contrast, sharpness, saturation, tone, labLook
        case lights, darks, whites, blacks
        case highlightRed, highlightGreen, highlightBlue
        case shadowRed, shadowGreen, shadowBlue
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.red = try c.decodeIfPresent(Int32.self, forKey: .red) ?? 0
        self.green = try c.decodeIfPresent(Int32.self, forKey: .green) ?? 0
        self.blue = try c.decodeIfPresent(Int32.self, forKey: .blue) ?? 0
        self.brightness = try c.decodeIfPresent(Int32.self, forKey: .brightness) ?? 0
        self.contrast = try c.decodeIfPresent(Int32.self, forKey: .contrast) ?? 0
        self.sharpness = try c.decodeIfPresent(Int32.self, forKey: .sharpness) ?? 0
        self.saturation = try c.decodeIfPresent(Int32.self, forKey: .saturation) ?? 0
        self.tone = try c.decodeIfPresent(Tone.self, forKey: .tone) ?? .none
        self.labLook = try c.decodeIfPresent(LabLookKind.self, forKey: .labLook) ?? .none
        self.lights = try c.decodeIfPresent(Int32.self, forKey: .lights) ?? 0
        self.darks = try c.decodeIfPresent(Int32.self, forKey: .darks) ?? 0
        self.whites = try c.decodeIfPresent(Int32.self, forKey: .whites) ?? 0
        self.blacks = try c.decodeIfPresent(Int32.self, forKey: .blacks) ?? 0
        self.highlightRed = try c.decodeIfPresent(Int32.self, forKey: .highlightRed) ?? 0
        self.highlightGreen = try c.decodeIfPresent(Int32.self, forKey: .highlightGreen) ?? 0
        self.highlightBlue = try c.decodeIfPresent(Int32.self, forKey: .highlightBlue) ?? 0
        self.shadowRed = try c.decodeIfPresent(Int32.self, forKey: .shadowRed) ?? 0
        self.shadowGreen = try c.decodeIfPresent(Int32.self, forKey: .shadowGreen) ?? 0
        self.shadowBlue = try c.decodeIfPresent(Int32.self, forKey: .shadowBlue) ?? 0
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
            tone: tone,
            labLook: labLook,
            lights: c(lights),
            darks: c(darks),
            whites: c(whites),
            blacks: c(blacks),
            highlightRed: c(highlightRed),
            highlightGreen: c(highlightGreen),
            highlightBlue: c(highlightBlue),
            shadowRed: c(shadowRed),
            shadowGreen: c(shadowGreen),
            shadowBlue: c(shadowBlue)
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

    public var zoneAdjust: ZoneAdjust {
        let kTone: Float = 0.72
        let kCol: Float = 4096.0 / 4000.0
        return ZoneAdjust(
            lights: lights >= 0 ? min(Float(lights) * 0.72, 480.0) : max(Float(lights) * 1.60, -800.0),
            darks: min(max(Float(darks) * kTone, -480.0), 480.0),
            whites: whites >= 0 ? min(Float(whites) * 0.95, 550.0) : max(Float(whites) * 1.40, -850.0),
            blacks: blacks >= 0 ? min(Float(blacks) * 0.65, 360.0) : max(Float(blacks) * 0.90, -520.0),
            hi0: Float(highlightRed) * kCol,
            hi1: Float(highlightGreen) * kCol,
            hi2: Float(highlightBlue) * kCol,
            sh0: Float(shadowRed) * kCol,
            sh1: Float(shadowGreen) * kCol,
            sh2: Float(shadowBlue) * kCol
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

public struct Table3D: Equatable, Sendable {
    public let n: Int
    public let data: [Float]
    public let data4: [SIMD4<Float>]

    public static func == (lhs: Table3D, rhs: Table3D) -> Bool {
        lhs.n == rhs.n && lhs.data == rhs.data
    }

    public init(n: Int, data: [Float]) {
        self.n = n
        self.data = data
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
    public static func lookup4(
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
    public static func lookupTetra4(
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
        let dx = Float(x - cx)
        let dy = Float(y - cy)
        let r = Int(sqrtf(dx * dx + dy * dy))
        return byRadius[min(r, byRadius.count - 1)]
    }

    @inline(__always)
    public func atFast(ptr: UnsafePointer<Float>, maxIdx: Int, dx: Float, dy2: Float) -> Float {
        let r = Int(sqrtf(dx * dx + dy2))
        return ptr[min(r, maxIdx)]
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
}


public struct EbpPlanes {
    public var w: Int
    public var h: Int
    public var p: [[UInt16]]

    public init(w: Int, h: Int) {
        self.w = w
        self.h = h
        self.p = (0..<3).map { _ in [UInt16](repeating: 0, count: w * h) }
    }

    public init(w: Int, h: Int, p: [[UInt16]]) {
        self.w = w
        self.h = h
        self.p = p
    }
}

public struct EbpFPlanes {
    public var w: Int
    public var h: Int
    public var p: [[Float]]

    public init(w: Int, h: Int) {
        self.w = w
        self.h = h
        self.p = (0..<3).map { _ in [Float](repeating: 0, count: w * h) }
    }

    public init(w: Int, h: Int, p: [[Float]]) {
        self.w = w
        self.h = h
        self.p = p
    }
}

public struct GainInfo: Equatable {
    public var lo: [Int32]
    public var hi: [Int32]
    public var lo2: Int32
    public var hi2: Int32
    public var k1: Double
    public var p: Double
    public var off: [Int32]
    public var s: [Double]
    public var knee: [Double]?

    public init(lo: [Int32], hi: [Int32], lo2: Int32, hi2: Int32, k1: Double, p: Double, off: [Int32], s: [Double], knee: [Double]? = nil) {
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

public enum EbpGamma {
    case auto(cap: Double)
    case fixed(Double)
}

public struct GammaEstimate {
    public var gamma: Double
    public var mean: Double
    public var median: Int32

    public init(gamma: Double, mean: Double, median: Int32) {
        self.gamma = gamma
        self.mean = mean
        self.median = median
    }
}

public struct HqParams {
    public var gain: GainInfo
    public var gamma: Double
    public var nv: Double
    public var bpMean: Double

    public init(gain: GainInfo, gamma: Double, nv: Double, bpMean: Double) {
        self.gain = gain
        self.gamma = gamma
        self.nv = nv
        self.bpMean = bpMean
    }
}

public struct HqOptions {
    public var lossModel: Bool
    public var noiseFilter: Bool

    public init(lossModel: Bool = true, noiseFilter: Bool = true) {
        self.lossModel = lossModel
        self.noiseFilter = noiseFilter
    }
}


public struct ICCLink {
    public let inp: [[Double]]
    public let clut: Table3D
    public let outp: [[Double]]

    public init(inp: [[Double]], clut: Table3D, outp: [[Double]]) {
        self.inp = inp
        self.clut = clut
        self.outp = outp
    }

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

    private static let cacheLock = NSLock()
    private static var linkCache: [String: (mtime: Date?, link: ICCLink)] = [:]

    public static func read(url: URL) throws -> ICCLink {
        let key = url.standardizedFileURL.path
        let mtime = (try? FileManager.default.attributesOfItem(atPath: key)[.modificationDate]) as? Date
        cacheLock.lock()
        if let hit = linkCache[key], hit.mtime == mtime {
            cacheLock.unlock()
            return hit.link
        }
        cacheLock.unlock()
        let d = try Data(contentsOf: url)
        let parsed = try parse(d, source: url.path)
        cacheLock.lock()
        if linkCache.count >= 24 { linkCache.removeAll() }
        linkCache[key] = (mtime: mtime, link: parsed)
        cacheLock.unlock()
        return parsed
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
    public static func interpPtr(_ x: Float, _ fp: UnsafePointer<Double>, _ nm1: Int) -> Float {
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


public struct SlidePath {
    public let posMatrix: Matrix3x10
    public let lut: [Float]
    public let link: ICCLink
    public let romm: Table3D

    public init(posMatrix: Matrix3x10, lut: [Float], link: ICCLink, romm: Table3D) {
        self.posMatrix = posMatrix
        self.lut = lut
        self.link = link
        self.romm = romm
    }

    public static func load(posMatrix: Matrix3x10, profilesDir: URL) throws -> SlidePath {
        let link = try ICCLink.read(url: profilesDir.appendingPathComponent("ColRevLut1.pf"))
        let rommData = try PakonImageResources.loadData("romm.srgb52.u8")
        let romm = try Table3D.fromU8(n: 52, bytes: rommData)
        return SlidePath(posMatrix: posMatrix, lut: Colour.cachedC41Lut, link: link, romm: romm)
    }
}


public enum ICE {
    public static let m: Double = 65535.0
    public static let mf: Float = 65535.0
    private static let tau: Float = 8847.23
    private static let slopeLimit: Float = 0.2
    private static let wFloor: Float = 0.02
    private static let bAnchor: Double = 0.98
    private static let phiAnchor: Double = 0.065
    private static let min3Dpi: UInt32 = 550
    public static let alpha: [Double] = [0.015, 0.015, 0.025]
    public static let pakonMetering: Double = 0.985

    public static let theta: Double = 1.0
    public static let gamma: Float = 1.1
    private static let ditherBand: (Double, Double) = (0.01, 0.99)
    private static let contrastDpi: UInt32 = 1600
    private static let ramp: Double = -960.42
    public static let coeffA: [[(Double, Double)]] = [
        [(1.210, 1.090), (1.170, 1.080), (1.040, 0.960)],
        [(1.230, 1.130), (1.140, 1.050), (0.930, 0.840)],
        [(1.130, 1.040), (1.080, 1.020), (0.970, 0.890)],
    ]
    public static let detailGain: Float = 1.25

    public static let level0: [(Int, Int, Int)] = [(-4, -2, 2), (-3, -3, 3), (-2, -4, 4), (-1, -4, 4), (0, -4, 4), (1, -4, 4), (2, -4, 4), (3, -3, 3), (4, -2, 2)]
    public static let level1: [(Int, Int, Int)] = [(-2, -1, 1), (-1, -2, 2), (0, -2, 2), (1, -2, 2), (2, -1, 1)]

    public static func pakonDpi(width: Int) -> UInt32 {
        UInt32(roundTiesEven(Double(width) / (24.0 / 25.4)))
    }

    @inline(__always)
    public static func density(_ v: Float) -> Float {
        log2(v + 1.0) * (mf / 16.0)
    }

    @inline(__always)
    public static func fromDensity(_ d: Float) -> Float {
        min(max(exp2(d * Float(16.0 / m)) - 1.0, 0.0), mf)
    }

    private static func anchor(_ fraction: Double) -> Double {
        Double(Int64(m * fraction))
    }

    private static func densityF(_ v: Double) -> Double {
        Double(density(Float(v)))
    }

    public static func reduce4(_ a: PlaneF32) -> PlaneF32 {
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

    public static func calibrate(red: PlaneF32, ir: PlaneF32) -> (Double, Double)? {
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

    public struct IceParams {
        public let c: Double
        public let irRef: Double
        public let theta: Double
        public let rampBias: Double
        public let rampS: Double
        public let phi: Double
        public let eta: (Double, Double)
        public let min3: Bool
        public let crossBeta: Bool
        public let colExtra: [Float]

        public init(cal: (Double, Double), dpi: UInt32, metering: Double, colNoise: [Float]) {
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
        public func weight(_ g: Float) -> Float {
            min(max(1.0 + (Float(rampBias) - g) * Float(rampS), ICE.wFloor), 1.0)
        }
    }
}

