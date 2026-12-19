import Foundation
import CoreGraphics
import PakonScan

public struct LiveConfig {
    public var rowSamples: Int
    public var irLane: Bool
    public var isNegative: Bool
    public var grey: Bool
    public var flatDark: [[Float]]
    public var flatGain: [[Float]]
    public var negMatrix: Matrix3x10?

    public init(
        rowSamples: Int = 0,
        irLane: Bool = false,
        isNegative: Bool = true,
        grey: Bool = false,
        flatDark: [[Float]] = [],
        flatGain: [[Float]] = [],
        negMatrix: Matrix3x10? = nil
    ) {
        self.rowSamples = rowSamples
        self.irLane = irLane
        self.isNegative = isNegative
        self.grey = grey
        self.flatDark = flatDark
        self.flatGain = flatGain
        self.negMatrix = negMatrix
    }
}

public final class LiveStrip: LiveTap, @unchecked Sendable {
    public static let targetHeight = 200
    public static let maxCols = 2800
    private static let autoDetectMinBytes = 800 * 1024
    private static let maxDetectSamples = 4_000_000
    private static let maxDetectBytes = maxDetectSamples * 2

    private static let cachedRpdTable: Table3D = {
        let data = try! PakonImageResources.loadData("rpd.srgb52.u8")
        return try! Table3D.fromU8(n: 52, bytes: data)
    }()

    private static let balanceCacheInterval: UInt64 = 8

    private let lock = NSLock()
    private var cfg: LiveConfig
    private var autoDetect = false
    private var detectBytesSeen = 0
    private var nextDetectBytes = autoDetectMinBytes
    private var width = 0
    private var ds = 1
    private var h = 0
    private var pending = Data()
    private var markerLocked = false
    private var marker = 0
    private var markerBuf: [UInt16] = []
    private var lag: [Int] = [0, 0, 0]
    private var maxLag = 0
    private var histCap = 1
    private var histBuf: [UInt16] = []
    private var histWrite = 0
    private var histCount = 0
    private var flatDarkFlat: [Float] = []
    private var flatGainFlat: [Float] = []
    private var regRowIdx = 0
    private var ring: [UInt16] = []
    private var head = 0
    private var filled = 0
    private var _seq: UInt64 = 0
    private var geometryGen: UInt64 = 0
    private var cachedBalance: Balance?
    private var cachedBalanceSeq: UInt64 = 0

    public var seq: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _seq
    }

    public init(config: LiveConfig = LiveConfig()) {
        self.cfg = config
        if config.rowSamples > 0 {
            initGeometry()
        }
    }

    public static func auto(isNegative: Bool, grey: Bool) -> LiveStrip {
        let s = LiveStrip(config: LiveConfig(isNegative: isNegative, grey: grey))
        s.autoDetect = true
        return s
    }

    public func configure(_ info: LiveInfo) {
        lock.lock()
        defer { lock.unlock() }
        var dark: [[Float]] = []
        var gain: [[Float]] = []
        let lp = info.cal.linePx
        if lp > 0, info.cal.dark.count >= 3 * lp, info.cal.bright.count >= 3 * lp {
            let d3 = (0..<3).map { c in Array(info.cal.dark[(c * lp)..<((c + 1) * lp)]) }
            let b3 = (0..<3).map { c in Array(info.cal.bright[(c * lp)..<((c + 1) * lp)]) }
            let fj = FlatJson(
                line_px: lp,
                px0: info.cal.px0,
                black_px: info.cal.blackPx,
                dark: d3,
                bright: b3,
                film: info.film.name,
                duties: info.cal.duty.map(Double.init),
                scan_duties: info.scanDuty.map(Double.init),
                row_samples: info.rowSamples,
                ir_lane: info.ir
            )
            if let ff = try? Flat.loadFlatField(fj, width: info.width) {
                dark = (0..<info.width).map { x in [ff.dark[3 * x], ff.dark[3 * x + 1], ff.dark[3 * x + 2]] }
                gain = (0..<info.width).map { x in [ff.gain[3 * x], ff.gain[3 * x + 1], ff.gain[3 * x + 2]] }
            }
        }
        let negMat = cfg.negMatrix
        cfg = LiveConfig(
            rowSamples: info.rowSamples,
            irLane: info.ir,
            isNegative: info.film.isNegative,
            grey: info.film.isGrey,
            flatDark: dark,
            flatGain: gain,
            negMatrix: negMat
        )
        autoDetect = false
        detectBytesSeen = 0
        nextDetectBytes = Self.autoDetectMinBytes
        pending.removeAll(keepingCapacity: true)
        initGeometry()
    }

    private func initGeometry() {
        let blocks = cfg.irLane ? 4 : 3
        let w = cfg.rowSamples / blocks
        guard w > 0 else { return }
        let dStep = max(1, Int(roundTiesEven(Double(w) / Double(Self.targetHeight))))
        let hh = max(1, w / dStep)
        let leads = Decode.trilinearLeads(width: w)
        let gm = max(0, max(leads.g, leads.b))
        let glo = min(0, min(leads.g, leads.b))
        width = w
        ds = dStep
        h = hh
        maxLag = gm - glo
        lag = [gm, gm - leads.g, gm - leads.b]
        histCap = maxLag + 1
        histBuf = [UInt16](repeating: 0, count: histCap * cfg.rowSamples)
        histWrite = 0
        histCount = 0
        markerBuf.removeAll(keepingCapacity: false)
        if cfg.flatDark.count == w && cfg.flatGain.count == w {
            var df = [Float]()
            var gf = [Float]()
            df.reserveCapacity(w * 3)
            gf.reserveCapacity(w * 3)
            for x in 0..<w {
                let d = cfg.flatDark[x]
                let g = cfg.flatGain[x]
                df.append(d[0]); df.append(d[1]); df.append(d[2])
                gf.append(g[0]); gf.append(g[1]); gf.append(g[2])
            }
            flatDarkFlat = df
            flatGainFlat = gf
        } else {
            flatDarkFlat = []
            flatGainFlat = []
        }
        ring = [UInt16](repeating: 0, count: Self.maxCols * hh * 3)
        head = 0
        filled = 0
        regRowIdx = 0
        markerLocked = false
        marker = 0
        cachedBalance = nil
        cachedBalanceSeq = 0
        geometryGen &+= 1
    }

    public func push(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        if cfg.rowSamples == 0 {
            guard autoDetect else {
                pending.removeAll(keepingCapacity: false)
                return
            }
            pending.append(chunk)
            detectBytesSeen += chunk.count
            if pending.count > Self.maxDetectBytes {
                let drop = ((pending.count - Self.maxDetectBytes) + 1) & ~1
                pending = Data(pending.dropFirst(drop))
            }
            if detectBytesSeen >= nextDetectBytes && pending.count >= 2 {
                let totalSamples = pending.count / 2
                let sampleCount = min(totalSamples, Self.maxDetectSamples)
                let byteOffset = (totalSamples - sampleCount) * 2
                var samples = [UInt16](unsafeUninitializedCapacity: sampleCount) { _, initializedCount in
                    initializedCount = sampleCount
                }
                pending.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    samples.withUnsafeMutableBytes { dst in
                        if let dstBase = dst.baseAddress {
                            memcpy(dstBase, base.advanced(by: byteOffset), sampleCount * 2)
                        }
                    }
                }
                if let layout = samples.withUnsafeBufferPointer({ Decode.detectRowLayout($0) }) {
                    cfg.rowSamples = layout.rowSamples
                    cfg.irLane = layout.irLane
                    autoDetect = false
                    detectBytesSeen = 0
                    nextDetectBytes = Self.autoDetectMinBytes
                    initGeometry()
                } else {
                    nextDetectBytes = detectBytesSeen + Self.autoDetectMinBytes / 2
                    return
                }
            } else {
                return
            }
        } else {
            pending.append(chunk)
        }

        let rowBytes = cfg.rowSamples * 2
        guard rowBytes > 0, h > 0 else { return }
        let availRows = pending.count / rowBytes
        if availRows == 0 { return }

        let lw = cfg.rowSamples
        let consumeBytes = availRows * rowBytes

        if !markerLocked {
            let oldCount = markerBuf.count
            markerBuf.append(contentsOf: repeatElement(UInt16(0), count: availRows * lw))
            pending.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                markerBuf.withUnsafeMutableBytes { dst in
                    if let dstBase = dst.baseAddress {
                        memcpy(dstBase.advanced(by: oldCount * 2), base, consumeBytes)
                    }
                }
            }
            if consumeBytes == pending.count {
                pending.removeAll(keepingCapacity: true)
            } else {
                pending.removeFirst(consumeBytes)
            }

            let markerRows = markerBuf.count / lw
            if markerRows < min(16, max(4, availRows)) && markerRows < 16 {
                return
            }
            let mc = markerBuf.withUnsafeBufferPointer {
                Decode.markerColumn(samples: $0, lines: markerRows, rowSamples: lw, minFrac: 0.6, sampleRows: markerRows)
            }
            marker = mc ?? 0
            markerLocked = true
            let saved = markerBuf
            markerBuf.removeAll(keepingCapacity: false)
            saved.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                for r in 0..<markerRows {
                    pushRowBytes(base.advanced(by: r * rowBytes))
                }
            }
            return
        }

        pending.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for r in 0..<availRows {
                pushRowBytes(base.advanced(by: r * rowBytes))
            }
        }
        if consumeBytes == pending.count {
            pending.removeAll(keepingCapacity: true)
        } else {
            pending.removeFirst(consumeBytes)
        }
    }

    private func pushRowBytes(_ srcBytes: UnsafeRawPointer) {
        let lw = cfg.rowSamples
        let writeOff = histWrite * lw
        histBuf.withUnsafeMutableBytes { dst in
            if let dstBase = dst.baseAddress {
                memcpy(dstBase.advanced(by: writeOff * 2), srcBytes, lw * 2)
            }
        }
        histWrite += 1
        if histWrite == histCap { histWrite = 0 }
        if histCount < histCap {
            histCount += 1
            if histCount < histCap { return }
        }

        let baseRowIdx = regRowIdx
        regRowIdx += 1

        if baseRowIdx % ds == 0 {
            let hasFlat = flatDarkFlat.count == width * 3 && flatGainFlat.count == width * 3
            let dstOff = head * h * 3
            let row0Off = ((histWrite + lag[0]) % histCap) * lw
            let row1Off = ((histWrite + lag[1]) % histCap) * lw
            let row2Off = ((histWrite + lag[2]) % histCap) * lw

            for yPix in 0..<h {
                let x = yPix * ds
                if x >= width { break }
                let flippedY = h - 1 - yPix
                let outBase = dstOff + 3 * flippedY
                let i0 = (3 * x + marker) % lw
                let i1 = (3 * x + 1 + marker) % lw
                let i2 = (3 * x + 2 + marker) % lw
                var v0 = Float(histBuf[row0Off + i0])
                var v1 = Float(histBuf[row1Off + i1])
                var v2 = Float(histBuf[row2Off + i2])
                if hasFlat {
                    let fIdx = 3 * x
                    v0 = (v0 - flatDarkFlat[fIdx]) * flatGainFlat[fIdx] + rawBlack
                    v1 = (v1 - flatDarkFlat[fIdx + 1]) * flatGainFlat[fIdx + 1] + rawBlack
                    v2 = (v2 - flatDarkFlat[fIdx + 2]) * flatGainFlat[fIdx + 2] + rawBlack
                }
                ring[outBase] = UInt16(min(max(v0 + 0.5, 0), 65535))
                ring[outBase + 1] = UInt16(min(max(v1 + 0.5, 0), 65535))
                ring[outBase + 2] = UInt16(min(max(v2 + 0.5, 0), 65535))
            }

            head += 1
            if head == Self.maxCols { head = 0 }
            if filled < Self.maxCols { filled += 1 }
            _seq &+= 1
        }
    }

    private static func subsampleImage(_ rgb: ImageU16, strideR: Int, strideC: Int) -> ImageU16 {
        if strideR <= 1 && strideC <= 1 { return rgb }
        let outR = (rgb.rows + strideR - 1) / strideR
        let outC = (rgb.cols + strideC - 1) / strideC
        var out = ImageU16(rows: outR, cols: outC, channels: 3)
        for yr in 0..<outR {
            let srcRowOff = (yr * strideR) * rgb.cols * 3
            let dstRowOff = yr * outC * 3
            for xc in 0..<outC {
                let s = srcRowOff + (xc * strideC) * 3
                let d = dstRowOff + xc * 3
                out.data[d] = rgb.data[s]
                out.data[d + 1] = rgb.data[s + 1]
                out.data[d + 2] = rgb.data[s + 2]
            }
        }
        return out
    }

    private static func liveRpdBalance(rgb: ImageU16, matrix m: Matrix3x10, lut: [Float]) -> Balance {
        let sr = rgb.rows >= 16 ? 4 : 1
        let sc = rgb.cols >= 16 ? 4 : 1
        let sub = subsampleImage(rgb, strideR: sr, strideC: sc)
        let p = Colour.rpdImage(sub, m, lut)
        let d = BalanceEngine.measureDmin(rgb: sub, pct: 99.5, sat: 63000.0, nwin: max(1, min(12, sub.rows)), winRows: max(4, sub.rows / 6))
            .map { Float(UInt16($0)) }
        let baseT = Colour.rpd((d[0], d[1], d[2]), m, lut)
        let base = [baseT.0, baseT.1, baseT.2]
        let baseMean = Stats.mean3(base[0], base[1], base[2])

        let count = p.rows * p.cols
        var lums = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let s = 3 * i
            lums[i] = Stats.mean3(p.data[s], p.data[s + 1], p.data[s + 2])
        }
        var lCopy = lums
        let cut = max(Stats.percentile(&lCopy, 25.0), baseMean + 80.0)
        var k0: [Float] = [], k1: [Float] = [], k2: [Float] = []
        k0.reserveCapacity(count)
        k1.reserveCapacity(count)
        k2.reserveCapacity(count)
        for i in 0..<count {
            let s = 3 * i
            let mx = max(p.data[s], max(p.data[s + 1], p.data[s + 2]))
            if lums[i] > cut && mx < 4000.0 {
                k0.append(p.data[s]); k1.append(p.data[s + 1]); k2.append(p.data[s + 2])
            }
        }
        if k0.count < 64 { return Balance() }
        let med = [Stats.median(&k0), Stats.median(&k1), Stats.median(&k2)]
        let mm = Stats.mean3(med[0], med[1], med[2])
        let targetMm = min(max(mm, 1500.0), 1950.0)
        let baseTarget: Float = 450.0
        let hueStrength: Float = 0.85

        var gain = [Float](repeating: 1, count: 3)
        var offset = [Float](repeating: 0, count: 3)
        for c in 0..<3 {
            let target = targetMm + (1.0 - hueStrength) * (med[c] - mm)
            let span = max(med[c] - base[c], 150.0)
            gain[c] = min(max((target - baseTarget) / span, 0.4), 2.5)
            offset[c] = target - gain[c] * med[c]
        }
        return Balance(gain: gain, offset: offset)
    }

    public func snapshotU8() -> (image: ImageU8, seq: UInt64)? {
        lock.lock()
        let cols = filled
        let hh = h
        let curSeq = _seq
        let curGen = geometryGen
        if cols < 4 || hh == 0 {
            lock.unlock()
            return nil
        }
        var u16 = ImageU16(rows: hh, cols: cols, channels: 3)
        let startCol = filled < Self.maxCols ? 0 : head
        for x in 0..<cols {
            let ringCol = (startCol + x) % Self.maxCols
            let srcOff = ringCol * hh * 3
            for y in 0..<hh {
                let dstOff = (y * cols + x) * 3
                let s = srcOff + y * 3
                u16.data[dstOff] = ring[s]
                u16.data[dstOff + 1] = ring[s + 1]
                u16.data[dstOff + 2] = ring[s + 2]
            }
        }
        let isNeg = cfg.isNegative
        let isGrey = cfg.grey
        let negMat = cfg.negMatrix
        let reusableBal: Balance? = {
            guard let b = cachedBalance, curSeq &- cachedBalanceSeq < Self.balanceCacheInterval else { return nil }
            return b
        }()
        lock.unlock()

        let outU8: ImageU8
        if !isNeg {
            var u8 = ImageU8(rows: hh, cols: cols, channels: 3)
            for i in 0..<(hh * cols * 3) { u8.data[i] = UInt8(u16.data[i] >> 8) }
            outU8 = u8
        } else {
            let mat = negMat ?? Colour.psi24NegMatrixDefault()
            let lut = Colour.cachedC41Lut
            let bal: Balance
            if let b = reusableBal {
                bal = b
            } else {
                let computed = Self.liveRpdBalance(rgb: u16, matrix: mat, lut: lut)
                lock.lock()
                if geometryGen == curGen && (cachedBalance == nil || curSeq >= cachedBalanceSeq) {
                    cachedBalance = computed
                    cachedBalanceSeq = curSeq
                }
                lock.unlock()
                bal = computed
            }
            let rendered = Colour.renderOem(rgb: u16, matrix: mat, lut: lut, table: Self.cachedRpdTable, bal: bal, adj: nil, grey: isGrey)
            var u8 = ImageU8(rows: hh, cols: cols, channels: 3)
            for i in 0..<(hh * cols * 3) { u8.data[i] = UInt8(rendered.data[i] >> 8) }
            outU8 = u8
        }
        return (outU8, curSeq)
    }

    public func renderCGImage() -> (image: CGImage, seq: UInt64)? {
        guard let snap = snapshotU8(),
              let cg = Output.cgImage(fromRGB8: snap.image) else {
            return nil
        }
        return (cg, snap.seq)
    }
}
