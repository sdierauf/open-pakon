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
    public static let targetHeight = 500
    public static let maxCols = 4800
    private static let autoDetectMinBytes = 800 * 1024
    private static let maxDetectSamples = 4_000_000
    private static let maxDetectBytes = maxDetectSamples * 2

    private enum ColKind: UInt8 {
        case content = 0
        case exposedWhite = 1
        case clearBlack = 2
    }

    private static var cachedRpdTable: Table3D? {
        try? ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52)
    }

    private static func balanceCacheInterval(forCols cols: Int, height h: Int) -> UInt64 {
        let scale = max(1.0, Double(h) / 200.0)
        if cols < Int(64.0 * scale) { return UInt64(max(1, Int((8.0 * scale).rounded()))) }
        if cols < Int(256.0 * scale) { return UInt64(max(1, Int((24.0 * scale).rounded()))) }
        if cols < Int(500.0 * scale) { return UInt64(max(1, Int((48.0 * scale).rounded()))) }
        return UInt64(max(1, Int((96.0 * scale).rounded())))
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
    private var flatGainFlat: [Float] = []
    private var flatBiasFlat: [Float] = []
    private var explicitSlideWhiteRef: Float? = nil
    private var slideWhiteRef: Float = 64000.0
    private var boxAccum: [Float] = []
    private var boxRowCount = 0
    private var ring: [UInt16] = []
    private var colKinds: [UInt8] = []
    private var head = 0
    private var filled = 0
    private var exposedWhiteInRing = 0
    private var contentInRing = 0
    private var trailingContentStreak = 0
    private var leaderTrimLocked = false
    private var didTrimLeader = false
    private var classifyNegMatrix: Matrix3x10 = Colour.psi24NegMatrixDefault()
    private var classifyCenterOff: (Float, Float, Float) = (0, 0, 0)
    private var totalColsWritten: UInt64 = 0
    private var _seq: UInt64 = 0
    private var geometryGen: UInt64 = 0
    private var cachedAnsel: LiveAnselCache?
    private var cachedAnselSeq: UInt64 = 0
    private var onUpdateHandler: (@Sendable (UInt64) -> Void)?

    // Guarded exclusively by renderLock (never acquired while holding `lock`).
    private var renderedCanvas: [UInt8] = []
    private var renderScratch: [UInt16] = []
    private var renderColKinds: [UInt8] = []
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
        updateClassifyMatrixLocked()
        if filled > 0 && cfg.isNegative {
            if !didTrimLeader {
                leaderTrimLocked = false
            }
            reclassifyRingLocked()
            maybeTrimExposedLeaderLocked()
        }
        cachedAnsel = nil
        cachedAnselSeq = 0
        geometryGen &+= 1
        lock.unlock()
    }

    private func reclassifyRingLocked() {
        let oldestCol = (head - filled + Self.maxCols) % Self.maxCols
        var whiteCount = 0
        var contentCount = 0
        var streak = 0
        for pos in 0..<filled {
            let idx = (oldestCol + pos) % Self.maxCols
            let kind = classifyColumnLocked(ringColIndex: idx)
            colKinds[idx] = kind.rawValue
            switch kind {
            case .exposedWhite:
                whiteCount += 1
                streak = 0
            case .content:
                contentCount += 1
                streak += 1
            case .clearBlack:
                streak = 0
            }
        }
        exposedWhiteInRing = whiteCount
        contentInRing = contentCount
        trailingContentStreak = streak
    }

    private func updateClassifyMatrixLocked() {
        let mat = cfg.negMatrix ?? Colour.psi24NegMatrixDefault()
        classifyNegMatrix = mat
        let m09 = mat[0][9]
        let m19 = mat[1][9]
        let m29 = mat[2][9]
        let mMean = (m09 + m19 + m29) * (1.0 / 3.0)
        classifyCenterOff = (mMean - m09, mMean - m19, mMean - m29)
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
        var configuredSlideRef: Float? = nil
        if !info.film.isNegative,
           !dark.isEmpty,
           info.cal.duty.count >= 3,
           info.scanDuty.count >= 3,
           info.cal.duty[0] > 0, info.cal.duty[1] > 0, info.cal.duty[2] > 0,
           info.scanDuty[0] > 0, info.scanDuty[1] > 0, info.scanDuty[2] > 0 {
            var refSum: Double = 0
            for c in 0..<3 {
                let ratio = min(Double(info.cal.duty[c]) / Double(info.scanDuty[c]), 1.0)
                refSum += Double(rawBlack) + 64000.0 * ratio
            }
            configuredSlideRef = max(Float(refSum / 3.0), 16000.0)
        }
        explicitSlideWhiteRef = configuredSlideRef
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
            var gf = [Float]()
            var bf = [Float]()
            gf.reserveCapacity(w * 3)
            bf.reserveCapacity(w * 3)
            for x in 0..<w {
                let d = cfg.flatDark[x]
                let g = cfg.flatGain[x]
                gf.append(g[0]); gf.append(g[1]); gf.append(g[2])
                bf.append(rawBlack - d[0] * g[0])
                bf.append(rawBlack - d[1] * g[1])
                bf.append(rawBlack - d[2] * g[2])
            }
            flatGainFlat = gf
            flatBiasFlat = bf
            if let explicit = explicitSlideWhiteRef {
                slideWhiteRef = explicit
            } else {
                // Estimate flat-fielded white level from the peak-illumination (minimum-gain)
                // interior pixel so CCD/diffuser vignetting does not inflate `slideWhiteRef`.
                let x0 = w / 10
                let x1 = max(x0 + 1, w - w / 10)
                var minRef: Float = 65535.0
                var foundRef = false
                for x in x0..<x1 {
                    let base = 3 * x
                    var pxSum: Float = 0
                    for c in 0..<3 {
                        pxSum += min(max(64000.0 * gf[base + c] + bf[base + c], 0.0), 65535.0)
                    }
                    let pxMean = pxSum * (1.0 / 3.0)
                    if pxMean < minRef {
                        minRef = pxMean
                        foundRef = true
                    }
                }
                slideWhiteRef = foundRef ? max(minRef, 16000.0) : 64000.0
            }
        } else {
            flatGainFlat = []
            flatBiasFlat = []
            slideWhiteRef = explicitSlideWhiteRef ?? 64000.0
        }
        boxAccum = dStep > 1 ? [Float](repeating: 0, count: hh * 3) : []
        boxRowCount = 0
        ring = [UInt16](repeating: 0, count: Self.maxCols * hh * 3)
        colKinds = [UInt8](repeating: ColKind.content.rawValue, count: Self.maxCols)
        head = 0
        filled = 0
        exposedWhiteInRing = 0
        contentInRing = 0
        trailingContentStreak = 0
        leaderTrimLocked = false
        didTrimLeader = false
        updateClassifyMatrixLocked()
        totalColsWritten = 0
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
                            resetBoxAccumLocked()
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

    private func resetBoxAccumLocked() {
        boxRowCount = 0
        if !boxAccum.isEmpty {
            boxAccum.withUnsafeMutableBufferPointer { buf in
                if let base = buf.baseAddress {
                    memset(base, 0, buf.count * MemoryLayout<Float>.stride)
                }
            }
        }
    }

    private func classifyColumnLocked(ringColIndex: Int) -> ColKind {
        let colOff = ringColIndex * h * 3
        let y0 = h / 10
        let y1 = max(y0 + 1, h - h / 10)
        let span = y1 - y0
        let step = max(1, span / 32)
        var total = 0
        var whiteCount = 0
        var blackCount = 0
        var openGateCount = 0

        if cfg.isNegative {
            let mat = classifyNegMatrix
            let lut = Colour.cachedC41Lut
            let cOff = classifyCenterOff
            let isGrey = cfg.grey
            var y = y0
            while y < y1 {
                let p = colOff + 3 * y
                let rpd = Colour.rpd((Float(ring[p]), Float(ring[p + 1]), Float(ring[p + 2])), mat, lut)
                let meanRpd = (rpd.0 + rpd.1 + rpd.2) * (1.0 / 3.0)
                if meanRpd >= 2150.0 {
                    if isGrey {
                        whiteCount += 1
                    } else {
                        let minCentered = min(rpd.0 + cOff.0, min(rpd.1 + cOff.1, rpd.2 + cOff.2))
                        if minCentered >= 1800.0 {
                            whiteCount += 1
                        }
                    }
                } else if meanRpd <= 850.0 {
                    blackCount += 1
                    if meanRpd <= 650.0 {
                        openGateCount += 1
                    }
                }
                total += 1
                y += step
            }
        } else {
            // Flat-fielded slide scans scale gain by calDuty / scanDuty (~0.7586 -> ~48,800 white ref).
            // On reversal film both open gate and exposed clear leader are bright white, so dark pixels
            // are opaque film/shadows (never open gate).
            let whiteMeanThresh = Int(slideWhiteRef * 0.90)
            let whiteMinThresh = Int(slideWhiteRef * 0.84)
            var y = y0
            while y < y1 {
                let p = colOff + 3 * y
                let r = Int(ring[p])
                let g = Int(ring[p + 1])
                let b = Int(ring[p + 2])
                let meanU16 = (r + g + b) / 3
                let minU16 = min(r, min(g, b))
                let maxU16 = max(r, max(g, b))
                if meanU16 >= whiteMeanThresh && minU16 >= whiteMinThresh {
                    whiteCount += 1
                } else if maxU16 <= 6000 {
                    blackCount += 1
                }
                total += 1
                y += step
            }
        }

        guard total > 0 else { return .content }
        if whiteCount * 100 >= total * 80 {
            return .exposedWhite
        }
        // Cut/tapered 35mm negative leader tongue: overwhelmingly pure open-gate + exposed-white
        // with no scene midtones. Classify <20% white as `.clearBlack` (never `.content`) so the
        // tapered tip ramp cannot trip `maxPreWhiteContent` before the full exposed leader arrives.
        if cfg.isNegative && (whiteCount + openGateCount) * 100 >= total * 85 {
            return whiteCount * 100 >= total * 20 ? .exposedWhite : .clearBlack
        }
        if blackCount * 100 >= total * 85 {
            return .clearBlack
        }
        return .content
    }

    private func maybeTrimExposedLeaderLocked() {
        guard !leaderTrimLocked else { return }
        let minWhiteToDrop = max(16, h / 12)
        let minContentCols = max(12, h / 25)
        let maxPreWhiteContent = minContentCols
        let lockContentCols = max(48, h / 3)
        let rebateMarginCols = max(8, h / 20)

        if exposedWhiteInRing < minWhiteToDrop {
            if contentInRing >= lockContentCols {
                leaderTrimLocked = true
            }
            return
        }

        guard trailingContentStreak >= minContentCols else { return }

        let oldestCol = (head - filled + Self.maxCols) % Self.maxCols
        var lastWhitePos = -1
        var whiteCount = 0
        for pos in 0..<filled {
            let idx = (oldestCol + pos) % Self.maxCols
            if colKinds[idx] == ColKind.exposedWhite.rawValue {
                lastWhitePos = pos
                whiteCount += 1
            }
        }
        guard lastWhitePos >= 0, whiteCount >= minWhiteToDrop else { return }

        var preWhiteContent = 0
        for pos in 0..<lastWhitePos {
            let idx = (oldestCol + pos) % Self.maxCols
            if colKinds[idx] == ColKind.content.rawValue {
                preWhiteContent += 1
            }
        }
        if preWhiteContent >= maxPreWhiteContent {
            leaderTrimLocked = true
            return
        }

        // Find the first real frame content after the exposed leader, skipping only a tiny
        // trilinear/edge fringe directly touching `lastWhitePos` when followed by a black rebate gap.
        let fringeMax = max(4, (maxLag + ds - 1) / ds + 2)
        var scanPos = lastWhitePos + 1
        if scanPos < filled && colKinds[(oldestCol + scanPos) % Self.maxCols] == ColKind.content.rawValue {
            var runEnd = scanPos
            while runEnd < filled && colKinds[(oldestCol + runEnd) % Self.maxCols] == ColKind.content.rawValue {
                runEnd += 1
            }
            if runEnd - scanPos <= fringeMax && runEnd < filled && colKinds[(oldestCol + runEnd) % Self.maxCols] == ColKind.clearBlack.rawValue {
                scanPos = runEnd
            }
        }
        var firstRealContentPos = filled - trailingContentStreak
        for pos in scanPos..<filled {
            let idx = (oldestCol + pos) % Self.maxCols
            if colKinds[idx] == ColKind.content.rawValue {
                firstRealContentPos = pos
                break
            }
        }

        let rawDrop = max(lastWhitePos + 1, firstRealContentPos - rebateMarginCols)
        let maxDrop = max(0, filled - minContentCols)
        let dropCount = min(rawDrop, maxDrop)
        guard dropCount > 0 else { return }

        for pos in 0..<dropCount {
            let idx = (oldestCol + pos) % Self.maxCols
            let k = colKinds[idx]
            if k == ColKind.exposedWhite.rawValue {
                exposedWhiteInRing -= 1
            } else if k == ColKind.content.rawValue {
                contentInRing -= 1
            }
        }
        filled -= dropCount
        didTrimLeader = true
        leaderTrimLocked = true
        cachedAnsel = nil
        cachedAnselSeq = 0
        geometryGen &+= 1
    }

    private func commitWrittenColumnLocked() {
        let writtenIdx = head
        if filled == Self.maxCols {
            let evicted = colKinds[writtenIdx]
            if evicted == ColKind.exposedWhite.rawValue {
                exposedWhiteInRing -= 1
            } else if evicted == ColKind.content.rawValue {
                contentInRing -= 1
            }
        }
        let kind = classifyColumnLocked(ringColIndex: writtenIdx)
        colKinds[writtenIdx] = kind.rawValue
        switch kind {
        case .exposedWhite:
            exposedWhiteInRing += 1
            trailingContentStreak = 0
        case .content:
            contentInRing += 1
            trailingContentStreak += 1
        case .clearBlack:
            trailingContentStreak = 0
        }

        head += 1
        if head == Self.maxCols { head = 0 }
        if filled < Self.maxCols { filled += 1 }
        totalColsWritten &+= 1
        _seq &+= 1
        maybeTrimExposedLeaderLocked()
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

        let hasFlat = flatGainFlat.count == width * 3 && flatBiasFlat.count == width * 3
        let row0Off = ((histWrite + lag[0]) % histCap) * lw
        let row1Off = ((histWrite + lag[1]) % histCap) * lw
        let row2Off = ((histWrite + lag[2]) % histCap) * lw

        if ds == 1 {
            let dstOff = head * h * 3
            for yPix in 0..<h {
                if yPix >= width { break }
                let flippedY = h - 1 - yPix
                let outBase = dstOff + 3 * flippedY
                let i0 = 3 * yPix
                var v0 = Float(histBuf[row0Off + i0])
                var v1 = Float(histBuf[row1Off + i0 + 1])
                var v2 = Float(histBuf[row2Off + i0 + 2])
                if hasFlat {
                    v0 = v0 * flatGainFlat[i0] + flatBiasFlat[i0]
                    v1 = v1 * flatGainFlat[i0 + 1] + flatBiasFlat[i0 + 1]
                    v2 = v2 * flatGainFlat[i0 + 2] + flatBiasFlat[i0 + 2]
                }
                ring[outBase] = UInt16(min(max(v0 + 0.5, 0), 65535))
                ring[outBase + 1] = UInt16(min(max(v1 + 0.5, 0), 65535))
                ring[outBase + 2] = UInt16(min(max(v2 + 0.5, 0), 65535))
            }
            commitWrittenColumnLocked()
            return
        }

        // 2D ds×ds box-averaged downsampling for crisp, alias-free high-res live preview.
        histBuf.withUnsafeBufferPointer { hBuf in
            boxAccum.withUnsafeMutableBufferPointer { aBuf in
                guard let hb = hBuf.baseAddress, let ab = aBuf.baseAddress else { return }
                let r0 = hb.advanced(by: row0Off)
                let r1 = hb.advanced(by: row1Off)
                let r2 = hb.advanced(by: row2Off)
                if hasFlat {
                    flatGainFlat.withUnsafeBufferPointer { gBuf in
                        flatBiasFlat.withUnsafeBufferPointer { bBuf in
                            guard let gb = gBuf.baseAddress, let bb = bBuf.baseAddress else { return }
                            for yPix in 0..<h {
                                let xStart = yPix * ds
                                let xEnd = min(xStart + ds, width)
                                var s0: Float = 0
                                var s1: Float = 0
                                var s2: Float = 0
                                var x = xStart
                                while x < xEnd {
                                    let idx = 3 * x
                                    s0 += min(max(Float(r0[idx]) * gb[idx] + bb[idx], 0), 65535)
                                    s1 += min(max(Float(r1[idx + 1]) * gb[idx + 1] + bb[idx + 1], 0), 65535)
                                    s2 += min(max(Float(r2[idx + 2]) * gb[idx + 2] + bb[idx + 2], 0), 65535)
                                    x += 1
                                }
                                let accBase = 3 * (h - 1 - yPix)
                                ab[accBase] += s0
                                ab[accBase + 1] += s1
                                ab[accBase + 2] += s2
                            }
                        }
                    }
                } else {
                    for yPix in 0..<h {
                        let xStart = yPix * ds
                        let xEnd = min(xStart + ds, width)
                        var s0: Float = 0
                        var s1: Float = 0
                        var s2: Float = 0
                        var x = xStart
                        while x < xEnd {
                            let idx = 3 * x
                            s0 += Float(r0[idx])
                            s1 += Float(r1[idx + 1])
                            s2 += Float(r2[idx + 2])
                            x += 1
                        }
                        let accBase = 3 * (h - 1 - yPix)
                        ab[accBase] += s0
                        ab[accBase + 1] += s1
                        ab[accBase + 2] += s2
                    }
                }
            }
        }

        boxRowCount += 1
        if boxRowCount == ds {
            let dstOff = head * h * 3
            let invArea = 1.0 / Float(ds * ds)
            ring.withUnsafeMutableBufferPointer { rBuf in
                boxAccum.withUnsafeMutableBufferPointer { aBuf in
                    guard let rb = rBuf.baseAddress, let ab = aBuf.baseAddress else { return }
                    let dst = rb.advanced(by: dstOff)
                    let count = h * 3
                    for i in 0..<count {
                        let v = ab[i] * invArea
                        dst[i] = UInt16(min(max(v + 0.5, 0), 65535))
                        ab[i] = 0
                    }
                }
            }
            boxRowCount = 0
            commitWrittenColumnLocked()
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
        let hasExposedWhiteForBalance: Bool

        while true {
            if renderScratch.count < minScratchSamples {
                renderScratch = [UInt16](unsafeUninitializedCapacity: minScratchSamples) { _, initializedCount in
                    initializedCount = minScratchSamples
                }
            }
            if renderColKinds.count < Self.maxCols {
                renderColKinds = [UInt8](repeating: ColKind.content.rawValue, count: Self.maxCols)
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
            let cacheInterval = Self.balanceCacheInterval(forCols: curCols, height: curH)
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

            let oldestCol = (head - filled + Self.maxCols) % Self.maxCols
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
            let needBalanceFilter = !incrementalNow && negNow && anselNow == nil && exposedWhiteInRing > 0 && (curCols - exposedWhiteInRing) >= 4
            if needBalanceFilter {
                colKinds.withUnsafeBufferPointer { src in
                    renderColKinds.withUnsafeMutableBufferPointer { dst in
                        guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                        memcpy(dBase, sBase.advanced(by: startCol), firstCols)
                        if secondCols > 0 {
                            memcpy(dBase.advanced(by: firstCols), sBase, secondCols)
                        }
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
            hasExposedWhiteForBalance = needBalanceFilter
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
                let balanceCrop: ImageU16
                if hasExposedWhiteForBalance {
                    // Exclude only `.exposedWhite` columns so `.clearBlack` handling stays identical
                    // whether `exposedWhiteInRing == 0` or `> 0`, and subsample to <=128x192 (~147 KB)
                    // since `nativeSceneBalance` samples a 64x96 grid.
                    var nonWhiteIndices: [Int] = []
                    nonWhiteIndices.reserveCapacity(cols)
                    for x in 0..<cols where renderColKinds[x] != ColKind.exposedWhite.rawValue {
                        nonWhiteIndices.append(x)
                    }
                    if nonWhiteIndices.count >= 4 && nonWhiteIndices.count < cols {
                        let yStep = max(1, (hh + 127) / 128)
                        let xStep = max(1, (nonWhiteIndices.count + 191) / 192)
                        let outRows = (hh + yStep - 1) / yStep
                        let outCols = (nonWhiteIndices.count + xStep - 1) / xStep
                        var filtered = ImageU16(uninitializedRows: outRows, cols: outCols, channels: 3)
                        u16.data.withUnsafeBufferPointer { src in
                            filtered.data.withUnsafeMutableBufferPointer { dst in
                                guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                                let srcStride = cols * 3
                                let dstStride = outCols * 3
                                var dy = 0
                                var sy = 0
                                while sy < hh {
                                    let sRow = sBase.advanced(by: sy * srcStride)
                                    let dRow = dBase.advanced(by: dy * dstStride)
                                    var dx = 0
                                    var xi = 0
                                    while xi < nonWhiteIndices.count {
                                        let s = nonWhiteIndices[xi] * 3
                                        let d = dx * 3
                                        dRow[d] = sRow[s]
                                        dRow[d + 1] = sRow[s + 1]
                                        dRow[d + 2] = sRow[s + 2]
                                        dx += 1
                                        xi += xStep
                                    }
                                    dy += 1
                                    sy += yStep
                                }
                            }
                        }
                        balanceCrop = filtered
                    } else {
                        balanceCrop = u16
                    }
                } else {
                    balanceCrop = u16
                }
                let sb = BalanceEngine.nativeSceneBalance(crops: [balanceCrop], matrix: mat, lut: lut, premium: false)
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
