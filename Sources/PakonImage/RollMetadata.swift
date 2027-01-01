import Foundation
import CoreGraphics
import PakonProto
import PakonSidecar



public struct EngineInfo: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var about: String
    public var available: Bool
    public var reason: String?
}


public struct RollMeta: Codable, Equatable, Sendable {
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
    public var leader: [Double]?
    public var dutyRatio: [Double]?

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
        preview: URL,
        leader: [Double]? = nil,
        dutyRatio: [Double]? = nil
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
        self.leader = leader
        self.dutyRatio = dutyRatio
    }
}

public struct AutoframeResult: Equatable, Sendable {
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

    private enum CodingKeys: String, CodingKey {
        case rotate, flipH, flipV
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.rotate = (try? c.decodeIfPresent(Int32.self, forKey: .rotate)) ?? 0
        self.flipH = (try? c.decodeIfPresent(Bool.self, forKey: .flipH)) ?? false
        self.flipV = (try? c.decodeIfPresent(Bool.self, forKey: .flipV)) ?? false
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

    public func applyF32(_ a: ImageF32, baseK: Int) -> ImageF32 {
        ImageTransform.transformD4F32(a, code: d4Code(baseK: baseK))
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
    public var rollFrameIndex: Int?

    public init(
        r0: Int,
        c0: Int,
        r1: Int,
        c1: Int,
        orient: Orient = Orient(),
        adj: Adjust? = nil,
        rollFrameIndex: Int? = nil
    ) {
        self.r0 = r0
        self.c0 = c0
        self.r1 = r1
        self.c1 = c1
        self.orient = orient
        self.adj = adj
        self.rollFrameIndex = rollFrameIndex
    }
}

public struct ExportRequest: Sendable {
    public var ribbonURL: URL
    public var irRibbonURL: URL?
    public var irNoiseURL: URL?
    public var outDir: URL
    public var film: FilmKind
    public var engine: ColorEngineKind
    public var printLut: PrintLutKind
    public var frames: [FrameCrop]
    public var dmin: [Double]?
    public var formats: Set<ExportFormat>
    public var useICE: Bool
    public var blackPoint: Bool
    public var sharpenRawExports: Bool
    public var measureInset: Float
    public var colourLock: [Float]?
    public var lockRollColour: Bool
    public var rawURL: URL?
    public var baseK: Int
    public var jpegQuality: Int
    public var dxFilmOverride: FilmInfo?
    public var contactHeader: ContactSheetHeader?
    public var baseCaptureDate: Date?
    public var leader: [Double]?
    public var dutyRatio: [Double]?
    public var allRollBoxes: [[Int]]?
    public var frontierSettings: FrontierRollSettings

    public init(
        ribbonURL: URL,
        irRibbonURL: URL? = nil,
        irNoiseURL: URL? = nil,
        outDir: URL,
        film: FilmKind,
        engine: ColorEngineKind = .psi3,
        printLut: PrintLutKind = .kodak,
        frames: [FrameCrop],
        dmin: [Double]? = nil,
        formats: Set<ExportFormat> = [.jpeg],
        useICE: Bool = true,
        blackPoint: Bool = false,
        sharpenRawExports: Bool = false,
        measureInset: Float = 0.0,
        colourLock: [Float]? = nil,
        lockRollColour: Bool = false,
        rawURL: URL? = nil,
        baseK: Int = 1,
        jpegQuality: Int = 92,
        dxFilmOverride: FilmInfo? = nil,
        contactHeader: ContactSheetHeader? = nil,
        baseCaptureDate: Date? = nil,
        leader: [Double]? = nil,
        dutyRatio: [Double]? = nil,
        allRollBoxes: [[Int]]? = nil,
        frontierSettings: FrontierRollSettings = FrontierRollSettings()
    ) {
        self.ribbonURL = ribbonURL
        self.irRibbonURL = irRibbonURL
        self.irNoiseURL = irNoiseURL
        self.outDir = outDir
        self.film = film
        self.engine = engine
        self.printLut = printLut
        self.frames = frames
        self.dmin = dmin
        self.formats = formats
        self.useICE = useICE
        self.blackPoint = blackPoint
        self.sharpenRawExports = sharpenRawExports
        self.measureInset = measureInset
        self.colourLock = colourLock
        self.lockRollColour = lockRollColour
        self.rawURL = rawURL
        self.baseK = baseK
        self.jpegQuality = jpegQuality
        self.dxFilmOverride = dxFilmOverride
        self.contactHeader = contactHeader
        self.baseCaptureDate = baseCaptureDate
        self.leader = leader
        self.dutyRatio = dutyRatio
        self.allRollBoxes = allRollBoxes
        self.frontierSettings = frontierSettings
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

