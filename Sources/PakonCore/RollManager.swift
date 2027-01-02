import Foundation
import CoreGraphics
import ImageIO
import Observation
import Synchronization
import PakonProto
@preconcurrency import PakonImage
import PakonImageVision
import PakonImageLabDirector
import PakonScan
import PakonSidecar

public struct FrameEdit: Codable, Equatable, Hashable, Sendable {
    public static let defaultSharpness: Int32 = 67
    public static let defaultClahe: Int32 = 20

    public var adjust: Adjust
    public var orient: Orient
    public var skip: Bool

    public init(adjust: Adjust = Adjust(sharpness: FrameEdit.defaultSharpness, clahe: FrameEdit.defaultClahe), orient: Orient = Orient(), skip: Bool = false) {
        self.adjust = adjust
        self.orient = orient
        self.skip = skip
    }

    private enum CodingKeys: String, CodingKey {
        case adjust, orient, skip
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.adjust = (try? c.decodeIfPresent(Adjust.self, forKey: .adjust)) ?? Adjust(sharpness: FrameEdit.defaultSharpness, clahe: FrameEdit.defaultClahe)
        self.orient = (try? c.decodeIfPresent(Orient.self, forKey: .orient)) ?? Orient()
        self.skip = (try? c.decodeIfPresent(Bool.self, forKey: .skip)) ?? false
    }
}

private struct IgnoredDecodable: Decodable {
    private struct AnyCodingKey: CodingKey {
        let stringValue: String
        let intValue: Int?

        init?(stringValue: String) {
            self.stringValue = stringValue
            self.intValue = nil
        }

        init?(intValue: Int) {
            self.stringValue = "\(intValue)"
            self.intValue = intValue
        }
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer() {
            if container.decodeNil() { return }
            if (try? container.decode(Bool.self)) != nil { return }
            if (try? container.decode(Double.self)) != nil { return }
            if (try? container.decode(String.self)) != nil { return }
        }
        if var unkeyed = try? decoder.unkeyedContainer() {
            while !unkeyed.isAtEnd {
                _ = try unkeyed.decode(IgnoredDecodable.self)
            }
            return
        }
        if let keyed = try? decoder.container(keyedBy: AnyCodingKey.self) {
            for key in keyed.allKeys {
                _ = try keyed.decode(IgnoredDecodable.self, forKey: key)
            }
            return
        }
    }
}

public struct FrameBox: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var r0: Int
    public var c0: Int
    public var r1: Int
    public var c1: Int

    public init(id: UUID = UUID(), r0: Int, c0: Int, r1: Int, c1: Int) {
        self.id = id
        self.r0 = r0
        self.c0 = c0
        self.r1 = r1
        self.c1 = c1
    }

    public var asArray: [Int] { [r0, c0, r1, c1] }
}

public struct PersistedRollEdits: Codable, Equatable, Sendable {
    public var colorEngine: String
    public var printLut: String?
    public var dxFilmOverride: String?
    public var dxIsoOverride: String?
    public var frames: [FrameEdit]
    public var autoOrientedFrames: [Bool]?
    public var frontierFaceDetector: Bool?
    public var frontierUnderOver: String?
    public var frontierUnderExposure: String?
    public var frontierOverExposure: String?
    public var frontierLook: String?
    public var frontierChannel: String?

    public var resolvedFrontierSettings: FrontierRollSettings {
        let legacyUO = frontierUnderOver.flatMap(FrontierUnderOverLevel.init(rawValue:))
        let under = frontierUnderExposure.flatMap(FrontierUnderOverLevel.init(rawValue:)) ?? legacyUO ?? .normal
        let over = frontierOverExposure.flatMap(FrontierUnderOverLevel.init(rawValue:)) ?? legacyUO ?? .normal
        return FrontierRollSettings(
            faceDetector: frontierFaceDetector ?? true,
            underExposure: under,
            overExposure: over,
            look: frontierLook.flatMap(FrontierLook.init(rawValue:)) ?? .standard,
            filmChannel: frontierChannel.flatMap(FrontierFilmChannel.init(rawValue:)) ?? .auto
        )
    }

    public init(
        colorEngine: String = ColorEngineKind.psi3.rawValue,
        printLut: String? = nil,
        dxFilmOverride: String? = nil,
        dxIsoOverride: String? = nil,
        frames: [FrameEdit] = [],
        autoOrientedFrames: [Bool]? = nil,
        frontierFaceDetector: Bool? = nil,
        frontierUnderOver: String? = nil,
        frontierUnderExposure: String? = nil,
        frontierOverExposure: String? = nil,
        frontierLook: String? = nil,
        frontierChannel: String? = nil
    ) {
        self.colorEngine = colorEngine
        self.printLut = printLut
        self.dxFilmOverride = dxFilmOverride
        self.dxIsoOverride = dxIsoOverride
        self.frames = frames
        self.autoOrientedFrames = autoOrientedFrames
        self.frontierFaceDetector = frontierFaceDetector
        self.frontierUnderOver = frontierUnderOver
        self.frontierUnderExposure = frontierUnderExposure
        self.frontierOverExposure = frontierOverExposure
        self.frontierLook = frontierLook
        self.frontierChannel = frontierChannel
    }

    public init(
        colorEngine: String = ColorEngineKind.psi3.rawValue,
        printLut: String? = nil,
        dxFilmOverride: String? = nil,
        dxIsoOverride: String? = nil,
        frames: [FrameEdit] = [],
        autoOrientedFrames: [Bool]? = nil,
        frontierSettings: FrontierRollSettings
    ) {
        self.init(
            colorEngine: colorEngine,
            printLut: printLut,
            dxFilmOverride: dxFilmOverride,
            dxIsoOverride: dxIsoOverride,
            frames: frames,
            autoOrientedFrames: autoOrientedFrames,
            frontierFaceDetector: frontierSettings.faceDetector,
            frontierUnderExposure: frontierSettings.underExposure.rawValue,
            frontierOverExposure: frontierSettings.overExposure.rawValue,
            frontierLook: frontierSettings.look.rawValue,
            frontierChannel: frontierSettings.filmChannel.rawValue
        )
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.colorEngine = (try? c.decodeIfPresent(String.self, forKey: .colorEngine)) ?? ColorEngineKind.psi3.rawValue
        self.printLut = (try? c.decodeIfPresent(String.self, forKey: .printLut)) ?? nil
        self.dxFilmOverride = (try? c.decodeIfPresent(String.self, forKey: .dxFilmOverride)) ?? nil
        self.dxIsoOverride = (try? c.decodeIfPresent(String.self, forKey: .dxIsoOverride)) ?? nil
        self.frontierFaceDetector = try? c.decodeIfPresent(Bool.self, forKey: .frontierFaceDetector)
        self.frontierUnderOver = try? c.decodeIfPresent(String.self, forKey: .frontierUnderOver)
        self.frontierUnderExposure = try? c.decodeIfPresent(String.self, forKey: .frontierUnderExposure)
        self.frontierOverExposure = try? c.decodeIfPresent(String.self, forKey: .frontierOverExposure)
        self.frontierLook = try? c.decodeIfPresent(String.self, forKey: .frontierLook)
        self.frontierChannel = try? c.decodeIfPresent(String.self, forKey: .frontierChannel)
        if c.contains(.frames), (try? c.decodeNil(forKey: .frames)) != true {
            if var arr = try? c.nestedUnkeyedContainer(forKey: .frames) {
                var decodedFrames: [FrameEdit] = []
                while !arr.isAtEnd {
                    let idx = arr.currentIndex
                    if let edit = try? arr.decode(FrameEdit.self) {
                        decodedFrames.append(edit)
                    } else {
                        if arr.currentIndex == idx {
                            _ = try? arr.decode(IgnoredDecodable.self)
                        }
                        decodedFrames.append(FrameEdit())
                        AppLogger.shared.warn("PersistedRollEdits: corrupt frame entry at index \(idx); substituted default FrameEdit", category: "sidecar")
                    }
                }
                self.frames = decodedFrames
            } else {
                self.frames = []
                AppLogger.shared.warn("PersistedRollEdits: 'frames' is not an array; defaulting to empty list", category: "sidecar")
            }
        } else {
            self.frames = []
        }
        if c.contains(.autoOrientedFrames), (try? c.decodeNil(forKey: .autoOrientedFrames)) != true {
            if let flags = try? c.decode([Bool].self, forKey: .autoOrientedFrames) {
                self.autoOrientedFrames = flags
            } else {
                self.autoOrientedFrames = nil
            }
        } else {
            self.autoOrientedFrames = nil
        }
    }
}

public enum AdjustViewMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case one
    case roll

    public var id: String { rawValue }
}

public struct FrameUndoSnapshot: Equatable, Sendable {
    public var boxes: [FrameBox]
    public var frameEdits: [FrameEdit]
    public var selectedBoxIndex: Int?
    public var format: FrameFormat?
    public var rollEdgeInset: Int?
    public var autoOrientedBoxIDs: Set<UUID>

    public init(
        boxes: [FrameBox],
        frameEdits: [FrameEdit],
        selectedBoxIndex: Int?,
        format: FrameFormat? = nil,
        rollEdgeInset: Int? = nil,
        autoOrientedBoxIDs: Set<UUID> = []
    ) {
        self.boxes = boxes
        self.frameEdits = frameEdits
        self.selectedBoxIndex = selectedBoxIndex
        self.format = format
        self.rollEdgeInset = rollEdgeInset
        self.autoOrientedBoxIDs = autoOrientedBoxIDs
    }
}

public struct AdjustUndoSnapshot: Equatable, Sendable {
    public var frameEdits: [FrameEdit]
    public var colorEngine: ColorEngineKind
    public var printLut: PrintLutKind
    public var frontierSettings: FrontierRollSettings

    public init(
        frameEdits: [FrameEdit],
        colorEngine: ColorEngineKind,
        printLut: PrintLutKind = .modern,
        frontierSettings: FrontierRollSettings = FrontierRollSettings()
    ) {
        self.frameEdits = frameEdits
        self.colorEngine = colorEngine
        self.printLut = printLut
        self.frontierSettings = frontierSettings
    }
}

public struct GradeClipboard: Equatable, Sendable {
    public var adjust: Adjust
    public var orient: Orient
    public var skip: Bool

    public init(adjust: Adjust, orient: Orient, skip: Bool) {
        self.adjust = adjust
        self.orient = orient
        self.skip = skip
    }
}

public struct ExportDestinationPreview: Equatable, Sendable {
    public let directory: URL
    public let directoryExists: Bool
    public let existingFormats: Set<ExportFormat>
    public let overwrittenFormats: Set<ExportFormat>
    public let willOverwriteExisting: Bool
    public let label: String

    public init(
        directory: URL,
        directoryExists: Bool,
        existingFormats: Set<ExportFormat> = [],
        overwrittenFormats: Set<ExportFormat> = [],
        label: String
    ) {
        self.directory = directory
        self.directoryExists = directoryExists
        self.existingFormats = existingFormats
        self.overwrittenFormats = overwrittenFormats
        self.willOverwriteExisting = !overwrittenFormats.isEmpty
        self.label = label
    }
}

public enum SelectionValueState: Equatable, Sendable {
    case uniform(Int)
    case mixed(primary: Int)
}

public enum AdjustField: String, CaseIterable, Sendable {
    case cyan
    case magenta
    case yellow
    case highlightCyan
    case highlightMagenta
    case highlightYellow
    case shadowCyan
    case shadowMagenta
    case shadowYellow
    case density
    case lights
    case darks
    case whites
    case blacks
    case contrast
    case clahe
    case saturation
    case sharpness
    case frontierHighlights
    case frontierShadows
    case frontierShadowSlope
    case frontierMidtoneSlope
    case frontierHighlightSlope
}

public enum ColorBalanceZone: String, CaseIterable, Identifiable, Sendable {
    case global
    case highlights
    case shadows

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .global: return "Global"
        case .highlights: return "Highlights"
        case .shadows: return "Shadows"
        }
    }

    public var fields: (cyan: AdjustField, magenta: AdjustField, yellow: AdjustField) {
        switch self {
        case .global: return (.cyan, .magenta, .yellow)
        case .highlights: return (.highlightCyan, .highlightMagenta, .highlightYellow)
        case .shadows: return (.shadowCyan, .shadowMagenta, .shadowYellow)
        }
    }

    public var next: ColorBalanceZone {
        switch self {
        case .global: return .highlights
        case .highlights: return .shadows
        case .shadows: return .global
        }
    }

    public var previous: ColorBalanceZone {
        switch self {
        case .global: return .shadows
        case .highlights: return .global
        case .shadows: return .highlights
        }
    }
}

public struct HistogramData: Equatable, Sendable {
    public var r: [Float]
    public var g: [Float]
    public var b: [Float]
    public var luma: [Float]
    public var clippedLowPct: Double
    public var clippedHighPct: Double

    public init(
        r: [Float] = [Float](repeating: 0, count: 64),
        g: [Float] = [Float](repeating: 0, count: 64),
        b: [Float] = [Float](repeating: 0, count: 64),
        luma: [Float] = [Float](repeating: 0, count: 64),
        clippedLowPct: Double = 0,
        clippedHighPct: Double = 0
    ) {
        self.r = r
        self.g = g
        self.b = b
        self.luma = luma
        self.clippedLowPct = clippedLowPct
        self.clippedHighPct = clippedHighPct
    }
}

public enum RollActivityPhase: Equatable, Sendable {
    case idle
    case prescanning
    case reframing
    case changingFilm
    case preparingPreviews

    public var isBusy: Bool {
        self != .idle
    }

    public var defaultTitle: String {
        switch self {
        case .idle: return ""
        case .prescanning, .reframing, .changingFilm: return "PRESCAN / PROCESSING"
        case .preparingPreviews: return "PREPARING PREVIEWS"
        }
    }

    public var targetSpace: AppSpace? {
        switch self {
        case .idle: return nil
        case .prescanning, .reframing, .changingFilm: return .frames
        case .preparingPreviews: return .adjust
        }
    }
}

typealias PreviewGenCounter = AutoGradeGenCounter

final class WorkIndexCounter: Sendable {
    private let nextIndex = Atomic<Int>(0)
    private let count: Int

    init(count: Int) {
        self.count = count
    }

    func next() -> Int? {
        let idx = nextIndex.wrappingAdd(1, ordering: .acquiringAndReleasing).oldValue
        return (idx >= 0 && idx < count) ? idx : nil
    }
}

final class TileBatchStreamer: Sendable {
    private struct BufferState {
        var pending: [Int: CGImage] = [:]
        var lastFlushTime: CFAbsoluteTime
    }

    private let state: Mutex<BufferState>
    private let minInterval: CFAbsoluteTime
    private let onFlush: @Sendable ([Int: CGImage]) -> Void

    init(minInterval: CFAbsoluteTime = 0.06, onFlush: @escaping @Sendable ([Int: CGImage]) -> Void) {
        self.state = Mutex(BufferState(lastFlushTime: CFAbsoluteTimeGetCurrent()))
        self.minInterval = minInterval
        self.onFlush = onFlush
    }

    func record(_ index: Int, image: CGImage, forceFlush: Bool = false) {
        let batch: [Int: CGImage]? = state.withLock { st in
            st.pending[index] = image
            let now = CFAbsoluteTimeGetCurrent()
            if forceFlush || (now - st.lastFlushTime) >= minInterval {
                let flushed = st.pending
                st.pending.removeAll(keepingCapacity: true)
                st.lastFlushTime = now
                return flushed
            }
            return nil
        }
        if let batch, !batch.isEmpty {
            onFlush(batch)
        }
    }

    func flush() {
        let batch: [Int: CGImage] = state.withLock { st in
            let flushed = st.pending
            st.pending.removeAll(keepingCapacity: true)
            st.lastFlushTime = CFAbsoluteTimeGetCurrent()
            return flushed
        }
        if !batch.isEmpty {
            onFlush(batch)
        }
    }
}

@MainActor
@Observable
public final class RollManager {
    static let maxUndoDepth = 50

    public var rollSource: RollSource?

    public var openedURL: URL? {
        rollSource?.url
    }

    public var isPlanarRoll: Bool {
        rollSource?.isPlanar ?? false
    }
    public var film: FilmKind = .c41 {
        didSet {
            if !isApplyingInferredSelection {
                userModifiedFilm = true
            }
        }
    }
    public var inferredFilm: FilmKind?
    public var format: FrameFormat = .full {
        didSet {
            if !isApplyingInferredSelection {
                userModifiedFormat = true
            }
        }
    }
    public var engine: ColorEngineKind = .psi3 {
        didSet {
            if !isApplyingInferredSelection {
                userModifiedEngine = true
            }
            if engine != oldValue && !isRestoringEdits && !isApplyingInferredSelection && !isApplyingUndoRedo && meta != nil {
                if continuousEditDepth == 0 {
                    pushAdjustUndo(AdjustUndoSnapshot(
                        frameEdits: frameEdits,
                        colorEngine: oldValue,
                        printLut: printLut,
                        frontierSettings: frontierSettings
                    ))
                }
                scheduleSidecarEditsSave()
            }
        }
    }
    public internal(set) var printLut: PrintLutKind = .modern {
        didSet {
            if !isApplyingInferredSelection && !isRestoringEdits {
                userModifiedPrintLut = true
            }
            if printLut != oldValue {
                _ = autoGrade.generation.next()
                autoGrade.isAutoGrading = false
            }
            if printLut != oldValue && !isRestoringEdits && !isApplyingInferredSelection && !isApplyingUndoRedo && meta != nil {
                if continuousEditDepth == 0 {
                    pushAdjustUndo(AdjustUndoSnapshot(
                        frameEdits: frameEdits,
                        colorEngine: engine,
                        printLut: oldValue,
                        frontierSettings: frontierSettings
                    ))
                }
                scheduleSidecarEditsSave()
            }
        }
    }
    public internal(set) var frontierSettings: FrontierRollSettings = FrontierRollSettings() {
        didSet {
            if frontierSettings != oldValue {
                _ = autoGrade.generation.next()
                autoGrade.isAutoGrading = false
            }
            if frontierSettings != oldValue && !isRestoringEdits && !isApplyingInferredSelection && !isApplyingUndoRedo && meta != nil {
                if continuousEditDepth == 0 {
                    pushAdjustUndo(AdjustUndoSnapshot(
                        frameEdits: frameEdits,
                        colorEngine: engine,
                        printLut: printLut,
                        frontierSettings: oldValue
                    ))
                }
                scheduleSidecarEditsSave()
            }
        }
    }
    /// Concrete `FrontierFilmChannel` resolved by the active `FrontierRoll` (useful when
    /// `frontierSettings.filmChannel == .auto` so the UI displays e.g. `Auto (Opticolor NC200)`).
    public internal(set) var resolvedFrontierChannel: FrontierFilmChannel? = nil

    nonisolated static func sanitizedEngine(_ candidate: ColorEngineKind, film: FilmKind, repoRoot: URL) -> ColorEngineKind {
        let frontierAvailable = (candidate == .frontier) ? RollEngine.isFrontierAvailable(repoRoot: repoRoot) : true
        return candidate.profile.isAvailable(for: film, frontierAssetsPresent: frontierAvailable) ? candidate : .psi3
    }

    public func switchColorEngine(to newEngine: ColorEngineKind) {
        let target = Self.sanitizedEngine(newEngine, film: film, repoRoot: paths.resourceRoot)
        guard engine != target else { return }

        if continuousEditDepth == 0 && meta != nil {
            pushAdjustUndo(currentAdjustSnapshot())
        }
        _ = autoGrade.generation.next()
        autoGrade.isAutoGrading = false
        cancelTransientAdjustWork()

        let defaultAdjust = Adjust(sharpness: FrameEdit.defaultSharpness, clahe: FrameEdit.defaultClahe)
        var resetEdits = frameEdits
        for i in resetEdits.indices {
            resetEdits[i].adjust = defaultAdjust
        }

        withoutSideEffects(restoringEdits: true, applyingInferredSelection: true, applyingUndoRedo: true) {
            userModifiedEngine = true
            engine = target
            frontierSettings = FrontierRollSettings()
            frameEdits = resetEdits
        }

        scheduleSidecarEditsSave()
        invalidatePreviewer(rebuild: true)
    }
    public var useICE: Bool = true {
        didSet {
            if useICE != oldValue && !isRestoringEdits && previewer != nil {
                originalAdjustImages = [:]
                _ = cancellationTokens.original.next()
                refreshAllPreviews()
                if showOriginal {
                    ensureOriginalPreviewsLoaded()
                }
            }
        }
    }

    // Tab-persistent UI state
    public var adjustViewMode: AdjustViewMode = .roll
    public var adjustPageStart: Int = 0


    public var effectivePreviewICE: Bool {
        film.effectiveICE(requested: useICE, hasIR: meta?.ir == true)
    }
    public var showClippingOverlay: Bool = false
    public var dxFilmOverride: String = "" {
        didSet {
            if dxFilmOverride != oldValue && !isRestoringEdits {
                scheduleSidecarEditsSave()
                let oldTrimmed = oldValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let newTrimmed = dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
                if oldTrimmed != newTrimmed && engine == .frontier && film == .c41 && frontierSettings.filmChannel == .auto {
                    _ = autoGrade.generation.next()
                    autoGrade.isAutoGrading = false
                    cancelTransientAdjustWork()
                    // Invalidate cached previewer without triggering an eager heavy FrontierRoll
                    // rebuild on every keystroke while typing in ExportView; AdjustView.onAppear
                    // rebuilds when needed and `activePreviewerIfMatching` prevents stale reuse.
                    invalidatePreviewer(rebuild: false)
                }
            }
        }
    }
    public var dxIsoOverride: String = "" {
        didSet {
            if dxIsoOverride != oldValue && !isRestoringEdits {
                scheduleSidecarEditsSave()
                let oldISO = resolvedFilmISO(overrideText: oldValue)
                let newISO = resolvedFilmISO(overrideText: dxIsoOverride)
                if newISO != oldISO, let prev = previewer {
                    prev.setFilmISO(newISO)
                    if meta != nil && !isBusy {
                        refreshAllPreviews()
                    }
                }
            }
        }
    }
    public var rollEdgeInset: Int = 0

    public internal(set) var activityPhase: RollActivityPhase = .idle

    public internal(set) var isBusy: Bool {
        get { activityPhase.isBusy }
        set {
            if !newValue {
                if activityPhase != .idle {
                    activityPhase = .idle
                }
            } else if activityPhase == .idle {
                activityPhase = .prescanning
            }
        }
    }

    public var busyTitle: String {
        activityPhase.defaultTitle
    }

    func setActivityPhase(_ phase: RollActivityPhase) {
        activityPhase = phase
    }
    public internal(set) var progressStep: String = ""
    public internal(set) var progressFraction: Double = 0.0
    public internal(set) var lastError: String?

    public internal(set) var meta: RollMeta?
    public internal(set) var previewStripImage: CGImage?
    public var boxes: [FrameBox] = [] {
        didSet {
            let nonEmpty = !boxes.isEmpty
            if hasBoxes != nonEmpty {
                hasBoxes = nonEmpty
            }
        }
    }
    public private(set) var hasBoxes: Bool = false
    public var selectedBoxID: UUID?

    public var selectedBoxIndex: Int? {
        get {
            selectedBoxID.flatMap { sid in boxes.firstIndex(where: { $0.id == sid }) }
        }
        set {
            if let idx = newValue, boxes.indices.contains(idx) {
                selectedBoxID = boxes[idx].id
            } else {
                selectedBoxID = nil
            }
        }
    }

    private static let defaultFrameEdit = FrameEdit()

    public var frameEdits: [FrameEdit] = [] {
        didSet {
            let nonEmpty = !frameEdits.isEmpty
            if hasFrameEdits != nonEmpty {
                hasFrameEdits = nonEmpty
            }
            syncEditedSelectedFrameCount()
            if !isRestoringEdits {
                scheduleSidecarEditsSave()
            }
        }
    }
    public private(set) var hasFrameEdits: Bool = false
    public var selectedFrameIndices: Set<Int> = [] {
        didSet {
            syncEditedSelectedFrameCount()
        }
    }
    public private(set) var editedSelectedFrameCount: Int = 0
    public var hasSelectedEditsToReset: Bool { editedSelectedFrameCount > 0 }

    private func syncEditedSelectedFrameCount() {
        var count = 0
        for idx in selectedFrameIndices where idx >= 0 && idx < frameEdits.count {
            if frameEdits[idx] != Self.defaultFrameEdit {
                count += 1
            }
        }
        if editedSelectedFrameCount != count {
            editedSelectedFrameCount = count
        }
    }
    public var primarySelectedFrameIndex: Int?
    public internal(set) var adjustImages: [Int: CGImage] = [:] {
        didSet {
            syncImageRevisions(old: oldValue, new: adjustImages)
        }
    }
    public internal(set) var originalAdjustImages: [Int: CGImage] = [:] {
        didSet {
            if originalAdjustImages.isEmpty {
                highResOriginalIndices.removeAll()
            } else if !highResOriginalIndices.isEmpty {
                highResOriginalIndices = highResOriginalIndices.filter { originalAdjustImages[$0] != nil }
            }
            syncImageRevisions(old: oldValue, new: originalAdjustImages)
        }
    }
    public internal(set) var imageRevisions: [Int: UInt64] = [:]

    private func syncImageRevisions(old: [Int: CGImage], new: [Int: CGImage]) {
        if adjustImages.isEmpty && originalAdjustImages.isEmpty {
            if !imageRevisions.isEmpty {
                imageRevisions = [:]
            }
            return
        }
        var next = imageRevisions
        var changed = false
        for (idx, cg) in new {
            if let prev = old[idx], prev === cg {
                continue
            }
            next[idx, default: 0] &+= 1
            changed = true
        }
        for idx in old.keys where new[idx] == nil {
            if adjustImages[idx] == nil && originalAdjustImages[idx] == nil {
                if next.removeValue(forKey: idx) != nil {
                    changed = true
                }
            } else {
                next[idx, default: 0] &+= 1
                changed = true
            }
        }
        if changed {
            imageRevisions = next
        }
    }
    public var showOriginal: Bool = false

    public internal(set) var canUndoFrames: Bool = false
    public internal(set) var canRedoFrames: Bool = false
    public internal(set) var canUndoAdjust: Bool = false
    public internal(set) var canRedoAdjust: Bool = false
    public internal(set) var copiedGrade: GradeClipboard?

    public var hasCopiedGrade: Bool { copiedGrade != nil }

    public internal(set) var hasPreviewer: Bool = false

    public var canAutoGrade: Bool {
        !autoGrade.isAutoGrading && !isBusy && hasPreviewer && hasBoxes && !selectedFrameIndices.isEmpty
    }



    public let paths: AppPaths
    public let settingsStore: SettingsStore
    public let settingsController: SettingsController
    public let sidecarStore: SidecarStore
    public let autoGrade: AutoGradeStore
    public let export: RollExportStore
    var autoGradeRuntime: AutoGradeRuntimeState { autoGrade.runtime }
    var autoGradeGen: AutoGradeGenCounter { autoGrade.generation }
    public var tasteProfileStore: TasteProfileStore { autoGrade.tasteStore }
    @ObservationIgnored public var workDirProvider: (() -> URL)?
    @ObservationIgnored public var onExportComplete: (() -> Void)?
    public var boxesDirty: Bool = false

    struct FocusedPreviewRequest {
        var indices: [Int]
    }

    struct PendingVisualsRequest {
        var image: CGImage
        var computeHistogram: Bool
        var computeClipping: Bool
        var completion: @MainActor (HistogramData?, CGImage?) -> Void
    }

    @ObservationIgnored var rollSessionGen: UInt64 = 0
    @ObservationIgnored var userModifiedFilm: Bool = false
    @ObservationIgnored var userModifiedFormat: Bool = false
    @ObservationIgnored var userModifiedEngine: Bool = false
    @ObservationIgnored var userModifiedPrintLut: Bool = false
    @ObservationIgnored private(set) var isApplyingInferredSelection: Bool = false
    @ObservationIgnored private(set) var isRestoringEdits: Bool = false
    @ObservationIgnored private(set) var isApplyingUndoRedo: Bool = false

    @discardableResult
    func withoutSideEffects<T>(
        restoringEdits: Bool = false,
        applyingInferredSelection: Bool = false,
        applyingUndoRedo: Bool = false,
        _ body: () throws -> T
    ) rethrows -> T {
        let prevRestoring = isRestoringEdits
        let prevInferred = isApplyingInferredSelection
        let prevUndoRedo = isApplyingUndoRedo
        if restoringEdits { isRestoringEdits = true }
        if applyingInferredSelection { isApplyingInferredSelection = true }
        if applyingUndoRedo { isApplyingUndoRedo = true }
        defer {
            isRestoringEdits = prevRestoring
            isApplyingInferredSelection = prevInferred
            isApplyingUndoRedo = prevUndoRedo
        }
        return try body()
    }

    @ObservationIgnored var frameHistory = UndoHistory<FrameUndoSnapshot>(maxDepth: RollManager.maxUndoDepth)
    @ObservationIgnored var adjustHistory = UndoHistory<AdjustUndoSnapshot>(maxDepth: RollManager.maxUndoDepth)
    @ObservationIgnored var continuousEditDepth: Int = 0
    @ObservationIgnored var pendingContinuousAdjustSnapshot: AdjustUndoSnapshot?
    @ObservationIgnored var lastNudgeUndoField: AdjustField?
    @ObservationIgnored var lastNudgeUndoSelection: Set<Int> = []
    @ObservationIgnored var lastNudgeUndoTime: Date?
    @ObservationIgnored var labDirectorBeforeImages: [Int: CGImage] = [:]
    @ObservationIgnored var labDirectorCompareEpoch: UInt64 = 0
    @ObservationIgnored var adjustUndoEpoch: UInt64 = 0

    @ObservationIgnored var prescanCancelFlag: AtomicFlag?
    @ObservationIgnored var exportCancelFlag: AtomicFlag?

    @ObservationIgnored public var previewer: (any RollPreviewing)? {
        didSet {
            let available = previewer != nil
            if hasPreviewer != available {
                hasPreviewer = available
            }
            let nextChannel = previewer?.resolvedFrontierChannel
            if resolvedFrontierChannel != nextChannel {
                resolvedFrontierChannel = nextChannel
            }
            if previewer !== oldValue {
                _ = cancellationTokens.previewDiscard.next()
                _ = autoGradeGen.next()
                if autoGrade.isAutoGrading {
                    autoGrade.isAutoGrading = false
                }
            }
        }
    }
    @ObservationIgnored var previewerSignature: String?
    @ObservationIgnored var pendingPreviewerRebuild: Bool = false
    public let cancellationTokens = RollCancellationTokens()
    @ObservationIgnored var previewRenderInFlight: Bool = false
    @ObservationIgnored var dirtyPreviewIndices: Set<Int> = []
    @ObservationIgnored var inFlightDirtyIndices: Set<Int> = []
    @ObservationIgnored var highResOriginalIndices: Set<Int> = []
    @ObservationIgnored var focusedPreviewRequest: FocusedPreviewRequest?
    @ObservationIgnored var visualsInFlight: Bool = false
    @ObservationIgnored var pendingVisualsRequest: PendingVisualsRequest?
    let previewQueue = DispatchQueue(label: "pakon.roll.preview", qos: .userInitiated, attributes: .concurrent)
    let rollJobQueue = DispatchQueue(label: "pakon.roll.jobs", qos: .userInitiated)

    public init(
        paths: AppPaths,
        settingsStore: SettingsStore,
        settingsController: SettingsController? = nil,
        sidecarStore: SidecarStore? = nil,
        tasteStore: TasteProfileStore? = nil,
        autoGradeServices: AutoGradeServices = .live
    ) {
        self.paths = paths
        self.settingsStore = settingsStore
        let sc = settingsController ?? SettingsController(store: settingsStore)
        self.settingsController = sc
        self.sidecarStore = sidecarStore ?? SidecarStore()
        let s = sc.settings
        let resolvedTaste = tasteStore ?? TasteProfileStore(paths: paths)
        self.autoGrade = AutoGradeStore(settings: s, tasteStore: resolvedTaste, services: autoGradeServices)
        self.export = RollExportStore(settings: s)
        withoutSideEffects(restoringEdits: true, applyingInferredSelection: true) {
            self.film = s.filmKind
            self.format = s.frameFormat
            self.engine = Self.sanitizedEngine(s.colorEngine, film: s.filmKind, repoRoot: paths.resourceRoot)
            self.printLut = s.printLut
            self.useICE = s.lastIce
        }
        RollEngine.prewarmFrontierAssetsIfPresent(repoRoot: paths.resourceRoot)
        VisionFeaturePrintProvider.install()
        self.sidecarStore.onWriteError = { [weak self] url, section, error in
            let msg = Self.formatSidecarWriteError(url: url, section: section, error: error)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.openedURL?.standardizedFileURL == url.standardizedFileURL {
                    self.lastError = msg
                }
            }
        }
    }

    nonisolated static func formatSidecarWriteError(url: URL, section: SidecarSection, error: Error) -> String {
        let name = url.lastPathComponent
        if let sidecarError = error as? SidecarError {
            switch sidecarError {
            case .newerVersion(_, let fileVersion, let supported):
                return "Edits for \(name) (\(section.key)) were not saved: refused to overwrite a newer-version sidecar (v\(fileVersion), this build supports v\(supported))."
            case .invalidFormat(let detail):
                return "Edits for \(name) (\(section.key)) were not saved: sidecar is corrupt or invalid (\(detail))."
            case .io(let detail):
                return "Failed to save \(section.key) for \(name): \(detail)"
            }
        }
        return "Failed to save \(section.key) for \(name): \(error.localizedDescription)"
    }

    public func clearTempDirAsync(full: Bool = true) {
        let tempDir = paths.tempDir
        rollJobQueue.async {
            AppPaths.clearTempDir(tempDir, full: full)
        }
    }

    var resolvedWorkDir: URL {
        workDirProvider?() ?? settingsController.settings.resolvedWorkDir
    }

    public var rollContainerFolder: URL? {
        rollSource?.containerFolder(in: resolvedWorkDir)
    }

    nonisolated static func sanitizeOrderSlug(_ rawName: String) -> String {
        let sanitizedScalars = rawName.unicodeScalars.map { scalar -> UnicodeScalar in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == " " || scalar == "-" || scalar == "_" || scalar == "." {
                return scalar
            }
            return "_"
        }
        var slug = String(String.UnicodeScalarView(sanitizedScalars))
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n\r"))
        if slug.count > 64 {
            slug = String(slug.prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n\r"))
        }
        return slug
    }

    nonisolated public static func defaultOrderSlug(for url: URL, isPlanar: Bool, workDir: URL? = nil) -> String {
        let source: RollSource = isPlanar ? .planarFolder(url) : .rawFile(url)
        return source.defaultOrderSlug(workDir: workDir)
    }


    func resetUndoHistory() {
        frameHistory.clear()
        adjustHistory.clear()
        continuousEditDepth = 0
        pendingContinuousAdjustSnapshot = nil
        lastNudgeUndoField = nil
        lastNudgeUndoSelection = []
        lastNudgeUndoTime = nil
        syncUndoAvailability()
    }

    func syncUndoAvailability() {
        canUndoFrames = frameHistory.canUndo
        canRedoFrames = frameHistory.canRedo
        canUndoAdjust = adjustHistory.canUndo
        canRedoAdjust = adjustHistory.canRedo
    }

    func scheduleSidecarEditsSave() {
        guard !isRestoringEdits, meta != nil, let url = rollSource?.sidecarRawURL else { return }
        let filmOvr = dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let isoOvr = dxIsoOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultOrient = Orient()
        let autoOrientedFlags: [Bool] = boxes.indices.map { idx in
            if autoGrade.runtime.hasAutoOrientedBox(boxes[idx].id) { return true }
            if frameEdits.indices.contains(idx), frameEdits[idx].orient != defaultOrient { return true }
            return false
        }
        let payload = PersistedRollEdits(
            colorEngine: engine.rawValue,
            printLut: printLut.rawValue,
            dxFilmOverride: filmOvr.isEmpty ? nil : filmOvr,
            dxIsoOverride: isoOvr.isEmpty ? nil : isoOvr,
            frames: frameEdits,
            autoOrientedFrames: autoOrientedFlags,
            frontierSettings: frontierSettings
        )
        sidecarStore.scheduleEdits(url: url, payload: payload, debounceSeconds: 0.3)
    }

    public func flushPendingSidecarSave() {
        sidecarStore.flushAsync()
    }

    /// Prepares the sidecar store to be flushed synchronously on a quit teardown queue,
    /// committing any uncommitted box edits and cancelling in-flight prescan/export jobs.
    public func prepareSidecarFlushOnQuit() {
        if boxesDirty {
            persistBoxes()
        }
        prescanCancelFlag?.value = true
        exportCancelFlag?.value = true
    }

    /// True while a prescan/reframe job or export job is active.
    public var hasActiveRollJob: Bool {
        isBusy || export.isExporting
    }

    /// Enqueues a barrier onto the serial `rollJobQueue` and waits up to `timeout` seconds.
    /// Returns `true` if all prior roll jobs finished before the deadline, `false` on timeout.
    @discardableResult
    nonisolated public func waitForRollJobs(timeout: TimeInterval = 5.0) -> Bool {
        let sem = DispatchSemaphore(value: 0)
        rollJobQueue.async {
            sem.signal()
        }
        return sem.wait(timeout: .now() + timeout) == .success
    }

    @discardableResult
    public func flushPendingSidecarWritesAndWait(timeout: TimeInterval = 2.0) -> Bool {
        sidecarStore.flushAndWait(timeout: timeout)
    }

    func resetAutoGradeSessionState() {
        labDirectorBeforeImages.removeAll()
        labDirectorCompareEpoch &+= 1
        autoGrade.resetSessionState()
        autoGrade.recordedTasteSessionGen = rollSessionGen
    }

    func remapAutoGradeState(_ oldToNew: [Int: Int]) {
        autoGrade.remapIndices(oldToNew)
        var newBefore: [Int: CGImage] = [:]
        for (oldIdx, img) in labDirectorBeforeImages {
            if let ni = oldToNew[oldIdx] {
                newBefore[ni] = img
            }
        }
        labDirectorBeforeImages = newBefore
        if newBefore.isEmpty {
            autoGrade.hasLabDirectorCompare = false
            autoGrade.isShowingLabDirectorBefore = false
        }
    }

    /// Unified session reset shared by `openRaw`, `openPlanarFolder`, `closeRoll`, and `runPrescan`.
    /// When `preserveRollOptions` is `false` (switching or closing a roll), also flushes pending sidecars,
    /// cancels in-flight jobs, resets user-selected roll options and export state, and updates `rollSource`.
    @discardableResult
    func resetRollState(for source: RollSource?, preserveRollOptions: Bool = false) -> UInt64 {
        rollSessionGen &+= 1
        let sessionGen = rollSessionGen

        if !preserveRollOptions {
            flushPendingSidecarSave()
            prescanCancelFlag?.value = true
            prescanCancelFlag = nil
            exportCancelFlag?.value = true
            exportCancelFlag = nil
        }

        withoutSideEffects(restoringEdits: true, applyingInferredSelection: !preserveRollOptions) {
            if !preserveRollOptions {
                userModifiedFilm = false
                userModifiedFormat = false
                userModifiedEngine = false
                userModifiedPrintLut = false
                printLut = settingsController.settings.printLut
                frontierSettings = FrontierRollSettings()
                engine = Self.sanitizedEngine(engine, film: film, repoRoot: paths.resourceRoot)
                setActivityPhase(.idle)
                rollSource = source
                inferredFilm = nil
                adjustPageStart = 0
                rollEdgeInset = 0
                dxFilmOverride = ""
                dxIsoOverride = ""
            }
            lastError = nil
            meta = nil
            previewStripImage = nil
            boxes = []
            boxesDirty = false
            selectedBoxID = nil
            frameEdits = []
            selectedFrameIndices = []
            primarySelectedFrameIndex = nil
            adjustImages = [:]
            originalAdjustImages = [:]
            showOriginal = false
            previewer = nil
            previewerSignature = nil
            pendingPreviewerRebuild = false
            previewRenderInFlight = false
            dirtyPreviewIndices.removeAll()
            inFlightDirtyIndices.removeAll()
            focusedPreviewRequest = nil
            pendingVisualsRequest = nil
            cancellationTokens.invalidateAll()
            resetAutoGradeSessionState()
            if !preserveRollOptions {
                let defaultOrderName = source?.defaultOrderSlug(workDir: resolvedWorkDir) ?? ""
                export.resetForNewRoll(defaultOrderName: defaultOrderName)
            }
        }
        resetUndoHistory()
        return sessionGen
    }

    public func openRaw(_ url: URL) {
        let source = RollSource.rawFile(url)
        let sessionGen = resetRollState(for: source)

        let scStore = self.sidecarStore
        rollJobQueue.async { [weak self] in
            let resolved = Self.resolveRawSidecarMetadata(url: url, sidecarStore: scStore)
            Task { @MainActor [weak self] in
                guard let self, self.rollSessionGen == sessionGen, self.rollSource == source else { return }
                self.applyResolvedSidecarMetadata(resolved)
                AppLogger.shared.info("openRaw \(url.lastPathComponent) film=\(self.film.name) inferred=\(self.inferredFilm?.name ?? "nil") format=\(self.format.rawValue)", category: "image")
            }
        }
    }

    struct ResolvedRawSidecarMetadata: Sendable {
        let sideFilm: FilmKind?
        let flatFilm: FilmKind?
        let classifiedFilm: FilmKind?
        let resolvedFilm: FilmKind?
        let detectedFilm: FilmKind?
        let sideFmt: FrameFormat?
        let savedEdits: PersistedRollEdits?
    }

    nonisolated static func resolveRawSidecarMetadata(
        url: URL,
        sidecarStore: SidecarStore
    ) -> ResolvedRawSidecarMetadata {
        _ = try? sidecarStore.consolidate(url)
        let snap = sidecarStore.readSnapshot(for: url)
        let sideFilm = snap.string(for: .film).flatMap(FilmKind.init(name:))
        let flatFilm = (snap.dict(for: .flat)?["film"] as? String).flatMap(FilmKind.init(name:))
        let classifiedFilm: FilmKind? = (sideFilm == nil && flatFilm == nil) ? FilmClassifier.inferFilmKindFromRaw(url) : nil
        let resolvedFilm = sideFilm ?? flatFilm ?? classifiedFilm
        let detectedFilm = flatFilm ?? classifiedFilm ?? sideFilm
        let sideFmt = snap.string(for: .format).flatMap(FrameFormat.init(rawValue:))
        let savedEdits = loadPersistedEdits(from: snap)
        return ResolvedRawSidecarMetadata(
            sideFilm: sideFilm,
            flatFilm: flatFilm,
            classifiedFilm: classifiedFilm,
            resolvedFilm: resolvedFilm,
            detectedFilm: detectedFilm,
            sideFmt: sideFmt,
            savedEdits: savedEdits
        )
    }

    func applyResolvedSidecarMetadata(
        _ resolved: ResolvedRawSidecarMetadata,
        respectCapturedFlags: Bool = false,
        userSetFilm: Bool = false,
        userSetFormat: Bool = false,
        userSetEngine: Bool = false,
        userSetPrintLut: Bool = false,
        defaultIce: Bool? = nil,
        applyEdits: Bool = true
    ) {
        withoutSideEffects(restoringEdits: true, applyingInferredSelection: true) {
            if let detectedFilm = resolved.detectedFilm {
                self.inferredFilm = detectedFilm
            }
            let skipFilm = self.userModifiedFilm || (respectCapturedFlags && userSetFilm)
            if !skipFilm, let resolvedFilm = resolved.resolvedFilm {
                self.film = resolvedFilm
                self.useICE = resolvedFilm.defaultICE(userPreference: defaultIce ?? self.settingsController.settings.lastIce)
            }
            let skipFormat = self.userModifiedFormat || (respectCapturedFlags && userSetFormat)
            if !skipFormat, let sideFmt = resolved.sideFmt {
                self.format = sideFmt
            }
            if applyEdits, let savedEdits = resolved.savedEdits {
                let skipEngine = self.userModifiedEngine || (respectCapturedFlags && userSetEngine)
                if !skipEngine, let eng = ColorEngineKind(rawValue: savedEdits.colorEngine) {
                    self.engine = eng
                }
                let skipPrintLut = self.userModifiedPrintLut || (respectCapturedFlags && userSetPrintLut)
                if !skipPrintLut {
                    self.printLut = Self.resolvedPersistedPrintLut(savedEdits.printLut)
                }
                self.frontierSettings = savedEdits.resolvedFrontierSettings
                self.dxFilmOverride = savedEdits.dxFilmOverride ?? ""
                self.dxIsoOverride = savedEdits.dxIsoOverride ?? ""
            }
            self.engine = Self.sanitizedEngine(self.engine, film: self.film, repoRoot: paths.resourceRoot)
        }
    }

    static func resolvedPersistedPrintLut(_ stored: String?) -> PrintLutKind {
        // Legacy sidecars saved before printLut existed were graded on Kodak RA-4.
        // Unknown non-nil strings from future versions fall back gracefully to Modern.
        guard let stored else { return .kodak }
        return PrintLutKind(rawValue: stored) ?? .modern
    }

    static func resolvedFrontierSettings(from saved: PersistedRollEdits) -> FrontierRollSettings {
        saved.resolvedFrontierSettings
    }

    public func openPlanarFolder(_ dir: URL) {
        let files = PlanarFolder.planarFiles(in: dir)
        guard !files.isEmpty else {
            if rollSource == nil {
                lastError = "No planar RAWs found in \(dir.path)"
            }
            AppLogger.shared.warn("openPlanarFolder empty: \(dir.path)", category: "image")
            return
        }
        resetRollState(for: .planarFolder(dir))
        AppLogger.shared.info("openPlanarFolder \(dir.lastPathComponent) (\(files.count) files)", category: "image")
    }

    func buildEnv() -> RollEnv {
        let eepDir = RollEnv.findEepromDir(eepromRoot: paths.eepromDir)
        return RollEnv(repoRoot: paths.resourceRoot, tempDir: paths.tempDir, eepromDir: eepDir)
    }

    nonisolated static func loadPersistedEdits(from snapshot: SidecarSnapshot) -> PersistedRollEdits? {
        guard let rawEdits = snapshot.sections[.edits] else {
            return nil
        }
        guard let dict = rawEdits as? [String: Any] else {
            AppLogger.shared.error("loadPersistedEdits: .edits section is not a JSON object (\(type(of: rawEdits))) for \(snapshot.rawURL.lastPathComponent)", category: "sidecar")
            return nil
        }
        guard JSONSerialization.isValidJSONObject(dict) else {
            AppLogger.shared.error("loadPersistedEdits: .edits section is not a valid JSON object for \(snapshot.rawURL.lastPathComponent)", category: "sidecar")
            return nil
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: dict, options: [])
            return try JSONDecoder().decode(PersistedRollEdits.self, from: data)
        } catch {
            AppLogger.shared.error("loadPersistedEdits: failed to decode .edits for \(snapshot.rawURL.lastPathComponent): \(error.localizedDescription)", category: "sidecar")
            return nil
        }
    }

    nonisolated static func loadCGImageUncached(from url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url),
              let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [
            kCGImageSourceShouldCache: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary)
    }

    public func clearLastError() {
        lastError = nil
    }

    public func currentExportSignature() -> Int {
        var hasher = Hasher()
        hasher.combine(film)
        hasher.combine(engine)
        hasher.combine(printLut)
        hasher.combine(frontierSettings)
        hasher.combine(useICE)
        hasher.combine(dxFilmOverride)
        hasher.combine(dxIsoOverride)
        hasher.combine(export.jpegQuality)
        hasher.combine(boxes.count)
        for b in boxes {
            hasher.combine(b.r0)
            hasher.combine(b.c0)
            hasher.combine(b.r1)
            hasher.combine(b.c1)
        }
        hasher.combine(frameEdits)
        return hasher.finalize()
    }

    public func closeRoll() {
        guard !export.isExporting, !isBusy else { return }
        resetRollState(for: nil)
    }

    public func cancelPrescan() {
        pendingPreviewerRebuild = false
        prescanCancelFlag?.value = true
        if isBusy {
            progressStep = "Cancelling..."
        }
    }

    nonisolated static func restoreSavedBoxes(
        url: URL,
        meta m: RollMeta,
        snapshot: SidecarSnapshot? = nil
    ) -> [FrameBox]? {
        let savedDict = (snapshot != nil) ? snapshot?.dict(for: .crops) : Sidecar.getDict(url, section: .crops)
        guard let saved = savedDict,
              let savedRows = saved["rows"] as? Int else {
            return nil
        }

        let stripsDict = (snapshot != nil) ? snapshot?.dict(for: .strips) : Sidecar.getDict(url, section: .strips)
        let rowSamples = Flat.flatRowLayout(url)?.0
            ?? (stripsDict?["row_samples"] as? Int)
            ?? (m.ir ? m.cols * 4 : m.cols * 3)
        let fileRows: Int = {
            if rowSamples > 0,
               let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size > 0 {
                return size / (2 * rowSamples)
            }
            return savedRows
        }()

        func resolveRowMap() -> RowMap? {
            guard savedRows != m.rows else { return nil }
            if let moved = Strips.planForRaw(url, rows: fileRows, rowSamples: rowSamples)?.moved,
               savedRows == moved.oldRows {
                return moved
            }
            if savedRows != fileRows,
               let moved = Strips.planForRaw(url, rows: savedRows, rowSamples: rowSamples)?.moved,
               savedRows == moved.oldRows {
                return moved
            }
            return nil
        }

        if let arr = saved["boxes"] as? [[Int]], !arr.isEmpty,
           saved["cols"] as? Int == m.cols {
            if savedRows == m.rows {
                let restored: [FrameBox] = arr.compactMap { b in
                    guard b.count == 4 else { return nil }
                    let (r0, c0, r1, c1) = (b[0], b[1], b[2], b[3])
                    guard 0 <= r0, r0 < r1, r1 <= m.rows,
                          0 <= c0, c0 < c1, c1 <= m.cols else { return nil }
                    return FrameBox(r0: r0, c0: c0, r1: r1, c1: c1)
                }
                if !restored.isEmpty { return restored }
            } else if let moved = resolveRowMap() {
                let restored: [FrameBox] = arr.compactMap { b in
                    guard b.count == 4 else { return nil }
                    let (oldR0, c0, oldR1, c1) = (b[0], b[1], b[2], b[3])
                    guard 0 <= oldR0, oldR0 < oldR1, oldR1 <= savedRows,
                          0 <= c0, c0 < c1, c1 <= m.cols else { return nil }
                    let r0 = max(0, min(m.rows - 1, moved.map(oldR0)))
                    let r1 = min(m.rows, moved.map(oldR1 - 1) + 1)
                    guard r0 < r1 else { return nil }
                    return FrameBox(r0: r0, c0: c0, r1: r1, c1: c1)
                }
                if !restored.isEmpty { return restored }
            }
        }

        // Legacy crops format: {"rows": Int, "centres": [Int], "widths": [Int]}
        if let centres = saved["centres"] as? [Int],
           let widths = saved["widths"] as? [Int],
           !centres.isEmpty, centres.count == widths.count {
            if savedRows == m.rows {
                let restored: [FrameBox] = zip(centres, widths).compactMap { centre, width in
                    guard width > 0 else { return nil }
                    let r0 = max(0, centre - width / 2)
                    let r1 = min(m.rows, r0 + width)
                    guard 0 <= r0, r0 < r1, r1 <= m.rows else { return nil }
                    return FrameBox(r0: r0, c0: 0, r1: r1, c1: m.cols)
                }
                if !restored.isEmpty { return restored }
            } else if let moved = resolveRowMap() {
                let restored: [FrameBox] = zip(centres, widths).compactMap { centre, width in
                    guard width > 0 else { return nil }
                    let oldR0 = max(0, min(savedRows - 1, centre - width / 2))
                    let oldR1 = min(savedRows, oldR0 + width)
                    guard oldR1 > oldR0 else { return nil }
                    let r0 = max(0, min(m.rows - 1, moved.map(oldR0)))
                    let r1 = min(m.rows, moved.map(oldR1 - 1) + 1)
                    guard r0 < r1 else { return nil }
                    return FrameBox(r0: r0, c0: 0, r1: r1, c1: m.cols)
                }
                if !restored.isEmpty { return restored }
            }
        }

        return nil
    }

    func restoreEditsAfterPrescan(_ savedEdits: PersistedRollEdits?) {
        withoutSideEffects(restoringEdits: true, applyingInferredSelection: true) {
            if let saved = savedEdits {
                if !userModifiedEngine, let eng = ColorEngineKind(rawValue: saved.colorEngine) {
                    engine = eng
                }
                if !userModifiedPrintLut {
                    printLut = Self.resolvedPersistedPrintLut(saved.printLut)
                }
                frontierSettings = saved.resolvedFrontierSettings
                dxFilmOverride = saved.dxFilmOverride ?? ""
                dxIsoOverride = saved.dxIsoOverride ?? ""
                frameEdits = Self.resizedEdits(saved.frames, toCount: boxes.count)
                let restoredCount = min(saved.frames.count, boxes.count)
                if restoredCount > 0 {
                    let defaultOrient = Orient()
                    let orientedBoxIDs: [UUID]
                    if let savedFlags = saved.autoOrientedFrames {
                        orientedBoxIDs = (0..<restoredCount).compactMap { idx in
                            let flagged = idx < savedFlags.count && savedFlags[idx]
                            let nonDefaultOrient = frameEdits[idx].orient != defaultOrient
                            return (flagged || nonDefaultOrient) ? boxes[idx].id : nil
                        }
                    } else {
                        // Legacy sidecar saved before autoOrientedFrames existed:
                        // treat all restored frames as already orientation-settled so reloading
                        // a previously edited scan never re-runs auto-orient and undoes manual
                        // rotations (including rotations back to 0°).
                        orientedBoxIDs = (0..<restoredCount).map { boxes[$0].id }
                    }
                    autoGrade.runtime.markAutoOrientedBoxes(orientedBoxIDs)
                }
            } else {
                frontierSettings = FrontierRollSettings()
                frameEdits = (0..<boxes.count).map { _ in FrameEdit() }
            }
            engine = Self.sanitizedEngine(engine, film: film, repoRoot: paths.resourceRoot)
            selectedFrameIndices = boxes.isEmpty ? [] : [0]
            primarySelectedFrameIndex = boxes.isEmpty ? nil : 0
            originalAdjustImages = [:]
            _ = cancellationTokens.original.next()
            resetUndoHistory()
        }
    }

    static func resizedEdits(_ edits: [FrameEdit], toCount count: Int) -> [FrameEdit] {
        if edits.count == count { return edits }
        if edits.count > count { return Array(edits.prefix(count)) }
        var out = edits
        out.append(contentsOf: repeatElement(FrameEdit(), count: count - edits.count))
        return out
    }


    // MARK: - Auto Grade (V2 Pooled + Closed-Loop Analysis)

    func resolveAutoGradeEngine(
        isGrey: Bool? = nil,
        isSlide: Bool? = nil,
        engineKind: ColorEngineKind? = nil,
        printLut: PrintLutKind? = nil,
        frontierProDITone: Bool? = nil,
        frontierLook: FrontierLook? = nil
    ) -> any AutoGradeEngine {
        AutoGradeEngines.resolve(
            isGrey: isGrey ?? film.isGrey,
            isSlide: isSlide ?? (film == .slide),
            engineKind: engineKind ?? engine,
            printLut: printLut ?? self.printLut,
            frontierProDITone: frontierProDITone ?? autoGrade.frontierProDITone,
            frontierLook: frontierLook ?? frontierSettings.look
        )
    }

    public func applyAutoGradeResults(_ grades: [Int: AutoGrade.Result]) {
        guard !grades.isEmpty else { return }
        let autoEngine = resolveAutoGradeEngine()
        var edits = frameEdits
        var editsChanged = false
        var dirtyIndices: Set<Int> = []
        let preSnapshot = (continuousEditDepth == 0) ? currentAdjustSnapshot() : nil

        for (idx, grade) in grades where edits.indices.contains(idx) {
            let old = edits[idx]
            var next = old
            autoEngine.apply(grade: grade, scope: .all, to: &next.adjust, bwGrade: nil)
            // Preserve sharpness, tone, orient, and skip untouched (Frontier sanitizes clahe to 0).
            if next != old {
                edits[idx] = next
                editsChanged = true
                dirtyIndices.insert(idx)
            }
        }

        if showOriginal {
            setShowOriginal(false)
        }
        if editsChanged {
            if let preSnapshot {
                pushAdjustUndo(preSnapshot)
            }
            frameEdits = edits
            refreshEditedPreviews(editedIndices: dirtyIndices)
        }
    }


    public func applyMockState(
        openedURL: URL?,
        isPlanarRoll: Bool = false,
        inferredFilm: FilmKind? = nil,
        meta: RollMeta?,
        previewStripImage: CGImage?,
        boxes: [FrameBox],
        frameEdits: [FrameEdit],
        adjustImages: [Int: CGImage],
        originalAdjustImages: [Int: CGImage] = [:],
        exportedFrames: [FrameFiles] = [],
        exportedOrderDir: URL? = nil,
        contactSheetURL: URL? = nil,
        contactSheetImage: CGImage? = nil,
        lastError: String? = nil
    ) {
        withoutSideEffects(restoringEdits: true) {
            self.rollSource = openedURL.map { isPlanarRoll ? .planarFolder($0) : .rawFile($0) }
            self.inferredFilm = inferredFilm
            self.meta = meta
            self.previewStripImage = previewStripImage
            self.boxes = boxes
            self.selectedBoxID = boxes.first?.id
            self.frameEdits = frameEdits
            self.selectedFrameIndices = boxes.isEmpty ? [] : [0]
            self.primarySelectedFrameIndex = boxes.isEmpty ? nil : 0
            self.adjustImages = adjustImages
            self.highResOriginalIndices.removeAll()
            self.originalAdjustImages = originalAdjustImages
            self.showOriginal = false
            self.lastError = lastError
            self.export.exportedFrames = exportedFrames
            self.export.exportedOrderDir = exportedOrderDir
            self.export.contactSheetURL = contactSheetURL
            if let contactSheetImage {
                self.export.contactSheetImage = contactSheetImage
            } else if let cs = contactSheetURL,
                      let src = CGImageSourceCreateWithURL(cs as CFURL, nil) {
                self.export.contactSheetImage = CGImageSourceCreateImageAtIndex(src, 0, nil)
            } else {
                self.export.contactSheetImage = nil
            }
            self.previewerSignature = currentPreviewSignature()
            self.dirtyPreviewIndices.removeAll()
            self.inFlightDirtyIndices.removeAll()
            self.focusedPreviewRequest = nil
            self.pendingVisualsRequest = nil
            self.cancellationTokens.invalidateAll()
        }
        resetUndoHistory()
    }
}
