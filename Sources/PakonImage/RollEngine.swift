import Foundation
import CoreGraphics
import PakonProto
import PakonSidecar
import PakonScan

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

public struct EngineInfo: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var about: String
    public var available: Bool
    public var reason: String?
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

public struct RollMeta: Codable, Equatable {
    public var ribbon: URL
    public var irRibbon: URL?
    public var irNoise: URL?
    public var ir: Bool
    public var rows: Int
    public var cols: Int
    public var previewScale: Int
    public var previewRows: Int
    public var previewCols: Int
    public var dmin: [Double]
    public var strips: [StripInfo]
    public var boxes: [[Int]]
    public var moved: Bool?
    public var oem: Bool
    public var oemNote: String?
    public var dx: FilmInfo?
    public var engines: [EngineInfo]
    public var baseK: Int
    public var preview: URL

    public init(
        ribbon: URL,
        irRibbon: URL? = nil,
        irNoise: URL? = nil,
        ir: Bool = false,
        rows: Int,
        cols: Int,
        previewScale: Int = 4,
        previewRows: Int,
        previewCols: Int,
        dmin: [Double] = [1.0, 1.0, 1.0],
        strips: [StripInfo] = [],
        boxes: [[Int]] = [],
        moved: Bool? = nil,
        oem: Bool = true,
        oemNote: String? = nil,
        dx: FilmInfo? = nil,
        engines: [EngineInfo] = [],
        baseK: Int = 1,
        preview: URL
    ) {
        self.ribbon = ribbon
        self.irRibbon = irRibbon
        self.irNoise = irNoise
        self.ir = ir
        self.rows = rows
        self.cols = cols
        self.previewScale = previewScale
        self.previewRows = previewRows
        self.previewCols = previewCols
        self.dmin = dmin
        self.strips = strips
        self.boxes = boxes
        self.moved = moved
        self.oem = oem
        self.oemNote = oemNote
        self.dx = dx
        self.engines = engines
        self.baseK = baseK
        self.preview = preview
    }
}

public struct AutoframeResult: Equatable {
    public var boxes: [[Int]]
    public var length: Int
    public var pitch: Int
}

public struct Orient: Codable, Equatable, Hashable, Sendable {
    public var rotate: Int32
    public var flipH: Bool
    public var flipV: Bool

    public init(rotate: Int32 = 0, flipH: Bool = false, flipV: Bool = false) {
        self.rotate = rotate
        self.flipH = flipH
        self.flipV = flipV
    }

    public var sheetTurn: Int32 {
        let m = posMod(Int(rotate), 360)
        let undo: Int32
        switch m {
        case 90: undo = -90
        case 270: undo = 90
        default: undo = 0
        }
        let signed = (flipH != flipV) ? -undo : undo
        return Int32(posMod(Int(signed), 360))
    }

    @inline(__always)
    internal func d4Code(baseK: Int) -> Int {
        let cw = posMod(floorDiv(Int(rotate), 90), 4)
        var k = posMod(baseK + 4 - cw, 4)
        let mirror: Bool
        if flipH && flipV {
            k = (k + 2) & 3
            mirror = false
        } else if flipV {
            k = (k + 2) & 3
            mirror = true
        } else {
            mirror = flipH
        }
        return k | (mirror ? 4 : 0)
    }

    public func apply(_ a: ImageU16, baseK: Int) -> ImageU16 {
        RollEngine.transformD4(a, code: d4Code(baseK: baseK))
    }

    public func applyU8(_ a: ImageU8, baseK: Int) -> ImageU8 {
        RollEngine.transformD4U8(a, code: d4Code(baseK: baseK))
    }

    public func applyPlane(_ a: PlaneU16, baseK: Int) -> PlaneU16 {
        RollEngine.transformD4Plane(a, code: d4Code(baseK: baseK))
    }
}

public struct FrameCrop: Codable, Equatable, Sendable {
    public var r0: Int
    public var c0: Int
    public var r1: Int
    public var c1: Int
    public var orient: Orient
    public var adj: Adjust?

    public init(r0: Int, c0: Int, r1: Int, c1: Int, orient: Orient = Orient(), adj: Adjust? = nil) {
        self.r0 = r0
        self.c0 = c0
        self.r1 = r1
        self.c1 = c1
        self.orient = orient
        self.adj = adj
    }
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

public struct ExportRequest {
    public var ribbonURL: URL
    public var irRibbonURL: URL?
    public var irNoiseURL: URL?
    public var outDir: URL
    public var film: FilmKind
    public var engine: ColorEngineKind
    public var frames: [FrameCrop]
    public var dmin: [Double]?
    public var formats: Set<ExportFormat>
    public var useICE: Bool
    public var blackPoint: Bool
    public var rawBorders: Bool
    public var measureInset: Float
    public var colourLock: [Float]?
    public var lockRollColour: Bool
    public var rawURL: URL?
    public var baseK: Int
    public var jpegQuality: Int
    public var dxFilmOverride: FilmInfo?
    public var contactHeader: ContactSheetHeader?
    public var baseCaptureDate: Date?

    public init(
        ribbonURL: URL,
        irRibbonURL: URL? = nil,
        irNoiseURL: URL? = nil,
        outDir: URL,
        film: FilmKind,
        engine: ColorEngineKind = .psi3,
        frames: [FrameCrop],
        dmin: [Double]? = nil,
        formats: Set<ExportFormat> = [.jpeg],
        useICE: Bool = true,
        blackPoint: Bool = false,
        rawBorders: Bool = false,
        measureInset: Float = 0.0,
        colourLock: [Float]? = nil,
        lockRollColour: Bool = false,
        rawURL: URL? = nil,
        baseK: Int = 1,
        jpegQuality: Int = 92,
        dxFilmOverride: FilmInfo? = nil,
        contactHeader: ContactSheetHeader? = nil,
        baseCaptureDate: Date? = nil
    ) {
        self.ribbonURL = ribbonURL
        self.irRibbonURL = irRibbonURL
        self.irNoiseURL = irNoiseURL
        self.outDir = outDir
        self.film = film
        self.engine = engine
        self.frames = frames
        self.dmin = dmin
        self.formats = formats
        self.useICE = useICE
        self.blackPoint = blackPoint
        self.rawBorders = rawBorders
        self.measureInset = measureInset
        self.colourLock = colourLock
        self.lockRollColour = lockRollColour
        self.rawURL = rawURL
        self.baseK = baseK
        self.jpegQuality = jpegQuality
        self.dxFilmOverride = dxFilmOverride
        self.contactHeader = contactHeader
        self.baseCaptureDate = baseCaptureDate
    }
}

public struct FrameFiles: Equatable, Sendable {
    public let index: Int
    public let jpegURL: URL?
    public let previewURL: URL?
    public let thumbURL: URL?
    public let tiffURL: URL?
    public let rawURL: URL?
    public let nlpURL: URL?
    public let rawTiffURL: URL?
    public let planarURL: URL?
    public let turnDeg: Int

    public init(
        index: Int,
        jpegURL: URL? = nil,
        previewURL: URL? = nil,
        thumbURL: URL? = nil,
        tiffURL: URL? = nil,
        rawURL: URL? = nil,
        nlpURL: URL? = nil,
        rawTiffURL: URL? = nil,
        planarURL: URL? = nil,
        turnDeg: Int = 0
    ) {
        self.index = index
        self.jpegURL = jpegURL
        self.previewURL = previewURL
        self.thumbURL = thumbURL
        self.tiffURL = tiffURL
        self.rawURL = rawURL
        self.nlpURL = nlpURL
        self.rawTiffURL = rawTiffURL
        self.planarURL = planarURL
        self.turnDeg = turnDeg
    }
}

public struct OemData {
    public let negMatrix: Matrix3x10
    public let posMatrix: Matrix3x10
    public let lut: [Float]
    public let table: Table3D
}

internal final class LruCache<Key: Hashable, Value> {
    private let capacity: Int
    private var dict: [Key: Value] = [:]
    private var order: [Key] = []

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    func get(_ key: Key) -> Value? {
        guard let v = dict[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return v
    }

    func put(_ key: Key, _ value: Value) {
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

private final class ResourceTableCache {
    static let shared = ResourceTableCache()
    private let lock = NSLock()
    private var tables: [String: Table3D] = [:]

    func table(named name: String, n: Int = 52) throws -> Table3D {
        let key = "\(name)#\(n)"
        lock.lock()
        if let cached = tables[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let bytes = try PakonImageResources.loadData(name)
        let built = try Table3D.fromU8(n: n, bytes: bytes)
        lock.lock()
        if let existing = tables[key] {
            lock.unlock()
            return existing
        }
        tables[key] = built
        lock.unlock()
        return built
    }
}

final class RollRenderer {
    let engine: ColorEngineKind
    let grey: Bool
    let base: [Float]
    let flare: [Float]?
    let rpdBalance: Balance?
    let profilesDir: URL
    let slide: SlidePath?
    let oem: OemData?
    let lut: [Float]
    let rpdJpeg: Table3D
    let shifts: [[Float]]?
    let rollColour: [Float]?
    private let lock = NSLock()
    var colourLocked: Bool = false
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

    init(
        env: RollEnv,
        req: ExportRequest,
        crops: [ImageU16],
        rollFrames: [ImageU16]?,
        slideFlare: [Float]? = nil,
        redDensityScale: Double = 1.0
    ) throws {
        self.engine = req.engine
        self.grey = req.film.isGrey
        self.profilesDir = env.profilesDir
        self.citras = env.useCitras
        self.pfd = env.usePfd
        self.psi3Ebp = env.psi3Ebp
        self.ebpNoise = env.ebpNoise
        self.blackPoint = req.blackPoint
        self.measureInset = req.measureInset
        self.preferGPU = env.preferGPU
        self.lut = Colour.cachedC41Lut

        self.rpdJpeg = try ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52)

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
            var s0: Float = 0, s1: Float = 0, s2: Float = 0
            for sh in shifts {
                let m = (sh[0] + sh[1] + sh[2]) / 3.0
                s0 += sh[0] - m
                s1 += sh[1] - m
                s2 += sh[2] - m
            }
            let nf = Float(shifts.count)
            self.rollColour = [s0 / nf, s1 / nf, s2 / nf]
            self.colourLocked = req.lockRollColour
        } else {
            self.rollColour = nil
            self.colourLocked = false
        }

        if env.useFalloff && req.film.isNegative && (req.engine == .psi3 || req.engine == .psi3premium) {
            self.falloff = Self.loadFalloff(repoRoot: env.repoRoot)
        } else {
            self.falloff = nil
        }

        if env.useNra && req.film.isNegative && (req.engine == .psi3 || req.engine == .psi3premium) {
            self.nra = try? Nra.load(anselDir: env.anselDir)
        } else {
            self.nra = nil
        }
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

    func tableFor(base: Table3D, profileURL: URL, adj: Adjust) throws -> Table3D {
        let key = "\(profileURL.lastPathComponent)_\(adj.saturation)_\(adj.tone.rawValue)"
        lock.lock()
        if let cached = tablesCache.get(key) {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let built = try ICC.adjustedTable(base: base, inputProfileURL: profileURL, saturation: adj.saturation, tone: adj.tone)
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

    func toneOf(frameIndex i: Int) -> ToneScale? {
        guard let tones = tones, i < tones.count else { return nil }
        let t = tones[i]
        if !citras { return .point(t) }
        let low = aggr.flatMap { i < $0.count ? $0[i] < 2 : nil } ?? false
        if low { return .ast(t) }
        return pfd ? .pfd(t) : .citras(t)
    }

    func field(frameIndex i: Int, part: ImageU16, adj: Adjust?) -> [Float]? {
        guard let o = oem else { return nil }
        var a = adj ?? Adjust()
        a.contrast = 0
        return Colour.rpdField(rgb: part, matrix: o.negMatrix, lut: o.lut, scpF: scpSmooth, bal: balanceOf(frameIndex: i), adj: a.cleaned)
    }

    func decisionsFrom(baseField: [Float], width: Int, height: Int, adj: Adjust?) -> HqParams? {
        guard engine == .psi24 && !grey else { return nil }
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

    func render(frameIndex i: Int, part: ImageU16, adj: Adjust?, decisions: HqParams? = nil, film: FilmKind, needU8: Bool = true) throws -> (Picture16, ImageU8) {
        let cleanedAdj = adj?.cleaned
        let emptyU8 = ImageU8(rows: 0, cols: 0, channels: 3)
        if film == .slide {
            var out: ImageU16
            if let sp = slide {
                if let a = cleanedAdj {
                    let rommProfile = profilesDir.appendingPathComponent("romm.pf")
                    let tbl = (a.saturation != 0 || a.tone != .none)
                        ? try tableFor(base: sp.romm, profileURL: rommProfile, adj: a)
                        : sp.romm
                    out = Slide.renderSlideAdjusted(rgb: part, slidePath: sp, flare: flare, adj: a, table: tbl)
                } else {
                    out = Slide.renderSlide(rgb: part, slidePath: sp, flare: flare)
                }
            } else {
                out = part
            }
            if blackPoint {
                Output.autoBlackPointWithin(&out, inset: measureInset)
            }
            let pic = Picture16.rgb(out)
            return (pic, needU8 ? Output.toU8(pic) : emptyU8)
        }

        guard let o = oem else {
            var pos = Fallback.invertC41(rgb: part, base: base, lut: lut)
            let pic: Picture16
            if grey {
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
            let u8: ImageU8
            if needU8 {
                u8 = grey ? Output.toU8(pic) : Fallback.renderJpeg(rgb: pos, rpdTable: rpdJpeg)
            } else {
                u8 = emptyU8
            }
            return (pic, u8)
        }

        if engine == .psi24 && !grey {
            let f = field(frameIndex: i, part: part, adj: cleanedAdj) ?? []
            let w = part.cols, h = part.rows
            let opts = HqOptions(lossModel: true, noiseFilter: ebpNoise)
            var img: ImageU16
            if let d = decisions {
                img = PSI24.renderHqGiven(rpd: f, width: w, height: h, params: d, opts: opts)
            } else if measureInset > 0.0 {
                let dy = Output.insetPx(h, inset: measureInset)
                let dx = Output.insetPx(w, inset: measureInset)
                if (dy > 0 || dx > 0) && h > 2 * dy && w > 2 * dx {
                    let iw = w - 2 * dx, ih = h - 2 * dy
                    var insetF = [Float](repeating: 0, count: ih * iw * 3)
                    for y in 0..<ih {
                        let sOff = ((y + dy) * w + dx) * 3
                        let dOff = y * iw * 3
                        insetF.replaceSubrange(dOff..<(dOff + iw * 3), with: f[sOff..<(sOff + iw * 3)])
                    }
                    var q = PSI24.preEbp(rpd: insetF, width: iw, height: ih)
                    let params = EBP.hqParams(&q, gamma: .auto(cap: PSI24.gammaCap))
                    img = PSI24.renderHqGiven(rpd: f, width: w, height: h, params: params, opts: opts)
                } else {
                    img = PSI24.renderHq(rpd: f, width: w, height: h, gamma: .auto(cap: PSI24.gammaCap), opts: opts).0
                }
            } else {
                img = PSI24.renderHq(rpd: f, width: w, height: h, gamma: .auto(cap: PSI24.gammaCap), opts: opts).0
            }

            if let c = cleanedAdj?.contrast, c != 0 {
                PSI24.applyContrast(&img, contrast: c)
            }
            if let a = cleanedAdj, (a.saturation != 0 || a.tone != .none) {
                let tbl = try srgbTableFor(adj: a)
                ICC.applySrgbTable(&img, table: tbl)
            }
            if blackPoint {
                Output.autoBlackPointWithin(&img, inset: measureInset)
            }
            if needU8 {
                return (.rgb(img), Self.u16ToU8Rounded(img))
            }
            return (.rgb(img), emptyU8)
        }

        // PSI 3 / PSI 3 Premium / B&W table render
        let tbl: Table3D
        if let a = cleanedAdj, (a.saturation != 0 || a.tone != .none) {
            tbl = try tableFor(base: o.table, profileURL: profilesDir.appendingPathComponent(engine.rpdProfileFilename), adj: a)
        } else {
            tbl = o.table
        }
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
            adj: cleanedAdj,
            grey: grey,
            preferGPU: preferGPU
        )
        return finishOemRender(out, cleanedAdj: cleanedAdj, needU8: needU8)
    }

    func renderFromPostNraBase(
        frameIndex i: Int,
        base: [UInt16],
        rows: Int,
        cols: Int,
        adj: Adjust?,
        film: FilmKind,
        needU8: Bool = true
    ) throws -> (Picture16, ImageU8) {
        let cleanedAdj = adj?.cleaned
        let emptyU8 = ImageU8(rows: 0, cols: 0, channels: 3)
        guard let o = oem else {
            return (.rgb(ImageU16(rows: rows, cols: cols, channels: 3)), emptyU8)
        }
        let tbl: Table3D
        if let a = cleanedAdj, (a.saturation != 0 || a.tone != .none) {
            tbl = try tableFor(base: o.table, profileURL: profilesDir.appendingPathComponent(engine.rpdProfileFilename), adj: a)
        } else {
            tbl = o.table
        }
        let out = Colour.renderFromPostNraBase(
            base: base,
            rows: rows,
            cols: cols,
            table: tbl,
            scpU: scpLuts,
            bal: balanceOf(frameIndex: i),
            falloff: falloff,
            tone: toneOf(frameIndex: i),
            adj: cleanedAdj,
            grey: grey
        )
        return finishOemRender(out, cleanedAdj: cleanedAdj, needU8: needU8)
    }

    private func finishOemRender(_ initialOut: ImageU16, cleanedAdj: Adjust?, needU8: Bool) -> (Picture16, ImageU8) {
        let emptyU8 = ImageU8(rows: 0, cols: 0, channels: 3)
        var out = initialOut
        if psi3Ebp && !grey {
            _ = EBP.applyToSrgb16(&out, gamma: .auto(cap: PSI24.gammaCap))
            if blackPoint {
                Output.autoBlackPointWithin(&out, inset: measureInset)
            }
            if needU8 {
                return (.rgb(out), Self.u16ToU8Rounded(out))
            }
            return (.rgb(out), emptyU8)
        }
        let keepColour = (cleanedAdj?.tone ?? .none) != Tone.none
        let pic: Picture16
        if grey && !keepColour {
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

public final class RollPreviewer {
    public static let smallPreviewMaxPx = 640
    public static let previewMaxPx = 1000

    private let meta: RollMeta
    private let film: FilmKind
    private let ribbonURL: URL
    private let mappedRibbon: NpyArray?
    private let irRibbonURL: URL?
    private let irNoise: [Float]
    private let baseK: Int
    private let useICE: Bool
    private let dpi: UInt32
    private let renderer: RollRenderer
    private struct BigCacheKey: Hashable {
        let index: Int
        let r0: Int
        let c0: Int
        let r1: Int
        let c1: Int
        let colourLocked: Bool
    }

    private struct PostNraKey: Hashable {
        let index: Int
        let r0: Int
        let c0: Int
        let r1: Int
        let c1: Int
        let useNra: Bool
        let isBig: Bool
    }

    private struct UnorientedCacheKey: Hashable {
        let index: Int
        let size: String
        let r0: Int
        let c0: Int
        let r1: Int
        let c1: Int
        let adj: Adjust?
        let colourLocked: Bool
        let original: Bool
        let icePreview: Bool
    }

    private let lock = NSLock()
    private let bigCache = LruCache<BigCacheKey, (ImageU16, ImageU8?, [Float]?)>(capacity: 8)
    private let postNraCache = LruCache<PostNraKey, (base: [UInt16], rows: Int, cols: Int)>(capacity: 24)
    private let unorientedCache = LruCache<UnorientedCacheKey, ImageU8>(capacity: 48)
    private let iceCropCache = LruCache<BigCacheKey, ImageU16>(capacity: 4)
    private var mappedIrRibbon: NpyArray?
    private var loupeRaw: (key: BigCacheKey, img: ImageU16)?
    private var loupePostNra: (key: PostNraKey, icePreview: Bool, base: [UInt16], rows: Int, cols: Int)?
    private var loupeU8: (key: UnorientedCacheKey, img: ImageU8)?
    private var smallParts: [ImageU16] = []
    private let smallBoxes: [(Int, Int, Int, Int)]
    private var fullDecisions: [HqParams?] = []

    internal var cachedRenderer: RollRenderer { renderer }

    fileprivate init(
        meta: RollMeta,
        film: FilmKind,
        ribbonURL: URL,
        mappedRibbon: NpyArray?,
        irRibbonURL: URL?,
        irNoise: [Float],
        baseK: Int,
        useICE: Bool,
        dpi: UInt32,
        renderer: RollRenderer,
        smallParts: [ImageU16],
        smallBoxes: [(Int, Int, Int, Int)],
        fullDecisions: [HqParams?]
    ) {
        self.meta = meta
        self.film = film
        self.ribbonURL = ribbonURL
        self.mappedRibbon = mappedRibbon
        self.irRibbonURL = irRibbonURL
        self.irNoise = irNoise
        self.baseK = baseK
        self.useICE = useICE
        self.dpi = dpi
        self.renderer = renderer
        self.smallParts = smallParts
        self.smallBoxes = smallBoxes
        self.fullDecisions = fullDecisions
    }

    public func setColourLock(_ on: Bool) {
        renderer.setColourLock(on)
    }

    public func frameJpeg(index i: Int, size: String, crop: FrameCrop, original: Bool = false, icePreview: Bool = false) throws -> Data {
        let imgU8 = try frameImageU8(index: i, size: size, crop: crop, original: original, icePreview: icePreview)
        return try Output.jpegBytes(img: imgU8, quality: 88, film: nil)
    }

    public func frameCGImage(index i: Int, size: String, crop: FrameCrop, original: Bool = false, icePreview: Bool = false) throws -> CGImage? {
        let imgU8 = try frameImageU8(index: i, size: size, crop: crop, original: original, icePreview: icePreview)
        return Output.cgImage(fromRGB8: imgU8)
    }

    public func frameImageU8(index i: Int, size: String, crop: FrameCrop, original: Bool = false, icePreview: Bool = false) throws -> ImageU8 {
        let effectiveICE = !original && icePreview && meta.ir && film != .bw && irRibbonURL != nil
        let colourLocked = renderer.isColourLocked()
        let cleanedAdj = original ? nil : crop.adj?.cleaned
        let u8Key = UnorientedCacheKey(
            index: i,
            size: size,
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1,
            adj: cleanedAdj,
            colourLocked: original ? false : colourLocked,
            original: original,
            icePreview: effectiveICE
        )
        lock.lock()
        if let cached = unorientedCache.get(u8Key) {
            lock.unlock()
            return crop.orient.applyU8(cached, baseK: baseK)
        }
        lock.unlock()

        let unoriented: ImageU8
        if original {
            let part = try loadSmallPart(index: i, crop: crop)
            unoriented = Output.toU8(.rgb(part))
        } else if effectiveICE {
            let fullCleaned = try loadCleanedFullCrop(index: i, crop: crop, colourLocked: colourLocked)
            let isBig = (size == "big")
            let part = Self.shrinkImageU16(fullCleaned, maxPx: isBig ? Self.previewMaxPx : Self.smallPreviewMaxPx)
            let decisions: HqParams?
            if isBig, renderer.engine == .psi24 && !renderer.grey,
               let bf = renderer.field(frameIndex: i, part: part, adj: nil) {
                decisions = renderer.decisionsFrom(baseField: bf, width: part.cols, height: part.rows, adj: cleanedAdj)
            } else {
                decisions = fullDecisions[safe: i] ?? nil
            }
            let (_, rendered) = try renderer.render(frameIndex: i, part: part, adj: cleanedAdj, decisions: decisions, film: film)
            unoriented = rendered
        } else if renderer.oem != nil && renderer.engine != .psi24 && film != .slide {
            let isBig = (size == "big")
            let postKey = PostNraKey(
                index: i,
                r0: crop.r0,
                c0: crop.c0,
                r1: crop.r1,
                c1: crop.c1,
                useNra: renderer.nra != nil,
                isBig: isBig
            )
            lock.lock()
            let cachedBase = postNraCache.get(postKey)
            lock.unlock()

            let entry: (base: [UInt16], rows: Int, cols: Int)
            if let hit = cachedBase {
                entry = hit
            } else {
                let part = isBig ? try loadBigPart(index: i, crop: crop).0 : try loadSmallPart(index: i, crop: crop)
                let oem = renderer.oem!
                let base = Colour.computePostNraBase(
                    rgb: part,
                    matrix: oem.negMatrix,
                    lut: oem.lut,
                    nra: renderer.nra,
                    preferGPU: renderer.preferGPU
                )
                entry = (base: base, rows: part.rows, cols: part.cols)
                lock.lock()
                postNraCache.put(postKey, entry)
                lock.unlock()
            }
            let (_, rendered) = try renderer.renderFromPostNraBase(
                frameIndex: i,
                base: entry.base,
                rows: entry.rows,
                cols: entry.cols,
                adj: cleanedAdj,
                film: film
            )
            unoriented = rendered
        } else if size == "big" {
            let (fullPart, origBase) = try loadBigPart(index: i, crop: crop)
            let decisions: HqParams?
            if let bf = origBase, renderer.engine == .psi24 && !renderer.grey {
                decisions = renderer.decisionsFrom(baseField: bf, width: fullPart.cols, height: fullPart.rows, adj: cleanedAdj)
            } else {
                decisions = fullDecisions[safe: i] ?? nil
            }
            let (_, rendered) = try renderer.render(frameIndex: i, part: fullPart, adj: cleanedAdj, decisions: decisions, film: film)
            unoriented = rendered
        } else {
            let part = try loadSmallPart(index: i, crop: crop)
            let dec = fullDecisions[safe: i] ?? nil
            let (_, rendered) = try renderer.render(frameIndex: i, part: part, adj: cleanedAdj, decisions: dec, film: film)
            unoriented = rendered
        }

        lock.lock()
        unorientedCache.put(u8Key, unoriented)
        lock.unlock()
        return crop.orient.applyU8(unoriented, baseK: baseK)
    }

    public func renderFullResForLoupe(index i: Int, crop: FrameCrop, icePreview: Bool = false) throws -> ImageU8 {
        let effectiveICE = icePreview && meta.ir && film != .bw && irRibbonURL != nil
        let colourLocked = renderer.isColourLocked()
        let cleanedAdj = crop.adj?.cleaned
        let u8Key = UnorientedCacheKey(
            index: i,
            size: "loupe",
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1,
            adj: cleanedAdj,
            colourLocked: colourLocked,
            original: false,
            icePreview: effectiveICE
        )
        lock.lock()
        if let cached = loupeU8, cached.key == u8Key {
            lock.unlock()
            return crop.orient.applyU8(cached.img, baseK: baseK)
        }
        lock.unlock()

        let fullPart: ImageU16
        if effectiveICE {
            fullPart = try loadCleanedFullCrop(index: i, crop: crop, colourLocked: colourLocked)
        } else {
            let rawKey = BigCacheKey(
                index: i,
                r0: crop.r0,
                c0: crop.c0,
                r1: crop.r1,
                c1: crop.c1,
                colourLocked: false
            )
            lock.lock()
            let cachedRaw = (loupeRaw?.key == rawKey) ? loupeRaw?.img : nil
            lock.unlock()
            if let hit = cachedRaw {
                fullPart = hit
            } else {
                let rib = try mappedRibbon ?? Npy.mapRead(ribbonURL)
                let read = try rib.readCropU16(r0: crop.r0, c0: crop.c0, r1: crop.r1, c1: crop.c1)
                lock.lock()
                loupeRaw = (rawKey, read)
                lock.unlock()
                fullPart = read
            }
        }

        let unoriented: ImageU8
        if let oem = renderer.oem, renderer.engine != .psi24 && film != .slide {
            let postKey = PostNraKey(
                index: i,
                r0: crop.r0,
                c0: crop.c0,
                r1: crop.r1,
                c1: crop.c1,
                useNra: renderer.nra != nil,
                isBig: true
            )
            lock.lock()
            let cachedBase: (base: [UInt16], rows: Int, cols: Int)? = (loupePostNra?.key == postKey && loupePostNra?.icePreview == effectiveICE)
                ? (loupePostNra!.base, loupePostNra!.rows, loupePostNra!.cols)
                : nil
            lock.unlock()

            let entry: (base: [UInt16], rows: Int, cols: Int)
            if let hit = cachedBase {
                entry = hit
            } else {
                let base = Colour.computePostNraBase(
                    rgb: fullPart,
                    matrix: oem.negMatrix,
                    lut: oem.lut,
                    nra: renderer.nra,
                    preferGPU: renderer.preferGPU
                )
                entry = (base: base, rows: fullPart.rows, cols: fullPart.cols)
                lock.lock()
                loupePostNra = (postKey, effectiveICE, entry.base, entry.rows, entry.cols)
                lock.unlock()
            }
            let (_, rendered) = try renderer.renderFromPostNraBase(
                frameIndex: i,
                base: entry.base,
                rows: entry.rows,
                cols: entry.cols,
                adj: cleanedAdj,
                film: film
            )
            unoriented = rendered
        } else {
            let dec = fullDecisions[safe: i] ?? nil
            let (_, rendered) = try renderer.render(frameIndex: i, part: fullPart, adj: cleanedAdj, decisions: dec, film: film)
            unoriented = rendered
        }

        lock.lock()
        loupeU8 = (u8Key, unoriented)
        lock.unlock()
        return crop.orient.applyU8(unoriented, baseK: baseK)
    }

    private func getIrRibbon() throws -> NpyArray? {
        guard let url = irRibbonURL else { return nil }
        lock.lock()
        if let cached = mappedIrRibbon {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let mapped = try Npy.mapRead(url)
        lock.lock()
        if mappedIrRibbon == nil { mappedIrRibbon = mapped }
        let res = mappedIrRibbon
        lock.unlock()
        return res
    }

    private func loadCleanedFullCrop(index i: Int, crop: FrameCrop, colourLocked: Bool) throws -> ImageU16 {
        let key = BigCacheKey(
            index: i,
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1,
            colourLocked: colourLocked
        )
        lock.lock()
        if let cached = iceCropCache.get(key) {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let rib = try mappedRibbon ?? Npy.mapRead(ribbonURL)
        let irArr = try getIrRibbon()
        let cleaned = try RollEngine.extractCleanedCrop(
            ribbonArr: rib,
            irArr: irArr,
            irNoise: irNoise,
            dpi: dpi,
            crop: crop,
            useICE: true,
            preferGPU: true
        )
        lock.lock()
        iceCropCache.put(key, cleaned)
        lock.unlock()
        return cleaned
    }

    private static func shrinkImageU16(_ img: ImageU16, maxPx: Int) -> ImageU16 {
        let chH = img.rows, chW = img.cols, ch = img.channels
        guard chH > 0, chW > 0, ch > 0 else { return img }
        let targetMax = max(1, maxPx)
        let f = max(1, (max(chH, chW) + targetMax - 1) / targetMax)
        if f <= 1 { return img }
        let oh = max(1, chH / f)
        let ow = max(1, chW / f)
        let fy = min(f, chH)
        let fx = min(f, chW)
        let area = UInt64(fy) * UInt64(fx)
        let halfArea = area / 2
        var out = ImageU16(uninitializedRows: oh, cols: ow, channels: ch)
        let accCount = ow * ch
        var acc = [UInt64](repeating: 0, count: accCount)
        let rowStride = chW * ch
        img.data.withUnsafeBufferPointer { srcBuf in
            out.data.withUnsafeMutableBufferPointer { dstBuf in
                acc.withUnsafeMutableBufferPointer { accBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress, let accPtr = accBuf.baseAddress else { return }
                    for oy in 0..<oh {
                        memset(accPtr, 0, accCount * MemoryLayout<UInt64>.stride)
                        let sy0 = oy * f
                        for dy in 0..<fy {
                            let rowPtr = src.advanced(by: (sy0 + dy) * rowStride)
                            for ox in 0..<ow {
                                let blkPtr = rowPtr.advanced(by: ox * f * ch)
                                let ap = ox * ch
                                for dx in 0..<fx {
                                    let sp = dx * ch
                                    for k in 0..<ch {
                                        accPtr[ap + k] &+= UInt64(blkPtr[sp + k])
                                    }
                                }
                            }
                        }
                        let dRow = dst.advanced(by: oy * accCount)
                        for j in 0..<accCount {
                            dRow[j] = UInt16((accPtr[j] &+ halfArea) / area)
                        }
                    }
                }
            }
        }
        return out
    }

    private func loadSmallPart(index i: Int, crop: FrameCrop) throws -> ImageU16 {
        let sameBox = smallBoxes[safe: i].map {
            $0.0 == crop.r0 && $0.1 == crop.c0 && $0.2 == crop.r1 && $0.3 == crop.c1
        } ?? false
        if sameBox, i < smallParts.count {
            return smallParts[i]
        }
        let rib = try mappedRibbon ?? Npy.mapRead(ribbonURL)
        return try rib.shrinkCropU16(r0: crop.r0, c0: crop.c0, r1: crop.r1, c1: crop.c1, maxPx: Self.smallPreviewMaxPx)
    }

    private func loadBigPart(index i: Int, crop: FrameCrop) throws -> (ImageU16, [Float]?) {
        let key = BigCacheKey(
            index: i,
            r0: crop.r0,
            c0: crop.c0,
            r1: crop.r1,
            c1: crop.c1,
            colourLocked: renderer.isColourLocked()
        )
        lock.lock()
        if let cached = bigCache.get(key) {
            lock.unlock()
            return (cached.0, cached.2)
        }
        lock.unlock()

        // Interactive previews skip dust removal (ICE runs at full resolution during export).
        let rib = try mappedRibbon ?? Npy.mapRead(ribbonURL)
        let resized = try rib.shrinkCropU16(r0: crop.r0, c0: crop.c0, r1: crop.r1, c1: crop.c1, maxPx: Self.previewMaxPx)
        let baseF = (renderer.engine == .psi24 && !renderer.grey) ? renderer.field(frameIndex: i, part: resized, adj: nil) : nil
        lock.lock()
        bigCache.put(key, (resized, nil, baseF))
        lock.unlock()
        return (resized, baseF)
    }
}

public enum RollEngine {
    public static func engines(env: RollEnv, film: FilmKind) -> [EngineInfo] {
        let hasEeprom = env.eepromDir != nil
        return ColorEngineKind.allCases.map { kind in
            let avail: Bool
            let reason: String?
            if film == .slide {
                avail = true; reason = nil
            } else if kind == .psi24 {
                avail = true; reason = nil
            } else {
                avail = hasEeprom
                reason = hasEeprom ? nil : "Needs scanner calibration (EEPROM archive)"
            }
            return EngineInfo(id: kind.rawValue, name: kind.displayName, about: kind.about, available: avail, reason: reason)
        }
    }

    public static func downsample(_ img: ImageU16, step: Int) -> ImageU16 {
        if step <= 1 { return img }
        let ny = stride(from: 0, to: img.rows, by: step).map { $0 }
        let nx = stride(from: 0, to: img.cols, by: step).map { $0 }
        var out = ImageU16(rows: ny.count, cols: nx.count, channels: img.channels)
        for (dy, sy) in ny.enumerated() {
            for (dx, sx) in nx.enumerated() {
                for c in 0..<img.channels {
                    out[dy, dx, c] = img[sy, sx, c]
                }
            }
        }
        return out
    }

    /// Parallel box-averaging downsample over each `step × step` block.
    public static func downsampleBoxAvg(_ img: ImageU16, step: Int) -> ImageU16 {
        if step <= 1 { return img }
        let h = img.rows, w = img.cols, ch = img.channels
        guard h > 0, w > 0, ch > 0 else {
            return ImageU16(rows: 0, cols: 0, channels: ch)
        }
        let oh = max(1, h / step)
        let ow = max(1, w / step)
        let fy = min(step, h)
        let fx = min(step, w)
        let area = UInt64(fy) * UInt64(fx)
        let halfArea = area / 2
        let rowStride = w * ch
        let accCount = ow * ch
        var out = ImageU16(uninitializedRows: oh, cols: ow, channels: ch)

        img.data.withUnsafeBufferPointer { srcBuf in
            out.data.withUnsafeMutableBufferPointer { dstBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                parallelRowRanges(oh) { oyRange in
                    var acc = [UInt64](repeating: 0, count: accCount)
                    acc.withUnsafeMutableBufferPointer { accBuf in
                        guard let accPtr = accBuf.baseAddress else { return }
                        for oy in oyRange {
                            memset(accPtr, 0, accCount * MemoryLayout<UInt64>.stride)
                            let sy0 = oy * step
                            if ch == 3 {
                                let blkStride = step * 3
                                for dy in 0..<fy {
                                    let rowPtr = src.advanced(by: (sy0 + dy) * rowStride)
                                    for ox in 0..<ow {
                                        let blkPtr = rowPtr.advanced(by: ox * blkStride)
                                        var s0: UInt64 = 0
                                        var s1: UInt64 = 0
                                        var s2: UInt64 = 0
                                        var idx = 0
                                        for _ in 0..<fx {
                                            s0 &+= UInt64(blkPtr[idx])
                                            s1 &+= UInt64(blkPtr[idx + 1])
                                            s2 &+= UInt64(blkPtr[idx + 2])
                                            idx &+= 3
                                        }
                                        let ap = ox * 3
                                        accPtr[ap] &+= s0
                                        accPtr[ap + 1] &+= s1
                                        accPtr[ap + 2] &+= s2
                                    }
                                }
                            } else {
                                let blkStride = step * ch
                                for dy in 0..<fy {
                                    let rowPtr = src.advanced(by: (sy0 + dy) * rowStride)
                                    for ox in 0..<ow {
                                        let blkPtr = rowPtr.advanced(by: ox * blkStride)
                                        let ap = ox * ch
                                        for dx in 0..<fx {
                                            let p = dx * ch
                                            for c in 0..<ch {
                                                accPtr[ap + c] &+= UInt64(blkPtr[p + c])
                                            }
                                        }
                                    }
                                }
                            }
                            let dRow = dst.advanced(by: oy * accCount)
                            for j in 0..<accCount {
                                dRow[j] = UInt16((accPtr[j] &+ halfArea) / area)
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    /// Parallel box-averaging downsample directly over a memory-mapped 3D `<u2` ribbon.
    public static func downsampleBoxAvg(mapped: NpyArray, step: Int) throws -> ImageU16 {
        guard mapped.descr == "<u2" || mapped.descr == "|u2" else {
            throw PakonImageError.message("npy: expected <u2, got \(mapped.descr)")
        }
        guard mapped.shape.count == 3 else {
            throw PakonImageError.message("npy: expected 3D shape, got \(mapped.shape)")
        }
        let h = mapped.shape[0], w = mapped.shape[1], ch = mapped.shape[2]
        guard h > 0, w > 0, ch > 0 else {
            return ImageU16(rows: 0, cols: 0, channels: max(ch, 0))
        }
        let (rc, ov1) = h.multipliedReportingOverflow(by: w)
        let (elems, ov2) = rc.multipliedReportingOverflow(by: ch)
        let (needBytes, ov3) = elems.multipliedReportingOverflow(by: 2)
        guard !ov1 && !ov2 && !ov3, mapped.payloadOffset >= 0, needBytes <= mapped.data.count - mapped.payloadOffset else {
            throw PakonImageError.message("npy: truncated payload")
        }
        if step <= 1 {
            return try mapped.readCropU16(r0: 0, c0: 0, r1: h, c1: w)
        }
        let oh = max(1, h / step)
        let ow = max(1, w / step)
        let fy = min(step, h)
        let fx = min(step, w)
        let area = UInt64(fy) * UInt64(fx)
        let halfArea = area / 2
        let rowStrideBytes = w * ch * 2
        let accCount = ow * ch
        var out = ImageU16(uninitializedRows: oh, cols: ow, channels: ch)

        mapped.data.withUnsafeBytes { raw in
            guard let rawBase = raw.baseAddress else { return }
            let srcBase = rawBase.advanced(by: mapped.payloadOffset)
            out.data.withUnsafeMutableBufferPointer { dstBuf in
                guard let dst = dstBuf.baseAddress else { return }
                parallelRowRanges(oh) { oyRange in
                    var acc = [UInt64](repeating: 0, count: accCount)
                    acc.withUnsafeMutableBufferPointer { accBuf in
                        guard let accPtr = accBuf.baseAddress else { return }
                        for oy in oyRange {
                            memset(accPtr, 0, accCount * MemoryLayout<UInt64>.stride)
                            let sy0 = oy * step
                            if ch == 3 {
                                let blkStrideBytes = step * 6
                                for dy in 0..<fy {
                                    let rowPtr = srcBase.advanced(by: (sy0 + dy) * rowStrideBytes)
                                    for ox in 0..<ow {
                                        let blkPtr = rowPtr.advanced(by: ox * blkStrideBytes)
                                        var s0: UInt64 = 0
                                        var s1: UInt64 = 0
                                        var s2: UInt64 = 0
                                        var byteOff = 0
                                        for _ in 0..<fx {
                                            s0 &+= UInt64(blkPtr.loadUnaligned(fromByteOffset: byteOff, as: UInt16.self).littleEndian)
                                            s1 &+= UInt64(blkPtr.loadUnaligned(fromByteOffset: byteOff &+ 2, as: UInt16.self).littleEndian)
                                            s2 &+= UInt64(blkPtr.loadUnaligned(fromByteOffset: byteOff &+ 4, as: UInt16.self).littleEndian)
                                            byteOff &+= 6
                                        }
                                        let ap = ox * 3
                                        accPtr[ap] &+= s0
                                        accPtr[ap + 1] &+= s1
                                        accPtr[ap + 2] &+= s2
                                    }
                                }
                            } else {
                                let pxBytes = ch * 2
                                let blkStrideBytes = step * pxBytes
                                for dy in 0..<fy {
                                    let rowPtr = srcBase.advanced(by: (sy0 + dy) * rowStrideBytes)
                                    for ox in 0..<ow {
                                        let blkPtr = rowPtr.advanced(by: ox * blkStrideBytes)
                                        let ap = ox * ch
                                        for dx in 0..<fx {
                                            let pBytes = dx * pxBytes
                                            for c in 0..<ch {
                                                accPtr[ap + c] &+= UInt64(blkPtr.loadUnaligned(fromByteOffset: pBytes &+ c &* 2, as: UInt16.self).littleEndian)
                                            }
                                        }
                                    }
                                }
                            }
                            let dRow = dst.advanced(by: oy * accCount)
                            for j in 0..<accCount {
                                dRow[j] = UInt16((accPtr[j] &+ halfArea) / area)
                            }
                        }
                    }
                }
            }
        }
        return out
    }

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

    internal static func transformD4(_ a: ImageU16, code: Int) -> ImageU16 {
        let r = transformD4Buffer(a.data, rows: a.rows, cols: a.cols, channels: a.channels, code: code)
        return ImageU16(rows: r.rows, cols: r.cols, channels: a.channels, data: r.data)
    }

    internal static func transformD4U8(_ a: ImageU8, code: Int) -> ImageU8 {
        let r = transformD4Buffer(a.data, rows: a.rows, cols: a.cols, channels: a.channels, code: code)
        return ImageU8(rows: r.rows, cols: r.cols, channels: a.channels, data: r.data)
    }

    internal static func transformD4Plane(_ a: PlaneU16, code: Int) -> PlaneU16 {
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

    private static func histogramPercentile(_ hist: UnsafePointer<UInt32>, limit: Int, count: Int, pct: Double) -> Float {
        guard count > 0, limit > 0 else { return .nan }
        let vi = Double(count - 1) * (pct / 100.0)
        let idx = Int(floor(vi))
        let g = vi - Double(idx)
        let needHi = idx + 1 < count

        var loVal = 0
        var hiVal = 0

        if idx >= count / 2 {
            let targetHi = needHi ? (count - (idx + 1)) : 0
            let targetLo = count - idx
            var acc = 0
            var gotHi = !needHi
            var v = limit - 1
            while v >= 0 {
                let c = Int(hist[v])
                if c > 0 {
                    acc += c
                    if !gotHi && acc >= targetHi {
                        hiVal = v
                        gotHi = true
                    }
                    if acc >= targetLo {
                        loVal = v
                        if !needHi { hiVal = v }
                        break
                    }
                }
                v -= 1
            }
        } else {
            let targetLo = idx + 1
            let targetHi = needHi ? (idx + 2) : targetLo
            var acc = 0
            var gotLo = false
            var v = 0
            while v < limit {
                let c = Int(hist[v])
                if c > 0 {
                    acc += c
                    if !gotLo && acc >= targetLo {
                        loVal = v
                        gotLo = true
                        if !needHi {
                            hiVal = v
                            break
                        }
                    }
                    if gotLo && acc >= targetHi {
                        hiVal = v
                        break
                    }
                }
                v += 1
            }
        }

        let lo = Float(loVal)
        let hi = Float(hiVal)
        let d = hi - lo
        return g >= 0.5 ? hi - d * Float(1.0 - g) : lo + d * Float(g)
    }

    private static func dmin(mapped: NpyArray) -> [Float] {
        guard mapped.descr == "<u2" || mapped.descr == "|u2", mapped.shape.count == 3 else {
            return [1, 1, 1]
        }
        let n = mapped.shape[0], w = mapped.shape[1], chs = mapped.shape[2]
        guard n > 0, w > 0, chs == 3 else { return [1, 1, 1] }
        let (rc, ov1) = n.multipliedReportingOverflow(by: w)
        let (elems, ov2) = rc.multipliedReportingOverflow(by: 3)
        let (bytes, ov3) = elems.multipliedReportingOverflow(by: 2)
        guard !ov1 && !ov2 && !ov3, mapped.payloadOffset >= 0, bytes <= mapped.data.count - mapped.payloadOffset else {
            return [1, 1, 1]
        }
        let nwin = 12
        let winRows = 1500
        let satCut = 63000
        let pct = 99.5
        let rowStrideBytes = w * 6

        var bands = [Float](repeating: 0, count: nwin * 3)
        mapped.data.withUnsafeBytes { raw in
            guard let rawBase = raw.baseAddress else { return }
            let srcBase = rawBase.advanced(by: mapped.payloadOffset)
            bands.withUnsafeMutableBufferPointer { bandBuf in
                guard let outBands = bandBuf.baseAddress else { return }
                parallelRows(nwin, minChunk: 1) { bw in
                    let r0 = min(n - 1, Int((Double(bw) + 0.5) / Double(nwin) * Double(n)))
                    let r1 = min(n, r0 + winRows)
                    let total = (r1 - r0) * w
                    var h0 = [UInt32](repeating: 0, count: 65536)
                    var h1 = [UInt32](repeating: 0, count: 65536)
                    var h2 = [UInt32](repeating: 0, count: 65536)
                    h0.withUnsafeMutableBufferPointer { b0 in
                        h1.withUnsafeMutableBufferPointer { b1 in
                            h2.withUnsafeMutableBufferPointer { b2 in
                                let p0 = b0.baseAddress!
                                let p1 = b1.baseAddress!
                                let p2 = b2.baseAddress!
                                for y in r0..<r1 {
                                    let rowPtr = srcBase.advanced(by: y * rowStrideBytes)
                                    var byteOff = 0
                                    for _ in 0..<w {
                                        let v0 = Int(rowPtr.loadUnaligned(fromByteOffset: byteOff, as: UInt16.self).littleEndian)
                                        let v1 = Int(rowPtr.loadUnaligned(fromByteOffset: byteOff &+ 2, as: UInt16.self).littleEndian)
                                        let v2 = Int(rowPtr.loadUnaligned(fromByteOffset: byteOff &+ 4, as: UInt16.self).littleEndian)
                                        p0[v0] &+= 1
                                        p1[v1] &+= 1
                                        p2[v2] &+= 1
                                        byteOff &+= 6
                                    }
                                }
                                let ptrs = (p0, p1, p2)
                                for c in 0..<3 {
                                    let hp = c == 0 ? ptrs.0 : (c == 1 ? ptrs.1 : ptrs.2)
                                    var above = 0
                                    var v = satCut
                                    while v < 65536 {
                                        above += Int(hp[v])
                                        v += 1
                                    }
                                    let belowCount = total - above
                                    if belowCount > 0 {
                                        outBands[bw * 3 + c] = histogramPercentile(hp, limit: satCut, count: belowCount, pct: pct)
                                    } else {
                                        outBands[bw * 3 + c] = histogramPercentile(hp, limit: 65536, count: total, pct: pct)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return (0..<3).map { c in
            var col = [Float](unsafeUninitializedCapacity: nwin) { buf, initializedCount in
                for bw in 0..<nwin { buf[bw] = bands[bw * 3 + c] }
                initializedCount = nwin
            }
            return max(Stats.median(&col), 1.0)
        }
    }

    private static func renderPreviewStripImage(
        env: RollEnv,
        small: ImageU16,
        dmin: [Float],
        film: FilmKind,
        redDensityScale: Double = 1.0
    ) throws -> ImageU8 {
        let rpdTable = try ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52)
        if film.isNegative {
            let eepromNegMatrix: Matrix3x10? = env.eepromDir.flatMap { dir in
                let dec = EepromLayout.decode(EepromLayout.loadDir(dir))
                return dec.decodable ? dec.negMatrix : nil
            }
            if let rawNegMat = eepromNegMatrix {
                let negMat = (film == .c41 && redDensityScale > 1.0)
                    ? scaleNegMatrixRed(rawNegMat, scale: redDensityScale)
                    : rawNegMat
                let lut = Colour.cachedC41Lut
                let sb = BalanceEngine.nativeSceneBalance(crops: [small], matrix: negMat, lut: lut, premium: false)
                let bal = sb.shifts?.first.map { Balance(gain: [1, 1, 1], offset: $0) } ?? Balance()
                let rendered = Colour.renderOemScp(
                    rgb: small,
                    matrix: negMat,
                    lut: lut,
                    table: rpdTable,
                    scpU: sb.scpLuts,
                    bal: bal,
                    grey: film.isGrey,
                    preferGPU: env.preferGPU
                )
                return Output.toU8(.rgb(rendered))
            }
            let inv = Fallback.invertC41(rgb: small, base: dmin, lut: Colour.cachedC41Lut)
            let j = Fallback.renderJpeg(rgb: inv, rpdTable: rpdTable)
            if film.isGrey {
                var gData = [UInt8](repeating: 0, count: j.rows * j.cols * 3)
                for i in 0..<(j.rows * j.cols) {
                    let yVal = UInt8(min(max(0.2126 * Float(j.data[3 * i]) + 0.7152 * Float(j.data[3 * i + 1]) + 0.0722 * Float(j.data[3 * i + 2]), 0), 255))
                    gData[3 * i] = yVal; gData[3 * i + 1] = yVal; gData[3 * i + 2] = yVal
                }
                return ImageU8(rows: j.rows, cols: j.cols, channels: 3, data: gData)
            }
            return j
        }
        return Output.toU8(.rgb(small))
    }

    private static func streamRepackedRibbon(
        rgb: ImageU16,
        ir: PlaneU16?,
        flat: FlatJson?,
        ranges: [Range<Int>],
        ribbonFile: URL,
        irFile: URL?,
        irNoiseFile: URL?
    ) throws {
        let cols = rgb.cols
        let writeGroup = DispatchGroup()
        let writeQueue = DispatchQueue.global(qos: .userInitiated)
        let writeLock = NSLock()
        var writeError: Error?
        func recordWriteError(_ err: Error) {
            writeLock.lock()
            if writeError == nil { writeError = err }
            writeLock.unlock()
        }

        writeGroup.enter()
        writeQueue.async {
            defer { writeGroup.leave() }
            do {
                try Npy.writeRows3(ribbonFile, rgb, ranges: ranges)
            } catch {
                recordWriteError(error)
            }
        }

        if let ir = ir, let fj = flat, let irF = irFile, let noiseF = irNoiseFile {
            writeGroup.enter()
            writeQueue.async {
                defer { writeGroup.leave() }
                do {
                    try Npy.writeRows2(irF, ir, ranges: ranges)
                    try Npy.writeF32(noiseF, ICE.irNoiseFactor(flat: fj, width: cols))
                } catch {
                    recordWriteError(error)
                }
            }
        }

        writeGroup.wait()
        if let err = writeError { throw err }
    }

    public static func rerenderPreviewStrip(env: RollEnv, meta: RollMeta, film: FilmKind) throws -> URL {
        let mapped = try Npy.mapRead(meta.ribbon)
        guard mapped.shape.count == 3 else {
            throw PakonImageError.message("\(meta.ribbon.path): expected 3D shape, got \(mapped.shape)")
        }
        let rows = mapped.shape[0]
        let cols = mapped.shape[1]
        let previewScale = max(rows / 16000, cols / 400, 1)
        let small = try downsampleBoxAvg(mapped: mapped, step: previewScale)
        let dminVals: [Float] = meta.dmin.count == 3 ? meta.dmin.map(Float.init) : dmin(mapped: mapped)
        let rowPairs = meta.boxes.compactMap { $0.count >= 3 ? ($0[0], $0[2]) : nil }
        let redScale = (film == .c41) ? measureRollRedDensityScale(mapped: mapped, frameRows: rowPairs) : 1.0
        let previewRGB = try renderPreviewStripImage(env: env, small: small, dmin: dminVals, film: film, redDensityScale: redScale)
        try Output.writeJpeg(url: meta.preview, img: Output.previewStrip(previewRGB), quality: 85, film: nil)
        return meta.preview
    }

    public static func prescan(
        env: RollEnv,
        rawURL: URL,
        film: FilmKind,
        format: FrameFormat,
        cancel: AtomicFlag? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws -> RollMeta {
        let emit: (String, Double) -> Void = { step, pct in
            progress?(step, roundTiesEven(pct * 1000.0) / 1000.0)
        }
        let ribOpts = RibbonOptions(layout: env.rowLayout, eepromDir: env.eepromDir, noFlat: env.noFlat)
        var rib = try RibbonBuilder.build(rawURL: rawURL, options: ribOpts, cancel: cancel) { step, frac in
            emit(step, 0.55 * frac)
        }
        if cancel?.value == true { throw PakonImageError.cancelled }

        let plan = Strips.planForRaw(rawURL, rows: rib.rgb.rows, rowSamples: rib.info.layout.rowSamples)
        try FileManager.default.createDirectory(at: env.tempDir, withIntermediateDirectories: true)
        let cols = rib.rgb.cols
        let hasIr = rib.ir != nil
        let ribbonFile = env.tempDir.appendingPathComponent("ribbon.npy")
        let previewURL = env.tempDir.appendingPathComponent("preview.jpg")

        var irFile: URL?
        var irNoiseFile: URL?
        if rib.ir != nil && rib.flat != nil {
            irFile = env.tempDir.appendingPathComponent("ir_ribbon.npy")
            irNoiseFile = env.tempDir.appendingPathComponent("ir_noise.npy")
        }

        let rows: Int
        let strips: [StripInfo]
        let boxes: [[Int]]
        let dminVals: [Float]
        let previewScale: Int
        let previewRGB: ImageU8

        if let pl = plan, pl.repacked {
            strips = pl.strips
            rows = pl.ranges.reduce(0) { $0 + max(0, min($1.upperBound, rib.rgb.rows) - max($1.lowerBound, 0)) }
            try streamRepackedRibbon(
                rgb: rib.rgb,
                ir: rib.ir,
                flat: rib.flat,
                ranges: pl.ranges,
                ribbonFile: ribbonFile,
                irFile: irFile,
                irNoiseFile: irNoiseFile
            )
            // Free full raw buffers before memory-mapping the packed ribbon.
            rib.rgb = ImageU16(rows: 0, cols: 0, channels: 3)
            rib.ir = nil

            let mapped = try Npy.mapRead(ribbonFile)
            emit("Framing", 0.65)
            let (starts, length, _) = Strips.frameStrips(mapped: mapped, strips: strips, positive: !film.isNegative, format: format)
            boxes = starts.map { [$0, 0, min($0 + length, rows), cols] }
            dminVals = dmin(mapped: mapped)

            if cancel?.value == true { throw PakonImageError.cancelled }
            emit("Rendering preview strip", 0.85)
            previewScale = max(rows / 16000, cols / 400, 1)
            let small = try downsampleBoxAvg(mapped: mapped, step: previewScale)
            let rowPairs = boxes.map { ($0[0], $0[2]) }
            let redScale = (film == .c41) ? measureRollRedDensityScale(mapped: mapped, frameRows: rowPairs) : 1.0
            previewRGB = try renderPreviewStripImage(env: env, small: small, dmin: dminVals, film: film, redDensityScale: redScale)
            try Output.writeJpeg(url: previewURL, img: Output.previewStrip(previewRGB), quality: 85, film: nil)
        } else {
            strips = plan?.strips ?? []
            rows = rib.rgb.rows
            let rgbSnapshot = rib.rgb
            let irSnapshot = rib.ir
            let flatSnapshot = rib.flat

            // Write ribbon.npy and ir_ribbon.npy concurrently in the background while framing, dmin, and preview.jpg run.
            let writeGroup = DispatchGroup()
            let writeQueue = DispatchQueue.global(qos: .userInitiated)
            let writeLock = NSLock()
            var writeError: Error?
            func recordWriteError(_ err: Error) {
                writeLock.lock()
                if writeError == nil { writeError = err }
                writeLock.unlock()
            }

            writeGroup.enter()
            writeQueue.async {
                defer { writeGroup.leave() }
                do {
                    try Npy.writeImageU16(ribbonFile, rgbSnapshot)
                } catch {
                    recordWriteError(error)
                }
            }

            if let ir = irSnapshot, let fj = flatSnapshot, let irF = irFile, let noiseF = irNoiseFile {
                writeGroup.enter()
                writeQueue.async {
                    defer { writeGroup.leave() }
                    do {
                        try Npy.writePlaneU16(irF, ir)
                        try Npy.writeF32(noiseF, ICE.irNoiseFactor(flat: fj, width: cols))
                    } catch {
                        recordWriteError(error)
                    }
                }
            }
            var waitedWrite = false
            defer { if !waitedWrite { writeGroup.wait() } }

            emit("Framing", 0.65)
            let (starts, length, _) = Strips.frameStrips(rgb: rgbSnapshot, strips: strips, positive: !film.isNegative, format: format)
            boxes = starts.map { [$0, 0, min($0 + length, rows), cols] }
            dminVals = BalanceEngine.dmin(rgb: rgbSnapshot)

            if cancel?.value == true { throw PakonImageError.cancelled }
            emit("Rendering preview strip", 0.85)
            previewScale = max(rows / 16000, cols / 400, 1)
            let small = downsampleBoxAvg(rgbSnapshot, step: previewScale)
            let rowPairs = boxes.map { ($0[0], $0[2]) }
            let redScale = (film == .c41) ? measureRollRedDensityScale(rgb: rgbSnapshot, frameRows: rowPairs) : 1.0
            previewRGB = try renderPreviewStripImage(env: env, small: small, dmin: dminVals, film: film, redDensityScale: redScale)
            try Output.writeJpeg(url: previewURL, img: Output.previewStrip(previewRGB), quality: 85, film: nil)

            emit("Saving ribbon", 0.95)
            writeGroup.wait()
            waitedWrite = true
            if let err = writeError { throw err }
        }

        let prodTable = ProdTable.read(url: ProdTable.path(repoRoot: env.repoRoot))
        let dxFilm: FilmInfo? = FilmMetadata.codeForRaw(rawURL).flatMap { prodTable.lookup(product: $0.0, generation: $0.1) }

        emit("Done", 1.0)
        return RollMeta(
            ribbon: ribbonFile,
            irRibbon: irFile,
            irNoise: irNoiseFile,
            ir: hasIr,
            rows: rows,
            cols: cols,
            previewScale: previewScale,
            previewRows: previewRGB.rows,
            previewCols: previewRGB.cols,
            dmin: dminVals.map(Double.init),
            strips: strips,
            boxes: boxes,
            moved: plan?.moved != nil,
            oem: env.eepromDir != nil,
            oemNote: env.eepromDir == nil ? "No EEPROM archive found" : nil,
            dx: dxFilm,
            engines: engines(env: env, film: film),
            baseK: 1,
            preview: previewURL
        )
    }

    public static func autoframe(ribbonURL: URL, film: FilmKind, format: FrameFormat, strips: [StripInfo]) throws -> AutoframeResult {
        let mapped = try Npy.mapRead(ribbonURL)
        guard mapped.shape.count == 3 else {
            throw PakonImageError.message("\(ribbonURL.path): expected 3D shape, got \(mapped.shape)")
        }
        let rows = mapped.shape[0]
        let cols = mapped.shape[1]
        let (starts, length, pitch) = Strips.frameStrips(mapped: mapped, strips: strips, positive: !film.isNegative, format: format)
        let boxes = starts.map { [$0, 0, min($0 + length, rows), cols] }
        return AutoframeResult(boxes: boxes, length: length, pitch: pitch)
    }

    public static func measureInterframeDmin(rgb: ImageU16, frameRows: [(Int, Int)]) -> [Double]? {
        let rows = rgb.rows, cols = rgb.cols
        guard frameRows.count >= 2, cols >= 10 else { return nil }
        let sorted = frameRows.sorted { $0.0 < $1.0 }
        let c0 = cols / 5
        let c1 = max(c0 + 1, cols - c0)
        var perGap: [[Float]] = [[], [], []]
        for idx in 0..<(sorted.count - 1) {
            let gapStart = sorted[idx].1
            let gapEnd = sorted[idx + 1].0
            if gapEnd < gapStart + 6 { continue }
            let trim = max((gapEnd - gapStart) / 5, 1)
            let r0 = max(0, gapStart + trim)
            let r1 = min(rows, gapEnd - trim)
            if r1 <= r0 { continue }
            var ch: [[Float]] = [[], [], []]
            for r in r0..<r1 {
                var x = c0
                while x < c1 {
                    for c in 0..<3 {
                        let v = Float(rgb[r, x, c])
                        if v > 4000.0 && v < 63000.0 { ch[c].append(v) }
                    }
                    x += 4
                }
            }
            if ch.allSatisfy({ !$0.isEmpty }) {
                for c in 0..<3 { perGap[c].append(Stats.median(&ch[c])) }
            }
        }
        if perGap[0].isEmpty { return nil }
        return (0..<3).map { Double(Stats.median(&perGap[$0])) }
    }

    public static func measureRollRedDensityScale(rgb: ImageU16, frameRows: [(Int, Int)]) -> Double {
        let targetRedSpanRatio = 0.95
        let maxRedDensityScale = 2.2
        let minRefSpan = 0.15
        let minRedSpan = 0.05
        let rows = rgb.rows, cols = rgb.cols
        if frameRows.isEmpty || cols < 10 { return 1.0 }
        let c0 = cols / 10, c1 = max(c0 + 1, cols - c0)
        let stepC = max((c1 - c0) / 64, 1)
        var spansR: [Float] = []
        var spansRef: [Float] = []

        for (rawA, rawB) in frameRows {
            let a = max(0, min(rawA, rows)), b = max(a, min(rawB, rows))
            if b <= a + 10 { continue }
            let h = b - a
            let r0 = a + h / 10, r1 = max(r0 + 1, b - h / 10)
            let stepR = max((r1 - r0) / 64, 1)
            var ch: [[Float]] = [[], [], []]
            var r = r0
            while r < r1 {
                var x = c0
                while x < c1 {
                    let p0 = rgb[r, x, 0], p1 = rgb[r, x, 1], p2 = rgb[r, x, 2]
                    if p0 < 63000 && p1 < 63000 && p2 < 63000 {
                        ch[0].append(max(Float(p0) - rawBlack, 1.0))
                        ch[1].append(max(Float(p1) - rawBlack, 1.0))
                        ch[2].append(max(Float(p2) - rawBlack, 1.0))
                    }
                    x += stepC
                }
                r += stepR
            }
            let n = ch[0].count
            if n < 16 { continue }
            let loIdx = (n * 2) / 100
            let hiIdx = ((n - 1) * 98) / 100
            var span = [0.0, 0.0, 0.0]
            for c in 0..<3 {
                let lo = Double(Stats.kth(&ch[c], loIdx))
                let hi = Double(Stats.kth(&ch[c], hiIdx))
                span[c] = max(0.0, log10(max(hi, 1.0) / max(lo, 1.0)))
            }
            let refSpan = 0.5 * (span[1] + span[2])
            if refSpan >= minRefSpan && span[0] >= minRedSpan {
                spansR.append(Float(span[0]))
                spansRef.append(Float(refSpan))
            }
        }
        if spansR.isEmpty { return 1.0 }
        let medR = Double(Stats.median(&spansR))
        let medRef = Double(Stats.median(&spansRef))
        if medRef <= 0.0 || medR <= 0.0 { return 1.0 }
        return min(max(targetRedSpanRatio / (medR / medRef), 1.0), maxRedDensityScale)
    }

    internal static func scaleNegMatrixRed(_ matrix: Matrix3x10, scale rs: Double) -> Matrix3x10 {
        if rs == 1.0 { return matrix }
        let rs2 = rs * rs
        return matrix.map { row in
            guard row.count >= 8 else { return row }
            var r = row
            r[0] = Float(Double(r[0]) * rs)
            r[3] = Float(Double(r[3]) * rs2)
            r[6] = Float(Double(r[6]) * rs)
            r[7] = Float(Double(r[7]) * rs)
            return r
        }
    }

    public static func extractCleanedCrop(
        ribbonArr: NpyArray,
        irArr: NpyArray?,
        irNoise: [Float],
        dpi: UInt32,
        crop: FrameCrop,
        useICE: Bool,
        preferGPU: Bool = true
    ) throws -> ImageU16 {
        let part = try ribbonArr.readCropU16(r0: crop.r0, c0: crop.c0, r1: crop.r1, c1: crop.c1)
        if useICE, let irArr = irArr {
            let irPart = try irArr.readCropPlaneU16(r0: crop.r0, c0: crop.c0, r1: crop.r1, c1: crop.c1)
            let xc0 = max(0, crop.c0)
            let nLo = min(xc0, irNoise.count)
            let nHi = min(irNoise.count, xc0 + irPart.cols)
            let noiseSlice = Array(irNoise[nLo..<nHi])
            let (cleaned, _) = ICE.cleanFrame(raw: part, ir: irPart, irNoise: noiseSlice, dpi: dpi, preferGPU: preferGPU, needMask: false)
            return cleaned
        }
        return part
    }

    public static func extractCleanedCrop(
        ribbonURL: URL,
        irURL: URL?,
        irNoise: [Float],
        dpi: UInt32,
        crop: FrameCrop,
        useICE: Bool,
        preferGPU: Bool = true
    ) throws -> ImageU16 {
        let ribbonArr = try Npy.mapRead(ribbonURL)
        let irArr: NpyArray? = useICE ? try irURL.map { try Npy.mapRead($0) } : nil
        return try extractCleanedCrop(
            ribbonArr: ribbonArr,
            irArr: irArr,
            irNoise: irNoise,
            dpi: dpi,
            crop: crop,
            useICE: useICE,
            preferGPU: preferGPU
        )
    }

    public static func measureInterframeDmin(mapped: NpyArray, frameRows: [(Int, Int)]) -> [Double]? {
        guard mapped.shape.count == 3, mapped.descr == "<u2" || mapped.descr == "|u2" else { return nil }
        let rows = mapped.shape[0], cols = mapped.shape[1], chs = mapped.shape[2]
        guard rows > 0, cols >= 10, chs == 3, frameRows.count >= 2 else { return nil }
        let (rc, ov1) = rows.multipliedReportingOverflow(by: cols)
        let (elems, ov2) = rc.multipliedReportingOverflow(by: 3)
        let (bytes, ov3) = elems.multipliedReportingOverflow(by: 2)
        guard !ov1 && !ov2 && !ov3, mapped.payloadOffset >= 0, bytes <= mapped.data.count - mapped.payloadOffset else { return nil }
        let sorted = frameRows.sorted { $0.0 < $1.0 }
        let c0 = cols / 5
        let c1 = max(c0 + 1, cols - c0)
        var perGap: [[Float]] = [[], [], []]
        mapped.data.withUnsafeBytes { raw in
            let src = raw.baseAddress!.advanced(by: mapped.payloadOffset).assumingMemoryBound(to: UInt16.self)
            for idx in 0..<(sorted.count - 1) {
                let gapStart = sorted[idx].1
                let gapEnd = sorted[idx + 1].0
                if gapEnd < gapStart + 6 { continue }
                let trim = max((gapEnd - gapStart) / 5, 1)
                let r0 = max(0, gapStart + trim)
                let r1 = min(rows, gapEnd - trim)
                if r1 <= r0 { continue }
                var ch: [[Float]] = [[], [], []]
                for r in r0..<r1 {
                    let rowOff = r * cols * 3
                    var x = c0
                    while x < c1 {
                        let p = rowOff + x * 3
                        for c in 0..<3 {
                            let v = Float(src[p + c])
                            if v > 4000.0 && v < 63000.0 { ch[c].append(v) }
                        }
                        x += 4
                    }
                }
                if ch.allSatisfy({ !$0.isEmpty }) {
                    for c in 0..<3 { perGap[c].append(Stats.median(&ch[c])) }
                }
            }
        }
        if perGap[0].isEmpty { return nil }
        return (0..<3).map { Double(Stats.median(&perGap[$0])) }
    }

    public static func measureRollRedDensityScale(mapped: NpyArray, frameRows: [(Int, Int)]) -> Double {
        guard mapped.shape.count == 3, mapped.descr == "<u2" || mapped.descr == "|u2" else { return 1.0 }
        let rows = mapped.shape[0], cols = mapped.shape[1], chs = mapped.shape[2]
        guard rows > 0, cols >= 10, chs == 3, !frameRows.isEmpty else { return 1.0 }
        let (rc, ov1) = rows.multipliedReportingOverflow(by: cols)
        let (elems, ov2) = rc.multipliedReportingOverflow(by: 3)
        let (bytes, ov3) = elems.multipliedReportingOverflow(by: 2)
        guard !ov1 && !ov2 && !ov3, mapped.payloadOffset >= 0, bytes <= mapped.data.count - mapped.payloadOffset else { return 1.0 }
        let targetRedSpanRatio = 0.95
        let maxRedDensityScale = 2.2
        let minRefSpan = 0.15
        let minRedSpan = 0.05
        let c0 = cols / 10, c1 = max(c0 + 1, cols - c0)
        let stepC = max((c1 - c0) / 64, 1)
        var spansR: [Float] = []
        var spansRef: [Float] = []

        mapped.data.withUnsafeBytes { raw in
            let src = raw.baseAddress!.advanced(by: mapped.payloadOffset).assumingMemoryBound(to: UInt16.self)
            for (rawA, rawB) in frameRows {
                let a = max(0, min(rawA, rows)), b = max(a, min(rawB, rows))
                if b <= a + 10 { continue }
                let h = b - a
                let r0 = a + h / 10, r1 = max(r0 + 1, b - h / 10)
                let stepR = max((r1 - r0) / 64, 1)
                var ch: [[Float]] = [[], [], []]
                var r = r0
                while r < r1 {
                    let rowOff = r * cols * 3
                    var x = c0
                    while x < c1 {
                        let p = rowOff + x * 3
                        let p0 = src[p], p1 = src[p + 1], p2 = src[p + 2]
                        if p0 < 63000 && p1 < 63000 && p2 < 63000 {
                            ch[0].append(max(Float(p0) - rawBlack, 1.0))
                            ch[1].append(max(Float(p1) - rawBlack, 1.0))
                            ch[2].append(max(Float(p2) - rawBlack, 1.0))
                        }
                        x += stepC
                    }
                    r += stepR
                }
                let n = ch[0].count
                if n < 16 { continue }
                let loIdx = (n * 2) / 100
                let hiIdx = ((n - 1) * 98) / 100
                var span = [0.0, 0.0, 0.0]
                for c in 0..<3 {
                    let lo = Double(Stats.kth(&ch[c], loIdx))
                    let hi = Double(Stats.kth(&ch[c], hiIdx))
                    span[c] = max(0.0, log10(max(hi, 1.0) / max(lo, 1.0)))
                }
                let refSpan = 0.5 * (span[1] + span[2])
                if refSpan >= minRefSpan && span[0] >= minRedSpan {
                    spansR.append(Float(span[0]))
                    spansRef.append(Float(refSpan))
                }
            }
        }
        if spansR.isEmpty { return 1.0 }
        let medR = Double(Stats.median(&spansR))
        let medRef = Double(Stats.median(&spansRef))
        if medRef <= 0.0 || medR <= 0.0 { return 1.0 }
        return min(max(targetRedSpanRatio / (medR / medRef), 1.0), maxRedDensityScale)
    }

    private static func shrinkFramesParallel(
        mapped: NpyArray,
        frames: [FrameCrop],
        maxPx: Int,
        cancel: AtomicFlag? = nil,
        progress: ((Int, Int) -> Void)? = nil
    ) throws -> [ImageU16] {
        guard !frames.isEmpty else { return [] }
        if cancel?.value == true { throw PakonImageError.cancelled }
        let count = frames.count
        if count == 1 {
            let f = frames[0]
            let shrunk = try mapped.shrinkCropU16(r0: f.r0, c0: f.c0, r1: f.r1, c1: f.c1, maxPx: maxPx)
            if cancel?.value == true { throw PakonImageError.cancelled }
            progress?(1, 1)
            return [shrunk]
        }
        var out = [ImageU16?](repeating: nil, count: count)
        let lock = NSLock()
        var firstError: Error?
        var done = 0
        DispatchQueue.concurrentPerform(iterations: count) { i in
            ParallelContext.withOuterParallelism {
                if cancel?.value == true {
                    lock.lock()
                    if firstError == nil { firstError = PakonImageError.cancelled }
                    lock.unlock()
                    return
                }
                let f = frames[i]
                do {
                    let shrunk = try mapped.shrinkCropU16(r0: f.r0, c0: f.c0, r1: f.r1, c1: f.c1, maxPx: maxPx)
                    if cancel?.value == true { throw PakonImageError.cancelled }
                    lock.lock()
                    out[i] = shrunk
                    done += 1
                    let cur = done
                    lock.unlock()
                    progress?(cur, count)
                } catch {
                    lock.lock()
                    if firstError == nil { firstError = error }
                    lock.unlock()
                }
            }
        }
        if let err = firstError { throw err }
        if cancel?.value == true { throw PakonImageError.cancelled }
        return out.map { $0 ?? ImageU16(rows: 0, cols: 0, channels: 3) }
    }

    public static func previewer(
        env: RollEnv,
        req: ExportRequest,
        meta: RollMeta,
        cancel: AtomicFlag? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws -> RollPreviewer {
        if cancel?.value == true { throw PakonImageError.cancelled }
        progress?("Preparing previews", 0.0)
        let irNoise: [Float]
        if let u = req.irNoiseURL {
            irNoise = (try? Npy.readF32(u)) ?? []
        } else {
            irNoise = []
        }

        let ribArr = try Npy.mapRead(req.ribbonURL)
        let ribbonCols = ribArr.shape.count >= 2 ? ribArr.shape[1] : meta.cols
        let dpi = ICE.pakonDpi(width: ribbonCols)

        // Interactive previews skip dust removal (ICE runs at full resolution during export)
        // and block-average directly from the memory-mapped ribbon in parallel.
        let smallParts = try shrinkFramesParallel(
            mapped: ribArr,
            frames: req.frames,
            maxPx: RollPreviewer.smallPreviewMaxPx,
            cancel: cancel
        ) { done, total in
            progress?("Prepared \(done)/\(total)", 0.5 * Double(done) / Double(max(1, total)))
        }

        if cancel?.value == true { throw PakonImageError.cancelled }
        progress?("Balancing roll", 0.6)
        let slideFlare = (req.film == .slide) ? RollRenderer.computeSlideFlare(mapped: ribArr) : nil
        if cancel?.value == true { throw PakonImageError.cancelled }
        let redScale = (req.film == .c41)
            ? measureRollRedDensityScale(mapped: ribArr, frameRows: req.frames.map { ($0.r0, $0.r1) })
            : 1.0
        if cancel?.value == true { throw PakonImageError.cancelled }
        let renderer = try RollRenderer(
            env: env,
            req: req,
            crops: smallParts,
            rollFrames: smallParts,
            slideFlare: slideFlare,
            redDensityScale: redScale
        )
        let fullDecisions = [HqParams?](repeating: nil, count: req.frames.count)

        let smallBoxes = req.frames.map { ($0.r0, $0.c0, $0.r1, $0.c1) }
        progress?("Ready", 1.0)
        return RollPreviewer(
            meta: meta,
            film: req.film,
            ribbonURL: req.ribbonURL,
            mappedRibbon: ribArr,
            irRibbonURL: req.irRibbonURL,
            irNoise: irNoise,
            baseK: req.baseK,
            useICE: req.useICE,
            dpi: dpi,
            renderer: renderer,
            smallParts: smallParts,
            smallBoxes: smallBoxes,
            fullDecisions: fullDecisions
        )
    }

    /// Clamps DNG border padding around `frames[i]` to half the inter-frame gap and within `0...ribbonRows`.
    public static func clampedBorderRows(
        forIndex i: Int,
        in frames: [FrameCrop],
        ribbonRows: Int,
        maxPad: Int = 24
    ) -> (r0: Int, r1: Int) {
        guard frames.indices.contains(i), ribbonRows > 0 else {
            return (0, 0)
        }
        let pad = max(0, maxPad)
        let crop = frames[i]
        let sorted = frames.enumerated().sorted {
            if $0.element.r0 != $1.element.r0 { return $0.element.r0 < $1.element.r0 }
            if $0.element.r1 != $1.element.r1 { return $0.element.r1 < $1.element.r1 }
            return $0.offset < $1.offset
        }
        guard let pos = sorted.firstIndex(where: { $0.offset == i }) else {
            let r0 = max(0, min(ribbonRows, crop.r0 - pad))
            let r1 = max(r0, min(ribbonRows, crop.r1 + pad))
            return (r0, r1)
        }
        let leftPad: Int
        if pos > 0 {
            let prevGap = crop.r0 - sorted[pos - 1].element.r1
            leftPad = min(pad, max(0, prevGap) / 2)
        } else {
            leftPad = pad
        }
        let rightPad: Int
        if pos + 1 < sorted.count {
            let nextGap = sorted[pos + 1].element.r0 - crop.r1
            rightPad = min(pad, max(0, nextGap) / 2)
        } else {
            rightPad = pad
        }
        let r0 = max(0, min(ribbonRows, crop.r0 - leftPad))
        let r1 = max(r0, min(ribbonRows, crop.r1 + rightPad))
        return (r0, r1)
    }

    public static func exportFrames(
        env: RollEnv,
        req: ExportRequest,
        previewer: RollPreviewer? = nil,
        cancel: AtomicFlag? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws -> [FrameFiles] {
        try exportFrames(
            env: env,
            req: req,
            existingRenderer: previewer?.cachedRenderer,
            cancel: cancel,
            progress: progress
        )
    }

    internal static func exportFrames(
        env: RollEnv,
        req: ExportRequest,
        existingRenderer: RollRenderer?,
        cancel: AtomicFlag? = nil,
        progress: ((String, Double) -> Void)? = nil
    ) throws -> [FrameFiles] {
        defer { MetalEngine.shared?.purgeScratchPool() }
        try FileManager.default.createDirectory(at: req.outDir, withIntermediateDirectories: true)
        let irNoise: [Float] = req.irNoiseURL.flatMap { try? Npy.readF32($0) } ?? []
        let ribArr = try Npy.mapRead(req.ribbonURL)
        let irArr: NpyArray? = req.useICE ? try req.irRibbonURL.map { try Npy.mapRead($0) } : nil
        let ribbonRows = ribArr.shape.first ?? 0
        let ribbonCols = ribArr.shape.count >= 2 ? ribArr.shape[1] : 2000
        let dpi = ICE.pakonDpi(width: ribbonCols)

        let needsRendered = !req.formats.isDisjoint(with: [.jpeg, .tiff, .contact])
        let needsU8 = req.formats.contains(.jpeg) || req.formats.contains(.contact)
        let needsTiff = req.formats.contains(.tiff)
        let needsRaw = req.formats.contains(.raw)
        let needsNlp = req.formats.contains(.nlp)
        let needsRawTiff = req.formats.contains(.rawTiff)
        let needsPlanar = req.formats.contains(.planar)
        let useBorderedDng = needsRaw && req.rawBorders && ribbonRows > 0
        let needsFullCrop = needsRendered || needsNlp || needsRawTiff || needsPlanar || (needsRaw && !useBorderedDng)
        let needsTurnedRaw = needsNlp || needsRawTiff || needsPlanar || (needsRaw && !useBorderedDng)

        let rowPairs = req.frames.map { ($0.r0, $0.r1) }
        let needsRedScale = req.film == .c41 && (
            needsRaw ||
            (needsRendered && existingRenderer == nil) ||
            (!needsRendered && needsNlp && existingRenderer?.oem?.negMatrix == nil)
        )
        let redScale = needsRedScale ? measureRollRedDensityScale(mapped: ribArr, frameRows: rowPairs) : 1.0

        let renderer: RollRenderer?
        let nlpNegMatrix: Matrix3x10?
        if needsRendered {
            if let existing = existingRenderer {
                renderer = existing
                nlpNegMatrix = existing.oem?.negMatrix
            } else {
                progress?("Balancing roll", 0.05)
                let cropsForBalance = try shrinkFramesParallel(mapped: ribArr, frames: req.frames, maxPx: 600, cancel: cancel)
                let slideFlare = (req.film == .slide) ? RollRenderer.computeSlideFlare(mapped: ribArr) : nil
                let r = try RollRenderer(
                    env: env,
                    req: req,
                    crops: cropsForBalance,
                    rollFrames: cropsForBalance,
                    slideFlare: slideFlare,
                    redDensityScale: redScale
                )
                renderer = r
                nlpNegMatrix = r.oem?.negMatrix
            }
        } else {
            renderer = nil
            if needsNlp && req.film != .slide {
                if let existing = existingRenderer, let negMat = existing.oem?.negMatrix {
                    nlpNegMatrix = negMat
                } else {
                    var eepromDecoded: Eeprom?
                    if let dir = env.eepromDir {
                        let bins = EepromLayout.loadDir(dir)
                        let dec = EepromLayout.decode(bins)
                        if dec.decodable { eepromDecoded = dec }
                    }
                    let rawNegMat: Matrix3x10?
                    if let negMat = eepromDecoded?.negMatrix {
                        rawNegMat = negMat
                    } else if req.engine == .psi24 {
                        rawNegMat = Colour.psi24NegMatrixDefault()
                    } else {
                        rawNegMat = nil
                    }
                    if let negMat = rawNegMat {
                        nlpNegMatrix = (req.film == .c41 && redScale > 1.0)
                            ? scaleNegMatrixRed(negMat, scale: redScale)
                            : negMat
                    } else {
                        nlpNegMatrix = nil
                    }
                }
            } else {
                nlpNegMatrix = nil
            }
        }
        let dxFilm: FilmInfo? = req.dxFilmOverride ?? {
            let prodTable = ProdTable.read(url: ProdTable.path(repoRoot: env.repoRoot))
            return req.rawURL.flatMap { FilmMetadata.codeForRaw($0).flatMap { prodTable.lookup(product: $0.0, generation: $0.1) } }
        }()

        // Optional interframe Dmin for linear DNG / NLP (zero-copy over mapped ribbon)
        var interframeDmin: [Double]? = (req.film == .slide) ? nil : req.dmin
        if req.formats.contains(.raw) || req.formats.contains(.nlp) {
            if req.film != .slide, let ifd = measureInterframeDmin(mapped: ribArr, frameRows: rowPairs) {
                interframeDmin = ifd
            }
        }

        let fmtDirs: [ExportFormat: String] = [
            .jpeg: "jpeg", .tiff: "tiff", .raw: "raw", .nlp: "nlp", .rawTiff: "raw_tiff", .planar: "planar"
        ]
        for (fmt, sub) in fmtDirs where req.formats.contains(fmt) {
            try FileManager.default.createDirectory(at: req.outDir.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        if req.formats.contains(.raw) {
            let dcpURL = req.outDir.appendingPathComponent("raw/Pakon_F135_NegativeLabPro.dcp")
            try Output.writePakonF135Dcp(url: dcpURL)
        }

        let total = req.frames.count
        let baseSeconds = req.baseCaptureDate.map { floor($0.timeIntervalSince1970) }
            ?? (floor(Date().timeIntervalSince1970) - Double(max(0, total - 1)))
        let baseDate = Date(timeIntervalSince1970: baseSeconds)
        let padWidth = max(2, String(total).count)
        var results = [FrameFiles?](repeating: nil, count: total)
        let wantContact = req.formats.contains(.contact)
        var contactThumbs = [(index: Int, image: CGImage, turnDeg: Int)?](repeating: nil, count: wantContact ? total : 0)
        let maxFramePx = req.frames.lazy
            .map { Int64(max(0, $0.r1 - $0.r0)) * Int64(max(0, $0.c1 - $0.c0)) }
            .max() ?? Int64(2250 * 1500)
        let framePx = max(Int64(1), maxFramePx)
        let memBudget: Int64 = req.useICE
            ? max(400 * 1024 * 1024, framePx * 220)
            : max(200 * 1024 * 1024, framePx * 90)
        let physMem = Int64(ProcessInfo.processInfo.physicalMemory)
        let rawMaxWorkers = max(1, min(ProcessInfo.processInfo.activeProcessorCount, Int(max(1, (physMem / 2) / memBudget))))
        let maxWorkers = req.useICE ? min(rawMaxWorkers, 3) : rawMaxWorkers
        let suppressNestedParallel = min(total, maxWorkers) > 1
        let sem = DispatchSemaphore(value: maxWorkers)
        let queue = DispatchQueue(label: "pakon.export", attributes: .concurrent)
        let group = DispatchGroup()
        let lock = NSLock()
        var firstError: Error?
        var finished = 0

        for (i, crop) in req.frames.enumerated() {
            if cancel?.value == true {
                lock.lock()
                if firstError == nil { firstError = PakonImageError.cancelled }
                lock.unlock()
                break
            }
            sem.wait()
            group.enter()
            queue.async {
                defer {
                    sem.signal()
                    group.leave()
                }
                let runFrame: () throws -> Void = {
                    if cancel?.value == true { throw PakonImageError.cancelled }
                    let numStr = String(format: "frame_%0*d", padWidth, i + 1)
                    let frameDate = baseDate.addingTimeInterval(Double(i))

                    let expandedForDng: ImageU16?
                    let fullOpt: ImageU16?
                    if useBorderedDng {
                        let (br0, br1) = Self.clampedBorderRows(forIndex: i, in: req.frames, ribbonRows: ribbonRows)
                        let borderCrop = FrameCrop(
                            r0: br0,
                            c0: crop.c0,
                            r1: br1,
                            c1: crop.c1,
                            orient: crop.orient,
                            adj: crop.adj
                        )
                        let expanded = try extractCleanedCrop(
                            ribbonArr: ribArr,
                            irArr: irArr,
                            irNoise: irNoise,
                            dpi: dpi,
                            crop: borderCrop,
                            useICE: req.useICE,
                            preferGPU: env.preferGPU
                        )
                        expandedForDng = expanded
                        if needsFullCrop {
                            let rowStart = max(0, crop.r0 - borderCrop.r0)
                            let rowEnd = min(expanded.rows, crop.r1 - borderCrop.r0)
                            fullOpt = expanded.sliceRows(rowStart..<rowEnd)
                        } else {
                            fullOpt = nil
                        }
                    } else {
                        expandedForDng = nil
                        if needsFullCrop {
                            fullOpt = try extractCleanedCrop(
                                ribbonArr: ribArr,
                                irArr: irArr,
                                irNoise: irNoise,
                                dpi: dpi,
                                crop: crop,
                                useICE: req.useICE,
                                preferGPU: env.preferGPU
                            )
                        } else {
                            fullOpt = nil
                        }
                    }

                    var jpegURL: URL?
                    var tiffURL: URL?
                    var contactThumb: CGImage?
                    if needsRendered, let r = renderer, let full = fullOpt {
                        let (pos16, u8) = try r.render(frameIndex: i, part: full, adj: crop.adj, film: req.film, needU8: needsU8)

                        if needsU8 {
                            let turnedU8 = crop.orient.applyU8(u8, baseK: req.baseK)
                            if req.formats.contains(.jpeg) {
                                let url = req.outDir.appendingPathComponent("jpeg/\(numStr).jpg")
                                try Output.writeJpeg(url: url, img: turnedU8, quality: req.jpegQuality, film: dxFilm, captureDate: frameDate)
                                jpegURL = url
                            }
                            if wantContact {
                                contactThumb = Output.contactThumbnailCGImage(fromRGB8: turnedU8, maxPx: 480)
                            }
                        }

                        if needsTiff {
                            let turned16: Picture16
                            switch pos16 {
                            case .rgb(let im): turned16 = .rgb(crop.orient.apply(im, baseK: req.baseK))
                            case .grey(let p): turned16 = .grey(crop.orient.applyPlane(p, baseK: req.baseK))
                            }
                            let url = req.outDir.appendingPathComponent("tiff/\(numStr).tif")
                            try Output.writeTiff16(url: url, pic: turned16, film: dxFilm, captureDate: frameDate)
                            tiffURL = url
                        }
                    }

                    let rawSharp = crop.adj?.sharpAmount ?? 0
                    let turnedRawOpt: ImageU16? = (needsTurnedRaw ? fullOpt.map {
                        let oriented = crop.orient.apply($0, baseK: req.baseK)
                        return rawSharp > 0 ? Colour.unsharpRawLinear(oriented, amount: rawSharp) : oriented
                    } : nil)

                    var rawOutURL: URL?
                    if needsRaw {
                        let dngSource: ImageU16
                        if let expanded = expandedForDng {
                            let oriented = crop.orient.apply(expanded, baseK: req.baseK)
                            dngSource = rawSharp > 0 ? Colour.unsharpRawLinear(oriented, amount: rawSharp) : oriented
                        } else if let turnedRaw = turnedRawOpt {
                            dngSource = turnedRaw
                        } else {
                            let fallbackRaw = try extractCleanedCrop(ribbonArr: ribArr, irArr: irArr, irNoise: irNoise, dpi: dpi, crop: crop, useICE: req.useICE, preferGPU: env.preferGPU)
                            let oriented = crop.orient.apply(fallbackRaw, baseK: req.baseK)
                            dngSource = rawSharp > 0 ? Colour.unsharpRawLinear(oriented, amount: rawSharp) : oriented
                        }
                        let url = req.outDir.appendingPathComponent("raw/\(numStr).dng")
                        try Output.writeLinearDng(url: url, raw: dngSource, base: interframeDmin, c41: req.film == .c41, redScale: redScale, film: dxFilm, captureDate: frameDate)
                        rawOutURL = url
                    }

                    var nlpURL: URL?
                    if needsNlp, let turnedRaw = turnedRawOpt {
                        let url = req.outDir.appendingPathComponent("nlp/\(numStr).tif")
                        try Output.writeNlpTiff16(url: url, raw: turnedRaw, negmat: nlpNegMatrix, base: interframeDmin, film: dxFilm, captureDate: frameDate)
                        nlpURL = url
                    }

                    var rawTiffURL: URL?
                    if needsRawTiff, let turnedRaw = turnedRawOpt {
                        let url = req.outDir.appendingPathComponent("raw_tiff/\(numStr).tif")
                        try Output.writeTiff16Raw(url: url, pic: .rgb(turnedRaw), film: dxFilm, captureDate: frameDate)
                        rawTiffURL = url
                    }

                    var planarURL: URL?
                    if needsPlanar, let turnedRaw = turnedRawOpt {
                        let url = req.outDir.appendingPathComponent("planar/\(numStr).raw")
                        try Output.writePlanarRaw(url: url, rgb: turnedRaw, captureDate: frameDate)
                        planarURL = url
                    }

                    let ff = FrameFiles(
                        index: i + 1,
                        jpegURL: jpegURL,
                        previewURL: nil,
                        thumbURL: nil,
                        tiffURL: tiffURL,
                        rawURL: rawOutURL,
                        nlpURL: nlpURL,
                        rawTiffURL: rawTiffURL,
                        planarURL: planarURL,
                        turnDeg: Int(crop.orient.sheetTurn)
                    )
                    lock.lock()
                    results[i] = ff
                    if wantContact, let thumb = contactThumb {
                        contactThumbs[i] = (index: i + 1, image: thumb, turnDeg: Int(crop.orient.sheetTurn))
                    }
                    finished += 1
                    let doneCount = finished
                    let frac = 0.1 + 0.85 * Double(doneCount) / Double(max(1, total))
                    lock.unlock()
                    progress?("Exported \(doneCount)/\(total)", frac)
                }
                do {
                    if suppressNestedParallel {
                        try ParallelContext.withOuterParallelism(runFrame)
                    } else {
                        try runFrame()
                    }
                } catch {
                    lock.lock()
                    if firstError == nil { firstError = error }
                    lock.unlock()
                }
            }
        }

        group.wait()
        if let err = firstError { throw err }

        let outFrames = results.compactMap { $0 }
        if wantContact {
            if cancel?.value == true { throw PakonImageError.cancelled }
            let csURL = req.outDir.appendingPathComponent("contact_sheet.jpg")
            let thumbs = contactThumbs.compactMap { $0 }
            _ = try Output.writeContactSheet(url: csURL, thumbnails: thumbs, header: req.contactHeader)
        }
        progress?("Done", 1.0)
        return outFrames
    }
}

private extension Array {
    subscript(safe idx: Int) -> Element? {
        indices.contains(idx) ? self[idx] : nil
    }
}
