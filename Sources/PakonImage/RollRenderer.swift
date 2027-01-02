import Foundation
import CoreGraphics
import Synchronization
import PakonProto
import PakonSidecar
import PakonImageContracts
import PakonImageColour
import PakonImageClean
import PakonImageFrontier

package struct OemData {
    package let negMatrix: Matrix3x10
    package let posMatrix: Matrix3x10
    package let lut: [Float]
    package let table: Table3D
}

final class RollRenderer: @unchecked Sendable {
    struct SettingsSnapshot: Sendable, Equatable {
        var colourLocked: Bool
        var filmISO: UInt32?
        var printLut: PrintLutKind
        var frontierSettings: FrontierRollSettings
    }

    enum SettingOverride<Value> {
        case rendererDefault
        case explicit(Value)
    }

    typealias FilmISOSelection = SettingOverride<UInt32?>
    typealias PrintLutSelection = SettingOverride<PrintLutKind>
    typealias ColourLockSelection = SettingOverride<Bool>

    let engine: ColorEngineKind
    let film: FilmKind
    let grey: Bool
    let rollBoxes: [[Int]]
    let backend: any ColorRenderBackend
    private let tableCache: RenderTableCache
    private let state: Mutex<SettingsSnapshot>

    // MARK: - Capability & Inspection Forwarding

    var usesPreOrientedInput: Bool { backend.requiresPreOrientedInput }
    var usesPostPfdFastPath: Bool { backend.usesPostPfdFastPath }
    var supportsPsi24Decisions: Bool { backend.supportsPsi24Decisions }
    var maxExportWorkersCap: Int? { backend.maxExportWorkersCap }
    var oem: OemData? { backend.oemData }
    var nra: Nra? { backend.nraState }
    var flare: [Float]? { backend.slideFlare }
    var shifts: [[Float]]? { backend.sbaState?.shifts }
    var rollColour: [Float]? { backend.sbaState?.rollColour }
    var preferGPU: Bool { backend.postConfig.preferGPU }
    var profilesDir: URL { backend.postConfig.profilesDir }
    var resolvedFrontierChannel: FrontierFilmChannel? { backend.resolvedFrontierChannel }

    func supportsReuse(for req: ExportRequest, repoRoot: URL) -> Bool {
        guard engine == req.engine, film == req.film else { return false }
        let reqBoxes = req.allRollBoxes ?? req.frames.map { [$0.r0, $0.c0, $0.r1, $0.c1] }
        guard rollBoxes == reqBoxes else { return false }
        if engine == .frontier && film == .c41 {
            guard backend.requestedFrontierChannel == req.frontierSettings.filmChannel else {
                return false
            }
            if req.frontierSettings.filmChannel == .auto {
                let reqDxName = Self.resolveFilmInfo(req: req, repoRoot: repoRoot).name
                if backend.frontierDxFilmName != reqDxName {
                    return false
                }
            }
        }
        return true
    }

    static func needsRedDensityScale(engine: ColorEngineKind, film: FilmKind) -> Bool {
        film == .c41 && engine != .frontier
    }

    static func needsBalanceCrops(engine: ColorEngineKind, film: FilmKind) -> Bool {
        !(engine == .frontier && film == .c41)
    }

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
        self.rollBoxes = req.allRollBoxes ?? req.frames.map { [$0.r0, $0.c0, $0.r1, $0.c1] }
        self.tableCache = RenderTableCache(profilesDir: env.profilesDir)

        let postConfig = RenderPostConfig(
            blackPoint: req.blackPoint,
            measureInset: req.measureInset,
            preferGPU: env.preferGPU,
            profilesDir: env.profilesDir
        )
        let resolvedFilm = Self.resolveFilmInfo(req: req, repoRoot: env.repoRoot)
        let (builtBackend, initialColourLocked) = try Self.makeBackend(
            env: env,
            req: req,
            postConfig: postConfig,
            rollBoxes: self.rollBoxes,
            crops: crops,
            rollFrames: rollFrames,
            mappedRibbon: mappedRibbon,
            slideFlare: slideFlare,
            redDensityScale: redDensityScale,
            dxFilmName: resolvedFilm.name,
            progress: progress
        )
        self.backend = builtBackend
        self.state = Mutex(SettingsSnapshot(
            colourLocked: initialColourLocked,
            filmISO: resolvedFilm.iso,
            printLut: req.printLut,
            frontierSettings: req.frontierSettings
        ))
    }

    private static func makeBackend(
        env: RollEnv,
        req: ExportRequest,
        postConfig: RenderPostConfig,
        rollBoxes: [[Int]],
        crops: [ImageU16],
        rollFrames: [ImageU16]?,
        mappedRibbon: NpyArray?,
        slideFlare: [Float]?,
        redDensityScale: Double,
        dxFilmName: String?,
        progress: ((String, Double) -> Void)?
    ) throws -> (backend: any ColorRenderBackend, initialColourLocked: Bool) {
        if req.engine == .frontier && req.film == .c41 {
            let assets = try FrontierAssets.shared(repoRoot: env.repoRoot)
            let sidecarNegMatrix = Self.resolveSidecarNegMatrix(rawURL: req.rawURL)
            let matrix = FrontierUnitMatrix.resolveNegMatrix(
                sidecarNegMatrix: sidecarNegMatrix,
                eepromDir: env.eepromDir,
                base: assets.profileMatrix(.pakonPcOni),
                jRef: assets.unitRefJacobian
            )
            let baseOpts = FrontierRoll.BaseOpts.fromEnv(
                assets,
                filmChannel: req.frontierSettings.filmChannel,
                dxFilmName: dxFilmName
            )
            let fr: FrontierRoll
            if let mapped = mappedRibbon, !rollBoxes.isEmpty {
                fr = try FrontierRoll(
                    assets: assets,
                    mappedRibbon: mapped,
                    boxes: rollBoxes,
                    baseK: req.baseK,
                    matrix: matrix,
                    leader: req.leader,
                    dutyRatio: req.dutyRatio,
                    base: baseOpts,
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
                    base: baseOpts,
                    progress: progress
                )
            }
            let levels = FrontierControls(adjust: nil, settings: req.frontierSettings).uoLevels()
            fr.warm(under: levels.0, over: levels.1, progress: progress)
            return (FrontierRenderBackend(postConfig: postConfig, frontierRoll: fr, dxFilmName: dxFilmName), false)
        }

        let lut = Colour.cachedC41Lut
        var eepromDecoded: Eeprom?
        if let dir = env.eepromDir {
            let bins = EepromLayout.loadDir(dir)
            let dec = EepromLayout.decode(bins)
            if dec.decodable { eepromDecoded = dec }
        }

        if req.film == .slide {
            let posMat = eepromDecoded?.posMatrix ?? Colour.posMatrixDefault()
            let sp = try? SlidePath.load(posMatrix: posMat, profilesDir: env.profilesDir)
            return (SlideRenderBackend(postConfig: postConfig, slidePath: sp, flare: slideFlare), false)
        }

        let engineTable = try ResourceTableCache.shared.table(named: req.engine.rpdTableResource, n: 52)

        let scaleC41 = (req.film == .c41 && redDensityScale > 1.0)
        let oemData: OemData?
        if let negMat = eepromDecoded?.negMatrix {
            let scaled = scaleC41 ? RollEngine.scaleNegMatrixRed(negMat, scale: redDensityScale) : negMat
            oemData = OemData(
                negMatrix: scaled,
                posMatrix: eepromDecoded?.posMatrix ?? Colour.posMatrixDefault(),
                lut: lut,
                table: engineTable
            )
        } else if req.engine == .psi24 {
            let defMat = Colour.psi24NegMatrixDefault()
            let scaled = scaleC41 ? RollEngine.scaleNegMatrixRed(defMat, scale: redDensityScale) : defMat
            oemData = OemData(
                negMatrix: scaled,
                posMatrix: Colour.posMatrixDefault(),
                lut: lut,
                table: engineTable
            )
        } else {
            oemData = nil
        }

        guard let oem = oemData else {
            let base: [Float]
            if let dm = req.dmin, dm.count == 3 {
                base = dm.map(Float.init)
            } else if let first = crops.first {
                base = BalanceEngine.dmin(rgb: first)
            } else {
                base = [64000, 64000, 64000]
            }
            return (FallbackRenderBackend(postConfig: postConfig, grey: req.film.isGrey, base: base, lut: lut), false)
        }

        let (sba, initialLocked) = RollSbaState.compute(
            env: env,
            req: req,
            oem: oem,
            crops: crops,
            rollFrames: rollFrames
        )

        if req.engine == .psi24 && !req.film.isGrey {
            return (
                PSI24RenderBackend(
                    postConfig: postConfig,
                    oem: oem,
                    sba: sba,
                    ebpNoise: env.ebpNoise
                ),
                initialLocked
            )
        }

        let falloff: Falloff? = (env.useFalloff && req.film.isNegative && req.engine.usesRpdTable)
            ? Self.loadFalloff(repoRoot: env.repoRoot)
            : nil
        let nra: Nra? = (env.useNra && req.film.isNegative && req.engine.usesRpdTable)
            ? (try? Nra.load(anselDir: env.anselDir))
            : nil

        return (
            OemRpdRenderBackend(
                postConfig: postConfig,
                engine: req.engine,
                grey: req.film.isGrey,
                oem: oem,
                sba: sba,
                citras: env.useCitras,
                pfd: env.usePfd,
                psi3Ebp: env.psi3Ebp,
                falloff: falloff,
                nra: nra
            ),
            initialLocked
        )
    }

    // MARK: - Static Helpers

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

    private static func resolveFilmInfo(req: ExportRequest, repoRoot: URL) -> (name: String?, iso: UInt32?) {
        let ovName = req.dxFilmOverride?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validOvName = (ovName?.isEmpty == false) ? ovName : nil
        let validOvIso: UInt32? = (req.dxFilmOverride?.iso ?? 0) > 0 ? req.dxFilmOverride?.iso : nil
        if validOvName != nil && validOvIso != nil {
            return (validOvName, validOvIso)
        }
        var dxInfo: FilmInfo?
        if let rawURL = req.rawURL,
           let code = FilmMetadata.codeForRaw(rawURL) {
            dxInfo = ProdTable.read(url: ProdTable.path(repoRoot: repoRoot)).lookup(product: code.0, generation: code.1)
        }
        let dxName = dxInfo?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validDxName = (dxName?.isEmpty == false) ? dxName : nil
        let validDxIso: UInt32? = (dxInfo?.iso ?? 0) > 0 ? dxInfo?.iso : nil
        return (validOvName ?? validDxName, validOvIso ?? validDxIso)
    }

    static func computeSlideFlare(mapped: NpyArray) -> [Float]? {
        guard let src = try? MappedRibbonU16(mapped), src.rows > 0, src.cols >= 8, src.channels == 3 else {
            return nil
        }
        let rows = src.rows, cols = src.cols
        let rowStep = max(1, (rows + 2999) / 3000)
        let colStep = max(1, (cols + 399) / 400)
        let outRows = (rows + rowStep - 1) / rowStep
        let outCols = (cols + colStep - 1) / colStep
        guard outRows > 0, outCols >= 8 else { return nil }

        var sub = ImageU16(uninitializedRows: outRows, cols: outCols, channels: 3)
        let srcRowStrideBytes = cols * 6
        src.withU16PayloadBytes { raw in
            guard let srcBase = raw.baseAddress else { return }
            sub.data.withUnsafeMutableBufferPointer { dstBuf in
                guard let dst = dstBuf.baseAddress else { return }
                for dy in 0..<outRows {
                    let sRow = srcBase.advanced(by: (dy * rowStep) * srcRowStrideBytes)
                    let dRow = dst.advanced(by: dy * outCols * 3)
                    for dx in 0..<outCols {
                        let sp = (dx * colStep) * 6
                        let dp = dx * 3
                        dRow[dp]     = UInt16(littleEndian: sRow.loadUnaligned(fromByteOffset: sp, as: UInt16.self))
                        dRow[dp + 1] = UInt16(littleEndian: sRow.loadUnaligned(fromByteOffset: sp &+ 2, as: UInt16.self))
                        dRow[dp + 2] = UInt16(littleEndian: sRow.loadUnaligned(fromByteOffset: sp &+ 4, as: UInt16.self))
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

    // MARK: - Mutable Settings

    func snapshotSettings() -> SettingsSnapshot {
        state.withLock { $0 }
    }

    func setColourLock(_ on: Bool) {
        state.withLock { $0.colourLocked = on }
    }

    func isColourLocked() -> Bool {
        state.withLock { $0.colourLocked }
    }

    func setFilmISO(_ iso: UInt32?) {
        let normalized = iso.flatMap { $0 > 0 ? $0 : nil }
        state.withLock { $0.filmISO = normalized }
    }

    func currentFilmISO() -> UInt32? {
        state.withLock { $0.filmISO }
    }

    func setPrintLut(_ lut: PrintLutKind) {
        state.withLock { $0.printLut = lut }
    }

    func currentPrintLut() -> PrintLutKind {
        state.withLock { $0.printLut }
    }

    func setFrontierSettings(_ settings: FrontierRollSettings) {
        state.withLock { $0.frontierSettings = settings }
    }

    func currentFrontierSettings() -> FrontierRollSettings {
        state.withLock { $0.frontierSettings }
    }

    func releaseKept() {
        backend.releaseKept()
    }

    // MARK: - Backend Delegation

    private func resolveColourLocked(_ selection: SettingOverride<Bool>) -> Bool {
        switch selection {
        case .rendererDefault: isColourLocked()
        case .explicit(let locked): locked
        }
    }

    private func makeContext(
        film: FilmKind,
        adj: Adjust?,
        needU8: Bool,
        isPreview: Bool,
        filmISO: FilmISOSelection,
        printLut: PrintLutSelection,
        colourLocked: ColourLockSelection = .rendererDefault,
        decisions: HqParams? = nil,
        partHash: UInt64 = 0,
        frontierSettings explicitFrontierSettings: FrontierRollSettings? = nil
    ) -> RenderContext {
        let needsSnap: Bool = {
            if case .rendererDefault = filmISO { return true }
            if case .rendererDefault = printLut { return true }
            if case .rendererDefault = colourLocked { return true }
            return explicitFrontierSettings == nil
        }()
        let snap: SettingsSnapshot? = needsSnap ? state.withLock { $0 } : nil
        let activeISO: UInt32? = switch filmISO {
        case .rendererDefault: snap!.filmISO
        case .explicit(let iso): iso.flatMap { $0 > 0 ? $0 : nil }
        }
        let activeLut: PrintLutKind = switch printLut {
        case .rendererDefault: snap!.printLut
        case .explicit(let lut): lut
        }
        let activeColourLocked: Bool = switch colourLocked {
        case .rendererDefault: snap!.colourLocked
        case .explicit(let locked): locked
        }
        return RenderContext(
            film: film,
            adj: adj,
            needU8: needU8,
            isPreview: isPreview,
            filmISO: activeISO,
            printLut: activeLut,
            colourLocked: activeColourLocked,
            frontierSettings: explicitFrontierSettings ?? snap!.frontierSettings,
            decisions: decisions,
            partHash: partHash,
            tableCache: tableCache
        )
    }

    func sbaColorDelta(frameIndex i: Int, colourLocked: ColourLockSelection = .rendererDefault) -> SIMD3<Float>? {
        backend.sbaState?.sbaColorDelta(frameIndex: i, colourLocked: resolveColourLocked(colourLocked))
    }

    func field(frameIndex i: Int, part: ImageU16, adj: Adjust?, colourLocked: ColourLockSelection = .rendererDefault) -> [Float]? {
        backend.rpdField(frameIndex: i, part: part, adj: adj, colourLocked: resolveColourLocked(colourLocked))
    }

    func decisionsFrom(baseField: [Float], width: Int, height: Int, adj: Adjust?) -> HqParams? {
        backend.decisionsFrom(baseField: baseField, width: width, height: height, adj: adj)
    }

    func render(
        frameIndex i: Int,
        part: ImageU16,
        adj: Adjust?,
        decisions: HqParams? = nil,
        film: FilmKind,
        needU8: Bool = true,
        isPreview: Bool = false,
        partHash: UInt64 = 0,
        filmISO: FilmISOSelection = .rendererDefault,
        printLut: PrintLutSelection = .rendererDefault,
        colourLocked: ColourLockSelection = .rendererDefault,
        frontierSettings: FrontierRollSettings? = nil
    ) throws -> (Picture16, ImageU8) {
        let ctx = makeContext(
            film: film,
            adj: adj,
            needU8: needU8,
            isPreview: isPreview,
            filmISO: filmISO,
            printLut: printLut,
            colourLocked: colourLocked,
            decisions: decisions,
            partHash: partHash,
            frontierSettings: frontierSettings
        )
        return try backend.render(frameIndex: i, part: part, context: ctx)
    }

    /// Unified export entry point that handles pre-oriented vs post-oriented backends transparently.
    func renderExportFrame(
        renderIndex: Int,
        rollFrameIndex: Int,
        unorientedPart: ImageU16,
        orient: Orient,
        baseK: Int,
        adj: Adjust?,
        film: FilmKind,
        needU8: Bool,
        filmISO: FilmISOSelection,
        printLut: PrintLutSelection,
        colourLocked: ColourLockSelection = .rendererDefault,
        frontierSettings: FrontierRollSettings
    ) throws -> (pic: Picture16, u8: ImageU8, alreadyOriented: Bool) {
        if backend.requiresPreOrientedInput {
            let oriented = orient.apply(unorientedPart, baseK: baseK)
            let (pic, u8) = try render(
                frameIndex: rollFrameIndex,
                part: oriented,
                adj: adj,
                film: film,
                needU8: needU8,
                isPreview: false,
                filmISO: filmISO,
                printLut: printLut,
                colourLocked: colourLocked,
                frontierSettings: frontierSettings
            )
            return (pic, u8, true)
        } else {
            let (pic, u8) = try render(
                frameIndex: renderIndex,
                part: unorientedPart,
                adj: adj,
                film: film,
                needU8: needU8,
                isPreview: false,
                filmISO: filmISO,
                printLut: printLut,
                colourLocked: colourLocked,
                frontierSettings: frontierSettings
            )
            return (pic, u8, false)
        }
    }

    func computePostNraBase(rgb: ImageU16) -> [UInt16] {
        backend.computePostNraBase(rgb: rgb)
    }

    func computePostPfdBase(frameIndex i: Int, rgb: ImageU16, colourLocked: ColourLockSelection = .rendererDefault) -> [Float] {
        backend.computePostPfdBase(frameIndex: i, rgb: rgb, colourLocked: resolveColourLocked(colourLocked))
    }

    func computePostPfdBase(frameIndex i: Int, base: [UInt16], rows: Int, cols: Int, colourLocked: ColourLockSelection = .rendererDefault) -> [Float] {
        backend.computePostPfdBase(frameIndex: i, base: base, rows: rows, cols: cols, colourLocked: resolveColourLocked(colourLocked))
    }

    func renderFromPostPfdBase(
        postPfd: [Float],
        rows: Int,
        cols: Int,
        adj: Adjust?,
        film: FilmKind,
        needU8: Bool = true,
        filmISO: FilmISOSelection = .rendererDefault,
        printLut: PrintLutSelection = .rendererDefault,
        colourLocked: ColourLockSelection = .rendererDefault
    ) throws -> (Picture16, ImageU8) {
        let ctx = makeContext(
            film: film,
            adj: adj,
            needU8: needU8,
            isPreview: true,
            filmISO: filmISO,
            printLut: printLut,
            colourLocked: colourLocked
        )
        guard let rendered = try backend.renderFromPostPfdBase(postPfd: postPfd, rows: rows, cols: cols, context: ctx) else {
            throw PakonImageError.message("renderFromPostPfdBase is not supported by \(type(of: backend))")
        }
        return rendered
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
        printLut: PrintLutSelection = .rendererDefault,
        colourLocked: ColourLockSelection = .rendererDefault
    ) throws -> (Picture16, ImageU8) {
        let ctx = makeContext(
            film: film,
            adj: adj,
            needU8: needU8,
            isPreview: true,
            filmISO: filmISO,
            printLut: printLut,
            colourLocked: colourLocked
        )
        guard let rendered = try backend.renderFromPostNraBase(frameIndex: i, base: base, rows: rows, cols: cols, context: ctx) else {
            throw PakonImageError.message("renderFromPostNraBase is not supported by \(type(of: backend))")
        }
        return rendered
    }
}
