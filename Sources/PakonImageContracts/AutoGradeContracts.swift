import Foundation

extension AutoGrade {
    // MARK: - Scopes & Mood

    public enum AutoGradeScope: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
        case all
        case colorOnly
        case toneOnly
        case crossoverOnly
        case wbOnly

        public static let uiCases: [AutoGradeScope] = [.all, .colorOnly, .toneOnly, .crossoverOnly]

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .all: return "All"
            case .colorOnly: return "Color"
            case .toneOnly: return "Tone"
            case .crossoverOnly: return "X-Over"
            case .wbOnly: return "WB"
            }
        }

        public var subtitle: String {
            switch self {
            case .all: return "Color, tone, endpoints, and crossover"
            case .colorOnly: return "Global color balance and saturation only"
            case .toneOnly: return "Density, contrast, lights, darks, whites, and blacks"
            case .crossoverOnly: return "Highlight and shadow crossover balance only"
            case .wbOnly: return "Neutral global white balance only"
            }
        }
    }

    public enum MoodMode: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
        case neutral
        case natural
        case preserveMood
        case exactMatch

        public static let uiCases: [MoodMode] = [.neutral, .natural, .preserveMood]

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .neutral: return "Neutral"
            case .natural: return "Natural"
            case .preserveMood: return "Preserve Mood"
            case .exactMatch: return "Exact Match"
            }
        }

        public var cctAdaptationFactor: Double {
            switch self {
            case .neutral: return 1.0
            case .natural: return 0.72
            case .preserveMood: return 0.38
            case .exactMatch: return 0.0
            }
        }

        public var tintAdaptationFactor: Double {
            switch self {
            case .neutral: return 1.0
            case .natural: return 0.85
            case .preserveMood: return 0.60
            case .exactMatch: return 0.0
            }
        }

        public static func fromStored(_ raw: String?) -> MoodMode {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let found = MoodMode(rawValue: raw) else {
                return .natural
            }
            return found
        }
    }

    // MARK: - Vision Semantic Hints (WS-2 -> WS-1 / WS-3 / WS-5)

    public struct NormalizedRect: Codable, Equatable, Hashable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        public var isEmpty: Bool { width <= 0 || height <= 0 }
    }

    public struct FaceHint: Codable, Equatable, Hashable, Sendable {
        public var boundingBox: NormalizedRect
        public var rollDegrees: Double
        public var yawDegrees: Double
        public var pitchDegrees: Double
        public var captureQuality: Double?
        public var skinRegionPointsCount: Int
        public var meanSkinRGB: [Double]?
        public var skinMaskFraction: Double

        public init(
            boundingBox: NormalizedRect,
            rollDegrees: Double = 0,
            yawDegrees: Double = 0,
            pitchDegrees: Double = 0,
            captureQuality: Double? = nil,
            skinRegionPointsCount: Int = 0,
            meanSkinRGB: [Double]? = nil,
            skinMaskFraction: Double = 0
        ) {
            self.boundingBox = boundingBox
            self.rollDegrees = rollDegrees
            self.yawDegrees = yawDegrees
            self.pitchDegrees = pitchDegrees
            self.captureQuality = captureQuality
            self.skinRegionPointsCount = skinRegionPointsCount
            self.meanSkinRGB = meanSkinRGB
            self.skinMaskFraction = skinMaskFraction
        }
    }

    public struct VisionHints: Codable, Equatable, Sendable {
        public var faces: [FaceHint]
        public var foregroundFraction: Double
        public var personFraction: Double
        public var skyFraction: Double
        public var snowOrCloudFraction: Double
        public var foliageFraction: Double
        public var classifications: [String: Double]
        public var aestheticsOverallScore: Double?
        public var isUtility: Bool
        public var horizonAngleDegrees: Double?
        public var smudgeConfidence: Double?
        public var featurePrintData: Data?
        public var suggestedQuarterTurnsCW: Int
        public var orientConfidence: Double
        public var skinMask: [Float]?
        public var subjectMask: [Float]?
        public var skyMask: [Float]?
        public var maskWidth: Int
        public var maskHeight: Int

        public init(
            faces: [FaceHint] = [],
            foregroundFraction: Double = 0,
            personFraction: Double = 0,
            skyFraction: Double = 0,
            snowOrCloudFraction: Double = 0,
            foliageFraction: Double = 0,
            classifications: [String: Double] = [:],
            aestheticsOverallScore: Double? = nil,
            isUtility: Bool = false,
            horizonAngleDegrees: Double? = nil,
            smudgeConfidence: Double? = nil,
            featurePrintData: Data? = nil,
            suggestedQuarterTurnsCW: Int = 0,
            orientConfidence: Double = 0,
            skinMask: [Float]? = nil,
            subjectMask: [Float]? = nil,
            skyMask: [Float]? = nil,
            maskWidth: Int = 0,
            maskHeight: Int = 0
        ) {
            self.faces = faces
            self.foregroundFraction = foregroundFraction
            self.personFraction = personFraction
            self.skyFraction = skyFraction
            self.snowOrCloudFraction = snowOrCloudFraction
            self.foliageFraction = foliageFraction
            self.classifications = classifications
            self.aestheticsOverallScore = aestheticsOverallScore
            self.isUtility = isUtility
            self.horizonAngleDegrees = horizonAngleDegrees
            self.smudgeConfidence = smudgeConfidence
            self.featurePrintData = featurePrintData
            self.suggestedQuarterTurnsCW = suggestedQuarterTurnsCW
            self.orientConfidence = orientConfidence
            self.skinMask = skinMask
            self.subjectMask = subjectMask
            self.skyMask = skyMask
            self.maskWidth = maskWidth
            self.maskHeight = maskHeight
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.faces = try c.decodeIfPresent([FaceHint].self, forKey: .faces) ?? []
            self.foregroundFraction = try c.decodeIfPresent(Double.self, forKey: .foregroundFraction) ?? 0
            self.personFraction = try c.decodeIfPresent(Double.self, forKey: .personFraction) ?? 0
            self.skyFraction = try c.decodeIfPresent(Double.self, forKey: .skyFraction) ?? 0
            self.snowOrCloudFraction = try c.decodeIfPresent(Double.self, forKey: .snowOrCloudFraction) ?? 0
            self.foliageFraction = try c.decodeIfPresent(Double.self, forKey: .foliageFraction) ?? 0
            self.classifications = try c.decodeIfPresent([String: Double].self, forKey: .classifications) ?? [:]
            self.aestheticsOverallScore = try c.decodeIfPresent(Double.self, forKey: .aestheticsOverallScore)
            self.isUtility = try c.decodeIfPresent(Bool.self, forKey: .isUtility) ?? false
            self.horizonAngleDegrees = try c.decodeIfPresent(Double.self, forKey: .horizonAngleDegrees)
            self.smudgeConfidence = try c.decodeIfPresent(Double.self, forKey: .smudgeConfidence)
            self.featurePrintData = try c.decodeIfPresent(Data.self, forKey: .featurePrintData)
            self.suggestedQuarterTurnsCW = try c.decodeIfPresent(Int.self, forKey: .suggestedQuarterTurnsCW) ?? 0
            self.orientConfidence = try c.decodeIfPresent(Double.self, forKey: .orientConfidence) ?? 0
            self.skinMask = try c.decodeIfPresent([Float].self, forKey: .skinMask)
            self.subjectMask = try c.decodeIfPresent([Float].self, forKey: .subjectMask)
            self.skyMask = try c.decodeIfPresent([Float].self, forKey: .skyMask)
            self.maskWidth = try c.decodeIfPresent(Int.self, forKey: .maskWidth) ?? 0
            self.maskHeight = try c.decodeIfPresent(Int.self, forKey: .maskHeight) ?? 0
        }

        public var topClassifications: [String] {
            classifications
                .sorted { $0.value > $1.value }
                .prefix(5)
                .map(\.key)
        }
    }

    public struct SemanticFrameContext: Codable, Equatable, Sendable {
        public var hasFaces: Bool
        public var faceCount: Int
        public var skinFraction: Double
        public var subjectFraction: Double
        public var skyFraction: Double
        public var snowOrCloudFraction: Double
        public var foliageFraction: Double
        public var sceneTags: [String]
        public var aestheticsScore: Double?
        public var smudgeConfidence: Double?
        public var sessionEmbedding: [Float]?
        public var skinMask: [Float]?
        public var subjectMask: [Float]?
        public var skyMask: [Float]?
        public var maskWidth: Int
        public var maskHeight: Int
        public var featurePrintData: Data?

        public init(
            hasFaces: Bool = false,
            faceCount: Int = 0,
            skinFraction: Double = 0,
            subjectFraction: Double = 0,
            skyFraction: Double = 0,
            snowOrCloudFraction: Double = 0,
            foliageFraction: Double = 0,
            sceneTags: [String] = [],
            aestheticsScore: Double? = nil,
            smudgeConfidence: Double? = nil,
            sessionEmbedding: [Float]? = nil,
            skinMask: [Float]? = nil,
            subjectMask: [Float]? = nil,
            skyMask: [Float]? = nil,
            maskWidth: Int = 0,
            maskHeight: Int = 0,
            featurePrintData: Data? = nil
        ) {
            self.hasFaces = hasFaces
            self.faceCount = faceCount
            self.skinFraction = skinFraction
            self.subjectFraction = subjectFraction
            self.skyFraction = skyFraction
            self.snowOrCloudFraction = snowOrCloudFraction
            self.foliageFraction = foliageFraction
            self.sceneTags = sceneTags
            self.aestheticsScore = aestheticsScore
            self.smudgeConfidence = smudgeConfidence
            self.sessionEmbedding = sessionEmbedding
            self.skinMask = skinMask
            self.subjectMask = subjectMask
            self.skyMask = skyMask
            self.maskWidth = maskWidth
            self.maskHeight = maskHeight
            self.featurePrintData = featurePrintData
        }

        public static func from(visionHints: VisionHints) -> SemanticFrameContext {
            let totalSkin = visionHints.faces.reduce(0.0) { $0 + $1.skinMaskFraction }
            let tags = visionHints.classifications
                .filter { $0.value >= 0.2 }
                .sorted { $0.value > $1.value }
                .prefix(8)
                .map(\.key)
            return SemanticFrameContext(
                hasFaces: !visionHints.faces.isEmpty,
                faceCount: visionHints.faces.count,
                skinFraction: min(max(totalSkin, 0.0), 1.0),
                subjectFraction: max(visionHints.foregroundFraction, visionHints.personFraction),
                skyFraction: visionHints.skyFraction,
                snowOrCloudFraction: visionHints.snowOrCloudFraction,
                foliageFraction: visionHints.foliageFraction,
                sceneTags: tags,
                aestheticsScore: visionHints.aestheticsOverallScore,
                smudgeConfidence: visionHints.smudgeConfidence,
                sessionEmbedding: nil,
                skinMask: visionHints.skinMask,
                subjectMask: visionHints.subjectMask,
                skyMask: visionHints.skyMask,
                maskWidth: visionHints.maskWidth,
                maskHeight: visionHints.maskHeight,
                featurePrintData: visionHints.featurePrintData
            )
        }
    }

    // MARK: - Film Physics & Taste Offsets

    public struct FilmPhysicsInput: Codable, Equatable, Sendable {
        public var filmStockName: String?
        public var nominalISO: UInt32?
        public var dmin: [Float]?
        public var isGrey: Bool
        public var isSlide: Bool
        public var isECN2: Bool
        public var engineKind: ColorEngineKind
        public var printLut: PrintLutKind

        public init(
            filmStockName: String? = nil,
            nominalISO: UInt32? = nil,
            dmin: [Float]? = nil,
            isGrey: Bool = false,
            isSlide: Bool = false,
            isECN2: Bool = false,
            engineKind: ColorEngineKind = .psi3,
            printLut: PrintLutKind = .kodak
        ) {
            self.filmStockName = filmStockName
            self.nominalISO = nominalISO
            self.dmin = dmin
            self.isGrey = isGrey
            self.isSlide = isSlide
            self.isECN2 = isECN2
            self.engineKind = engineKind
            self.printLut = printLut
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.filmStockName = try c.decodeIfPresent(String.self, forKey: .filmStockName)
            self.nominalISO = try c.decodeIfPresent(UInt32.self, forKey: .nominalISO)
            self.dmin = try c.decodeIfPresent( [Float].self, forKey: .dmin)
            self.isGrey = try c.decodeIfPresent(Bool.self, forKey: .isGrey) ?? false
            self.isSlide = try c.decodeIfPresent(Bool.self, forKey: .isSlide) ?? false
            self.isECN2 = try c.decodeIfPresent(Bool.self, forKey: .isECN2) ?? false
            self.engineKind = try c.decodeIfPresent(ColorEngineKind.self, forKey: .engineKind) ?? .psi3
            if let rawLut = try c.decodeIfPresent(String.self, forKey: .printLut) {
                self.printLut = PrintLutKind(rawValue: rawLut) ?? .kodak
            } else {
                self.printLut = .kodak
            }
        }
    }

    public struct TasteBias: Codable, Equatable, Sendable {
        public var redOffset: Double
        public var greenOffset: Double
        public var blueOffset: Double
        public var brightnessOffset: Double
        public var contrastOffset: Double
        public var saturationOffset: Double
        public var lightsOffset: Double
        public var darksOffset: Double
        public var whitesOffset: Double
        public var blacksOffset: Double
        public var highlightRedOffset: Double
        public var highlightGreenOffset: Double
        public var highlightBlueOffset: Double
        public var shadowRedOffset: Double
        public var shadowGreenOffset: Double
        public var shadowBlueOffset: Double
        public var frontierShadowSlopeOffset: Double
        public var frontierMidtoneSlopeOffset: Double
        public var frontierHighlightSlopeOffset: Double

        public static let zero = TasteBias()

        public init(
            redOffset: Double = 0,
            greenOffset: Double = 0,
            blueOffset: Double = 0,
            brightnessOffset: Double = 0,
            contrastOffset: Double = 0,
            saturationOffset: Double = 0,
            lightsOffset: Double = 0,
            darksOffset: Double = 0,
            whitesOffset: Double = 0,
            blacksOffset: Double = 0,
            highlightRedOffset: Double = 0,
            highlightGreenOffset: Double = 0,
            highlightBlueOffset: Double = 0,
            shadowRedOffset: Double = 0,
            shadowGreenOffset: Double = 0,
            shadowBlueOffset: Double = 0,
            frontierShadowSlopeOffset: Double = 0,
            frontierMidtoneSlopeOffset: Double = 0,
            frontierHighlightSlopeOffset: Double = 0
        ) {
            self.redOffset = redOffset
            self.greenOffset = greenOffset
            self.blueOffset = blueOffset
            self.brightnessOffset = brightnessOffset
            self.contrastOffset = contrastOffset
            self.saturationOffset = saturationOffset
            self.lightsOffset = lightsOffset
            self.darksOffset = darksOffset
            self.whitesOffset = whitesOffset
            self.blacksOffset = blacksOffset
            self.highlightRedOffset = highlightRedOffset
            self.highlightGreenOffset = highlightGreenOffset
            self.highlightBlueOffset = highlightBlueOffset
            self.shadowRedOffset = shadowRedOffset
            self.shadowGreenOffset = shadowGreenOffset
            self.shadowBlueOffset = shadowBlueOffset
            self.frontierShadowSlopeOffset = frontierShadowSlopeOffset
            self.frontierMidtoneSlopeOffset = frontierMidtoneSlopeOffset
            self.frontierHighlightSlopeOffset = frontierHighlightSlopeOffset
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.redOffset = try c.decodeIfPresent(Double.self, forKey: .redOffset) ?? 0
            self.greenOffset = try c.decodeIfPresent(Double.self, forKey: .greenOffset) ?? 0
            self.blueOffset = try c.decodeIfPresent(Double.self, forKey: .blueOffset) ?? 0
            self.brightnessOffset = try c.decodeIfPresent(Double.self, forKey: .brightnessOffset) ?? 0
            self.contrastOffset = try c.decodeIfPresent(Double.self, forKey: .contrastOffset) ?? 0
            self.saturationOffset = try c.decodeIfPresent(Double.self, forKey: .saturationOffset) ?? 0
            self.lightsOffset = try c.decodeIfPresent(Double.self, forKey: .lightsOffset) ?? 0
            self.darksOffset = try c.decodeIfPresent(Double.self, forKey: .darksOffset) ?? 0
            self.whitesOffset = try c.decodeIfPresent(Double.self, forKey: .whitesOffset) ?? 0
            self.blacksOffset = try c.decodeIfPresent(Double.self, forKey: .blacksOffset) ?? 0
            self.highlightRedOffset = try c.decodeIfPresent(Double.self, forKey: .highlightRedOffset) ?? 0
            self.highlightGreenOffset = try c.decodeIfPresent(Double.self, forKey: .highlightGreenOffset) ?? 0
            self.highlightBlueOffset = try c.decodeIfPresent(Double.self, forKey: .highlightBlueOffset) ?? 0
            self.shadowRedOffset = try c.decodeIfPresent(Double.self, forKey: .shadowRedOffset) ?? 0
            self.shadowGreenOffset = try c.decodeIfPresent(Double.self, forKey: .shadowGreenOffset) ?? 0
            self.shadowBlueOffset = try c.decodeIfPresent(Double.self, forKey: .shadowBlueOffset) ?? 0
            self.frontierShadowSlopeOffset = try c.decodeIfPresent(Double.self, forKey: .frontierShadowSlopeOffset) ?? 0
            self.frontierMidtoneSlopeOffset = try c.decodeIfPresent(Double.self, forKey: .frontierMidtoneSlopeOffset) ?? 0
            self.frontierHighlightSlopeOffset = try c.decodeIfPresent(Double.self, forKey: .frontierHighlightSlopeOffset) ?? 0
        }
    }

    // MARK: - V2 Options & Output

    public struct SolveOptions: Codable, Equatable, Sendable {
        public var isGrey: Bool
        public var isSlide: Bool
        public var moodMode: MoodMode
        public var bwGrade: BWGrade
        public var scope: AutoGradeScope
        public var useClosedLoop: Bool
        public var useSessionGraph: Bool
        public var filmPhysics: FilmPhysicsInput?
        public var tasteBias: TasteBias?
        public var anchorFrameIndices: [Int]
        public var frontierProDITone: Bool
        public var frontierLook: FrontierLook

        public init(
            isGrey: Bool = false,
            isSlide: Bool = false,
            moodMode: MoodMode = .natural,
            bwGrade: BWGrade = .classic25,
            scope: AutoGradeScope = .all,
            useClosedLoop: Bool = true,
            useSessionGraph: Bool = true,
            filmPhysics: FilmPhysicsInput? = nil,
            tasteBias: TasteBias? = nil,
            anchorFrameIndices: [Int] = [],
            frontierProDITone: Bool = true,
            frontierLook: FrontierLook = .standard
        ) {
            self.isGrey = isGrey
            self.isSlide = isSlide
            self.moodMode = moodMode
            self.bwGrade = bwGrade
            self.scope = scope
            self.useClosedLoop = useClosedLoop
            self.useSessionGraph = useSessionGraph
            self.filmPhysics = filmPhysics
            self.tasteBias = tasteBias
            self.anchorFrameIndices = anchorFrameIndices
            self.frontierProDITone = frontierProDITone
            self.frontierLook = frontierLook
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.isGrey = try c.decodeIfPresent(Bool.self, forKey: .isGrey) ?? false
            self.isSlide = try c.decodeIfPresent(Bool.self, forKey: .isSlide) ?? false
            self.moodMode = try c.decodeIfPresent(MoodMode.self, forKey: .moodMode) ?? .natural
            self.bwGrade = try c.decodeIfPresent(BWGrade.self, forKey: .bwGrade) ?? .classic25
            self.scope = try c.decodeIfPresent(AutoGradeScope.self, forKey: .scope) ?? .all
            self.useClosedLoop = try c.decodeIfPresent(Bool.self, forKey: .useClosedLoop) ?? true
            self.useSessionGraph = try c.decodeIfPresent(Bool.self, forKey: .useSessionGraph) ?? true
            self.filmPhysics = try c.decodeIfPresent(FilmPhysicsInput.self, forKey: .filmPhysics)
            self.tasteBias = try c.decodeIfPresent(TasteBias.self, forKey: .tasteBias)
            self.anchorFrameIndices = try c.decodeIfPresent([Int].self, forKey: .anchorFrameIndices) ?? []
            self.frontierProDITone = try c.decodeIfPresent(Bool.self, forKey: .frontierProDITone) ?? true
            self.frontierLook = try c.decodeIfPresent(FrontierLook.self, forKey: .frontierLook) ?? .standard
        }
    }

    public struct AutoGradeDiagnosis: Codable, Equatable, Hashable, Sendable {
        public var summary: String
        public var exposureNote: String?
        public var illuminantNote: String?
        public var crossoverNote: String?
        public var skinNote: String?
        public var stockNote: String?
        public var detailLines: [String]
        public var tags: [String]
        public var confidence: Double
        public var sessionID: Int?
        public var estimatedEVShift: Double
        public var estimatedCCTKelvin: Double?
        public var skinProtected: Bool
        public var filmAgingScore: Double
        public var crossoverCorrected: Bool
        public var closedLoopResidualDeltaE: Double?

        public init(
            summary: String,
            exposureNote: String? = nil,
            illuminantNote: String? = nil,
            crossoverNote: String? = nil,
            skinNote: String? = nil,
            stockNote: String? = nil,
            detailLines: [String] = [],
            tags: [String] = [],
            confidence: Double = 0.0,
            sessionID: Int? = nil,
            estimatedEVShift: Double = 0.0,
            estimatedCCTKelvin: Double? = nil,
            skinProtected: Bool = false,
            filmAgingScore: Double = 0.0,
            crossoverCorrected: Bool = false,
            closedLoopResidualDeltaE: Double? = nil
        ) {
            self.summary = summary
            self.exposureNote = exposureNote
            self.illuminantNote = illuminantNote
            self.crossoverNote = crossoverNote
            self.skinNote = skinNote
            self.stockNote = stockNote
            self.detailLines = detailLines
            self.tags = tags
            self.confidence = confidence
            self.sessionID = sessionID
            self.estimatedEVShift = estimatedEVShift
            self.estimatedCCTKelvin = estimatedCCTKelvin
            self.skinProtected = skinProtected
            self.filmAgingScore = filmAgingScore
            self.crossoverCorrected = crossoverCorrected
            self.closedLoopResidualDeltaE = closedLoopResidualDeltaE
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
            self.exposureNote = try c.decodeIfPresent(String.self, forKey: .exposureNote)
            self.illuminantNote = try c.decodeIfPresent(String.self, forKey: .illuminantNote)
            self.crossoverNote = try c.decodeIfPresent(String.self, forKey: .crossoverNote)
            self.skinNote = try c.decodeIfPresent(String.self, forKey: .skinNote)
            self.stockNote = try c.decodeIfPresent(String.self, forKey: .stockNote)
            self.detailLines = try c.decodeIfPresent([String].self, forKey: .detailLines) ?? []
            self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
            self.confidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0.0
            self.sessionID = try c.decodeIfPresent(Int.self, forKey: .sessionID)
            self.estimatedEVShift = try c.decodeIfPresent(Double.self, forKey: .estimatedEVShift) ?? 0.0
            self.estimatedCCTKelvin = try c.decodeIfPresent(Double.self, forKey: .estimatedCCTKelvin)
            self.skinProtected = try c.decodeIfPresent(Bool.self, forKey: .skinProtected) ?? false
            self.filmAgingScore = try c.decodeIfPresent(Double.self, forKey: .filmAgingScore) ?? 0.0
            self.crossoverCorrected = try c.decodeIfPresent(Bool.self, forKey: .crossoverCorrected) ?? false
            self.closedLoopResidualDeltaE = try c.decodeIfPresent(Double.self, forKey: .closedLoopResidualDeltaE)
        }
    }

    public struct AutoGradeResultV2: Equatable, Sendable {
        public var result: Result
        public var diagnosis: AutoGradeDiagnosis

        public init(result: Result, diagnosis: AutoGradeDiagnosis) {
            self.result = result
            self.diagnosis = diagnosis
        }
    }

    public struct SolveOutputV2: Sendable {
        public var results: [Int: AutoGradeResultV2]
        public var sessionAssignments: [Int: Int]
        public var rollSummary: AutoGradeDiagnosis?
        public var labDirectorNotes: String?
        public var sessionSummary: AutoGradeSessionSummary?

        public init(
            results: [Int: AutoGradeResultV2] = [:],
            sessionAssignments: [Int: Int] = [:],
            rollSummary: AutoGradeDiagnosis? = nil,
            labDirectorNotes: String? = nil,
            sessionSummary: AutoGradeSessionSummary? = nil
        ) {
            self.results = results
            self.sessionAssignments = sessionAssignments
            self.rollSummary = rollSummary
            self.labDirectorNotes = labDirectorNotes
            self.sessionSummary = sessionSummary
        }
    }

    // MARK: - Lab Director (WS-3)

    public struct RollContextPacket: Codable, Equatable, Sendable {
        public var frameCount: Int
        public var filmStockName: String?
        public var iso: UInt32?
        public var isGrey: Bool
        public var isSlide: Bool
        public var currentMoodMode: MoodMode
        public var medianY02: Double
        public var medianY25: Double
        public var medianY50: Double
        public var medianY98: Double
        public var medianSpan: Double
        public var medianCastR: Double
        public var medianCastG: Double
        public var medianCastB: Double
        public var highlightCastR: Double
        public var highlightCastG: Double
        public var highlightCastB: Double
        public var shadowCastR: Double
        public var shadowCastG: Double
        public var shadowCastB: Double
        public var highlightClipPct: Double
        public var shadowClipPct: Double
        public var hasLivePreviewTelemetry: Bool
        public var currentAdjustSummary: String?
        public var faceFrameCount: Int
        public var sessionCount: Int
        public var sceneSummaries: [String]
        public var aestheticsAverage: Double?

        public init(
            frameCount: Int,
            filmStockName: String? = nil,
            iso: UInt32? = nil,
            isGrey: Bool = false,
            isSlide: Bool = false,
            currentMoodMode: MoodMode = .natural,
            medianY02: Double = 8,
            medianY25: Double = 42,
            medianY50: Double = 128,
            medianY98: Double = 240,
            medianSpan: Double = 200,
            medianCastR: Double = 0,
            medianCastG: Double = 0,
            medianCastB: Double = 0,
            highlightCastR: Double = 0,
            highlightCastG: Double = 0,
            highlightCastB: Double = 0,
            shadowCastR: Double = 0,
            shadowCastG: Double = 0,
            shadowCastB: Double = 0,
            highlightClipPct: Double = 0,
            shadowClipPct: Double = 0,
            hasLivePreviewTelemetry: Bool = false,
            currentAdjustSummary: String? = nil,
            faceFrameCount: Int = 0,
            sessionCount: Int = 1,
            sceneSummaries: [String] = [],
            aestheticsAverage: Double? = nil
        ) {
            self.frameCount = frameCount
            self.filmStockName = filmStockName
            self.iso = iso
            self.isGrey = isGrey
            self.isSlide = isSlide
            self.currentMoodMode = currentMoodMode
            self.medianY02 = medianY02
            self.medianY25 = medianY25
            self.medianY50 = medianY50
            self.medianY98 = medianY98
            self.medianSpan = medianSpan
            self.medianCastR = medianCastR
            self.medianCastG = medianCastG
            self.medianCastB = medianCastB
            self.highlightCastR = highlightCastR
            self.highlightCastG = highlightCastG
            self.highlightCastB = highlightCastB
            self.shadowCastR = shadowCastR
            self.shadowCastG = shadowCastG
            self.shadowCastB = shadowCastB
            self.highlightClipPct = highlightClipPct
            self.shadowClipPct = shadowClipPct
            self.hasLivePreviewTelemetry = hasLivePreviewTelemetry
            self.currentAdjustSummary = currentAdjustSummary
            self.faceFrameCount = faceFrameCount
            self.sessionCount = sessionCount
            self.sceneSummaries = sceneSummaries
            self.aestheticsAverage = aestheticsAverage
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.frameCount = try c.decodeIfPresent(Int.self, forKey: .frameCount) ?? 0
            self.filmStockName = try c.decodeIfPresent(String.self, forKey: .filmStockName)
            self.iso = try c.decodeIfPresent(UInt32.self, forKey: .iso)
            self.isGrey = try c.decodeIfPresent(Bool.self, forKey: .isGrey) ?? false
            self.isSlide = try c.decodeIfPresent(Bool.self, forKey: .isSlide) ?? false
            self.currentMoodMode = try c.decodeIfPresent(MoodMode.self, forKey: .currentMoodMode) ?? .natural
            self.medianY02 = try c.decodeIfPresent(Double.self, forKey: .medianY02) ?? 8
            self.medianY25 = try c.decodeIfPresent(Double.self, forKey: .medianY25) ?? 42
            self.medianY50 = try c.decodeIfPresent(Double.self, forKey: .medianY50) ?? 128
            self.medianY98 = try c.decodeIfPresent(Double.self, forKey: .medianY98) ?? 240
            self.medianSpan = try c.decodeIfPresent(Double.self, forKey: .medianSpan) ?? 200
            self.medianCastR = try c.decodeIfPresent(Double.self, forKey: .medianCastR) ?? 0
            self.medianCastG = try c.decodeIfPresent(Double.self, forKey: .medianCastG) ?? 0
            self.medianCastB = try c.decodeIfPresent(Double.self, forKey: .medianCastB) ?? 0
            self.highlightCastR = try c.decodeIfPresent(Double.self, forKey: .highlightCastR) ?? 0
            self.highlightCastG = try c.decodeIfPresent(Double.self, forKey: .highlightCastG) ?? 0
            self.highlightCastB = try c.decodeIfPresent(Double.self, forKey: .highlightCastB) ?? 0
            self.shadowCastR = try c.decodeIfPresent(Double.self, forKey: .shadowCastR) ?? 0
            self.shadowCastG = try c.decodeIfPresent(Double.self, forKey: .shadowCastG) ?? 0
            self.shadowCastB = try c.decodeIfPresent(Double.self, forKey: .shadowCastB) ?? 0
            self.highlightClipPct = try c.decodeIfPresent(Double.self, forKey: .highlightClipPct) ?? 0
            self.shadowClipPct = try c.decodeIfPresent(Double.self, forKey: .shadowClipPct) ?? 0
            self.hasLivePreviewTelemetry = try c.decodeIfPresent(Bool.self, forKey: .hasLivePreviewTelemetry) ?? false
            self.currentAdjustSummary = try c.decodeIfPresent(String.self, forKey: .currentAdjustSummary)
            self.faceFrameCount = try c.decodeIfPresent(Int.self, forKey: .faceFrameCount) ?? 0
            self.sessionCount = try c.decodeIfPresent(Int.self, forKey: .sessionCount) ?? 1
            self.sceneSummaries = try c.decodeIfPresent([String].self, forKey: .sceneSummaries) ?? []
            self.aestheticsAverage = try c.decodeIfPresent(Double.self, forKey: .aestheticsAverage)
        }
    }

    public struct DirectorRollDirective: Codable, Equatable, Sendable {
        public var summary: String
        public var suggestedMoodMode: MoodMode?
        public var suggestedBWGrade: BWGrade?
        public var redDelta: Int
        public var greenDelta: Int
        public var blueDelta: Int
        public var brightnessDelta: Int
        public var contrastDelta: Int
        public var saturationDelta: Int
        public var lightsDelta: Int
        public var darksDelta: Int
        public var whitesDelta: Int
        public var blacksDelta: Int
        public var highlightRedDelta: Int
        public var highlightGreenDelta: Int
        public var highlightBlueDelta: Int
        public var shadowRedDelta: Int
        public var shadowGreenDelta: Int
        public var shadowBlueDelta: Int
        public var targetFrameIndices: [Int]?
        public var rationale: [String]
        public var usedAppleIntelligence: Bool
        public var confidence: Double

        public init(
            summary: String,
            suggestedMoodMode: MoodMode? = nil,
            suggestedBWGrade: BWGrade? = nil,
            redDelta: Int = 0,
            greenDelta: Int = 0,
            blueDelta: Int = 0,
            brightnessDelta: Int = 0,
            contrastDelta: Int = 0,
            saturationDelta: Int = 0,
            lightsDelta: Int = 0,
            darksDelta: Int = 0,
            whitesDelta: Int = 0,
            blacksDelta: Int = 0,
            highlightRedDelta: Int = 0,
            highlightGreenDelta: Int = 0,
            highlightBlueDelta: Int = 0,
            shadowRedDelta: Int = 0,
            shadowGreenDelta: Int = 0,
            shadowBlueDelta: Int = 0,
            targetFrameIndices: [Int]? = nil,
            rationale: [String] = [],
            usedAppleIntelligence: Bool = false,
            confidence: Double = 0.0
        ) {
            self.summary = summary
            self.suggestedMoodMode = suggestedMoodMode
            self.suggestedBWGrade = suggestedBWGrade
            self.redDelta = redDelta
            self.greenDelta = greenDelta
            self.blueDelta = blueDelta
            self.brightnessDelta = brightnessDelta
            self.contrastDelta = contrastDelta
            self.saturationDelta = saturationDelta
            self.lightsDelta = lightsDelta
            self.darksDelta = darksDelta
            self.whitesDelta = whitesDelta
            self.blacksDelta = blacksDelta
            self.highlightRedDelta = highlightRedDelta
            self.highlightGreenDelta = highlightGreenDelta
            self.highlightBlueDelta = highlightBlueDelta
            self.shadowRedDelta = shadowRedDelta
            self.shadowGreenDelta = shadowGreenDelta
            self.shadowBlueDelta = shadowBlueDelta
            self.targetFrameIndices = targetFrameIndices
            self.rationale = rationale
            self.usedAppleIntelligence = usedAppleIntelligence
            self.confidence = confidence
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
            self.suggestedMoodMode = try c.decodeIfPresent(MoodMode.self, forKey: .suggestedMoodMode)
            self.suggestedBWGrade = try c.decodeIfPresent(BWGrade.self, forKey: .suggestedBWGrade)
            self.redDelta = try c.decodeIfPresent(Int.self, forKey: .redDelta) ?? 0
            self.greenDelta = try c.decodeIfPresent(Int.self, forKey: .greenDelta) ?? 0
            self.blueDelta = try c.decodeIfPresent(Int.self, forKey: .blueDelta) ?? 0
            self.brightnessDelta = try c.decodeIfPresent(Int.self, forKey: .brightnessDelta) ?? 0
            self.contrastDelta = try c.decodeIfPresent(Int.self, forKey: .contrastDelta) ?? 0
            self.saturationDelta = try c.decodeIfPresent(Int.self, forKey: .saturationDelta) ?? 0
            self.lightsDelta = try c.decodeIfPresent(Int.self, forKey: .lightsDelta) ?? 0
            self.darksDelta = try c.decodeIfPresent(Int.self, forKey: .darksDelta) ?? 0
            self.whitesDelta = try c.decodeIfPresent(Int.self, forKey: .whitesDelta) ?? 0
            self.blacksDelta = try c.decodeIfPresent(Int.self, forKey: .blacksDelta) ?? 0
            self.highlightRedDelta = try c.decodeIfPresent(Int.self, forKey: .highlightRedDelta) ?? 0
            self.highlightGreenDelta = try c.decodeIfPresent(Int.self, forKey: .highlightGreenDelta) ?? 0
            self.highlightBlueDelta = try c.decodeIfPresent(Int.self, forKey: .highlightBlueDelta) ?? 0
            self.shadowRedDelta = try c.decodeIfPresent(Int.self, forKey: .shadowRedDelta) ?? 0
            self.shadowGreenDelta = try c.decodeIfPresent(Int.self, forKey: .shadowGreenDelta) ?? 0
            self.shadowBlueDelta = try c.decodeIfPresent(Int.self, forKey: .shadowBlueDelta) ?? 0
            self.targetFrameIndices = try c.decodeIfPresent([Int].self, forKey: .targetFrameIndices)
            self.rationale = try c.decodeIfPresent([String].self, forKey: .rationale) ?? []
            self.usedAppleIntelligence = try c.decodeIfPresent(Bool.self, forKey: .usedAppleIntelligence) ?? false
            self.confidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0.0
        }
    }

    public struct FrameDirectorContext: Codable, Equatable, Sendable {
        public var frameIndex: Int
        public var frameNumber: Int
        public var positionInBatch: Int
        public var totalTargets: Int
        public var currentAdjust: Adjust
        public var sessionID: Int?
        public var sceneSummary: String?
        public var y02: Double
        public var y25: Double
        public var y50: Double
        public var y98: Double
        public var span: Double
        public var hiClipPct: Double
        public var shClipPct: Double
        public var midCastR: Double
        public var midCastG: Double
        public var midCastB: Double
        public var hiCastR: Double
        public var hiCastG: Double
        public var hiCastB: Double
        public var shCastR: Double
        public var shCastG: Double
        public var shCastB: Double
        public var hasLivePreviewTelemetry: Bool
        public var previousFrameAnchor: String?
        public var rollContext: AutoGrade.RollContextPacket

        public init(
            frameIndex: Int,
            frameNumber: Int? = nil,
            positionInBatch: Int = 1,
            totalTargets: Int = 1,
            currentAdjust: Adjust = Adjust(),
            sessionID: Int? = nil,
            sceneSummary: String? = nil,
            y02: Double = 8,
            y25: Double = 42,
            y50: Double = 128,
            y98: Double = 240,
            span: Double = 200,
            hiClipPct: Double = 0,
            shClipPct: Double = 0,
            midCastR: Double = 0,
            midCastG: Double = 0,
            midCastB: Double = 0,
            hiCastR: Double = 0,
            hiCastG: Double = 0,
            hiCastB: Double = 0,
            shCastR: Double = 0,
            shCastG: Double = 0,
            shCastB: Double = 0,
            hasLivePreviewTelemetry: Bool = false,
            previousFrameAnchor: String? = nil,
            rollContext: AutoGrade.RollContextPacket = AutoGrade.RollContextPacket(frameCount: 1)
        ) {
            self.frameIndex = frameIndex
            self.frameNumber = frameNumber ?? (frameIndex + 1)
            self.positionInBatch = positionInBatch
            self.totalTargets = totalTargets
            self.currentAdjust = currentAdjust
            self.sessionID = sessionID
            self.sceneSummary = sceneSummary
            self.y02 = y02
            self.y25 = y25
            self.y50 = y50
            self.y98 = y98
            self.span = span
            self.hiClipPct = hiClipPct
            self.shClipPct = shClipPct
            self.midCastR = midCastR
            self.midCastG = midCastG
            self.midCastB = midCastB
            self.hiCastR = hiCastR
            self.hiCastG = hiCastG
            self.hiCastB = hiCastB
            self.shCastR = shCastR
            self.shCastG = shCastG
            self.shCastB = shCastB
            self.hasLivePreviewTelemetry = hasLivePreviewTelemetry
            self.previousFrameAnchor = previousFrameAnchor
            self.rollContext = rollContext
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let decodedFrameIndex = try c.decodeIfPresent(Int.self, forKey: .frameIndex) ?? 0
            let decodedTotal = try c.decodeIfPresent(Int.self, forKey: .totalTargets) ?? 1
            self.frameIndex = decodedFrameIndex
            self.frameNumber = try c.decodeIfPresent(Int.self, forKey: .frameNumber) ?? (decodedFrameIndex + 1)
            self.positionInBatch = try c.decodeIfPresent(Int.self, forKey: .positionInBatch) ?? 1
            self.totalTargets = decodedTotal
            self.currentAdjust = try c.decodeIfPresent(Adjust.self, forKey: .currentAdjust) ?? Adjust()
            self.sessionID = try c.decodeIfPresent(Int.self, forKey: .sessionID)
            self.sceneSummary = try c.decodeIfPresent(String.self, forKey: .sceneSummary)
            self.y02 = try c.decodeIfPresent(Double.self, forKey: .y02) ?? 8
            self.y25 = try c.decodeIfPresent(Double.self, forKey: .y25) ?? 42
            self.y50 = try c.decodeIfPresent(Double.self, forKey: .y50) ?? 128
            self.y98 = try c.decodeIfPresent(Double.self, forKey: .y98) ?? 240
            self.span = try c.decodeIfPresent(Double.self, forKey: .span) ?? 200
            self.hiClipPct = try c.decodeIfPresent(Double.self, forKey: .hiClipPct) ?? 0
            self.shClipPct = try c.decodeIfPresent(Double.self, forKey: .shClipPct) ?? 0
            self.midCastR = try c.decodeIfPresent(Double.self, forKey: .midCastR) ?? 0
            self.midCastG = try c.decodeIfPresent(Double.self, forKey: .midCastG) ?? 0
            self.midCastB = try c.decodeIfPresent(Double.self, forKey: .midCastB) ?? 0
            self.hiCastR = try c.decodeIfPresent(Double.self, forKey: .hiCastR) ?? 0
            self.hiCastG = try c.decodeIfPresent(Double.self, forKey: .hiCastG) ?? 0
            self.hiCastB = try c.decodeIfPresent(Double.self, forKey: .hiCastB) ?? 0
            self.shCastR = try c.decodeIfPresent(Double.self, forKey: .shCastR) ?? 0
            self.shCastG = try c.decodeIfPresent(Double.self, forKey: .shCastG) ?? 0
            self.shCastB = try c.decodeIfPresent(Double.self, forKey: .shCastB) ?? 0
            self.hasLivePreviewTelemetry = try c.decodeIfPresent(Bool.self, forKey: .hasLivePreviewTelemetry) ?? false
            self.previousFrameAnchor = try c.decodeIfPresent(String.self, forKey: .previousFrameAnchor)
            self.rollContext = try c.decodeIfPresent(AutoGrade.RollContextPacket.self, forKey: .rollContext)
                ?? AutoGrade.RollContextPacket(frameCount: max(1, decodedTotal))
        }
    }

    public struct DirectorFrameResult: Codable, Equatable, Sendable {
        public var frameIndex: Int
        public var updatedAdjust: Adjust
        public var appliedDelta: AutoGrade.DirectorRollDirective
        public var summary: String
        public var usedAppleIntelligence: Bool
        public var confidence: Double

        public init(
            frameIndex: Int,
            updatedAdjust: Adjust,
            appliedDelta: AutoGrade.DirectorRollDirective,
            summary: String,
            usedAppleIntelligence: Bool = false,
            confidence: Double = 0.0
        ) {
            self.frameIndex = frameIndex
            self.updatedAdjust = updatedAdjust
            self.appliedDelta = appliedDelta
            self.summary = summary
            self.usedAppleIntelligence = usedAppleIntelligence
            self.confidence = confidence
        }
    }

    public enum LabDirectorAvailability: Equatable, Sendable {
        case available
        case unavailable(reason: String)

        public var isAvailable: Bool {
            if case .available = self { return true }
            return false
        }
    }

    public struct LabDirectorNote: Identifiable, Equatable, Sendable {
        public let id: UUID
        public var prompt: String
        public var summary: String
        public var rationale: [String]
        public var appliedDeltaBadges: [String]
        public var usedAppleIntelligence: Bool
        public var timestamp: Date

        public init(
            id: UUID = UUID(),
            prompt: String,
            summary: String,
            rationale: [String] = [],
            appliedDeltaBadges: [String] = [],
            usedAppleIntelligence: Bool = false,
            timestamp: Date = Date()
        ) {
            self.id = id
            self.prompt = prompt
            self.summary = summary
            self.rationale = rationale
            self.appliedDeltaBadges = appliedDeltaBadges
            self.usedAppleIntelligence = usedAppleIntelligence
            self.timestamp = timestamp
        }
    }

    // MARK: - UI / Core Summaries (WS-5 <-> WS-6)

    public struct LearnedStockTasteSummary: Identifiable, Equatable, Codable, Sendable {
        public var id: String { stockKey }
        public var stockKey: String
        public var displayName: String
        public var sampleCount: Int
        public var redDelta: Double
        public var greenDelta: Double
        public var blueDelta: Double
        public var brightnessDelta: Double
        public var contrastDelta: Double
        public var saturationDelta: Double
        public var lightsDelta: Double
        public var darksDelta: Double
        public var whitesDelta: Double
        public var blacksDelta: Double
        public var highlightRedDelta: Double
        public var highlightGreenDelta: Double
        public var highlightBlueDelta: Double
        public var shadowRedDelta: Double
        public var shadowGreenDelta: Double
        public var shadowBlueDelta: Double
        public var updatedAt: Date

        public init(
            stockKey: String,
            displayName: String,
            sampleCount: Int,
            redDelta: Double = 0,
            greenDelta: Double = 0,
            blueDelta: Double = 0,
            brightnessDelta: Double = 0,
            contrastDelta: Double = 0,
            saturationDelta: Double = 0,
            lightsDelta: Double = 0,
            darksDelta: Double = 0,
            whitesDelta: Double = 0,
            blacksDelta: Double = 0,
            highlightRedDelta: Double = 0,
            highlightGreenDelta: Double = 0,
            highlightBlueDelta: Double = 0,
            shadowRedDelta: Double = 0,
            shadowGreenDelta: Double = 0,
            shadowBlueDelta: Double = 0,
            updatedAt: Date = Date()
        ) {
            self.stockKey = stockKey
            self.displayName = displayName
            self.sampleCount = sampleCount
            self.redDelta = redDelta
            self.greenDelta = greenDelta
            self.blueDelta = blueDelta
            self.brightnessDelta = brightnessDelta
            self.contrastDelta = contrastDelta
            self.saturationDelta = saturationDelta
            self.lightsDelta = lightsDelta
            self.darksDelta = darksDelta
            self.whitesDelta = whitesDelta
            self.blacksDelta = blacksDelta
            self.highlightRedDelta = highlightRedDelta
            self.highlightGreenDelta = highlightGreenDelta
            self.highlightBlueDelta = highlightBlueDelta
            self.shadowRedDelta = shadowRedDelta
            self.shadowGreenDelta = shadowGreenDelta
            self.shadowBlueDelta = shadowBlueDelta
            self.updatedAt = updatedAt
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.stockKey = try c.decode(String.self, forKey: .stockKey)
            self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? stockKey
            self.sampleCount = try c.decodeIfPresent(Int.self, forKey: .sampleCount) ?? 0
            self.redDelta = try c.decodeIfPresent(Double.self, forKey: .redDelta) ?? 0
            self.greenDelta = try c.decodeIfPresent(Double.self, forKey: .greenDelta) ?? 0
            self.blueDelta = try c.decodeIfPresent(Double.self, forKey: .blueDelta) ?? 0
            self.brightnessDelta = try c.decodeIfPresent(Double.self, forKey: .brightnessDelta) ?? 0
            self.contrastDelta = try c.decodeIfPresent(Double.self, forKey: .contrastDelta) ?? 0
            self.saturationDelta = try c.decodeIfPresent(Double.self, forKey: .saturationDelta) ?? 0
            self.lightsDelta = try c.decodeIfPresent(Double.self, forKey: .lightsDelta) ?? 0
            self.darksDelta = try c.decodeIfPresent(Double.self, forKey: .darksDelta) ?? 0
            self.whitesDelta = try c.decodeIfPresent(Double.self, forKey: .whitesDelta) ?? 0
            self.blacksDelta = try c.decodeIfPresent(Double.self, forKey: .blacksDelta) ?? 0
            self.highlightRedDelta = try c.decodeIfPresent(Double.self, forKey: .highlightRedDelta) ?? 0
            self.highlightGreenDelta = try c.decodeIfPresent(Double.self, forKey: .highlightGreenDelta) ?? 0
            self.highlightBlueDelta = try c.decodeIfPresent(Double.self, forKey: .highlightBlueDelta) ?? 0
            self.shadowRedDelta = try c.decodeIfPresent(Double.self, forKey: .shadowRedDelta) ?? 0
            self.shadowGreenDelta = try c.decodeIfPresent(Double.self, forKey: .shadowGreenDelta) ?? 0
            self.shadowBlueDelta = try c.decodeIfPresent(Double.self, forKey: .shadowBlueDelta) ?? 0
            self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        }
    }

    public struct TasteProfileSummary: Equatable, Codable, Sendable {
        public var totalSamples: Int
        public var stockCount: Int
        public var globalBiasSummary: String
        public var stocks: [LearnedStockTasteSummary]

        public static let empty = TasteProfileSummary(
            totalSamples: 0,
            stockCount: 0,
            globalBiasSummary: "No learned tweaks yet",
            stocks: []
        )

        public init(
            totalSamples: Int = 0,
            stockCount: Int = 0,
            globalBiasSummary: String = "No learned tweaks yet",
            stocks: [LearnedStockTasteSummary] = []
        ) {
            self.totalSamples = totalSamples
            self.stockCount = stockCount
            self.globalBiasSummary = globalBiasSummary
            self.stocks = stocks
        }
    }

    public struct SessionClusterSummary: Identifiable, Equatable, Codable, Sendable {
        public var id: Int { sessionID }
        public var sessionID: Int
        public var label: String
        public var frameIndices: [Int]
        public var anchorFrameIndex: Int?
        public var estimatedCCTKelvin: Double?

        public init(
            sessionID: Int,
            label: String,
            frameIndices: [Int],
            anchorFrameIndex: Int? = nil,
            estimatedCCTKelvin: Double? = nil
        ) {
            self.sessionID = sessionID
            self.label = label
            self.frameIndices = frameIndices
            self.anchorFrameIndex = anchorFrameIndex
            self.estimatedCCTKelvin = estimatedCCTKelvin
        }
    }

    public struct AutoGradeSessionSummary: Equatable, Codable, Sendable {
        public var sessions: [SessionClusterSummary]

        public init(sessions: [SessionClusterSummary] = []) {
            self.sessions = sessions
        }
    }
}
