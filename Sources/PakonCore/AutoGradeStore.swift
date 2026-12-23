import Foundation
import CoreGraphics
import PakonImage
import PakonImageVision
import PakonImageLabDirector
import PakonCoreBase

// MARK: - Injectable Async Service Protocols

public protocol VisionSemanticsProviding: Sendable {
    func analyze(image: ImageU8) async -> AutoGrade.VisionHints
}

public protocol TapSegmenting: Sendable {
    func segment(
        image: ImageU8,
        normalizedPoint: CGPoint,
        allowVision: Bool
    ) async -> TapSegmentResult
}

public protocol AutoOrienting: Sendable {
    func detect(image: ImageU8) async -> AutoOrientSuggestion
}

public protocol LabDirectorSessionClient: Sendable {
    func availability() -> AutoGrade.LabDirectorAvailability
    func parseDeterministicDirective(
        prompt: String,
        context: AutoGrade.RollContextPacket
    ) -> AutoGrade.DirectorRollDirective
    func direct(
        prompt: String,
        context: AutoGrade.RollContextPacket,
        contactSheetImage: CGImage?,
        enableAppleIntelligence: Bool
    ) async -> AutoGrade.DirectorRollDirective
    func directFrame(
        prompt: String,
        frameContext: AutoGrade.FrameDirectorContext,
        frameImage: CGImage?,
        enableAppleIntelligence: Bool
    ) async -> AutoGrade.DirectorFrameResult
}

public struct LiveVisionSemanticsProvider: VisionSemanticsProviding {
    public init() {}
    public func analyze(image: ImageU8) async -> AutoGrade.VisionHints {
        await VisionSemanticsAnalyzer.analyze(image: image)
    }
}

public struct LiveTapSegmenter: TapSegmenting {
    public init() {}
    public func segment(
        image: ImageU8,
        normalizedPoint: CGPoint,
        allowVision: Bool
    ) async -> TapSegmentResult {
        await VisionTapSegmenter.segment(
            image: image,
            normalizedPoint: normalizedPoint,
            allowVision: allowVision
        )
    }
}

public struct LiveAutoOrienter: AutoOrienting {
    public init() {}
    public func detect(image: ImageU8) async -> AutoOrientSuggestion {
        await AutoOrientDetector.detect(image: image)
    }
}

public struct LiveLabDirectorClient: LabDirectorSessionClient {
    public init() {}
    public func availability() -> AutoGrade.LabDirectorAvailability {
        LabDirector.availability()
    }
    public func parseDeterministicDirective(
        prompt: String,
        context: AutoGrade.RollContextPacket
    ) -> AutoGrade.DirectorRollDirective {
        LabDirector.parseDeterministicDirective(prompt: prompt, context: context)
    }
    public func direct(
        prompt: String,
        context: AutoGrade.RollContextPacket,
        contactSheetImage: CGImage?,
        enableAppleIntelligence: Bool
    ) async -> AutoGrade.DirectorRollDirective {
        await LabDirector.direct(
            prompt: prompt,
            context: context,
            contactSheetImage: contactSheetImage,
            enableAppleIntelligence: enableAppleIntelligence
        )
    }
    public func directFrame(
        prompt: String,
        frameContext: AutoGrade.FrameDirectorContext,
        frameImage: CGImage?,
        enableAppleIntelligence: Bool
    ) async -> AutoGrade.DirectorFrameResult {
        await LabDirector.directFrame(
            prompt: prompt,
            frameContext: frameContext,
            frameImage: frameImage,
            enableAppleIntelligence: enableAppleIntelligence
        )
    }
}

public struct AutoGradeServices: Sendable {
    public var vision: any VisionSemanticsProviding
    public var tapSegmenter: any TapSegmenting
    public var autoOrienter: any AutoOrienting
    public var labDirector: any LabDirectorSessionClient

    public init(
        vision: any VisionSemanticsProviding = LiveVisionSemanticsProvider(),
        tapSegmenter: any TapSegmenting = LiveTapSegmenter(),
        autoOrienter: any AutoOrienting = LiveAutoOrienter(),
        labDirector: any LabDirectorSessionClient = LiveLabDirectorClient()
    ) {
        self.vision = vision
        self.tapSegmenter = tapSegmenter
        self.autoOrienter = autoOrienter
        self.labDirector = labDirector
    }

    public static let live = AutoGradeServices()
}

// MARK: - Observable Store

/// Narrow `@MainActor` store owning all Auto Grade V2, Ring-Around, Lab Director,
/// Tap Balance, and learned taste UI state. Owned by `RollManager` with NO `objectWillChange` relay.
@MainActor
public final class AutoGradeStore: ObservableObject {
    @Published public var flavor: AutoGrade.Flavor = .pakon
    @Published public var moodMode: AutoGrade.MoodMode = .natural
    @Published public var bwGrade: BWGrade = .classic25
    @Published public var scope: AutoGrade.AutoGradeScope = .all
    @Published public var useVision: Bool = true
    @Published public var useLabDirector: Bool = true
    @Published public var enableLabLookDNA: Bool = false
    @Published public var personalTasteEnabled: Bool = true
    @Published public var autoOrientOnAdjust: Bool = true
    public var pendingAutoOrientOnAdjust: Bool = false

    @Published public var diagnoses: [Int: AutoGrade.AutoGradeDiagnosis] = [:]
    @Published public var anchorFrames: Set<Int> = []
    @Published public var sessionSummary: AutoGrade.AutoGradeSessionSummary? = nil
    @Published public var ringAroundCandidates: [AutoGrade.RingAroundCandidate] = []
    @Published public var showRingAroundSheet: Bool = false
    @Published public var isGeneratingRingAround: Bool = false
    @Published public var labDirectorBarVisible: Bool = false
    @Published public var labDirectorPrompt: String = ""
    @Published public var isRunningLabDirector: Bool = false
    @Published public var labDirectorCompletedCount: Int = 0
    @Published public var labDirectorTotalCount: Int = 0
    @Published public var labDirectorActiveFrameNumber: Int? = nil
    @Published public var lastLabDirectorNote: AutoGrade.LabDirectorNote? = nil
    @Published public var labDirectorAvailabilityText: String = ""
    @Published public var hasLabDirectorCompare: Bool = false
    @Published public var isShowingLabDirectorBefore: Bool = false
    @Published public var isSegmentingTapTarget: Bool = false
    @Published public var tapBalanceOverlayText: String? = nil
    @Published public var learnedTasteSummary: AutoGrade.TasteProfileSummary = .empty
    @Published public var statusText: String? = nil
    @Published public var lastResults: [Int: AutoGrade.Result] = [:]
    @Published public internal(set) var isAutoGrading: Bool = false

    public let runtime: AutoGradeRuntimeState
    public let services: AutoGradeServices
    public let generation = AutoGradeGenCounter()
    var recordedTasteAdjusts: [Int: Adjust] = [:]
    var recordedTasteSessionGen: UInt64? = nil

    public var tasteStore: TasteProfileStore { runtime.tasteStore }

    public init(
        settings: AppSettings,
        tasteStore: TasteProfileStore,
        services: AutoGradeServices = .live
    ) {
        self.runtime = AutoGradeRuntimeState(tasteStore: tasteStore)
        self.services = services
        self.flavor = settings.resolvedAutoGradeFlavor
        self.moodMode = .natural
        self.scope = .all
        self.bwGrade = settings.resolvedAutoGradeBWGrade
        self.useVision = settings.autoGradeUseVision
        self.useLabDirector = settings.autoGradeUseLabDirector
        self.enableLabLookDNA = settings.autoGradeEnableLabLookDNA
        self.personalTasteEnabled = settings.autoGradePersonalTasteEnabled
        self.autoOrientOnAdjust = settings.autoOrientOnAdjust
        self.learnedTasteSummary = tasteStore.summary()
    }

    public func resetSessionState() {
        runtime.resetForNewSession()
        _ = generation.next()
        isAutoGrading = false
        diagnoses = [:]
        anchorFrames = []
        sessionSummary = nil
        ringAroundCandidates = []
        showRingAroundSheet = false
        isGeneratingRingAround = false
        isRunningLabDirector = false
        labDirectorCompletedCount = 0
        labDirectorTotalCount = 0
        labDirectorActiveFrameNumber = nil
        lastLabDirectorNote = nil
        hasLabDirectorCompare = false
        isShowingLabDirectorBefore = false
        isSegmentingTapTarget = false
        tapBalanceOverlayText = nil
        statusText = nil
        lastResults = [:]
        recordedTasteAdjusts = [:]
        recordedTasteSessionGen = nil
        pendingAutoOrientOnAdjust = false
    }

    public func remapIndices(_ oldToNew: [Int: Int]) {
        runtime.remapIndices(oldToNew)
        var newDiag: [Int: AutoGrade.AutoGradeDiagnosis] = [:]
        for (k, v) in diagnoses {
            if let nk = oldToNew[k] { newDiag[nk] = v }
        }
        diagnoses = newDiag
        anchorFrames = Set(anchorFrames.compactMap { oldToNew[$0] })
        var newResults: [Int: AutoGrade.Result] = [:]
        for (k, v) in lastResults {
            if let nk = oldToNew[k] { newResults[nk] = v }
        }
        lastResults = newResults
        var newTaste: [Int: Adjust] = [:]
        for (k, v) in recordedTasteAdjusts {
            if let nk = oldToNew[k] { newTaste[nk] = v }
        }
        recordedTasteAdjusts = newTaste
        sessionSummary = nil
    }
}
