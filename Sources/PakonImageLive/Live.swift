import Foundation
import CoreGraphics
import PakonProto
import PakonImageCore
import PakonImageDecode
import PakonImageColour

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

    private static var cachedRpdTable: Table3D? {
        try? ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52)
    }

    private static func balanceCacheInterval(forCols cols: Int) -> UInt64 {
        if cols < 64 { return 8 }
        if cols < 256 { return 24 }
        return 48
    }

    private struct LiveAnselCache {
        let id: UInt64
        let scpU: [[UInt16]]?
        let bal: Balance
    }

    private let lock = NSLock()
    private let renderLock = NSLock()
    private var cfg: LiveConfig
    private var autoDetect = false
    private var detectBytesSeen = 0
    private var nextDetectBytes = autoDetectMinBytes
    private var width = 0
    private var ds = 1
    private var h = 0
    private var pending = Data()
    private var markerLocked = false
    private var hasRealMarkers = false
    private var markerMissStreak = 0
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
    private var totalColsWritten: UInt64 = 0
    private var _seq: UInt64 = 0
    private var geometryGen: UInt64 = 0
    private var cachedAnsel: LiveAnselCache?
    private var cachedAnselSeq: UInt64 = 0
    private var onUpdateHandler: (@Sendable (UInt64) -> Void)?

    // Guarded exclusively by renderLock (never acquired while holding `lock`).
    private var renderedCanvas: [UInt8] = []
    private var renderScratch: [UInt16] = []
    private var lastRenderedCols: Int = 0
    private var lastRenderedH: Int = 0
    private var lastRenderedTotal: UInt64 = 0
    private var lastRenderedGen: UInt64 = 0
    private var lastRenderedAnselID: UInt64 = 0
    private var nextAnselID: UInt64 = 1

    public var seq: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _seq
    }

    public func setOnUpdate(_ handler: (@Sendable (UInt64) -> Void)?) {
        lock.lock()
        onUpdateHandler = handler
        lock.unlock()
    }

    public init(config: LiveConfig = LiveConfig()) {
        self.cfg = config
        if config.rowSamples > 0 {
            initGeometry()
        }
    }

    public static func auto(isNegative: Bool, grey: Bool, negMatrix: Matrix3x10? = nil) -> LiveStrip {
        let s = LiveStrip(config: LiveConfig(isNegative: isNegative, grey: grey, negMatrix: negMatrix))
        s.autoDetect = true
        return s
    }

    public func setNegMatrix(_ matrix: Matrix3x10?) {
        lock.lock()
        cfg.negMatrix = matrix
        cachedAnsel = nil
        cachedAnselSeq = 0
        geometryGen &+= 1
        lock.unlock()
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
        totalColsWritten = 0
        regRowIdx = 0
        markerLocked = false
        hasRealMarkers = false
        markerMissStreak = 0
        cachedAnsel = nil
        cachedAnselSeq = 0
        geometryGen &+= 1
    }

    public func push(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        var unlocked = false
        defer {
            if !unlocked {
                lock.unlock()
            }
        }
        let prevSeq = _seq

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

        if !markerLocked {
            guard availRows >= 8 else { return }
            let tailRows = min(availRows, 16)
            let tailStart = availRows - tailRows
            let tailByteOffset = tailStart * rowBytes
            let tailSamples = tailRows * lw
            var probe = [UInt16](unsafeUninitializedCapacity: tailSamples) { _, initializedCount in
                initializedCount = tailSamples
            }
            pending.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                probe.withUnsafeMutableBytes { dst in
                    if let dstBase = dst.baseAddress {
                        memcpy(dstBase, base.advanced(by: tailByteOffset), tailSamples * 2)
                    }
                }
            }
            if let mc = probe.withUnsafeBufferPointer({
                Decode.markerColumn(samples: $0, lines: tailRows, rowSamples: lw, minFrac: 0.6, sampleRows: tailRows)
            }) {
                let drop = tailByteOffset + mc * 2
                if drop >= pending.count {
                    pending.removeAll(keepingCapacity: true)
                } else if drop > 0 {
                    pending.removeSubrange(pending.startIndex..<(pending.startIndex + drop))
                }
                markerLocked = true
                hasRealMarkers = true
                markerMissStreak = 0
            } else {
                var whiteCount = 0
                let step = max(1, tailSamples / 4096)
                var checked = 0
                var i = 0
                while i < tailSamples {
                    if probe[i] > 50000 { whiteCount += 1 }
                    checked += 1
                    i += step
                }
                let isWhiteLeader = checked > 0 && whiteCount * 100 >= checked * 80
                if isWhiteLeader {
                    let drop = tailStart * rowBytes
                    if drop > 0 {
                        pending.removeSubrange(pending.startIndex..<(pending.startIndex + drop))
                    }
                    return
                }
                if availRows >= 32 {
                    markerLocked = true
                    hasRealMarkers = false
                    markerMissStreak = 0
                } else {
                    return
                }
            }
        }

        // Consume byte-aligned rows from pending, resyncing if real markers slip.
        var cursor = 0
        let totalBytes = pending.count
        while totalBytes - cursor >= rowBytes {
            if hasRealMarkers {
                let word0: UInt16 = pending.withUnsafeBytes { raw in
                    guard raw.baseAddress != nil else { return 0 }
                    return raw.loadUnaligned(fromByteOffset: cursor, as: UInt16.self).littleEndian
                }
                if (word0 & 1) == 1 {
                    markerMissStreak = 0
                } else {
                    markerMissStreak += 1
                    if markerMissStreak >= 4 {
                        let remRows = (totalBytes - cursor) / rowBytes
                        if remRows < 8 {
                            break
                        }
                        let probeRows = min(remRows, 16)
                        let probeSamples = probeRows * lw
                        var probe = [UInt16](unsafeUninitializedCapacity: probeSamples) { _, initializedCount in
                            initializedCount = probeSamples
                        }
                        pending.withUnsafeBytes { raw in
                            guard let base = raw.baseAddress else { return }
                            probe.withUnsafeMutableBytes { dst in
                                if let dstBase = dst.baseAddress {
                                    memcpy(dstBase, base.advanced(by: cursor), probeSamples * 2)
                                }
                            }
                        }
                        if let newMc = probe.withUnsafeBufferPointer({
                            Decode.markerColumn(samples: $0, lines: probeRows, rowSamples: lw, minFrac: 0.6, sampleRows: probeRows)
                        }), newMc != 0 {
                            cursor += newMc * 2
                            histCount = 0
                            markerMissStreak = 0
                            continue
                        }
                    }
                }
            }
            pending.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                pushRowBytes(base.advanced(by: cursor))
            }
            cursor += rowBytes
        }
        if cursor >= pending.count {
            pending.removeAll(keepingCapacity: true)
        } else if cursor > 0 {
            pending.removeSubrange(pending.startIndex..<(pending.startIndex + cursor))
        }

        let callback: ((@Sendable (UInt64) -> Void), UInt64)?
        if _seq != prevSeq && filled >= 4, let handler = onUpdateHandler {
            callback = (handler, _seq)
        } else {
            callback = nil
        }
        unlocked = true
        lock.unlock()
        if let (handler, newSeq) = callback {
            handler(newSeq)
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
                let i0 = 3 * x
                let i1 = i0 + 1
                let i2 = i0 + 2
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
            totalColsWritten &+= 1
            _seq &+= 1
        }
    }

    public func snapshotU8() -> (image: ImageU8, seq: UInt64)? {
        renderLock.lock()
        defer { renderLock.unlock() }
        guard let state = updateRenderedCanvasLocked() else { return nil }
        return (makeImageU8FromCanvas(hh: state.hh, cols: state.cols), state.seq)
    }

    private func runRowWork(rows: Int, workPixels: Int, _ body: (Range<Int>) -> Void) {
        if workPixels < 16_384 {
            body(0..<rows)
        } else {
            parallelRowRanges(rows, body)
        }
    }

    private func renderOemScpSlice(
        rgb: ImageU16,
        matrix: Matrix3x10,
        lut: [Float],
        ansel: LiveAnselCache,
        grey: Bool,
        slicePixels: Int
    ) -> ImageU16 {
        let run: () -> ImageU16 = {
            guard let table = Self.cachedRpdTable else { return rgb }
            return Colour.renderOemScp(
                rgb: rgb,
                matrix: matrix,
                lut: lut,
                table: table,
                scpU: ansel.scpU,
                bal: ansel.bal,
                grey: grey,
                preferGPU: true
            )
        }
        return slicePixels < 16_384 ? ParallelContext.withOuterParallelism(run) : run()
    }

    private func updateRenderedCanvasLocked() -> (hh: Int, cols: Int, seq: UInt64)? {
        var minScratchSamples = Self.maxCols * max(lastRenderedH, Self.targetHeight) * 3
        let cols: Int
        let hh: Int
        let curSeq: UInt64
        let curGen: UInt64
        let curTotal: UInt64
        let isNeg: Bool
        let isGrey: Bool
        let negMat: Matrix3x10?
        let reusableAnsel: LiveAnselCache?
        let isIncremental: Bool
        let copyCols: Int
        let colStride: Int

        while true {
            if renderScratch.count < minScratchSamples {
                renderScratch = [UInt16](unsafeUninitializedCapacity: minScratchSamples) { _, initializedCount in
                    initializedCount = minScratchSamples
                }
            }

            lock.lock()
            let curCols = filled
            let curH = h
            let seqNow = _seq
            let genNow = geometryGen
            let totalNow = totalColsWritten
            if curCols < 4 || curH == 0 {
                lock.unlock()
                return nil
            }
            let negNow = cfg.isNegative
            let greyNow = cfg.grey
            let matNow = cfg.negMatrix
            let cacheInterval = Self.balanceCacheInterval(forCols: curCols)
            let anselNow: LiveAnselCache? = {
                guard negNow, let a = cachedAnsel, seqNow &- cachedAnselSeq < cacheInterval else { return nil }
                return a
            }()

            let delta64 = totalNow &- lastRenderedTotal
            let canReuseCanvas = genNow == lastRenderedGen
                && curH == lastRenderedH
                && lastRenderedCols > 0
                && renderedCanvas.count == curH * Self.maxCols * 3

            if canReuseCanvas,
               delta64 == 0,
               lastRenderedCols == curCols,
               (!negNow || anselNow?.id == lastRenderedAnselID) {
                lock.unlock()
                return (hh: curH, cols: curCols, seq: seqNow)
            }

            let incrementalNow: Bool
            if canReuseCanvas, delta64 > 0, delta64 < UInt64(curCols) {
                if negNow {
                    incrementalNow = anselNow != nil && anselNow!.id == lastRenderedAnselID
                } else {
                    incrementalNow = lastRenderedAnselID == 0
                }
            } else {
                incrementalNow = false
            }

            let copyCount = incrementalNow ? Int(delta64) : curCols
            let stride = curH * 3
            let totalSamples = copyCount * stride
            if totalSamples > renderScratch.count {
                minScratchSamples = Self.maxCols * stride
                lock.unlock()
                continue
            }

            let oldestCol = filled < Self.maxCols ? 0 : head
            let startCol = (oldestCol + (curCols - copyCount)) % Self.maxCols
            let firstCols = min(copyCount, Self.maxCols - startCol)
            let secondCols = copyCount - firstCols
            ring.withUnsafeBufferPointer { src in
                renderScratch.withUnsafeMutableBufferPointer { dst in
                    guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                    let firstSamples = firstCols * stride
                    memcpy(dBase, sBase.advanced(by: startCol * stride), firstSamples * MemoryLayout<UInt16>.stride)
                    if secondCols > 0 {
                        let secondSamples = secondCols * stride
                        memcpy(dBase.advanced(by: firstSamples), sBase, secondSamples * MemoryLayout<UInt16>.stride)
                    }
                }
            }
            lock.unlock()

            cols = curCols
            hh = curH
            curSeq = seqNow
            curGen = genNow
            curTotal = totalNow
            isNeg = negNow
            isGrey = greyNow
            negMat = matNow
            reusableAnsel = anselNow
            isIncremental = incrementalNow
            copyCols = copyCount
            colStride = stride
            break
        }

        let slicePixels = copyCols * hh
        var u16 = ImageU16(uninitializedRows: hh, cols: copyCols, channels: 3)
        renderScratch.withUnsafeBufferPointer { src in
            u16.data.withUnsafeMutableBufferPointer { dst in
                guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                let rowStride = copyCols * 3
                runRowWork(rows: hh, workPixels: slicePixels) { yRange in
                    for y in yRange {
                        let sRowOff = y * 3
                        let dRowOff = y * rowStride
                        for x in 0..<copyCols {
                            let s = sRowOff + x * colStride
                            let d = dRowOff + x * 3
                            dBase[d] = sBase[s]
                            dBase[d + 1] = sBase[s + 1]
                            dBase[d + 2] = sBase[s + 2]
                        }
                    }
                }
            }
        }

        if isIncremental {
            let rendered: ImageU16
            let anselID: UInt64
            if isNeg, let ansel = reusableAnsel {
                let mat = negMat ?? Colour.psi24NegMatrixDefault()
                let lut = Colour.cachedC41Lut
                rendered = renderOemScpSlice(
                    rgb: u16,
                    matrix: mat,
                    lut: lut,
                    ansel: ansel,
                    grey: isGrey,
                    slicePixels: slicePixels
                )
                anselID = ansel.id
            } else {
                rendered = u16
                anselID = 0
            }
            let delta = copyCols
            let newCols = min(lastRenderedCols + delta, Self.maxCols)
            let dropCols = max(0, lastRenderedCols + delta - Self.maxCols)
            let keepCols = lastRenderedCols - dropCols
            let deltaRowWords = delta * 3
            let dstRowStride = Self.maxCols * 3
            let dropBytes = dropCols * 3
            let keepBytes = keepCols * 3
            let canvasWorkPixels = (dropBytes > 0 ? newCols : delta) * hh
            rendered.data.withUnsafeBufferPointer { sBuf in
                renderedCanvas.withUnsafeMutableBufferPointer { dBuf in
                    guard let sBase = sBuf.baseAddress, let dBase = dBuf.baseAddress else { return }
                    runRowWork(rows: hh, workPixels: canvasWorkPixels) { yRange in
                        for y in yRange {
                            let dRow = dBase.advanced(by: y * dstRowStride)
                            if dropBytes > 0 && keepBytes > 0 {
                                memmove(dRow, dRow.advanced(by: dropBytes), keepBytes)
                            }
                            let sRow = sBase.advanced(by: y * deltaRowWords)
                            let dTail = dRow.advanced(by: keepBytes)
                            for i in 0..<deltaRowWords {
                                dTail[i] = UInt8(truncatingIfNeeded: sRow[i] >> 8)
                            }
                        }
                    }
                }
            }
            lastRenderedCols = newCols
            lastRenderedH = hh
            lastRenderedTotal = curTotal
            lastRenderedGen = curGen
            lastRenderedAnselID = anselID
            return (hh: hh, cols: newCols, seq: curSeq)
        }

        let rendered: ImageU16
        let anselID: UInt64
        if !isNeg {
            rendered = u16
            anselID = 0
        } else {
            let mat = negMat ?? Colour.psi24NegMatrixDefault()
            let lut = Colour.cachedC41Lut
            let ansel: LiveAnselCache
            if let a = reusableAnsel {
                ansel = a
            } else {
                let sb = BalanceEngine.nativeSceneBalance(crops: [u16], matrix: mat, lut: lut, premium: false)
                let bal = sb.shifts?.first.map { Balance(gain: [1, 1, 1], offset: $0) } ?? Balance()
                let newID = nextAnselID
                nextAnselID &+= 1
                if nextAnselID == 0 { nextAnselID = 1 }
                let computed = LiveAnselCache(id: newID, scpU: sb.scpLuts, bal: bal)
                lock.lock()
                if geometryGen == curGen && (cachedAnsel == nil || curSeq >= cachedAnselSeq) {
                    cachedAnsel = computed
                    cachedAnselSeq = curSeq
                }
                lock.unlock()
                ansel = computed
            }
            rendered = renderOemScpSlice(
                rgb: u16,
                matrix: mat,
                lut: lut,
                ansel: ansel,
                grey: isGrey,
                slicePixels: slicePixels
            )
            anselID = ansel.id
        }

        let canvasCount = hh * Self.maxCols * 3
        if renderedCanvas.count != canvasCount {
            renderedCanvas = [UInt8](repeating: 0, count: canvasCount)
        }
        let srcRowStride = cols * 3
        let dstRowStride = Self.maxCols * 3
        rendered.data.withUnsafeBufferPointer { sBuf in
            renderedCanvas.withUnsafeMutableBufferPointer { dBuf in
                guard let sBase = sBuf.baseAddress, let dBase = dBuf.baseAddress else { return }
                runRowWork(rows: hh, workPixels: cols * hh) { yRange in
                    for y in yRange {
                        let sRow = sBase.advanced(by: y * srcRowStride)
                        let dRow = dBase.advanced(by: y * dstRowStride)
                        for i in 0..<srcRowStride {
                            dRow[i] = UInt8(truncatingIfNeeded: sRow[i] >> 8)
                        }
                    }
                }
            }
        }
        lastRenderedCols = cols
        lastRenderedH = hh
        lastRenderedTotal = curTotal
        lastRenderedGen = curGen
        lastRenderedAnselID = anselID
        return (hh: hh, cols: cols, seq: curSeq)
    }

    private func makeImageU8FromCanvas(hh: Int, cols: Int) -> ImageU8 {
        if cols == Self.maxCols {
            return ImageU8(rows: hh, cols: cols, channels: 3, data: renderedCanvas)
        }
        var out = ImageU8(uninitializedRows: hh, cols: cols, channels: 3)
        let canvasStride = Self.maxCols * 3
        let outStride = cols * 3
        renderedCanvas.withUnsafeBufferPointer { src in
            out.data.withUnsafeMutableBufferPointer { dst in
                guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                for y in 0..<hh {
                    memcpy(dBase.advanced(by: y * outStride), sBase.advanced(by: y * canvasStride), outStride)
                }
            }
        }
        return out
    }

    private func makeCGImageFromCanvas(hh: Int, cols: Int) -> CGImage? {
        guard cols > 0, hh > 0 else { return nil }
        let outStride = cols * 3
        let byteCount = hh * outStride
        guard let mutable = NSMutableData(length: byteCount) else { return nil }
        let dBase = mutable.mutableBytes.assumingMemoryBound(to: UInt8.self)
        let canvasStride = Self.maxCols * 3
        renderedCanvas.withUnsafeBufferPointer { src in
            guard let sBase = src.baseAddress else { return }
            if cols == Self.maxCols {
                memcpy(dBase, sBase, byteCount)
            } else {
                for y in 0..<hh {
                    memcpy(dBase.advanced(by: y * outStride), sBase.advanced(by: y * canvasStride), outStride)
                }
            }
        }
        guard let provider = CGDataProvider(data: mutable as CFData) else { return nil }
        return CGImage(
            width: cols,
            height: hh,
            bitsPerComponent: 8,
            bitsPerPixel: 24,
            bytesPerRow: outStride,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    public func renderCGImage() -> (image: CGImage, seq: UInt64)? {
        renderLock.lock()
        defer { renderLock.unlock() }
        guard let state = updateRenderedCanvasLocked(),
              let cg = makeCGImageFromCanvas(hh: state.hh, cols: state.cols) else {
            return nil
        }
        return (cg, state.seq)
    }
}
