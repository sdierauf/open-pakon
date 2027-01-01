import Foundation
import Synchronization
import PakonProto
import PakonImageContracts
import PakonImageFrontier

/// Immutable post-processing configuration shared across all color render backends.
struct RenderPostConfig: Sendable {
    let blackPoint: Bool
    let measureInset: Float
    let preferGPU: Bool
    let profilesDir: URL
}

/// Thread-safe per-roll cache for adjusted 3D LUTs and sRGB adjustment tables.
final class RenderTableCache: @unchecked Sendable {
    private struct Storage {
        var tables = LruCache<String, Table3D>(capacity: 16)
        var srgbTables = LruCache<String, Table3D>(capacity: 16)
    }

    let profilesDir: URL
    private let storage = Mutex(Storage())

    init(profilesDir: URL) {
        self.profilesDir = profilesDir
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
        if let cached = storage.withLock({ $0.tables.get(key) }) {
            return cached
        }
        let built = try ICC.adjustedTable(
            base: base,
            inputProfileURL: profileURL,
            saturation: adj.saturation,
            tone: adj.tone,
            tableIdentity: tableIdentity,
            isRpd: isRpd
        )
        storage.withLock { $0.tables.put(key, built) }
        return built
    }

    func srgbTableFor(adj: Adjust) throws -> Table3D {
        let key = "srgb_\(adj.saturation)_\(adj.tone.rawValue)"
        if let cached = storage.withLock({ $0.srgbTables.get(key) }) {
            return cached
        }
        let built = try ICC.srgbAdjustTable(folder: profilesDir, saturation: adj.saturation, tone: adj.tone, n: 33)
        storage.withLock { $0.srgbTables.put(key, built) }
        return built
    }

    func resolveOemTable(for engine: ColorEngineKind, printLut: PrintLutKind, adj cleanedAdj: Adjust?) throws -> Table3D {
        let base = try ResourceTableCache.shared.rpdTable(for: engine, printLut: printLut)
        if let a = cleanedAdj, (a.saturation != 0 || a.tone != .none) {
            return try tableFor(
                base: base,
                profileURL: profilesDir.appendingPathComponent(engine.rpdProfileFilename),
                adj: a,
                tableIdentity: printLut.tableIdentity(for: engine),
                isRpd: true
            )
        }
        return base
    }
}

/// Per-roll scene balance state shared by OEM RPD and PSI 2.4 negative backends.
struct RollSbaState {
    let shifts: [[Float]]?
    let scpLuts: [[UInt16]]?
    let scpSmooth: [[Float]]?
    let tones: [[Float]]?
    let aggr: [UInt8]?
    let rpdBalance: Balance?
    let rollColour: [Float]?

    static func compute(
        env: RollEnv,
        req: ExportRequest,
        oem: OemData,
        crops: [ImageU16],
        rollFrames: [ImageU16]?
    ) -> (sba: RollSbaState, initialColourLocked: Bool) {
        let shifts: [[Float]]?
        let scpLuts: [[UInt16]]?
        let scpSmooth: [[Float]]?
        let tones: [[Float]]?
        let aggr: [UInt8]?
        let rpdBalance: Balance?

        if req.film.isNegative && env.useSba, !crops.isEmpty {
            let sb = BalanceEngine.nativeSceneBalance(
                crops: crops,
                matrix: oem.negMatrix,
                lut: oem.lut,
                sceneDmin: req.dmin,
                premium: req.engine == .psi3premium
            )
            shifts = sb.shifts
            scpLuts = sb.scpLuts
            scpSmooth = sb.scpLuts.map { Colour.smoothScp($0, width: 9) }
            tones = sb.tones
            aggr = sb.aggr
            rpdBalance = nil
        } else {
            shifts = nil
            scpLuts = nil
            scpSmooth = nil
            tones = nil
            aggr = nil
            if req.film.isNegative {
                if let rf = rollFrames?.first {
                    rpdBalance = BalanceEngine.rollBalance(
                        rgb: rf,
                        matrix: oem.negMatrix,
                        lut: oem.lut,
                        strength: BalanceEngine.oemBalanceStrength
                    )
                } else if let c0 = crops.first {
                    rpdBalance = BalanceEngine.rollBalance(
                        rgb: c0,
                        matrix: oem.negMatrix,
                        lut: oem.lut,
                        strength: BalanceEngine.oemBalanceStrength
                    )
                } else {
                    rpdBalance = nil
                }
            } else {
                rpdBalance = nil
            }
        }

        let rollColour: [Float]?
        let initialLocked: Bool
        if let lock = req.colourLock, lock.count == 3 {
            rollColour = lock
            initialLocked = true
        } else if let shifts, !shifts.isEmpty {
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
            rollColour = [m0 - mm, m1 - mm, m2 - mm]
            initialLocked = req.lockRollColour
        } else {
            rollColour = nil
            initialLocked = false
        }

        let state = RollSbaState(
            shifts: shifts,
            scpLuts: scpLuts,
            scpSmooth: scpSmooth,
            tones: tones,
            aggr: aggr,
            rpdBalance: rpdBalance,
            rollColour: rollColour
        )
        return (state, initialLocked)
    }

    func balanceOf(frameIndex i: Int, colourLocked: Bool) -> Balance? {
        if let shifts, i < shifts.count {
            var o = shifts[i]
            if colourLocked, let c = rollColour {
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
    func sbaColorDelta(frameIndex i: Int, colourLocked: Bool) -> SIMD3<Float>? {
        guard !colourLocked, let shifts, i >= 0, i < shifts.count, let rc = rollColour, rc.count == 3 else {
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

    func toneOf(frameIndex i: Int, citras: Bool, pfd: Bool) -> ToneScale? {
        guard let tones, i < tones.count else { return nil }
        let t = tones[i]
        if !citras { return .point(t) }
        let low = aggr.flatMap { i < $0.count ? $0[i] < 2 : nil } ?? false
        if low { return .ast(t) }
        return pfd ? .pfd(t) : .citras(t)
    }
}

/// Per-frame render invocation parameters passed to a `ColorRenderBackend`.
struct RenderContext {
    let film: FilmKind
    let adj: Adjust?
    let needU8: Bool
    let isPreview: Bool
    let filmISO: UInt32?
    let printLut: PrintLutKind
    let colourLocked: Bool
    let frontierSettings: FrontierRollSettings
    let decisions: HqParams?
    let partHash: UInt64
    let tableCache: RenderTableCache
}

/// Unified color rendering backend contract. Each conformer holds only its own
/// non-optional engine state and inherits the shared film post-processing tail mixin.
protocol ColorRenderBackend: AnyObject {
    var postConfig: RenderPostConfig { get }
    var requiresPreOrientedInput: Bool { get }
    var usesPostPfdFastPath: Bool { get }
    var supportsPsi24Decisions: Bool { get }
    var maxExportWorkersCap: Int? { get }
    var oemData: OemData? { get }
    var nraState: Nra? { get }
    var slideFlare: [Float]? { get }
    var sbaState: RollSbaState? { get }

    func releaseKept()
    func render(frameIndex: Int, part: ImageU16, context: RenderContext) throws -> (Picture16, ImageU8)
    func rpdField(frameIndex: Int, part: ImageU16, adj: Adjust?, colourLocked: Bool) -> [Float]?
    func decisionsFrom(baseField: [Float], width: Int, height: Int, adj: Adjust?) -> HqParams?
    func computePostNraBase(rgb: ImageU16) -> [UInt16]
    func computePostPfdBase(frameIndex: Int, rgb: ImageU16, colourLocked: Bool) -> [Float]
    func computePostPfdBase(frameIndex: Int, base: [UInt16], rows: Int, cols: Int, colourLocked: Bool) -> [Float]
    func renderFromPostPfdBase(postPfd: [Float], rows: Int, cols: Int, context: RenderContext) throws -> (Picture16, ImageU8)
    func renderFromPostNraBase(frameIndex: Int, base: [UInt16], rows: Int, cols: Int, context: RenderContext) throws -> (Picture16, ImageU8)
}

extension ColorRenderBackend {
    var requiresPreOrientedInput: Bool { false }
    var usesPostPfdFastPath: Bool { false }
    var supportsPsi24Decisions: Bool { false }
    var maxExportWorkersCap: Int? { nil }
    var oemData: OemData? { nil }
    var nraState: Nra? { nil }
    var slideFlare: [Float]? { nil }
    var sbaState: RollSbaState? { nil }

    func releaseKept() {}

    func rpdField(frameIndex: Int, part: ImageU16, adj: Adjust?, colourLocked: Bool) -> [Float]? {
        nil
    }

    func decisionsFrom(baseField: [Float], width: Int, height: Int, adj: Adjust?) -> HqParams? {
        nil
    }

    func computePostNraBase(rgb: ImageU16) -> [UInt16] {
        []
    }

    func computePostPfdBase(frameIndex: Int, rgb: ImageU16, colourLocked: Bool) -> [Float] {
        []
    }

    func computePostPfdBase(frameIndex: Int, base: [UInt16], rows: Int, cols: Int, colourLocked: Bool) -> [Float] {
        []
    }

    func renderFromPostPfdBase(postPfd: [Float], rows: Int, cols: Int, context: RenderContext) throws -> (Picture16, ImageU8) {
        (.rgb(ImageU16(rows: rows, cols: cols, channels: 3)), ImageU8(rows: 0, cols: 0, channels: 3))
    }

    func renderFromPostNraBase(frameIndex: Int, base: [UInt16], rows: Int, cols: Int, context: RenderContext) throws -> (Picture16, ImageU8) {
        (.rgb(ImageU16(rows: rows, cols: cols, channels: 3)), ImageU8(rows: 0, cols: 0, channels: 3))
    }

    // MARK: - Shared Post-Processing Mixin

    /// Clears post-LUT fields (`sharpness`, `clahe`, `shadowToe`) so pre-LUT stages do not run
    /// legacy 3x3 USM and post-only edits hit fast `adj == nil` render paths.
    static func preLutAdjust(_ adj: Adjust?) -> Adjust? {
        guard var a = adj else { return nil }
        a.sharpness = 0
        a.clahe = 0
        a.shadowToe = nil
        return a.cleaned
    }

    static func u16ToU8Rounded(_ img: ImageU16) -> ImageU8 {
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

    /// Applies the display-code shadow toe in place to the final gamma sRGB image.
    static func applyShadowToe(_ toe: ShadowToe?, to image: inout ImageU16) {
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

    /// Applies post-LUT Balanced Film Sharpness followed by Fast Local Laplacian local contrast.
    func applyFilmPostProcess(_ img: inout ImageU16, cleanedAdj: Adjust?, isGrey: Bool, filmISO: UInt32?) {
        if let sharp = cleanedAdj?.sharpAmount, sharp > 0 {
            FilmSharpness.apply(&img, amount: sharp, isGrey: isGrey, iso: filmISO, preferGPU: postConfig.preferGPU)
        }
        if let lc = cleanedAdj?.claheStrength, lc > 0 {
            LocalLaplacian.apply(&img, sliderStrength: lc, iso: filmISO, preferGPU: postConfig.preferGPU)
        }
    }

    /// Shared post-LUT pipeline: film sharpness, local contrast, shadow toe, optional greyscale
    /// conversion, auto black point, and 8-bit packing.
    func finishPostProcess(
        _ initialOut: ImageU16,
        cleanedAdj: Adjust?,
        film: FilmKind,
        grey: Bool,
        needU8: Bool,
        filmISO: UInt32?,
        roundedU8: Bool
    ) -> (Picture16, ImageU8) {
        let emptyU8 = ImageU8(rows: 0, cols: 0, channels: 3)
        let isToned = (cleanedAdj?.tone ?? .none) != .none
        var out = initialOut
        applyFilmPostProcess(&out, cleanedAdj: cleanedAdj, isGrey: grey || isToned, filmISO: filmISO)
        Self.applyShadowToe(film.isNegative && !film.isGrey ? cleanedAdj?.shadowToe : nil, to: &out)
        if grey && !isToned {
            var g = Colour.toGrey(out)
            if postConfig.blackPoint {
                Output.autoBlackPointWithin(&g, inset: postConfig.measureInset)
            }
            let pic = Picture16.grey(g)
            return (pic, needU8 ? Output.toU8(pic) : emptyU8)
        }
        if postConfig.blackPoint {
            Output.autoBlackPointWithin(&out, inset: postConfig.measureInset)
        }
        let pic = Picture16.rgb(out)
        guard needU8 else { return (pic, emptyU8) }
        return (pic, roundedU8 ? Self.u16ToU8Rounded(out) : Output.toU8(pic))
    }
}

// MARK: - 1. Frontier Backend

final class FrontierRenderBackend: ColorRenderBackend {
    let postConfig: RenderPostConfig
    let frontierRoll: FrontierRoll

    var requiresPreOrientedInput: Bool { true }
    var maxExportWorkersCap: Int? { 3 }

    init(postConfig: RenderPostConfig, frontierRoll: FrontierRoll) {
        self.postConfig = postConfig
        self.frontierRoll = frontierRoll
    }

    func releaseKept() {
        frontierRoll.releaseKept()
    }

    func render(frameIndex: Int, part: ImageU16, context: RenderContext) throws -> (Picture16, ImageU8) {
        let controls = FrontierControls(adjust: context.adj?.cleaned, settings: context.frontierSettings)
        let workers = ParallelContext.isInOuterParallelism ? 1 : 4
        if context.isPreview {
            let u8 = try frontierRoll.renderPreviewU8(
                frameIndex: frameIndex,
                orientedPart: part,
                partHash: context.partHash,
                controls: controls,
                workers: workers,
                preferGPU: postConfig.preferGPU
            )
            return (.rgb(ImageU16(rows: 0, cols: 0, channels: 3)), u8)
        } else {
            let (u16, u8) = try frontierRoll.renderExport(
                frameIndex: frameIndex,
                orientedPart: part,
                controls: controls,
                needU8: context.needU8,
                workers: workers,
                preferGPU: postConfig.preferGPU
            )
            return (.rgb(u16), u8)
        }
    }
}

// MARK: - 2. Slide Backend

final class SlideRenderBackend: ColorRenderBackend {
    let postConfig: RenderPostConfig
    let slidePath: SlidePath?
    let flare: [Float]?

    var slideFlare: [Float]? { flare }

    init(postConfig: RenderPostConfig, slidePath: SlidePath?, flare: [Float]?) {
        self.postConfig = postConfig
        self.slidePath = slidePath
        self.flare = flare
    }

    func render(frameIndex: Int, part: ImageU16, context: RenderContext) throws -> (Picture16, ImageU8) {
        let cleanedAdj = context.adj?.cleaned
        let preLutAdj = Self.preLutAdjust(cleanedAdj)
        let out: ImageU16
        if let sp = slidePath {
            if let a = preLutAdj {
                let rommProfile = postConfig.profilesDir.appendingPathComponent("romm.pf")
                let tbl = (a.saturation != 0 || a.tone != .none)
                    ? try context.tableCache.tableFor(base: sp.romm, profileURL: rommProfile, adj: a, tableIdentity: "romm.pf", isRpd: false)
                    : sp.romm
                out = Slide.renderSlideAdjusted(
                    rgb: part,
                    slidePath: sp,
                    flare: flare,
                    adj: a,
                    table: tbl,
                    preferGPU: postConfig.preferGPU
                )
            } else {
                out = Slide.renderSlide(rgb: part, slidePath: sp, flare: flare, preferGPU: postConfig.preferGPU)
            }
        } else {
            out = part
        }
        return finishPostProcess(
            out,
            cleanedAdj: cleanedAdj,
            film: context.film,
            grey: false,
            needU8: context.needU8,
            filmISO: context.filmISO,
            roundedU8: false
        )
    }
}

// MARK: - 3. PSI 2.4 Backend

final class PSI24RenderBackend: ColorRenderBackend {
    let postConfig: RenderPostConfig
    let oem: OemData
    let sba: RollSbaState
    let ebpNoise: Bool

    var supportsPsi24Decisions: Bool { true }
    var oemData: OemData? { oem }
    var sbaState: RollSbaState? { sba }

    init(postConfig: RenderPostConfig, oem: OemData, sba: RollSbaState, ebpNoise: Bool) {
        self.postConfig = postConfig
        self.oem = oem
        self.sba = sba
        self.ebpNoise = ebpNoise
    }

    static func decisionAdjust(_ adj: Adjust?) -> Adjust? {
        guard let a = adj else { return nil }
        return Adjust(red: a.red, green: a.green, blue: a.blue, brightness: a.brightness).cleaned
    }

    func rpdField(frameIndex i: Int, part: ImageU16, adj: Adjust?, colourLocked: Bool) -> [Float]? {
        var a = adj ?? Adjust()
        a.contrast = 0
        a.sharpness = 0
        return Colour.rpdField(
            rgb: part,
            matrix: oem.negMatrix,
            lut: oem.lut,
            scpF: sba.scpSmooth,
            bal: sba.balanceOf(frameIndex: i, colourLocked: colourLocked),
            adj: a.cleaned
        )
    }

    func decisionsFrom(baseField: [Float], width: Int, height: Int, adj: Adjust?) -> HqParams? {
        if postConfig.measureInset > 0.0 {
            let dy = Output.insetPx(height, inset: postConfig.measureInset)
            let dx = Output.insetPx(width, inset: postConfig.measureInset)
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

    func render(frameIndex i: Int, part: ImageU16, context: RenderContext) throws -> (Picture16, ImageU8) {
        let cleanedAdj = context.adj?.cleaned
        let preLutAdj = Self.preLutAdjust(cleanedAdj)
        let f = rpdField(frameIndex: i, part: part, adj: preLutAdj, colourLocked: context.colourLocked) ?? []
        let w = part.cols, h = part.rows
        let opts = HqOptions(lossModel: true, noiseFilter: ebpNoise)
        var img: ImageU16
        if let d = context.decisions {
            img = PSI24.renderHqGiven(rpd: f, width: w, height: h, params: d, opts: opts)
        } else {
            let decisionAdj = Self.decisionAdjust(cleanedAdj)
            let df: [Float]
            if decisionAdj == preLutAdj {
                df = f
            } else {
                df = rpdField(frameIndex: i, part: part, adj: decisionAdj, colourLocked: context.colourLocked) ?? f
            }
            let params: HqParams
            if postConfig.measureInset > 0.0 {
                let dy = Output.insetPx(h, inset: postConfig.measureInset)
                let dx = Output.insetPx(w, inset: postConfig.measureInset)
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
            let tbl = try context.tableCache.srgbTableFor(adj: a)
            ICC.applySrgbTable(&img, table: tbl, preferGPU: postConfig.preferGPU)
        }
        return finishPostProcess(
            img,
            cleanedAdj: cleanedAdj,
            film: context.film,
            grey: false,
            needU8: context.needU8,
            filmISO: context.filmISO,
            roundedU8: true
        )
    }
}

// MARK: - 4. OEM RPD Backend (PSI 3 / PSI 3 Premium / B&W)

final class OemRpdRenderBackend: ColorRenderBackend {
    let postConfig: RenderPostConfig
    let engine: ColorEngineKind
    let grey: Bool
    let oem: OemData
    let sba: RollSbaState
    let citras: Bool
    let pfd: Bool
    let psi3Ebp: Bool
    let falloff: Falloff?
    let nra: Nra?

    var usesPostPfdFastPath: Bool { engine.usesRpdTable }
    var oemData: OemData? { oem }
    var nraState: Nra? { nra }
    var sbaState: RollSbaState? { sba }

    init(
        postConfig: RenderPostConfig,
        engine: ColorEngineKind,
        grey: Bool,
        oem: OemData,
        sba: RollSbaState,
        citras: Bool,
        pfd: Bool,
        psi3Ebp: Bool,
        falloff: Falloff?,
        nra: Nra?
    ) {
        self.postConfig = postConfig
        self.engine = engine
        self.grey = grey
        self.oem = oem
        self.sba = sba
        self.citras = citras
        self.pfd = pfd
        self.psi3Ebp = psi3Ebp
        self.falloff = falloff
        self.nra = nra
    }

    func rpdField(frameIndex i: Int, part: ImageU16, adj: Adjust?, colourLocked: Bool) -> [Float]? {
        var a = adj ?? Adjust()
        a.contrast = 0
        a.sharpness = 0
        return Colour.rpdField(
            rgb: part,
            matrix: oem.negMatrix,
            lut: oem.lut,
            scpF: sba.scpSmooth,
            bal: sba.balanceOf(frameIndex: i, colourLocked: colourLocked),
            adj: a.cleaned
        )
    }

    func computePostNraBase(rgb: ImageU16) -> [UInt16] {
        Colour.computePostNraBase(
            rgb: rgb,
            matrix: oem.negMatrix,
            lut: oem.lut,
            nra: nra,
            preferGPU: postConfig.preferGPU
        )
    }

    func computePostPfdBase(frameIndex i: Int, rgb: ImageU16, colourLocked: Bool) -> [Float] {
        Colour.computePostPfdBase(
            rgb: rgb,
            matrix: oem.negMatrix,
            lut: oem.lut,
            scpU: sba.scpLuts,
            bal: sba.balanceOf(frameIndex: i, colourLocked: colourLocked),
            falloff: falloff,
            tone: sba.toneOf(frameIndex: i, citras: citras, pfd: pfd),
            preferGPU: postConfig.preferGPU
        )
    }

    func computePostPfdBase(frameIndex i: Int, base: [UInt16], rows: Int, cols: Int, colourLocked: Bool) -> [Float] {
        Colour.computePostPfdBase(
            base: base,
            rows: rows,
            cols: cols,
            scpU: sba.scpLuts,
            bal: sba.balanceOf(frameIndex: i, colourLocked: colourLocked),
            falloff: falloff,
            tone: sba.toneOf(frameIndex: i, citras: citras, pfd: pfd)
        )
    }

    func render(frameIndex i: Int, part: ImageU16, context: RenderContext) throws -> (Picture16, ImageU8) {
        let cleanedAdj = context.adj?.cleaned
        let preLutAdj = Self.preLutAdjust(cleanedAdj)
        let tbl = try context.tableCache.resolveOemTable(for: engine, printLut: context.printLut, adj: cleanedAdj)
        let out = Colour.renderOemScp(
            rgb: part,
            matrix: oem.negMatrix,
            lut: oem.lut,
            table: tbl,
            scpU: sba.scpLuts,
            bal: sba.balanceOf(frameIndex: i, colourLocked: context.colourLocked),
            falloff: falloff,
            tone: sba.toneOf(frameIndex: i, citras: citras, pfd: pfd),
            nra: nra,
            adj: preLutAdj,
            grey: grey,
            preferGPU: postConfig.preferGPU
        )
        return finishOem(out, cleanedAdj: cleanedAdj, film: context.film, needU8: context.needU8, filmISO: context.filmISO)
    }

    func renderFromPostPfdBase(postPfd: [Float], rows: Int, cols: Int, context: RenderContext) throws -> (Picture16, ImageU8) {
        let cleanedAdj = context.adj?.cleaned
        let preLutAdj = Self.preLutAdjust(cleanedAdj)
        let tbl = try context.tableCache.resolveOemTable(for: engine, printLut: context.printLut, adj: cleanedAdj)
        let out = Colour.renderFromPostPfdBase(
            postPfd: postPfd,
            rows: rows,
            cols: cols,
            table: tbl,
            adj: preLutAdj,
            grey: grey,
            preferGPU: postConfig.preferGPU
        )
        return finishOem(out, cleanedAdj: cleanedAdj, film: context.film, needU8: context.needU8, filmISO: context.filmISO)
    }

    func renderFromPostNraBase(frameIndex i: Int, base: [UInt16], rows: Int, cols: Int, context: RenderContext) throws -> (Picture16, ImageU8) {
        let cleanedAdj = context.adj?.cleaned
        let preLutAdj = Self.preLutAdjust(cleanedAdj)
        let tbl = try context.tableCache.resolveOemTable(for: engine, printLut: context.printLut, adj: cleanedAdj)
        let out = Colour.renderFromPostNraBase(
            base: base,
            rows: rows,
            cols: cols,
            table: tbl,
            scpU: sba.scpLuts,
            bal: sba.balanceOf(frameIndex: i, colourLocked: context.colourLocked),
            falloff: falloff,
            tone: sba.toneOf(frameIndex: i, citras: citras, pfd: pfd),
            adj: preLutAdj,
            grey: grey,
            preferGPU: postConfig.preferGPU
        )
        return finishOem(out, cleanedAdj: cleanedAdj, film: context.film, needU8: context.needU8, filmISO: context.filmISO)
    }

    private func finishOem(
        _ initialOut: ImageU16,
        cleanedAdj: Adjust?,
        film: FilmKind,
        needU8: Bool,
        filmISO: UInt32?
    ) -> (Picture16, ImageU8) {
        if psi3Ebp && !grey {
            var out = initialOut
            _ = EBP.applyToSrgb16(&out, gamma: .auto(cap: PSI24.gammaCap))
            return finishPostProcess(
                out,
                cleanedAdj: cleanedAdj,
                film: film,
                grey: false,
                needU8: needU8,
                filmISO: filmISO,
                roundedU8: true
            )
        }
        return finishPostProcess(
            initialOut,
            cleanedAdj: cleanedAdj,
            film: film,
            grey: grey,
            needU8: needU8,
            filmISO: filmISO,
            roundedU8: false
        )
    }
}

// MARK: - 5. Fallback Backend

final class FallbackRenderBackend: ColorRenderBackend {
    let postConfig: RenderPostConfig
    let grey: Bool
    let base: [Float]
    let lut: [Float]

    init(postConfig: RenderPostConfig, grey: Bool, base: [Float], lut: [Float]) {
        self.postConfig = postConfig
        self.grey = grey
        self.base = base
        self.lut = lut
    }

    func render(frameIndex: Int, part: ImageU16, context: RenderContext) throws -> (Picture16, ImageU8) {
        let cleanedAdj = context.adj?.cleaned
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
                let tbl = try context.tableCache.srgbTableFor(adj: a)
                ICC.applySrgbTable(&pos, table: tbl, preferGPU: postConfig.preferGPU)
            }
        }
        return finishPostProcess(
            pos,
            cleanedAdj: cleanedAdj,
            film: context.film,
            grey: grey,
            needU8: context.needU8,
            filmISO: context.filmISO,
            roundedU8: false
        )
    }
}
