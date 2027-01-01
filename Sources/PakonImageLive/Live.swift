import Foundation
import CoreGraphics
import Synchronization
import PakonProto
import PakonImageCore
import PakonImageDecode
import PakonImageColour

package struct LiveConfig: Sendable {
    package var rowSamples: Int
    package var irLane: Bool
    package var isNegative: Bool
    package var grey: Bool
    package var flatDark: [[Float]]
    package var flatGain: [[Float]]
    package var negMatrix: Matrix3x10?

    package init(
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

// MARK: - Live Film Strategy

private enum LiveColKind: UInt8, Sendable {
    case content = 0
    case exposedWhite = 1
    case clearBlack = 2
}

private struct LiveAnselCache: Sendable {
    let id: UInt64
    let scpU: [[UInt16]]?
    let bal: Balance
}

private protocol LiveFilmStrategy: Sendable {
    var usesSceneBalance: Bool { get }
    var reclassifiesOnMatrixChange: Bool { get }

    func classifyColumn(ring: [UInt16], colOff: Int, height h: Int) -> LiveColKind
    func canReuseRenderedCanvas(cachedAnsel: LiveAnselCache?, lastRenderedAnselID: UInt64) -> Bool
    func canRenderIncremental(cachedAnsel: LiveAnselCache?, lastRenderedAnselID: UInt64) -> Bool
    func renderIncremental(rgb: ImageU16, cachedAnsel: LiveAnselCache?, slicePixels: Int) -> (image: ImageU16, anselID: UInt64)
    func renderFull(
        rgb: ImageU16,
        cols: Int,
        height hh: Int,
        cachedAnsel: LiveAnselCache?,
        hasExposedWhiteForBalance: Bool,
        colKinds: [UInt8],
        slicePixels: Int,
        allocateAnselID: () -> UInt64,
        storeAnsel: (LiveAnselCache) -> Void
    ) -> (image: ImageU16, anselID: UInt64)
}

private struct NegativeLiveStrategy: LiveFilmStrategy {
    let matrix: Matrix3x10
    let centerOff: (Float, Float, Float)
    let isGrey: Bool

    var usesSceneBalance: Bool { true }
    var reclassifiesOnMatrixChange: Bool { true }

    init(negMatrix: Matrix3x10?, isGrey: Bool) {
        let mat = negMatrix ?? Colour.psi24NegMatrixDefault()
        self.matrix = mat
        let m09 = mat[0][9]
        let m19 = mat[1][9]
        let m29 = mat[2][9]
        let mMean = (m09 + m19 + m29) * (1.0 / 3.0)
        self.centerOff = (mMean - m09, mMean - m19, mMean - m29)
        self.isGrey = isGrey
    }

    func classifyColumn(ring: [UInt16], colOff: Int, height h: Int) -> LiveColKind {
        let y0 = h / 10
        let y1 = max(y0 + 1, h - h / 10)
        let step = max(1, (y1 - y0) / 32)
        let lut = Colour.cachedC41Lut
        var total = 0
        var whiteCount = 0
        var blackCount = 0
        var openGateCount = 0

        var y = y0
        while y < y1 {
            let p = colOff + 3 * y
            let rpd = Colour.rpd((Float(ring[p]), Float(ring[p + 1]), Float(ring[p + 2])), matrix, lut)
            let meanRpd = (rpd.0 + rpd.1 + rpd.2) * (1.0 / 3.0)
            if meanRpd >= 2150.0 {
                if isGrey {
                    whiteCount += 1
                } else {
                    let minCentered = min(rpd.0 + centerOff.0, min(rpd.1 + centerOff.1, rpd.2 + centerOff.2))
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

        guard total > 0 else { return .content }
        if whiteCount * 100 >= total * 80 {
            return .exposedWhite
        }
        // Cut/tapered 35mm negative leader tongue: overwhelmingly pure open-gate + exposed-white
        // with no scene midtones. Classify <20% white as `.clearBlack` (never `.content`) so the
        // tapered tip ramp cannot trip `maxPreWhiteContent` before the full exposed leader arrives.
        if (whiteCount + openGateCount) * 100 >= total * 85 {
            return whiteCount * 100 >= total * 20 ? .exposedWhite : .clearBlack
        }
        if blackCount * 100 >= total * 85 {
            return .clearBlack
        }
        return .content
    }

    func canReuseRenderedCanvas(cachedAnsel: LiveAnselCache?, lastRenderedAnselID: UInt64) -> Bool {
        cachedAnsel?.id == lastRenderedAnselID
    }

    func canRenderIncremental(cachedAnsel: LiveAnselCache?, lastRenderedAnselID: UInt64) -> Bool {
        cachedAnsel != nil && cachedAnsel!.id == lastRenderedAnselID
    }

    func renderIncremental(rgb: ImageU16, cachedAnsel: LiveAnselCache?, slicePixels: Int) -> (image: ImageU16, anselID: UInt64) {
        guard let ansel = cachedAnsel else { return (rgb, 0) }
        let rendered = renderOemScpSlice(rgb: rgb, ansel: ansel, slicePixels: slicePixels)
        return (rendered, ansel.id)
    }

    func renderFull(
        rgb: ImageU16,
        cols: Int,
        height hh: Int,
        cachedAnsel: LiveAnselCache?,
        hasExposedWhiteForBalance: Bool,
        colKinds: [UInt8],
        slicePixels: Int,
        allocateAnselID: () -> UInt64,
        storeAnsel: (LiveAnselCache) -> Void
    ) -> (image: ImageU16, anselID: UInt64) {
        let lut = Colour.cachedC41Lut
        let ansel: LiveAnselCache
        if let cached = cachedAnsel {
            ansel = cached
        } else {
            let balanceCrop = makeBalanceCrop(
                rgb: rgb,
                cols: cols,
                height: hh,
                hasExposedWhiteForBalance: hasExposedWhiteForBalance,
                colKinds: colKinds
            )
            let sb = BalanceEngine.nativeSceneBalance(crops: [balanceCrop], matrix: matrix, lut: lut, premium: false)
            let bal = sb.shifts?.first.map { Balance(gain: [1, 1, 1], offset: $0) } ?? Balance()
            let computed = LiveAnselCache(id: allocateAnselID(), scpU: sb.scpLuts, bal: bal)
            storeAnsel(computed)
            ansel = computed
        }
        let rendered = renderOemScpSlice(rgb: rgb, ansel: ansel, slicePixels: slicePixels)
        return (rendered, ansel.id)
    }

    private func renderOemScpSlice(rgb: ImageU16, ansel: LiveAnselCache, slicePixels: Int) -> ImageU16 {
        let mat = matrix
        let grey = isGrey
        let run: () -> ImageU16 = {
            guard let table = try? ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52) else { return rgb }
            return Colour.renderOemScp(
                rgb: rgb,
                matrix: mat,
                lut: Colour.cachedC41Lut,
                table: table,
                scpU: ansel.scpU,
                bal: ansel.bal,
                grey: grey,
                preferGPU: true
            )
        }
        return slicePixels < 16_384 ? ParallelContext.withOuterParallelism(run) : run()
    }

    private func makeBalanceCrop(
        rgb: ImageU16,
        cols: Int,
        height hh: Int,
        hasExposedWhiteForBalance: Bool,
        colKinds: [UInt8]
    ) -> ImageU16 {
        guard hasExposedWhiteForBalance else { return rgb }
        // Exclude only `.exposedWhite` columns so `.clearBlack` handling stays identical
        // whether `exposedWhiteInRing == 0` or `> 0`, and subsample to <=128x192 (~147 KB)
        // since `nativeSceneBalance` samples a 64x96 grid.
        var nonWhiteIndices: [Int] = []
        nonWhiteIndices.reserveCapacity(cols)
        for x in 0..<cols where colKinds[x] != LiveColKind.exposedWhite.rawValue {
            nonWhiteIndices.append(x)
        }
        guard nonWhiteIndices.count >= 4 && nonWhiteIndices.count < cols else { return rgb }
        let yStep = max(1, (hh + 127) / 128)
        let xStep = max(1, (nonWhiteIndices.count + 191) / 192)
        let outRows = (hh + yStep - 1) / yStep
        let outCols = (nonWhiteIndices.count + xStep - 1) / xStep
        var filtered = ImageU16(uninitializedRows: outRows, cols: outCols, channels: 3)
        rgb.data.withUnsafeBufferPointer { src in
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
        return filtered
    }
}

private struct SlideLiveStrategy: LiveFilmStrategy {
    let whiteRef: Float

    var usesSceneBalance: Bool { false }
    var reclassifiesOnMatrixChange: Bool { false }

    func classifyColumn(ring: [UInt16], colOff: Int, height h: Int) -> LiveColKind {
        let y0 = h / 10
        let y1 = max(y0 + 1, h - h / 10)
        let step = max(1, (y1 - y0) / 32)
        // Flat-fielded slide scans scale gain by calDuty / scanDuty (~0.7586 -> ~48,800 white ref).
        // On reversal film both open gate and exposed clear leader are bright white, so dark pixels
        // are opaque film/shadows (never open gate).
        let whiteMeanThresh = Int(whiteRef * 0.90)
        let whiteMinThresh = Int(whiteRef * 0.84)
        var total = 0
        var whiteCount = 0
        var blackCount = 0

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

        guard total > 0 else { return .content }
        if whiteCount * 100 >= total * 80 {
            return .exposedWhite
        }
        if blackCount * 100 >= total * 85 {
            return .clearBlack
        }
        return .content
    }

    func canReuseRenderedCanvas(cachedAnsel: LiveAnselCache?, lastRenderedAnselID: UInt64) -> Bool {
        true
    }

    func canRenderIncremental(cachedAnsel: LiveAnselCache?, lastRenderedAnselID: UInt64) -> Bool {
        lastRenderedAnselID == 0
    }

    func renderIncremental(rgb: ImageU16, cachedAnsel: LiveAnselCache?, slicePixels: Int) -> (image: ImageU16, anselID: UInt64) {
        (rgb, 0)
    }

    func renderFull(
        rgb: ImageU16,
        cols: Int,
        height hh: Int,
        cachedAnsel: LiveAnselCache?,
        hasExposedWhiteForBalance: Bool,
        colKinds: [UInt8],
        slicePixels: Int,
        allocateAnselID: () -> UInt64,
        storeAnsel: (LiveAnselCache) -> Void
    ) -> (image: ImageU16, anselID: UInt64) {
        (rgb, 0)
    }
}

// MARK: - LiveStrip

package final class LiveStrip: LiveTap, Sendable {
    package static let targetHeight = 500
    package static let maxCols = 4800
    private static let autoDetectMinBytes = 800 * 1024
    private static let maxDetectSamples = 4_000_000
    private static let maxDetectBytes = maxDetectSamples * 2

    private static func balanceCacheInterval(forCols cols: Int, height h: Int) -> UInt64 {
        let scale = max(1.0, Double(h) / 200.0)
        if cols < Int(64.0 * scale) { return UInt64(max(1, Int((8.0 * scale).rounded()))) }
        if cols < Int(256.0 * scale) { return UInt64(max(1, Int((24.0 * scale).rounded()))) }
        if cols < Int(500.0 * scale) { return UInt64(max(1, Int((48.0 * scale).rounded()))) }
        return UInt64(max(1, Int((96.0 * scale).rounded())))
    }

    private static func makeStrategy(cfg: LiveConfig, slideWhiteRef: Float) -> any LiveFilmStrategy {
        if cfg.isNegative {
            return NegativeLiveStrategy(negMatrix: cfg.negMatrix, isGrey: cfg.grey)
        }
        return SlideLiveStrategy(whiteRef: slideWhiteRef)
    }

    private struct StripState: Sendable {
        var cfg: LiveConfig
        var strategy: any LiveFilmStrategy
        var autoDetect = false
        var detectBytesSeen = 0
        var nextDetectBytes = LiveStrip.autoDetectMinBytes
        var width = 0
        var ds = 1
        var h = 0
        var pending = Data()
        var markerLocked = false
        var hasRealMarkers = false
        var markerMissStreak = 0
        var lag: [Int] = [0, 0, 0]
        var maxLag = 0
        var histCap = 1
        var histBuf: [UInt16] = []
        var histWrite = 0
        var histCount = 0
        var flatGainFlat: [Float] = []
        var flatBiasFlat: [Float] = []
        var explicitSlideWhiteRef: Float? = nil
        var slideWhiteRef: Float = 64000.0
        var boxAccum: [Float] = []
        var boxRowCount = 0
        var ring: [UInt16] = []
        var colKinds: [UInt8] = []
        var head = 0
        var filled = 0
        var exposedWhiteInRing = 0
        var contentInRing = 0
        var trailingContentStreak = 0
        var leaderTrimLocked = false
        var didTrimLeader = false
        var totalColsWritten: UInt64 = 0
        var seq: UInt64 = 0
        var geometryGen: UInt64 = 0
        var cachedAnsel: LiveAnselCache?
        var cachedAnselSeq: UInt64 = 0
        var onUpdateHandler: (@Sendable (UInt64) -> Void)?

        init(config: LiveConfig, autoDetect: Bool = false) {
            self.cfg = config
            self.strategy = LiveStrip.makeStrategy(cfg: config, slideWhiteRef: 64000.0)
            self.autoDetect = autoDetect
            if config.rowSamples > 0 {
                initGeometry()
            }
        }

        mutating func refreshStrategy() {
            strategy = LiveStrip.makeStrategy(cfg: cfg, slideWhiteRef: slideWhiteRef)
        }

        mutating func reclassifyRing() {
            let oldestCol = (head - filled + LiveStrip.maxCols) % LiveStrip.maxCols
            var whiteCount = 0
            var contentCount = 0
            var streak = 0
            for pos in 0..<filled {
                let idx = (oldestCol + pos) % LiveStrip.maxCols
                let kind = strategy.classifyColumn(ring: ring, colOff: idx * h * 3, height: h)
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

        mutating func initGeometry() {
            let blocks = cfg.irLane ? 4 : 3
            let w = cfg.rowSamples / blocks
            guard w > 0 else { return }
            let dStep = max(1, Int(roundTiesEven(Double(w) / Double(LiveStrip.targetHeight))))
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
            ring = [UInt16](repeating: 0, count: LiveStrip.maxCols * hh * 3)
            colKinds = [UInt8](repeating: LiveColKind.content.rawValue, count: LiveStrip.maxCols)
            head = 0
            filled = 0
            exposedWhiteInRing = 0
            contentInRing = 0
            trailingContentStreak = 0
            leaderTrimLocked = false
            didTrimLeader = false
            refreshStrategy()
            totalColsWritten = 0
            markerLocked = false
            hasRealMarkers = false
            markerMissStreak = 0
            cachedAnsel = nil
            cachedAnselSeq = 0
            geometryGen &+= 1
        }

        mutating func resetBoxAccum() {
            boxRowCount = 0
            if !boxAccum.isEmpty {
                boxAccum.withUnsafeMutableBufferPointer { buf in
                    if let base = buf.baseAddress {
                        memset(base, 0, buf.count * MemoryLayout<Float>.stride)
                    }
                }
            }
        }

        mutating func maybeTrimExposedLeader() {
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

            let oldestCol = (head - filled + LiveStrip.maxCols) % LiveStrip.maxCols
            var lastWhitePos = -1
            var whiteCount = 0
            for pos in 0..<filled {
                let idx = (oldestCol + pos) % LiveStrip.maxCols
                if colKinds[idx] == LiveColKind.exposedWhite.rawValue {
                    lastWhitePos = pos
                    whiteCount += 1
                }
            }
            guard lastWhitePos >= 0, whiteCount >= minWhiteToDrop else { return }

            var preWhiteContent = 0
            for pos in 0..<lastWhitePos {
                let idx = (oldestCol + pos) % LiveStrip.maxCols
                if colKinds[idx] == LiveColKind.content.rawValue {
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
            if scanPos < filled && colKinds[(oldestCol + scanPos) % LiveStrip.maxCols] == LiveColKind.content.rawValue {
                var runEnd = scanPos
                while runEnd < filled && colKinds[(oldestCol + runEnd) % LiveStrip.maxCols] == LiveColKind.content.rawValue {
                    runEnd += 1
                }
                if runEnd - scanPos <= fringeMax && runEnd < filled && colKinds[(oldestCol + runEnd) % LiveStrip.maxCols] == LiveColKind.clearBlack.rawValue {
                    scanPos = runEnd
                }
            }
            var firstRealContentPos = filled - trailingContentStreak
            for pos in scanPos..<filled {
                let idx = (oldestCol + pos) % LiveStrip.maxCols
                if colKinds[idx] == LiveColKind.content.rawValue {
                    firstRealContentPos = pos
                    break
                }
            }

            let rawDrop = max(lastWhitePos + 1, firstRealContentPos - rebateMarginCols)
            let maxDrop = max(0, filled - minContentCols)
            let dropCount = min(rawDrop, maxDrop)
            guard dropCount > 0 else { return }

            for pos in 0..<dropCount {
                let idx = (oldestCol + pos) % LiveStrip.maxCols
                let k = colKinds[idx]
                if k == LiveColKind.exposedWhite.rawValue {
                    exposedWhiteInRing -= 1
                } else if k == LiveColKind.content.rawValue {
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

        mutating func commitWrittenColumn() {
            let writtenIdx = head
            if filled == LiveStrip.maxCols {
                let evicted = colKinds[writtenIdx]
                if evicted == LiveColKind.exposedWhite.rawValue {
                    exposedWhiteInRing -= 1
                } else if evicted == LiveColKind.content.rawValue {
                    contentInRing -= 1
                }
            }
            let kind = strategy.classifyColumn(ring: ring, colOff: writtenIdx * h * 3, height: h)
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
            if head == LiveStrip.maxCols { head = 0 }
            if filled < LiveStrip.maxCols { filled += 1 }
            totalColsWritten &+= 1
            seq &+= 1
            maybeTrimExposedLeader()
        }

        @inline(__always)
        private static func sampleCalibratedRow(
            r0: UnsafePointer<UInt16>,
            r1: UnsafePointer<UInt16>,
            r2: UnsafePointer<UInt16>,
            width: Int,
            h: Int,
            ds: Int,
            flatGain: UnsafePointer<Float>?,
            flatBias: UnsafePointer<Float>?,
            clampPerSample: Bool,
            emit: (_ flippedY: Int, _ s0: Float, _ s1: Float, _ s2: Float) -> Void
        ) {
            for yPix in 0..<h {
                let xStart = yPix * ds
                let xEnd = min(xStart + ds, width)
                if xStart >= xEnd { break }
                var s0: Float = 0
                var s1: Float = 0
                var s2: Float = 0
                var x = xStart
                while x < xEnd {
                    let idx = 3 * x
                    var v0 = Float(r0[idx])
                    var v1 = Float(r1[idx + 1])
                    var v2 = Float(r2[idx + 2])
                    if let gb = flatGain, let bb = flatBias {
                        v0 = v0 * gb[idx] + bb[idx]
                        v1 = v1 * gb[idx + 1] + bb[idx + 1]
                        v2 = v2 * gb[idx + 2] + bb[idx + 2]
                        if clampPerSample {
                            v0 = min(max(v0, 0), 65535)
                            v1 = min(max(v1, 0), 65535)
                            v2 = min(max(v2, 0), 65535)
                        }
                    }
                    s0 += v0
                    s1 += v1
                    s2 += v2
                    x += 1
                }
                emit(h - 1 - yPix, s0, s1, s2)
            }
        }

        mutating func pushRowBytes(_ srcBytes: UnsafeRawPointer) {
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
            let curWidth = width
            let curH = h
            let curDs = ds
            let flatGain = flatGainFlat
            let flatBias = flatBiasFlat

            @inline(__always)
            func sampleRow(
                r0: UnsafePointer<UInt16>,
                r1: UnsafePointer<UInt16>,
                r2: UnsafePointer<UInt16>,
                clampPerSample: Bool,
                emit: (_ flippedY: Int, _ s0: Float, _ s1: Float, _ s2: Float) -> Void
            ) {
                flatGain.withUnsafeBufferPointer { gBuf in
                    flatBias.withUnsafeBufferPointer { bBuf in
                        let gb = hasFlat ? gBuf.baseAddress : nil
                        let bb = hasFlat ? bBuf.baseAddress : nil
                        Self.sampleCalibratedRow(
                            r0: r0, r1: r1, r2: r2,
                            width: curWidth, h: curH, ds: curDs,
                            flatGain: gb, flatBias: bb,
                            clampPerSample: clampPerSample,
                            emit: emit
                        )
                    }
                }
            }

            if curDs == 1 {
                let dstOff = head * curH * 3
                histBuf.withUnsafeBufferPointer { hBuf in
                    ring.withUnsafeMutableBufferPointer { rBuf in
                        guard let hb = hBuf.baseAddress, let rb = rBuf.baseAddress else { return }
                        let dst = rb.advanced(by: dstOff)
                        sampleRow(
                            r0: hb.advanced(by: row0Off),
                            r1: hb.advanced(by: row1Off),
                            r2: hb.advanced(by: row2Off),
                            clampPerSample: false
                        ) { flippedY, v0, v1, v2 in
                            let outBase = 3 * flippedY
                            dst[outBase] = UInt16(min(max(v0 + 0.5, 0), 65535))
                            dst[outBase + 1] = UInt16(min(max(v1 + 0.5, 0), 65535))
                            dst[outBase + 2] = UInt16(min(max(v2 + 0.5, 0), 65535))
                        }
                    }
                }
                commitWrittenColumn()
                return
            }

            // 2D ds×ds box-averaged downsampling for crisp, alias-free high-res live preview.
            histBuf.withUnsafeBufferPointer { hBuf in
                boxAccum.withUnsafeMutableBufferPointer { aBuf in
                    guard let hb = hBuf.baseAddress, let ab = aBuf.baseAddress else { return }
                    sampleRow(
                        r0: hb.advanced(by: row0Off),
                        r1: hb.advanced(by: row1Off),
                        r2: hb.advanced(by: row2Off),
                        clampPerSample: true
                    ) { flippedY, s0, s1, s2 in
                        let accBase = 3 * flippedY
                        ab[accBase] += s0
                        ab[accBase + 1] += s1
                        ab[accBase + 2] += s2
                    }
                }
            }

            boxRowCount += 1
            if boxRowCount == curDs {
                let dstOff = head * curH * 3
                let invArea = 1.0 / Float(curDs * curDs)
                ring.withUnsafeMutableBufferPointer { rBuf in
                    boxAccum.withUnsafeMutableBufferPointer { aBuf in
                        guard let rb = rBuf.baseAddress, let ab = aBuf.baseAddress else { return }
                        let dst = rb.advanced(by: dstOff)
                        let count = curH * 3
                        for i in 0..<count {
                            let v = ab[i] * invArea
                            dst[i] = UInt16(min(max(v + 0.5, 0), 65535))
                            ab[i] = 0
                        }
                    }
                }
                boxRowCount = 0
                commitWrittenColumn()
            }
        }
    }

    // Guarded exclusively by `renderState` (never acquired while holding `state`).
    private struct RenderState: Sendable {
        var renderedCanvas: [UInt8] = []
        var renderScratch: [UInt16] = []
        var renderColKinds: [UInt8] = []
        var lastRenderedCols: Int = 0
        var lastRenderedH: Int = 0
        var lastRenderedTotal: UInt64 = 0
        var lastRenderedGen: UInt64 = 0
        var lastRenderedAnselID: UInt64 = 0
        var nextAnselID: UInt64 = 1

        mutating func allocateAnselID() -> UInt64 {
            let id = nextAnselID
            nextAnselID &+= 1
            if nextAnselID == 0 { nextAnselID = 1 }
            return id
        }
    }

    private let state: Mutex<StripState>
    private let renderState = Mutex<RenderState>(RenderState())

    package var seq: UInt64 {
        state.withLock { $0.seq }
    }

    package func setOnUpdate(_ handler: (@Sendable (UInt64) -> Void)?) {
        state.withLock { $0.onUpdateHandler = handler }
    }

    package init(config: LiveConfig = LiveConfig()) {
        self.state = Mutex(StripState(config: config))
    }

    private init(config: LiveConfig, autoDetect: Bool) {
        self.state = Mutex(StripState(config: config, autoDetect: autoDetect))
    }

    package static func auto(isNegative: Bool, grey: Bool, negMatrix: Matrix3x10? = nil) -> LiveStrip {
        LiveStrip(
            config: LiveConfig(isNegative: isNegative, grey: grey, negMatrix: negMatrix),
            autoDetect: true
        )
    }

    package func setNegMatrix(_ matrix: Matrix3x10?) {
        state.withLock { s in
            s.cfg.negMatrix = matrix
            s.refreshStrategy()
            if s.filled > 0 && s.strategy.reclassifiesOnMatrixChange {
                if !s.didTrimLeader {
                    s.leaderTrimLocked = false
                }
                s.reclassifyRing()
                s.maybeTrimExposedLeader()
            }
            s.cachedAnsel = nil
            s.cachedAnselSeq = 0
            s.geometryGen &+= 1
        }
    }

    package func configure(_ info: LiveInfo) {
        state.withLock { s in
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
            s.explicitSlideWhiteRef = configuredSlideRef
            let negMat = s.cfg.negMatrix
            s.cfg = LiveConfig(
                rowSamples: info.rowSamples,
                irLane: info.ir,
                isNegative: info.film.isNegative,
                grey: info.film.isGrey,
                flatDark: dark,
                flatGain: gain,
                negMatrix: negMat
            )
            s.autoDetect = false
            s.detectBytesSeen = 0
            s.nextDetectBytes = Self.autoDetectMinBytes
            s.pending.removeAll(keepingCapacity: true)
            s.initGeometry()
        }
    }

    package func push(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        let callback: ((@Sendable (UInt64) -> Void), UInt64)? = state.withLock { s in
            let prevSeq = s.seq

            if s.cfg.rowSamples == 0 {
                guard s.autoDetect else {
                    s.pending.removeAll(keepingCapacity: false)
                    return nil
                }
                s.pending.append(chunk)
                s.detectBytesSeen += chunk.count
                if s.pending.count > Self.maxDetectBytes {
                    let drop = ((s.pending.count - Self.maxDetectBytes) + 1) & ~1
                    s.pending = Data(s.pending.dropFirst(drop))
                }
                if s.detectBytesSeen >= s.nextDetectBytes && s.pending.count >= 2 {
                    let totalSamples = s.pending.count / 2
                    let sampleCount = min(totalSamples, Self.maxDetectSamples)
                    let byteOffset = (totalSamples - sampleCount) * 2
                    var samples = [UInt16](unsafeUninitializedCapacity: sampleCount) { _, initializedCount in
                        initializedCount = sampleCount
                    }
                    s.pending.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        samples.withUnsafeMutableBytes { dst in
                            if let dstBase = dst.baseAddress {
                                memcpy(dstBase, base.advanced(by: byteOffset), sampleCount * 2)
                            }
                        }
                    }
                    if let layout = samples.withUnsafeBufferPointer({ Decode.detectRowLayout($0) }) {
                        s.cfg.rowSamples = layout.rowSamples
                        s.cfg.irLane = layout.irLane
                        s.autoDetect = false
                        s.detectBytesSeen = 0
                        s.nextDetectBytes = Self.autoDetectMinBytes
                        s.initGeometry()
                    } else {
                        s.nextDetectBytes = s.detectBytesSeen + Self.autoDetectMinBytes / 2
                        return nil
                    }
                } else {
                    return nil
                }
            } else {
                s.pending.append(chunk)
            }

            let rowBytes = s.cfg.rowSamples * 2
            guard rowBytes > 0, s.h > 0 else { return nil }
            let availRows = s.pending.count / rowBytes
            if availRows == 0 { return nil }

            let lw = s.cfg.rowSamples

            if !s.markerLocked {
                guard availRows >= 8 else { return nil }
                let tailRows = min(availRows, 16)
                let tailStart = availRows - tailRows
                let tailByteOffset = tailStart * rowBytes
                let tailSamples = tailRows * lw
                var probe = [UInt16](unsafeUninitializedCapacity: tailSamples) { _, initializedCount in
                    initializedCount = tailSamples
                }
                s.pending.withUnsafeBytes { raw in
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
                    if drop >= s.pending.count {
                        s.pending.removeAll(keepingCapacity: true)
                    } else if drop > 0 {
                        s.pending.removeSubrange(s.pending.startIndex..<(s.pending.startIndex + drop))
                    }
                    s.markerLocked = true
                    s.hasRealMarkers = true
                    s.markerMissStreak = 0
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
                            s.pending.removeSubrange(s.pending.startIndex..<(s.pending.startIndex + drop))
                        }
                        return nil
                    }
                    if availRows >= 32 {
                        s.markerLocked = true
                        s.hasRealMarkers = false
                        s.markerMissStreak = 0
                    } else {
                        return nil
                    }
                }
            }

            // Consume byte-aligned rows from pending, resyncing if real markers slip.
            // Scope `pendingSnapshot` so its extra reference is released before mutating `s.pending` in place.
            var cursor = 0
            do {
                let pendingSnapshot = s.pending
                let totalBytes = pendingSnapshot.count
                while totalBytes - cursor >= rowBytes {
                    if s.hasRealMarkers {
                        let word0: UInt16 = pendingSnapshot.withUnsafeBytes { raw in
                            guard raw.baseAddress != nil else { return 0 }
                            return raw.loadUnaligned(fromByteOffset: cursor, as: UInt16.self).littleEndian
                        }
                        if (word0 & 1) == 1 {
                            s.markerMissStreak = 0
                        } else {
                            s.markerMissStreak += 1
                            if s.markerMissStreak >= 4 {
                                let remRows = (totalBytes - cursor) / rowBytes
                                if remRows < 8 {
                                    break
                                }
                                let probeRows = min(remRows, 16)
                                let probeSamples = probeRows * lw
                                var probe = [UInt16](unsafeUninitializedCapacity: probeSamples) { _, initializedCount in
                                    initializedCount = probeSamples
                                }
                                pendingSnapshot.withUnsafeBytes { raw in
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
                                    s.histCount = 0
                                    s.resetBoxAccum()
                                    s.markerMissStreak = 0
                                    continue
                                }
                            }
                        }
                    }
                    pendingSnapshot.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        s.pushRowBytes(base.advanced(by: cursor))
                    }
                    cursor += rowBytes
                }
            }
            if cursor >= s.pending.count {
                s.pending.removeAll(keepingCapacity: true)
            } else if cursor > 0 {
                s.pending.removeSubrange(s.pending.startIndex..<(s.pending.startIndex + cursor))
            }

            if s.seq != prevSeq && s.filled >= 4, let handler = s.onUpdateHandler {
                return (handler, s.seq)
            }
            return nil
        }

        if let (handler, newSeq) = callback {
            handler(newSeq)
        }
    }

    package func snapshotU8() -> (image: ImageU8, seq: UInt64)? {
        renderState.withLock { rs in
            guard let res = updateRenderedCanvasLocked(&rs) else { return nil }
            return (makeImageU8FromCanvas(rs, hh: res.hh, cols: res.cols), res.seq)
        }
    }

    private func runRowWork(rows: Int, workPixels: Int, _ body: (Range<Int>) -> Void) {
        if workPixels < 16_384 {
            body(0..<rows)
        } else {
            parallelRowRanges(rows, body)
        }
    }

    private enum SnapshotAction {
        case empty
        case reuseCanvas(hh: Int, cols: Int, seq: UInt64)
        case growScratch(minSamples: Int)
        case render(
            cols: Int,
            hh: Int,
            seq: UInt64,
            gen: UInt64,
            total: UInt64,
            strategy: any LiveFilmStrategy,
            reusableAnsel: LiveAnselCache?,
            isIncremental: Bool,
            copyCols: Int,
            colStride: Int,
            hasExposedWhiteForBalance: Bool
        )
    }

    private func updateRenderedCanvasLocked(_ rs: inout RenderState) -> (hh: Int, cols: Int, seq: UInt64)? {
        var minScratchSamples = Self.maxCols * max(rs.lastRenderedH, Self.targetHeight) * 3
        let cols: Int
        let hh: Int
        let curSeq: UInt64
        let curGen: UInt64
        let curTotal: UInt64
        let strategy: any LiveFilmStrategy
        let reusableAnsel: LiveAnselCache?
        let isIncremental: Bool
        let copyCols: Int
        let colStride: Int
        let hasExposedWhiteForBalance: Bool

        while true {
            if rs.renderScratch.count < minScratchSamples {
                rs.renderScratch = [UInt16](unsafeUninitializedCapacity: minScratchSamples) { _, initializedCount in
                    initializedCount = minScratchSamples
                }
            }
            if rs.renderColKinds.count < Self.maxCols {
                rs.renderColKinds = [UInt8](repeating: LiveColKind.content.rawValue, count: Self.maxCols)
            }

            let action: SnapshotAction = state.withLock { s in
                let curCols = s.filled
                let curH = s.h
                let seqNow = s.seq
                let genNow = s.geometryGen
                let totalNow = s.totalColsWritten
                if curCols < 4 || curH == 0 {
                    return .empty
                }
                let strat = s.strategy
                let cacheInterval = Self.balanceCacheInterval(forCols: curCols, height: curH)
                let anselNow: LiveAnselCache? = {
                    guard strat.usesSceneBalance, let a = s.cachedAnsel, seqNow &- s.cachedAnselSeq < cacheInterval else {
                        return nil
                    }
                    return a
                }()

                let delta64 = totalNow &- rs.lastRenderedTotal
                let canReuseCanvas = genNow == rs.lastRenderedGen
                    && curH == rs.lastRenderedH
                    && rs.lastRenderedCols > 0
                    && rs.renderedCanvas.count == curH * Self.maxCols * 3

                if canReuseCanvas,
                   delta64 == 0,
                   rs.lastRenderedCols == curCols,
                   strat.canReuseRenderedCanvas(cachedAnsel: anselNow, lastRenderedAnselID: rs.lastRenderedAnselID) {
                    return .reuseCanvas(hh: curH, cols: curCols, seq: seqNow)
                }

                let incrementalNow: Bool
                if canReuseCanvas, delta64 > 0, delta64 < UInt64(curCols) {
                    incrementalNow = strat.canRenderIncremental(cachedAnsel: anselNow, lastRenderedAnselID: rs.lastRenderedAnselID)
                } else {
                    incrementalNow = false
                }

                let copyCount = incrementalNow ? Int(delta64) : curCols
                let stride = curH * 3
                let totalSamples = copyCount * stride
                if totalSamples > rs.renderScratch.count {
                    return .growScratch(minSamples: Self.maxCols * stride)
                }

                let oldestCol = (s.head - s.filled + Self.maxCols) % Self.maxCols
                let startCol = (oldestCol + (curCols - copyCount)) % Self.maxCols
                let firstCols = min(copyCount, Self.maxCols - startCol)
                let secondCols = copyCount - firstCols
                s.ring.withUnsafeBufferPointer { src in
                    rs.renderScratch.withUnsafeMutableBufferPointer { dst in
                        guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                        let firstSamples = firstCols * stride
                        memcpy(dBase, sBase.advanced(by: startCol * stride), firstSamples * MemoryLayout<UInt16>.stride)
                        if secondCols > 0 {
                            let secondSamples = secondCols * stride
                            memcpy(dBase.advanced(by: firstSamples), sBase, secondSamples * MemoryLayout<UInt16>.stride)
                        }
                    }
                }
                let needBalanceFilter = !incrementalNow
                    && strat.usesSceneBalance
                    && anselNow == nil
                    && s.exposedWhiteInRing > 0
                    && (curCols - s.exposedWhiteInRing) >= 4
                if needBalanceFilter {
                    s.colKinds.withUnsafeBufferPointer { src in
                        rs.renderColKinds.withUnsafeMutableBufferPointer { dst in
                            guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                            memcpy(dBase, sBase.advanced(by: startCol), firstCols)
                            if secondCols > 0 {
                                memcpy(dBase.advanced(by: firstCols), sBase, secondCols)
                            }
                        }
                    }
                }

                return .render(
                    cols: curCols,
                    hh: curH,
                    seq: seqNow,
                    gen: genNow,
                    total: totalNow,
                    strategy: strat,
                    reusableAnsel: anselNow,
                    isIncremental: incrementalNow,
                    copyCols: copyCount,
                    colStride: stride,
                    hasExposedWhiteForBalance: needBalanceFilter
                )
            }

            switch action {
            case .empty:
                return nil
            case .reuseCanvas(let curH, let curCols, let seqNow):
                return (hh: curH, cols: curCols, seq: seqNow)
            case .growScratch(let needed):
                minScratchSamples = needed
                continue
            case .render(let c, let hVal, let sVal, let gVal, let tVal, let strat, let ansel, let inc, let cc, let st, let hasWhite):
                cols = c
                hh = hVal
                curSeq = sVal
                curGen = gVal
                curTotal = tVal
                strategy = strat
                reusableAnsel = ansel
                isIncremental = inc
                copyCols = cc
                colStride = st
                hasExposedWhiteForBalance = hasWhite
            }
            break
        }

        let slicePixels = copyCols * hh
        var u16 = ImageU16(uninitializedRows: hh, cols: copyCols, channels: 3)
        rs.renderScratch.withUnsafeBufferPointer { src in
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
            let (rendered, anselID) = strategy.renderIncremental(
                rgb: u16,
                cachedAnsel: reusableAnsel,
                slicePixels: slicePixels
            )
            let delta = copyCols
            let newCols = min(rs.lastRenderedCols + delta, Self.maxCols)
            let dropCols = max(0, rs.lastRenderedCols + delta - Self.maxCols)
            let keepCols = rs.lastRenderedCols - dropCols
            let deltaRowWords = delta * 3
            let dstRowStride = Self.maxCols * 3
            let dropBytes = dropCols * 3
            let keepBytes = keepCols * 3
            let canvasWorkPixels = (dropBytes > 0 ? newCols : delta) * hh
            rendered.data.withUnsafeBufferPointer { sBuf in
                rs.renderedCanvas.withUnsafeMutableBufferPointer { dBuf in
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
            rs.lastRenderedCols = newCols
            rs.lastRenderedH = hh
            rs.lastRenderedTotal = curTotal
            rs.lastRenderedGen = curGen
            rs.lastRenderedAnselID = anselID
            return (hh: hh, cols: newCols, seq: curSeq)
        }

        let (rendered, anselID) = strategy.renderFull(
            rgb: u16,
            cols: cols,
            height: hh,
            cachedAnsel: reusableAnsel,
            hasExposedWhiteForBalance: hasExposedWhiteForBalance,
            colKinds: rs.renderColKinds,
            slicePixels: slicePixels,
            allocateAnselID: { rs.allocateAnselID() },
            storeAnsel: { computed in
                state.withLock { s in
                    if s.geometryGen == curGen && (s.cachedAnsel == nil || curSeq >= s.cachedAnselSeq) {
                        s.cachedAnsel = computed
                        s.cachedAnselSeq = curSeq
                    }
                }
            }
        )

        let canvasCount = hh * Self.maxCols * 3
        if rs.renderedCanvas.count != canvasCount {
            rs.renderedCanvas = [UInt8](repeating: 0, count: canvasCount)
        }
        let srcRowStride = cols * 3
        let dstRowStride = Self.maxCols * 3
        rendered.data.withUnsafeBufferPointer { sBuf in
            rs.renderedCanvas.withUnsafeMutableBufferPointer { dBuf in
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
        rs.lastRenderedCols = cols
        rs.lastRenderedH = hh
        rs.lastRenderedTotal = curTotal
        rs.lastRenderedGen = curGen
        rs.lastRenderedAnselID = anselID
        return (hh: hh, cols: cols, seq: curSeq)
    }

    private func makeImageU8FromCanvas(_ rs: RenderState, hh: Int, cols: Int) -> ImageU8 {
        if cols == Self.maxCols {
            return ImageU8(rows: hh, cols: cols, channels: 3, data: rs.renderedCanvas)
        }
        var out = ImageU8(uninitializedRows: hh, cols: cols, channels: 3)
        let canvasStride = Self.maxCols * 3
        let outStride = cols * 3
        rs.renderedCanvas.withUnsafeBufferPointer { src in
            out.data.withUnsafeMutableBufferPointer { dst in
                guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                for y in 0..<hh {
                    memcpy(dBase.advanced(by: y * outStride), sBase.advanced(by: y * canvasStride), outStride)
                }
            }
        }
        return out
    }

    private func makeCGImageFromCanvas(_ rs: RenderState, hh: Int, cols: Int) -> CGImage? {
        guard cols > 0, hh > 0 else { return nil }
        let outStride = cols * 3
        let byteCount = hh * outStride
        guard let mutable = NSMutableData(length: byteCount) else { return nil }
        let dBase = mutable.mutableBytes.assumingMemoryBound(to: UInt8.self)
        let canvasStride = Self.maxCols * 3
        rs.renderedCanvas.withUnsafeBufferPointer { src in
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

    package func renderCGImage() -> (image: CGImage, seq: UInt64)? {
        renderState.withLock { rs in
            guard let res = updateRenderedCanvasLocked(&rs),
                  let cg = makeCGImageFromCanvas(rs, hh: res.hh, cols: res.cols) else {
                return nil
            }
            return (cg, res.seq)
        }
    }
}
