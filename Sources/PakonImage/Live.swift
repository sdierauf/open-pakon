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
    private static let autoDetectMinBytes = 400 * 1024

    private static let cachedRpdTable: Table3D = {
        let data = try! PakonImageResources.loadData("rpd.srgb52.u8")
        return try! Table3D.fromU8(n: 52, bytes: data)
    }()

    private let lock = NSLock()
    private var cfg: LiveConfig
    private var autoDetect = false
    private var nextDetectBytes = autoDetectMinBytes
    private var width = 0
    private var ds = 1
    private var h = 0
    private var pending = Data()
    private var markerLocked = false
    private var marker = 0
    private var lag: [Int] = [0, 0, 0]
    private var maxLag = 0
    private var rowHistory: [[UInt16]] = []
    private var regRowIdx = 0
    private var ring: [UInt16] = []
    private var head = 0
    private var filled = 0
    public private(set) var seq: UInt64 = 0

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
        rowHistory.removeAll(keepingCapacity: true)
        ring = [UInt16](repeating: 0, count: Self.maxCols * hh * 3)
        head = 0
        filled = 0
        regRowIdx = 0
        markerLocked = false
        marker = 0
    }

    public func push(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        pending.append(chunk)
        if cfg.rowSamples == 0 {
            if autoDetect && pending.count >= nextDetectBytes {
                let sampleCount = pending.count / 2
                var samples = [UInt16](repeating: 0, count: sampleCount)
                pending.withUnsafeBytes { raw in
                    _ = samples.withUnsafeMutableBytes { dst in
                        memcpy(dst.baseAddress!, raw.baseAddress!, sampleCount * 2)
                    }
                }
                if let layout = samples.withUnsafeBufferPointer({ Decode.detectRowLayout($0) }) {
                    cfg.rowSamples = layout.rowSamples
                    cfg.irLane = layout.irLane
                    autoDetect = false
                    initGeometry()
                } else {
                    nextDetectBytes = pending.count + Self.autoDetectMinBytes / 2
                    return
                }
            } else {
                return
            }
        }

        let rowBytes = cfg.rowSamples * 2
        guard rowBytes > 0, h > 0 else { return }
        let availRows = pending.count / rowBytes
        if availRows == 0 { return }

        let lw = cfg.rowSamples
        var rows: [[UInt16]] = []
        rows.reserveCapacity(availRows)
        pending.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for r in 0..<availRows {
                var row = [UInt16](repeating: 0, count: lw)
                _ = row.withUnsafeMutableBytes { dst in
                    memcpy(dst.baseAddress!, base.advanced(by: r * rowBytes), rowBytes)
                }
                rows.append(row)
            }
        }
        pending.removeFirst(availRows * rowBytes)

        var startIdx = 0
        if !markerLocked {
            rowHistory.append(contentsOf: rows)
            if rowHistory.count < min(16, max(4, availRows)) && rowHistory.count < 16 {
                return
            }
            var flat = [UInt16]()
            flat.reserveCapacity(rowHistory.count * lw)
            for r in rowHistory { flat.append(contentsOf: r) }
            let mc = flat.withUnsafeBufferPointer {
                Decode.markerColumn(samples: $0, lines: rowHistory.count, rowSamples: lw, minFrac: 0.6, sampleRows: rowHistory.count)
            }
            marker = mc ?? 0
            markerLocked = true
            let allRows = rowHistory
            rowHistory.removeAll(keepingCapacity: true)
            for r in allRows { pushRow(r) }
            return
        }

        while startIdx < rows.count {
            pushRow(rows[startIdx])
            startIdx += 1
        }
    }

    private func pushRow(_ row: [UInt16]) {
        rowHistory.append(row)
        if rowHistory.count <= maxLag { return }
        let baseRowIdx = regRowIdx
        regRowIdx += 1

        if baseRowIdx % ds == 0 {
            let lw = cfg.rowSamples
            var colPixels = [UInt16](repeating: 0, count: h * 3)
            let hasFlat = cfg.flatDark.count == width && cfg.flatGain.count == width
            for yPix in 0..<h {
                let x = yPix * ds
                if x >= width { break }
                let flippedY = h - 1 - yPix
                for c in 0..<3 {
                    let histIdx = rowHistory.count - 1 - maxLag + lag[c]
                    let sampleRow = rowHistory[histIdx]
                    var v = Float(sampleRow[(3 * x + c + marker) % lw])
                    if hasFlat {
                        v = (v - cfg.flatDark[x][c]) * cfg.flatGain[x][c] + rawBlack
                    }
                    colPixels[3 * flippedY + c] = UInt16(min(max(v + 0.5, 0), 65535))
                }
            }

            let dstOff = head * h * 3
            for k in 0..<(h * 3) {
                ring[dstOff + k] = colPixels[k]
            }
            head = (head + 1) % Self.maxCols
            filled = min(filled + 1, Self.maxCols)
            seq &+= 1
        }
        rowHistory.removeFirst()
    }

    private static func liveRpdBalance(rgb: ImageU16, matrix m: Matrix3x10, lut: [Float]) -> Balance {
        let p = Colour.rpdImage(rgb, m, lut)
        let d = BalanceEngine.measureDmin(rgb: rgb, pct: 99.5, sat: 63000.0, nwin: max(1, min(12, rgb.rows)), winRows: max(16, rgb.rows / 6))
            .map { Float(UInt16($0)) }
        let baseT = Colour.rpd((d[0], d[1], d[2]), m, lut)
        let base = [baseT.0, baseT.1, baseT.2]
        let baseMean = Stats.mean3(base[0], base[1], base[2])

        let count = p.rows * p.cols
        let lums = (0..<count).map { i in Stats.mean3(p.data[3 * i], p.data[3 * i + 1], p.data[3 * i + 2]) }
        var lCopy = lums
        let cut = max(Stats.percentile(&lCopy, 25.0), baseMean + 80.0)
        var k0: [Float] = [], k1: [Float] = [], k2: [Float] = []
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
        let curSeq = seq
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
        lock.unlock()

        let outU8: ImageU8
        if !isNeg {
            var u8 = ImageU8(rows: hh, cols: cols, channels: 3)
            for i in 0..<(hh * cols * 3) { u8.data[i] = UInt8(u16.data[i] >> 8) }
            outU8 = u8
        } else {
            let mat = negMat ?? Colour.psi24NegMatrixDefault()
            let lut = Colour.cachedC41Lut
            let bal = Self.liveRpdBalance(rgb: u16, matrix: mat, lut: lut)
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
