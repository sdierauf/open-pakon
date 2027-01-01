import Foundation
import CoreGraphics
import PakonProto
import PakonSidecar
import PakonImageContracts
import PakonImageFrontier



public struct OemData {
    public let negMatrix: Matrix3x10
    public let posMatrix: Matrix3x10
    public let lut: [Float]
    public let table: Table3D
}


final class RollRenderer {
    let engine: ColorEngineKind
    let film: FilmKind
    let grey: Bool
    let base: [Float]
    let flare: [Float]?
    let rpdBalance: Balance?
    let profilesDir: URL
    let slide: SlidePath?
    let oem: OemData?
    let frontierRoll: FrontierRoll?
    let rollBoxes: [[Int]]
    let lut: [Float]
    let shifts: [[Float]]?
    let rollColour: [Float]?
    private let lock = NSLock()
    private var colourLocked: Bool = false
    private var filmISO: UInt32?
    private var printLut: PrintLutKind = .kodak
    private var frontierSettings: FrontierRollSettings
    let scpLuts: [[UInt16]]?
    let scpSmooth: [[Float]]?
    let tones: [[Float]]?
    let aggr: [UInt8]?
    let citras: Bool
    let pfd: Bool
    let falloff: Falloff?
    let nra: Nra?
    let psi3Ebp: Bool
    let ebpNoise: Bool
    let blackPoint: Bool
    let measureInset: Float
    let preferGPU: Bool
    private let tablesCache = LruCache<String, Table3D>(capacity: 16)
    private let srgbTablesCache = LruCache<String, Table3D>(capacity: 16)

    var usesPreOrientedInput: Bool { frontierRoll != nil }
    var usesPostPfdFastPath: Bool { oem != nil && engine.usesRpdTable && film != .slide }

    init(
        env: RollEnv,
        req: ExportRequest,
        crops: [ImageU16],
        rollFrames: [ImageU16]?,
        mappedRibbon: NpyArray? = nil,
        slideFlare: [Float]? = nil,
        redDensityScale: Double = 1.0,
        progress: ((String, Double) -> Void)? = nil
    ) throws {
        self.engine = req.engine
        self.film = req.film
        self.grey = req.film.isGrey
        self.profilesDir = env.profilesDir
        self.citras = env.useCitras
        self.pfd = env.usePfd
        self.psi3Ebp = env.psi3Ebp
        self.ebpNoise = env.ebpNoise
        self.blackPoint = req.blackPoint
        self.measureInset = req.measureInset
        self.preferGPU = env.preferGPU
        self.frontierSettings = req.frontierSettings
        self.rollBoxes = req.allRollBoxes ?? req.frames.map { [$0.r0, $0.c0, $0.r1, $0.c1] }
        self.filmISO = Self.resolveFilmISO(req: req, repoRoot: env.repoRoot)
        self.printLut = req.printLut

        if req.engine == .frontier && req.film == .c41 {
            self.lut = []
            self.slide = nil
            self.oem = nil
            self.base = (req.dmin?.count == 3) ? req.dmin!.map(Float.init) : [64000, 64000, 64000]
            self.flare = nil
            self.shifts = nil
            self.scpLuts = nil
            self.scpSmooth = nil
            self.tones = nil
            self.aggr = nil
            self.rpdBalance = nil
            self.rollColour = nil
            self.colourLocked = false
            self.falloff = nil
            self.nra = nil

            let assets = try FrontierAssets.shared(repoRoot: env.repoRoot)
            let sidecarNegMatrix = Self.resolveSidecarNegMatrix(rawURL: req.rawURL)
            let matrix = FrontierUnitMatrix.resolveNegMatrix(
                sidecarNegMatrix: sidecarNegMatrix,
                eepromDir: env.eepromDir,
                base: assets.profileMatrix(.pakonPcOni),
                jRef: assets.unitRefJacobian
            )
            let fr: FrontierRoll
            if let mapped = mappedRibbon, !self.rollBoxes.isEmpty {
                fr = try FrontierRoll(
                    assets: assets,
                    mappedRibbon: mapped,
                    boxes: self.rollBoxes,
                    baseK: req.baseK,
                    matrix: matrix,
                    leader: req.leader,
                    dutyRatio: req.dutyRatio,
                    progress: progress
                )
            } else {
                fr = try FrontierRoll(
                    assets: assets,
                    frames: crops,
                    baseK: req.baseK,
                    matrix: matrix,
                    leader: req.leader,
                    dutyRatio: req.dutyRatio,
                    progress: progress
                )
            }
            let levels = FrontierControls(adjust: nil, settings: req.frontierSettings).uoLevels()
            fr.warm(under: levels.0, over: levels.1, progress: progress)
            self.frontierRoll = fr
            return
        }

        self.frontierRoll = nil
        self.lut = Colour.cachedC41Lut

        var eepromDecoded: Eeprom?
        if let dir = env.eepromDir {
            let bins = EepromLayout.loadDir(dir)
            let dec = EepromLayout.decode(bins)
            if dec.decodable { eepromDecoded = dec }
        }

        let engineTable = try ResourceTableCache.shared.table(named: req.engine.rpdTableResource, n: 52)

        if req.film == .slide {
            let posMat = eepromDecoded?.posMatrix ?? Colour.posMatrixDefault()
            self.slide = try? SlidePath.load(posMatrix: posMat, profilesDir: env.profilesDir)
            self.oem = nil
        } else {
            self.slide = nil
            let scaleC41 = (req.film == .c41 && redDensityScale > 1.0)
            if let negMat = eepromDecoded?.negMatrix {
                let scaled = scaleC41 ? RollEngine.scaleNegMatrixRed(negMat, scale: redDensityScale) : negMat
                self.oem = OemData(negMatrix: scaled, posMatrix: eepromDecoded?.posMatrix ?? Colour.posMatrixDefault(), lut: self.lut, table: engineTable)
            } else if req.engine == .psi24 {
                let defMat = Colour.psi24NegMatrixDefault()
                let scaled = scaleC41 ? RollEngine.scaleNegMatrixRed(defMat, scale: redDensityScale) : defMat
                self.oem = OemData(negMatrix: scaled, posMatrix: Colour.posMatrixDefault(), lut: self.lut, table: engineTable)
            } else {
                self.oem = nil
            }
        }

        if let dm = req.dmin, dm.count == 3 {
            self.base = dm.map(Float.init)
        } else if let first = crops.first {
            self.base = BalanceEngine.dmin(rgb: first)
        } else {
            self.base = [64000, 64000, 64000]
        }

        self.flare = (req.film == .slide) ? slideFlare : nil

        if req.film.isNegative && env.useSba, let o = self.oem, !crops.isEmpty {
            let sb = BalanceEngine.nativeSceneBalance(
                crops: crops,
                matrix: o.negMatrix,
                lut: self.lut,
                sceneDmin: req.dmin,
                premium: req.engine == .psi3premium
            )
            self.shifts = sb.shifts
            self.scpLuts = sb.scpLuts
            self.scpSmooth = sb.scpLuts.map { Colour.smoothScp($0, width: 9) }
            self.tones = sb.tones
            self.aggr = sb.aggr
            self.rpdBalance = nil
        } else {
            self.shifts = nil
            self.scpLuts = nil
            self.scpSmooth = nil
            self.tones = nil
            self.aggr = nil
            if req.film.isNegative, let o = self.oem {
                if let rf = rollFrames?.first {
                    self.rpdBalance = BalanceEngine.rollBalance(rgb: rf, matrix: o.negMatrix, lut: self.lut, strength: BalanceEngine.oemBalanceStrength)
                } else if let c0 = crops.first {
                    self.rpdBalance = BalanceEngine.rollBalance(rgb: c0, matrix: o.negMatrix, lut: self.lut, strength: BalanceEngine.oemBalanceStrength)
                } else {
                    self.rpdBalance = nil
                }
            } else {
                self.rpdBalance = nil
            }
        }

        if let lock = req.colourLock, lock.count == 3 {
            self.rollColour = lock
            self.colourLocked = true
        } else if let shifts = self.shifts, !shifts.isEmpty {
            var c0: [Float] = []
            var c1: [Float] = []
            var c2: [Float] = []
            c0.reserveCapacity(shifts.count)
            c1.reserveCapacity(shifts.count)
            c2.reserveCapacity(shifts.count)
            for sh in shifts {
                let m = (sh[0] + sh[1] + sh[2]) / 3.0
                c0.append(sh[0] - m)
                c1.append(sh[1] - m)
                c2.append(sh[2] - m)
            }
            let m0 = Stats.median(&c0)
            let m1 = Stats.median(&c1)
            let m2 = Stats.median(&c2)
            let mm = (m0 + m1 + m2) / 3.0
            self.rollColour = [m0 - mm, m1 - mm, m2 - mm]
            self.colourLocked = req.lockRollColour
        } else {
            self.rollColour = nil
            self.colourLocked = false
        }

        if env.useFalloff && req.film.isNegative && req.engine.usesRpdTable {
            self.falloff = Self.loadFalloff(repoRoot: env.repoRoot)
        } else {
            self.falloff = nil
        }

        if env.useNra && req.film.isNegative && req.engine.usesRpdTable {
            self.nra = try? Nra.load(anselDir: env.anselDir)
        } else {
            self.nra = nil
        }
    }

    private static func resolveSidecarNegMatrix(rawURL: URL?) -> [[Float]]? {
        guard let url = rawURL,
              let dict = Sidecar.getDict(url, section: .flat),
              let rawMat = dict["neg_matrix"] as? [[Any]],
              rawMat.count == 3,
              rawMat.allSatisfy({ $0.count == 10 }) else {
            return nil
        }
        let parsed: [[Float]] = rawMat.map { row in
            row.compactMap { v in
                if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
                if let d = v as? Double { return Float(d) }
                if let f = v as? Float { return f }
                if let n = v as? NSNumber { return n.floatValue }
                return nil
            }
        }
        guard parsed.allSatisfy({ $0.count == 10 && $0.allSatisfy(\.isFinite) }) else { return nil }
        return parsed
    }

    private static func resolveFilmISO(req: ExportRequest, repoRoot: URL) -> UInt32? {
        if let ovIso = req.dxFilmOverride?.iso, ovIso > 0 {
            return ovIso
        }
        if let rawURL = req.rawURL,
           let code = FilmMetadata.codeForRaw(rawURL),
           let dx = ProdTable.read(url: ProdTable.path(repoRoot: repoRoot)).lookup(product: code.0, generation: code.1),
           dx.iso > 0 {
            return dx.iso
        }
        return nil
    }

    static func computeSlideFlare(mapped: NpyArray) -> [Float]? {
        guard mapped.shape.count == 3, mapped.descr == "<u2" || mapped.descr == "|u2" else { return nil }
        let rows = mapped.shape[0], cols = mapped.shape[1], chs = mapped.shape[2]
        guard rows > 0, cols >= 8, chs == 3 else { return nil }
        let (rc, ov1) = rows.multipliedReportingOverflow(by: cols)
        let (elems, ov2) = rc.multipliedReportingOverflow(by: 3)
        let (bytes, ov3) = elems.multipliedReportingOverflow(by: 2)
        guard !ov1 && !ov2 && !ov3, mapped.payloadOffset >= 0, bytes <= mapped.data.count - mapped.payloadOffset else { return nil }

        let rowStep = max(1, (rows + 2999) / 3000)
        let colStep = max(1, (cols + 399) / 400)
        let outRows = (rows + rowStep - 1) / rowStep
        let outCols = (cols + colStep - 1) / colStep
        guard outRows > 0, outCols >= 8 else { return nil }

        var sub = ImageU16(uninitializedRows: outRows, cols: outCols, channels: 3)
        let srcRowStride = cols * 3
        mapped.data.withUnsafeBytes { raw in
            guard let rawBase = raw.baseAddress else { return }
            let src = rawBase.advanced(by: mapped.payloadOffset).assumingMemoryBound(to: UInt16.self)
            sub.data.withUnsafeMutableBufferPointer { dstBuf in
                guard let dst = dstBuf.baseAddress else { return }
                for dy in 0..<outRows {
                    let sRow = src.advanced(by: (dy * rowStep) * srcRowStride)
                    let dRow = dst.advanced(by: dy * outCols * 3)
                    for dx in 0..<outCols {
                        let sp = (dx * colStep) * 3
                        let dp = dx * 3
                        dRow[dp]     = sRow[sp]
                        dRow[dp + 1] = sRow[sp + 1]
                        dRow[dp + 2] = sRow[sp + 2]
                    }
                }
            }
        }
        let gaps = Slide.findSlideGaps(rgb: sub, minRows: max(2, 80 / rowStep), k: 3.0)
        return Slide.measureSlideFlare(rgb: sub, gaps: gaps)
    }

    private static func loadFalloff(repoRoot: URL) -> Falloff? {
        let p = repoRoot.appendingPathComponent("oem/ansel/falloff/falloff-srcType-SUC-NEGATIVE_35-NO.dpi")
        guard let text = try? String(contentsOf: p, encoding: .utf8) else {
            return nil
        }
        var scale: Float?
        var maxV: Float?
        var stops: Float?
        for rawLine in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count == 2 else { continue }
            let key = parts[0].lowercased()
            if key == "scale" { scale = Float(parts[1]) }
            if key == "max" { maxV = Float(parts[1]) }
            if key == "stops" { stops = Float(parts[1]) }
        }
        if let sc = scale, let mx = maxV, let st = stops {
            return Falloff(scale: sc, max: mx, stops: st)
        }
        return nil
    }

    func setColourLock(_ on: Bool) {
        lock.lock()
        colourLocked = on
        lock.unlock()
    }

    func isColourLocked() -> Bool {
        lock.lock()
        let v = colourLocked
        lock.unlock()
        return v
    }

    func setFilmISO(_ iso: UInt32?) {
        let normalized = iso.flatMap { $0 > 0 ? $0 : nil }
        lock.lock()
        filmISO = normalized
        lock.unlock()
    }

    func currentFilmISO() -> UInt32? {
        lock.lock()
        let v = filmISO
        lock.unlock()
        return v
    }

    func setPrintLut(_ lut: PrintLutKind) {
        lock.lock()
        printLut = lut
        lock.unlock()
    }

    func currentPrintLut() -> PrintLutKind {
        lock.lock()
        let v = printLut
        lock.unlock()
        return v
    }

    func setFrontierSettings(_ settings: FrontierRollSettings) {
        lock.lock()
        frontierSettings = settings
        lock.unlock()
    }

    func currentFrontierSettings() -> FrontierRollSettings {
        lock.lock()
        let v = frontierSettings
        lock.unlock()
        return v
    }

    func releaseKept() {
        frontierRoll?.releaseKept()
    }

    func renderFrontier(
        rollFrameIndex: Int,
        orientedPart: ImageU16,
        adj: Adjust?,
        needU8: Bool,
        isPreview: Bool,
        partHash: UInt64 = 0,
        frontierSettings explicitFrontierSettings: FrontierRollSettings? = nil
    ) throws -> (Picture16, ImageU8) {
        guard let fr = frontierRoll else {
            throw PakonImageError.message("Frontier renderer requested without initialized FrontierRoll")
        }
        let settings = explicitFrontierSettings ?? currentFrontierSettings()
        let controls = FrontierControls(adjust: adj?.cleaned, settings: settings)
        let workers = ParallelContext.isInOuterParallelism ? 1 : 4
        if isPreview {
            let u8 = try fr.renderPreviewU8(
                frameIndex: rollFrameIndex,
                orientedPart: orientedPart,
                partHash: partHash,
                controls: controls,
                workers: workers,
                preferGPU: preferGPU
            )
            return (.rgb(ImageU16(rows: 0, cols: 0, channels: 3)), u8)
        } else {
            let (u16, u8) = try fr.renderExport(
                frameIndex: rollFrameIndex,
                orientedPart: orientedPart,
                controls: controls,
                needU8: needU8,
                workers: workers,
                preferGPU: preferGPU
            )
            return (.rgb(u16), u8)
        }
    }

    enum FilmISOSelection {
        case rendererDefault
        case explicit(UInt32?)
    }

    enum PrintLutSelection {
        case rendererDefault
        case explicit(PrintLutKind)
    }

    private func resolvedISO(_ selection: FilmISOSelection) -> UInt32? {
        switch selection {
        case .rendererDefault:
            return currentFilmISO()
        case .explicit(let iso):
            return iso.flatMap { $0 > 0 ? $0 : nil }
        }
    }

    private func resolvedPrintLut(_ selection: PrintLutSelection) -> PrintLutKind {
        switch selection {
        case .rendererDefault:
            return currentPrintLut()
        case .explicit(let lut):
            return lut
        }
    }

    private func resolveOemTable(for lut: PrintLutKind, adj cleanedAdj: Adjust?) throws -> Table3D {
        let base = try ResourceTableCache.shared.rpdTable(for: engine, printLut: lut)
        if let a = cleanedAdj, (a.saturation != 0 || a.tone != .none) {
            return try tableFor(
                base: base,
                profileURL: profilesDir.appendingPathComponent(engine.rpdProfileFilename),
                adj: a,
                tableIdentity: lut.tableIdentity(for: engine),
                isRpd: true
            )
        }
        return base
    }

    func tableFor(
        base: Table3D,
        profileURL: URL,
        adj: Adjust,
        tableIdentity: String? = nil,
        isRpd: Bool? = nil
    ) throws -> Table3D {
        let id = tableIdentity ?? "tok:\(base.cacheToken)"
        let rpdTag = isRpd.map { $0 ? "1" : "0" } ?? "auto"
        let key = "\(id)|\(profileURL.lastPathComponent)|\(rpdTag)|\(adj.saturation)|\(adj.tone.rawValue)"
        lock.lock()
        if let cached = tablesCache.get(key) {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let built = try ICC.adjustedTable(
            base: base,
            inputProfileURL: profileURL,
            saturation: adj.saturation,
            tone: adj.tone,
            tableIdentity: tableIdentity,
            isRpd: isRpd
        )
        lock.lock()
        tablesCache.put(key, built)
        lock.unlock()
        return built
    }

    func srgbTableFor(adj: Adjust) throws -> Table3D {
        let key = "srgb_\(adj.saturation)_\(adj.tone.rawValue)"
        lock.lock()
        if let cached = srgbTablesCache.get(key) {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let built = try ICC.srgbAdjustTable(folder: profilesDir, saturation: adj.saturation, tone: adj.tone, n: 33)
        lock.lock()
        srgbTablesCache.put(key, built)
        lock.unlock()
        return built
    }

    func balanceOf(frameIndex i: Int) -> Balance? {
        if let shifts = shifts, i < shifts.count {
            var o = shifts[i]
            if isColourLocked(), let c = rollColour {
                let n = (o[0] + o[1] + o[2]) / 3.0
                o = [n + c[0], n + c[1], n + c[2]]
            }
            return Balance(gain: [1, 1, 1], offset: o)
        }
        return rpdBalance
    }

    /// Returns the zero-centered RPD color offset that per-frame SBA applied to frame `i`
    /// relative to the roll median (`rollColour`), or `nil` when roll color lock is active
    /// or per-frame SBA shifts are unavailable.
    func sbaColorDelta(frameIndex i: Int) -> SIMD3<Float>? {
        guard !isColourLocked(), let shifts, i >= 0, i < shifts.count, let rc = rollColour, rc.count == 3 else {
            return nil
        }
        let sh = shifts[i]
        guard sh.count == 3 else { return nil }
        let m = (sh[0] + sh[1] + sh[2]) / 3.0
        let d0 = (sh[0] - m) - rc[0]
        let d1 = (sh[1] - m) - rc[1]
        let d2 = (sh[2] - m) - rc[2]
        guard d0.isFinite && d1.isFinite && d2.isFinite else { return nil }
        let dm = (d0 + d1 + d2) / 3.0
        return SIMD3<Float>(d0 - dm, d1 - dm, d2 - dm)
    }

    func toneOf(frameIndex i: Int) -> ToneScale? {
        guard let tones = tones, i < tones.count else { return nil }
        let t = tones[i]
        if !citras { return .point(t) }
        let low = aggr.flatMap { i < $0.count ? $0[i] < 2 : nil } ?? false
        if low { return .ast(t) }
        return pfd ? .pfd(t) : .citras(t)
    }

    static func psi24DecisionAdjust(_ adj: Adjust?) -> Adjust? {
        guard let a = adj else { return nil }
        return Adjust(red: a.red, green: a.green, blue: a.blue, brightness: a.brightness).cleaned
    }

    func field(frameIndex i: Int, part: ImageU16, adj: Adjust?) -> [Float]? {
        guard let o = oem else { return nil }
        var a = adj ?? Adjust()
        a.contrast = 0
        a.sharpness = 0
        return Colour.rpdField(rgb: part, matrix: o.negMatrix, lut: o.lut, scpF: scpSmooth, bal: balanceOf(frameIndex: i), adj: a.cleaned)
    }

    func decisionsFrom(baseField: [Float], width: Int, height: Int, adj: Adjust?) -> HqParams? {
        guard engine == .psi24 && !grey else { return nil }
        if measureInset > 0.0 {
            let dy = Output.insetPx(height, inset: measureInset)
            let dx = Output.insetPx(width, inset: measureInset)
            if (dy > 0 || dx > 0) && height > 2 * dy && width > 2 * dx {
                let iw = width - 2 * dx, ih = height - 2 * dy
                var insetF = [Float](repeating: 0, count: ih * iw * 3)
                for y in 0..<ih {
                    let sOff = ((y + dy) * width + dx) * 3
                    let dOff = y * iw * 3
                    insetF.replaceSubrange(dOff..<(dOff + iw * 3), with: baseField[sOff..<(sOff + iw * 3)])
                }
                return PSI24.hqDecisionsShifted(base: insetF, width: iw, height: ih, off: adj?.offsets, gamma: .auto(cap: PSI24.gammaCap))
            }
        }
        return PSI24.hqDecisionsShifted(base: baseField, width: width, height: height, off: adj?.offsets, gamma: .auto(cap: PSI24.gammaCap))
    }

    private static func u16ToU8Rounded(_ img: ImageU16) -> ImageU8 {
        let h = img.rows, w = img.cols, ch = img.channels
        let count = h * w * ch
        guard count > 0 else { return ImageU8(rows: h, cols: w, channels: ch) }
        let rowLen = w * ch
        let data = [UInt8](unsafeUninitializedCapacity: count) { dstBuf, initializedCount in
            img.data.withUnsafeBufferPointer { srcBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                parallelRowRanges(h) { yRange in
                    let start = yRange.lowerBound * rowLen
                    let end = yRange.upperBound * rowLen
                    for i in start..<end {
                        dst[i] = UInt8((UInt32(src[i]) + 128) / 257)
                    }
                }
            }
            initializedCount = count
        }
        return ImageU8(rows: h, cols: w, channels: ch, data: data)
    }

    /// Applies the display-code toe in place to the final gamma sRGB image.
    private static func applyShadowToe(_ toe: ShadowToe?, to image: inout ImageU16) {
        guard let toe, image.channels == 3, image.rows > 0, image.cols > 0 else { return }
        let applicator = ShadowToe.Applicator(toe)
        let rows = image.rows
        let rowLen = image.cols * 3
        image.data.withUnsafeMutableBufferPointer { buffer in
            guard let pixels = buffer.baseAddress else { return }
            parallelRows(rows) { y in
                let start = y * rowLen
                for p in stride(from: start, to: start + rowLen, by: 3) {
                    let adjusted = applicator.applying(to: SIMD3<Float>(
                        Float(pixels[p]) / 65535,
                        Float(pixels[p + 1]) / 65535,
                        Float(pixels[p + 2]) / 65535
                    ))
                    pixels[p] = UInt16(min(65535, max(0, adjusted.x * 65535 + 0.5)))
                    pixels[p + 1] = UInt16(min(65535, max(0, adjusted.y * 65535 + 0.5)))
                    pixels[p + 2] = UInt16(min(65535, max(0, adjusted.z * 65535 + 0.5)))
                }
            }
        }
    }

    /// Returns a copy of `adj` with post-LUT fields (`sharpness`, `clahe`, `shadowToe`) cleared
    /// so pre-LUT OEM/Slide/PSI24 stages do not run legacy 3x3 USM and default post-only edits
    /// hit fast `adj == nil` render paths.
    private static func preLutAdjust(_ adj: Adjust?) -> Adjust? {
        guard var a = adj else { return nil }
        a.sharpness = 0
        a.clahe = 0
        a.shadowToe = nil
        return a.cleaned
    }

    /// Applies post-LUT Balanced Film Sharpness (RL deconv + edge-masked dye-cloud chroma)
    /// followed by halo-free Fast Local Laplacian local contrast.
    private func applyFilmPostProcess(_ img: inout ImageU16, cleanedAdj: Adjust?, isGrey: Bool, filmISO: UInt32?) {
        if let sharp = cleanedAdj?.sharpAmount, sharp > 0 {
            FilmSharpness.apply(&img, amount: sharp, isGrey: isGrey, iso: filmISO, preferGPU: preferGPU)
        }
        if let lc = cleanedAdj?.claheStrength, lc > 0 {
            LocalLaplacian.apply(&img, sliderStrength: lc, iso: filmISO, preferGPU: preferGPU)
        }
    }

    func render(
        frameIndex i: Int,
        part: ImageU16,
        adj: Adjust?,
        decisions: HqParams? = nil,
        film: FilmKind,
        needU8: Bool = true,
        filmISO: FilmISOSelection = .rendererDefault,
        printLut: PrintLutSelection = .rendererDefault
    ) throws -> (Picture16, ImageU8) {
        let activeISO = resolvedISO(filmISO)
        let activePrintLut = resolvedPrintLut(printLut)
        let cleanedAdj = adj?.cleaned
        let preLutAdj = Self.preLutAdjust(cleanedAdj)
        let isToned = (cleanedAdj?.tone ?? .none) != .none
        let emptyU8 = ImageU8(rows: 0, cols: 0, channels: 3)
        if film == .slide {
            var out: ImageU16
            if let sp = slide {
                if let a = preLutAdj {
                    let rommProfile = profilesDir.appendingPathComponent("romm.pf")
                    let tbl = (a.saturation != 0 || a.tone != .none)
                        ? try tableFor(base: sp.romm, profileURL: rommProfile, adj: a, tableIdentity: "romm.pf", isRpd: false)
                        : sp.romm
                    out = Slide.renderSlideAdjusted(rgb: part, slidePath: sp, flare: flare, adj: a, table: tbl, preferGPU: preferGPU)
                } else {
                    out = Slide.renderSlide(rgb: part, slidePath: sp, flare: flare, preferGPU: preferGPU)
                }
            } else {
                out = part
            }
            applyFilmPostProcess(&out, cleanedAdj: cleanedAdj, isGrey: isToned, filmISO: activeISO)
            Self.applyShadowToe(film.isNegative && !film.isGrey ? cleanedAdj?.shadowToe : nil, to: &out)
            if blackPoint {
                Output.autoBlackPointWithin(&out, inset: measureInset)
            }
            let pic = Picture16.rgb(out)
            return (pic, needU8 ? Output.toU8(pic) : emptyU8)
        }

        guard let o = oem else {
            var pos = Fallback.invertC41(rgb: part, base: base, lut: lut)
            if let a = cleanedAdj {
                let contrast = a.contrastSlope
                let off = a.offsets
                let zone = a.zoneAdjust
                let hasOff = off.0 != 0 || off.1 != 0 || off.2 != 0
                if contrast != 0 || hasOff || zone.isActive {
                    let toRpd: Float = 4095.0 / 65535.0
                    let fromRpd: Float = 65535.0 / 4095.0
                    let h = pos.rows, w = pos.cols
                    pos.data.withUnsafeMutableBufferPointer { buf in
                        guard let ptr = buf.baseAddress else { return }
                        parallelRows(h) { y in
                            let rOff = y * w * 3
                            for x in 0..<w {
                                let p = rOff + x * 3
                                let r = Colour.rpdUser(
                                    (Float(ptr[p]) * toRpd, Float(ptr[p + 1]) * toRpd, Float(ptr[p + 2]) * toRpd),
                                    contrast: contrast,
                                    off: off,
                                    zone: zone
                                )
                                ptr[p] = UInt16(min(max(r.0 * fromRpd + 0.5, 0), 65535))
                                ptr[p + 1] = UInt16(min(max(r.1 * fromRpd + 0.5, 0), 65535))
                                ptr[p + 2] = UInt16(min(max(r.2 * fromRpd + 0.5, 0), 65535))
                            }
                        }
                    }
                }
                if a.saturation != 0 || a.tone != .none {
                    let tbl = try srgbTableFor(adj: a)
                    ICC.applySrgbTable(&pos, table: tbl, preferGPU: preferGPU)
                }
                applyFilmPostProcess(&pos, cleanedAdj: a, isGrey: grey || isToned, filmISO: activeISO)
                Self.applyShadowToe(film.isNegative && !film.isGrey ? a.shadowToe : nil, to: &pos)
            }
            let keepColour = (cleanedAdj?.tone ?? .none) != .none
            let pic: Picture16
            if grey && !keepColour {
                var g = Colour.toGrey(pos)
                if blackPoint {
                    Output.autoBlackPointWithin(&g, inset: measureInset)
                }
                pic = .grey(g)
            } else {
                if blackPoint {
                    Output.autoBlackPointWithin(&pos, inset: measureInset)
                }
                pic = .rgb(pos)
            }
            let u8 = needU8 ? Output.toU8(pic) : emptyU8
            return (pic, u8)
        }

        if engine == .psi24 && !grey {
            let f = field(frameIndex: i, part: part, adj: preLutAdj) ?? []
            let w = part.cols, h = part.rows
            let opts = HqOptions(lossModel: true, noiseFilter: ebpNoise)
            var img: ImageU16
            if let d = decisions {
                img = PSI24.renderHqGiven(rpd: f, width: w, height: h, params: d, opts: opts)
            } else {
                let decisionAdj = Self.psi24DecisionAdjust(cleanedAdj)
                let df: [Float]
                if decisionAdj == preLutAdj {
                    df = f
                } else {
                    df = field(frameIndex: i, part: part, adj: decisionAdj) ?? f
                }
                let params: HqParams
                if measureInset > 0.0 {
                    let dy = Output.insetPx(h, inset: measureInset)
                    let dx = Output.insetPx(w, inset: measureInset)
                    if (dy > 0 || dx > 0) && h > 2 * dy && w > 2 * dx {
                        let iw = w - 2 * dx, ih = h - 2 * dy
                        var insetF = [Float](repeating: 0, count: ih * iw * 3)
                        for y in 0..<ih {
                            let sOff = ((y + dy) * w + dx) * 3
                            let dOff = y * iw * 3
                            insetF.replaceSubrange(dOff..<(dOff + iw * 3), with: df[sOff..<(sOff + iw * 3)])
                        }
                        var q = PSI24.preEbp(rpd: insetF, width: iw, height: ih)
                        params = EBP.hqParams(&q, gamma: .auto(cap: PSI24.gammaCap))
                    } else {
                        var q = PSI24.preEbp(rpd: df, width: w, height: h)
                        params = EBP.hqParams(&q, gamma: .auto(cap: PSI24.gammaCap))
                    }
                } else {
                    var q = PSI24.preEbp(rpd: df, width: w, height: h)
                    params = EBP.hqParams(&q, gamma: .auto(cap: PSI24.gammaCap))
                }
                img = PSI24.renderHqGiven(rpd: f, width: w, height: h, params: params, opts: opts)
            }

            if let c = cleanedAdj?.contrast, c != 0 {
                PSI24.applyContrast(&img, contrast: c)
            }
            if let a = cleanedAdj, (a.saturation != 0 || a.tone != .none) {
                let tbl = try srgbTableFor(adj: a)
                ICC.applySrgbTable(&img, table: tbl, preferGPU: preferGPU)
            }
            applyFilmPostProcess(&img, cleanedAdj: cleanedAdj, isGrey: isToned, filmISO: activeISO)
            Self.applyShadowToe(film.isNegative && !film.isGrey ? cleanedAdj?.shadowToe : nil, to: &img)
            if blackPoint {
                Output.autoBlackPointWithin(&img, inset: measureInset)
            }
            if needU8 {
                return (.rgb(img), Self.u16ToU8Rounded(img))
            }
            return (.rgb(img), emptyU8)
        }

        // PSI 3 / PSI 3 Premium / B&W table render
        let tbl = try resolveOemTable(for: activePrintLut, adj: cleanedAdj)
        let out = Colour.renderOemScp(
            rgb: part,
            matrix: o.negMatrix,
            lut: o.lut,
            table: tbl,
            scpU: scpLuts,
            bal: balanceOf(frameIndex: i),
            falloff: falloff,
            tone: toneOf(frameIndex: i),
            nra: nra,
            adj: preLutAdj,
            grey: grey,
            preferGPU: preferGPU
        )
        return finishOemRender(out, cleanedAdj: cleanedAdj, film: film, needU8: needU8, filmISO: activeISO)
    }

    func computePostPfdBase(
        frameIndex i: Int,
        rgb: ImageU16
    ) -> [Float] {
        guard let o = oem else { return [] }
        return Colour.computePostPfdBase(
            rgb: rgb,
            matrix: o.negMatrix,
            lut: o.lut,
            scpU: scpLuts,
            bal: balanceOf(frameIndex: i),
            falloff: falloff,
            tone: toneOf(frameIndex: i),
            preferGPU: preferGPU
        )
    }

    func computePostPfdBase(
        frameIndex i: Int,
        base: [UInt16],
        rows: Int,
        cols: Int
    ) -> [Float] {
        Colour.computePostPfdBase(
            base: base,
            rows: rows,
            cols: cols,
            scpU: scpLuts,
            bal: balanceOf(frameIndex: i),
            falloff: falloff,
            tone: toneOf(frameIndex: i)
        )
    }

    func renderFromPostPfdBase(
        postPfd: [Float],
        rows: Int,
        cols: Int,
        adj: Adjust?,
        film: FilmKind,
        needU8: Bool = true,
        filmISO: FilmISOSelection = .rendererDefault,
        printLut: PrintLutSelection = .rendererDefault
    ) throws -> (Picture16, ImageU8) {
        let activeISO = resolvedISO(filmISO)
        let activePrintLut = resolvedPrintLut(printLut)
        let cleanedAdj = adj?.cleaned
        let preLutAdj = Self.preLutAdjust(cleanedAdj)
        let emptyU8 = ImageU8(rows: 0, cols: 0, channels: 3)
        guard oem != nil else {
            return (.rgb(ImageU16(rows: rows, cols: cols, channels: 3)), emptyU8)
        }
        let tbl = try resolveOemTable(for: activePrintLut, adj: cleanedAdj)
        let out = Colour.renderFromPostPfdBase(
            postPfd: postPfd,
            rows: rows,
            cols: cols,
            table: tbl,
            adj: preLutAdj,
            grey: grey,
            preferGPU: preferGPU
        )
        return finishOemRender(out, cleanedAdj: cleanedAdj, film: film, needU8: needU8, filmISO: activeISO)
    }

    func renderFromPostNraBase(
        frameIndex i: Int,
        base: [UInt16],
        rows: Int,
        cols: Int,
        adj: Adjust?,
        film: FilmKind,
        needU8: Bool = true,
        filmISO: FilmISOSelection = .rendererDefault,
        printLut: PrintLutSelection = .rendererDefault
    ) throws -> (Picture16, ImageU8) {
        let activeISO = resolvedISO(filmISO)
        let activePrintLut = resolvedPrintLut(printLut)
        let cleanedAdj = adj?.cleaned
        let preLutAdj = Self.preLutAdjust(cleanedAdj)
        let emptyU8 = ImageU8(rows: 0, cols: 0, channels: 3)
        guard oem != nil else {
            return (.rgb(ImageU16(rows: rows, cols: cols, channels: 3)), emptyU8)
        }
        let tbl = try resolveOemTable(for: activePrintLut, adj: cleanedAdj)
        let out = Colour.renderFromPostNraBase(
            base: base,
            rows: rows,
            cols: cols,
            table: tbl,
            scpU: scpLuts,
            bal: balanceOf(frameIndex: i),
            falloff: falloff,
            tone: toneOf(frameIndex: i),
            adj: preLutAdj,
            grey: grey,
            preferGPU: preferGPU
        )
        return finishOemRender(out, cleanedAdj: cleanedAdj, film: film, needU8: needU8, filmISO: activeISO)
    }

    private func finishOemRender(_ initialOut: ImageU16, cleanedAdj: Adjust?, film: FilmKind, needU8: Bool, filmISO: UInt32?) -> (Picture16, ImageU8) {
        let emptyU8 = ImageU8(rows: 0, cols: 0, channels: 3)
        let isToned = (cleanedAdj?.tone ?? .none) != Tone.none
        var out = initialOut
        if psi3Ebp && !grey {
            _ = EBP.applyToSrgb16(&out, gamma: .auto(cap: PSI24.gammaCap))
            applyFilmPostProcess(&out, cleanedAdj: cleanedAdj, isGrey: isToned, filmISO: filmISO)
            Self.applyShadowToe(film.isNegative && !film.isGrey ? cleanedAdj?.shadowToe : nil, to: &out)
            if blackPoint {
                Output.autoBlackPointWithin(&out, inset: measureInset)
            }
            if needU8 {
                return (.rgb(out), Self.u16ToU8Rounded(out))
            }
            return (.rgb(out), emptyU8)
        }
        applyFilmPostProcess(&out, cleanedAdj: cleanedAdj, isGrey: grey || isToned, filmISO: filmISO)
        Self.applyShadowToe(film.isNegative && !film.isGrey ? cleanedAdj?.shadowToe : nil, to: &out)
        let pic: Picture16
        if grey && !isToned {
            var g = Colour.toGrey(out)
            if blackPoint {
                Output.autoBlackPointWithin(&g, inset: measureInset)
            }
            pic = .grey(g)
        } else {
            if blackPoint {
                Output.autoBlackPointWithin(&out, inset: measureInset)
            }
            pic = .rgb(out)
        }
        return (pic, needU8 ? Output.toU8(pic) : emptyU8)
    }
}

