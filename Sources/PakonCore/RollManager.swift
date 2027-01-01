import Foundation
import CoreGraphics
import ImageIO
import Combine
import PakonProto
@preconcurrency import PakonImage
import PakonImageVision
import PakonImageLabDirector
import PakonScan
import PakonSidecar

public struct FrameEdit: Codable, Equatable, Sendable {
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
    public var frontierLook: String?

    public init(
        colorEngine: String = ColorEngineKind.psi3.rawValue,
        printLut: String? = nil,
        dxFilmOverride: String? = nil,
        dxIsoOverride: String? = nil,
        frames: [FrameEdit] = [],
        autoOrientedFrames: [Bool]? = nil,
        frontierFaceDetector: Bool? = nil,
        frontierUnderOver: String? = nil,
        frontierLook: String? = nil
    ) {
        self.colorEngine = colorEngine
        self.printLut = printLut
        self.dxFilmOverride = dxFilmOverride
        self.dxIsoOverride = dxIsoOverride
        self.frames = frames
        self.autoOrientedFrames = autoOrientedFrames
        self.frontierFaceDetector = frontierFaceDetector
        self.frontierUnderOver = frontierUnderOver
        self.frontierLook = frontierLook
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.colorEngine = (try? c.decodeIfPresent(String.self, forKey: .colorEngine)) ?? ColorEngineKind.psi3.rawValue
        self.printLut = (try? c.decodeIfPresent(String.self, forKey: .printLut)) ?? nil
        self.dxFilmOverride = (try? c.decodeIfPresent(String.self, forKey: .dxFilmOverride)) ?? nil
        self.dxIsoOverride = (try? c.decodeIfPresent(String.self, forKey: .dxIsoOverride)) ?? nil
        self.frontierFaceDetector = try? c.decodeIfPresent(Bool.self, forKey: .frontierFaceDetector)
        self.frontierUnderOver = try? c.decodeIfPresent(String.self, forKey: .frontierUnderOver)
        self.frontierLook = try? c.decodeIfPresent(String.self, forKey: .frontierLook)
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

final class PreviewGenCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        value &+= 1
        return value
    }

    func current() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class WorkIndexCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var nextIndex: Int = 0
    private let count: Int

    init(count: Int) {
        self.count = count
    }

    func next() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard nextIndex < count else { return nil }
        let idx = nextIndex
        nextIndex += 1
        return idx
    }
}

final class TileBatchStreamer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [Int: CGImage] = [:]
    private var lastFlushTime: CFAbsoluteTime
    private let minInterval: CFAbsoluteTime
    private let onFlush: @Sendable ([Int: CGImage]) -> Void

    init(minInterval: CFAbsoluteTime = 0.06, onFlush: @escaping @Sendable ([Int: CGImage]) -> Void) {
        self.lastFlushTime = CFAbsoluteTimeGetCurrent()
        self.minInterval = minInterval
        self.onFlush = onFlush
    }

    func record(_ index: Int, image: CGImage, forceFlush: Bool = false) {
        var batch: [Int: CGImage]?
        lock.lock()
        pending[index] = image
        let now = CFAbsoluteTimeGetCurrent()
        if forceFlush || (now - lastFlushTime) >= minInterval {
            batch = pending
            pending.removeAll(keepingCapacity: true)
            lastFlushTime = now
        }
        lock.unlock()
        if let batch, !batch.isEmpty {
            onFlush(batch)
        }
    }

    func flush() {
        lock.lock()
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        lastFlushTime = CFAbsoluteTimeGetCurrent()
        lock.unlock()
        if !batch.isEmpty {
            onFlush(batch)
        }
    }
}

@MainActor
public final class RollManager: ObservableObject {
    static let maxUndoDepth = 50

    @Published public var openedURL: URL?
    @Published public var isPlanarRoll: Bool = false
    @Published public var film: FilmKind = .c41 {
        didSet {
            if !isApplyingInferredSelection {
                userModifiedFilm = true
            }
        }
    }
    @Published public var inferredFilm: FilmKind?
    @Published public var format: FrameFormat = .full {
        didSet {
            if !isApplyingInferredSelection {
                userModifiedFormat = true
            }
        }
    }
    @Published public var engine: ColorEngineKind = .psi3 {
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
    @Published public internal(set) var printLut: PrintLutKind = .modern {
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
    @Published public var frontierSettings: FrontierRollSettings = FrontierRollSettings() {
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

    nonisolated static func sanitizedEngine(_ candidate: ColorEngineKind, film: FilmKind, repoRoot: URL) -> ColorEngineKind {
        guard candidate == .frontier else { return candidate }
        if film == .c41 && RollEngine.isFrontierAvailable(repoRoot: repoRoot) {
            return .frontier
        }
        return .psi3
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

        isRestoringEdits = true
        isApplyingInferredSelection = true
        isApplyingUndoRedo = true
        userModifiedEngine = true
        engine = target
        frontierSettings = FrontierRollSettings()
        frameEdits = resetEdits
        isApplyingUndoRedo = false
        isApplyingInferredSelection = false
        isRestoringEdits = false

        previewer = nil
        previewerSignature = nil
        adjustImages = [:]
        originalAdjustImages = [:]
        dirtyPreviewIndices.removeAll()
        inFlightDirtyIndices.removeAll()
        focusedPreviewRequest = nil
        _ = previewGen.next()
        _ = previewDiscardGen.next()
        _ = originalGen.next()
        scheduleSidecarEditsSave()
        ensurePreviewerReady()
    }
    @Published public var useICE: Bool = true {
        didSet {
            if useICE != oldValue && !isRestoringEdits && previewer != nil {
                originalAdjustImages = [:]
                _ = originalGen.next()
                refreshAllPreviews()
                if showOriginal {
                    ensureOriginalPreviewsLoaded()
                }
            }
        }
    }

    // Tab-persistent UI state
    @Published public var adjustViewMode: AdjustViewMode = .roll
    @Published public var adjustPageStart: Int = 0


    public var effectivePreviewICE: Bool {
        useICE && (meta?.ir == true) && film != .bw
    }
    @Published public var showClippingOverlay: Bool = false
    @Published public var dxFilmOverride: String = "" {
        didSet {
            if dxFilmOverride != oldValue && !isRestoringEdits {
                scheduleSidecarEditsSave()
            }
        }
    }
    @Published public var dxIsoOverride: String = "" {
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
    @Published public var rollEdgeInset: Int = 0

    @Published public internal(set) var isBusy: Bool = false
    @Published public internal(set) var busyTitle: String = "PRESCAN / PROCESSING"
    @Published public internal(set) var progressStep: String = ""
    @Published public internal(set) var progressFraction: Double = 0.0
    @Published public internal(set) var lastError: String?

    @Published public internal(set) var meta: RollMeta?
    @Published public internal(set) var previewStripImage: CGImage?
    @Published public var boxes: [FrameBox] = []
    @Published public var selectedBoxID: UUID? {
        didSet {
            guard !isSyncingBoxSelection else { return }
            isSyncingBoxSelection = true
            defer { isSyncingBoxSelection = false }
            selectedBoxIndex = selectedBoxID.flatMap { sid in boxes.firstIndex(where: { $0.id == sid }) }
        }
    }
    @Published public var selectedBoxIndex: Int? {
        didSet {
            guard !isSyncingBoxSelection else { return }
            isSyncingBoxSelection = true
            defer { isSyncingBoxSelection = false }
            if let idx = selectedBoxIndex, boxes.indices.contains(idx) {
                selectedBoxID = boxes[idx].id
            } else {
                selectedBoxID = nil
            }
        }
    }

    @Published public var frameEdits: [FrameEdit] = [] {
        didSet {
            if !isRestoringEdits {
                scheduleSidecarEditsSave()
            }
        }
    }
    @Published public var selectedFrameIndices: Set<Int> = []
    @Published public var primarySelectedFrameIndex: Int?
    @Published public internal(set) var adjustImages: [Int: CGImage] = [:] {
        didSet {
            syncImageRevisions(old: oldValue, new: adjustImages)
        }
    }
    @Published public internal(set) var originalAdjustImages: [Int: CGImage] = [:] {
        didSet {
            if originalAdjustImages.isEmpty {
                highResOriginalIndices.removeAll()
            } else if !highResOriginalIndices.isEmpty {
                highResOriginalIndices = highResOriginalIndices.filter { originalAdjustImages[$0] != nil }
            }
            syncImageRevisions(old: oldValue, new: originalAdjustImages)
        }
    }
    @Published public internal(set) var imageRevisions: [Int: UInt64] = [:]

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
    @Published public var showOriginal: Bool = false

    @Published public internal(set) var canUndoFrames: Bool = false
    @Published public internal(set) var canRedoFrames: Bool = false
    @Published public internal(set) var canUndoAdjust: Bool = false
    @Published public internal(set) var canRedoAdjust: Bool = false
    @Published public internal(set) var copiedGrade: GradeClipboard?

    public var hasCopiedGrade: Bool { copiedGrade != nil }

    @Published public internal(set) var hasPreviewer: Bool = false

    public var canAutoGrade: Bool {
        !autoGrade.isAutoGrading && !isBusy && hasPreviewer && !boxes.isEmpty && !selectedFrameIndices.isEmpty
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
    public var workDirProvider: (() -> URL)?
    public var onExportComplete: (() -> Void)?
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

    var rollSessionGen: UInt64 = 0
    var userModifiedFilm: Bool = false
    var userModifiedFormat: Bool = false
    var userModifiedEngine: Bool = false
    var userModifiedPrintLut: Bool = false
    var isApplyingInferredSelection: Bool = false
    var isRestoringEdits: Bool = false
    var isApplyingUndoRedo: Bool = false
    var isSyncingBoxSelection: Bool = false

    var frameUndoStack: [FrameUndoSnapshot] = []
    var frameRedoStack: [FrameUndoSnapshot] = []
    var adjustUndoStack: [AdjustUndoSnapshot] = []
    var adjustRedoStack: [AdjustUndoSnapshot] = []
    var continuousEditDepth: Int = 0
    var pendingContinuousAdjustSnapshot: AdjustUndoSnapshot?
    var lastNudgeUndoField: AdjustField?
    var lastNudgeUndoSelection: Set<Int> = []
    var lastNudgeUndoTime: Date?
    var labDirectorBeforeImages: [Int: CGImage] = [:]
    var labDirectorCompareEpoch: UInt64 = 0
    var adjustUndoEpoch: UInt64 = 0

    var prescanCancelFlag: AtomicFlag?
    var exportCancelFlag: AtomicFlag?

    public var previewer: (any RollPreviewing)? {
        didSet {
            let available = previewer != nil
            if hasPreviewer != available {
                hasPreviewer = available
            }
            if previewer !== oldValue {
                _ = previewDiscardGen.next()
                _ = autoGradeGen.next()
                if autoGrade.isAutoGrading {
                    autoGrade.isAutoGrading = false
                }
            }
        }
    }
    var previewerSignature: String?
    let previewGen = PreviewGenCounter()
    let previewDiscardGen = PreviewGenCounter()
    let originalGen = PreviewGenCounter()
    let visualsGen = PreviewGenCounter()
    let loupeGen = PreviewGenCounter()
    let eyedropperGen = PreviewGenCounter()
    var previewRenderInFlight: Bool = false
    var dirtyPreviewIndices: Set<Int> = []
    var inFlightDirtyIndices: Set<Int> = []
    var highResOriginalIndices: Set<Int> = []
    var focusedPreviewRequest: FocusedPreviewRequest?
    var visualsInFlight: Bool = false
    var pendingVisualsRequest: PendingVisualsRequest?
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
        self.isApplyingInferredSelection = true
        self.isRestoringEdits = true
        self.film = s.filmKind
        self.format = s.frameFormat
        self.engine = Self.sanitizedEngine(s.colorEngine, film: s.filmKind, repoRoot: paths.resourceRoot)
        self.printLut = s.printLut
        self.useICE = s.lastIce
        self.isApplyingInferredSelection = false
        self.isRestoringEdits = false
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
        guard let url = openedURL else { return nil }
        let workDir = resolvedWorkDir
        if isPlanarRoll {
            return WorkDirPaths.nestedRollFolder(for: url.appendingPathComponent("placeholder.raw"), in: workDir)
        }
        return WorkDirPaths.nestedRollFolder(for: url, in: workDir)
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

    public static func defaultOrderSlug(for url: URL, isPlanar: Bool, workDir: URL? = nil) -> String {
        let rawName: String
        if isPlanar {
            rawName = url.lastPathComponent
        } else if let workDir, let folder = WorkDirPaths.nestedRollFolder(for: url, in: workDir) {
            rawName = folder.lastPathComponent
        } else {
            rawName = url.deletingPathExtension().lastPathComponent
        }
        let slug = sanitizeOrderSlug(rawName)
        guard !slug.isEmpty, (try? OrderManager.validateCustomName(slug)) != nil else {
            return ""
        }
        return slug
    }


    func resetUndoHistory() {
        frameUndoStack.removeAll()
        frameRedoStack.removeAll()
        adjustUndoStack.removeAll()
        adjustRedoStack.removeAll()
        continuousEditDepth = 0
        pendingContinuousAdjustSnapshot = nil
        lastNudgeUndoField = nil
        lastNudgeUndoSelection = []
        lastNudgeUndoTime = nil
        syncUndoAvailability()
    }

    func syncUndoAvailability() {
        canUndoFrames = !frameUndoStack.isEmpty
        canRedoFrames = !frameRedoStack.isEmpty
        canUndoAdjust = !adjustUndoStack.isEmpty
        canRedoAdjust = !adjustRedoStack.isEmpty
    }

    func scheduleSidecarEditsSave() {
        guard !isRestoringEdits, !isPlanarRoll, meta != nil, let url = openedURL else { return }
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
            frontierFaceDetector: frontierSettings.faceDetector,
            frontierUnderOver: frontierSettings.underOver.rawValue,
            frontierLook: frontierSettings.look.rawValue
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

    public func openRaw(_ url: URL) {
        labDirectorBeforeImages.removeAll()
        flushPendingSidecarSave()
        prescanCancelFlag?.value = true
        prescanCancelFlag = nil
        exportCancelFlag?.value = true
        exportCancelFlag = nil
        rollSessionGen &+= 1
        let sessionGen = rollSessionGen
        isRestoringEdits = true
        isApplyingInferredSelection = true
        userModifiedFilm = false
        userModifiedFormat = false
        userModifiedEngine = false
        userModifiedPrintLut = false
        printLut = settingsController.settings.printLut
        frontierSettings = FrontierRollSettings()
        engine = Self.sanitizedEngine(engine, film: film, repoRoot: paths.resourceRoot)
        isApplyingInferredSelection = false
        isBusy = false
        busyTitle = "PRESCAN / PROCESSING"
        lastError = nil
        openedURL = url
        isPlanarRoll = false
        inferredFilm = nil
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
        adjustPageStart = 0
        rollEdgeInset = 0
        dxFilmOverride = ""
        dxIsoOverride = ""
        let workDir = resolvedWorkDir
        previewer = nil
        previewerSignature = nil
        previewRenderInFlight = false
        dirtyPreviewIndices.removeAll()
        inFlightDirtyIndices.removeAll()
        focusedPreviewRequest = nil
        _ = previewGen.next()
        _ = previewDiscardGen.next()
        _ = originalGen.next()
        cancelActiveVisuals()
        _ = loupeGen.next()
        _ = eyedropperGen.next()
        resetAutoGradeSessionState()
        export.resetForNewRoll(defaultOrderName: Self.defaultOrderSlug(for: url, isPlanar: false, workDir: workDir))
        isRestoringEdits = false
        resetUndoHistory()

        let expectedURL = url
        let scStore = self.sidecarStore
        rollJobQueue.async { [weak self] in
            let resolved = Self.resolveRawSidecarMetadata(url: url, sidecarStore: scStore)
            Task { @MainActor [weak self] in
                guard let self, self.rollSessionGen == sessionGen, self.openedURL == expectedURL else { return }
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
        isApplyingInferredSelection = true
        isRestoringEdits = true
        defer {
            isApplyingInferredSelection = false
            isRestoringEdits = false
        }
        if let detectedFilm = resolved.detectedFilm {
            self.inferredFilm = detectedFilm
        }
        let skipFilm = self.userModifiedFilm || (respectCapturedFlags && userSetFilm)
        if !skipFilm, let resolvedFilm = resolved.resolvedFilm {
            self.film = resolvedFilm
            if resolvedFilm == .bw {
                self.useICE = false
            } else if resolvedFilm == .bwc41 {
                self.useICE = true
            } else {
                self.useICE = defaultIce ?? self.settingsController.settings.lastIce
            }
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
            self.frontierSettings = FrontierRollSettings(
                faceDetector: savedEdits.frontierFaceDetector ?? true,
                underOver: savedEdits.frontierUnderOver.flatMap(FrontierUnderOverLevel.init(rawValue:)) ?? .normal,
                look: savedEdits.frontierLook.flatMap(FrontierLook.init(rawValue:)) ?? .standard
            )
            self.dxFilmOverride = savedEdits.dxFilmOverride ?? ""
            self.dxIsoOverride = savedEdits.dxIsoOverride ?? ""
        }
        self.engine = Self.sanitizedEngine(self.engine, film: self.film, repoRoot: paths.resourceRoot)
    }

    static func resolvedPersistedPrintLut(_ stored: String?) -> PrintLutKind {
        // Legacy sidecars saved before printLut existed were graded on Kodak RA-4.
        // Unknown non-nil strings from future versions fall back gracefully to Modern.
        guard let stored else { return .kodak }
        return PrintLutKind(rawValue: stored) ?? .modern
    }

    public func openPlanarFolder(_ dir: URL) {
        let files = PlanarFolder.planarFiles(in: dir)
        guard !files.isEmpty else {
            if openedURL == nil {
                lastError = "No planar RAWs found in \(dir.path)"
            }
            AppLogger.shared.warn("openPlanarFolder empty: \(dir.path)", category: "image")
            return
        }
        flushPendingSidecarSave()
        labDirectorBeforeImages.removeAll()
        lastError = nil
        prescanCancelFlag?.value = true
        prescanCancelFlag = nil
        exportCancelFlag?.value = true
        exportCancelFlag = nil
        rollSessionGen &+= 1
        isRestoringEdits = true
        isApplyingInferredSelection = true
        userModifiedFilm = false
        userModifiedFormat = false
        userModifiedEngine = false
        userModifiedPrintLut = false
        printLut = settingsController.settings.printLut
        frontierSettings = FrontierRollSettings()
        engine = Self.sanitizedEngine(engine, film: film, repoRoot: paths.resourceRoot)
        isApplyingInferredSelection = false
        isBusy = false
        busyTitle = "PRESCAN / PROCESSING"
        openedURL = dir
        isPlanarRoll = true
        inferredFilm = nil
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
        adjustPageStart = 0
        rollEdgeInset = 0
        dxFilmOverride = ""
        dxIsoOverride = ""
        let workDir = resolvedWorkDir
        previewer = nil
        previewerSignature = nil
        previewRenderInFlight = false
        dirtyPreviewIndices.removeAll()
        inFlightDirtyIndices.removeAll()
        focusedPreviewRequest = nil
        _ = previewGen.next()
        _ = previewDiscardGen.next()
        _ = originalGen.next()
        cancelActiveVisuals()
        _ = loupeGen.next()
        _ = eyedropperGen.next()
        resetAutoGradeSessionState()
        export.resetForNewRoll(defaultOrderName: Self.defaultOrderSlug(for: dir, isPlanar: true, workDir: workDir))
        isRestoringEdits = false
        resetUndoHistory()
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
        hasher.combine(film.name)
        hasher.combine(engine.rawValue)
        hasher.combine(printLut.rawValue)
        hasher.combine(frontierSettings.faceDetector)
        hasher.combine(frontierSettings.underOver.rawValue)
        hasher.combine(frontierSettings.look.rawValue)
        hasher.combine(useICE)
        hasher.combine(dxFilmOverride)
        hasher.combine(dxIsoOverride)
        hasher.combine(export.jpegQuality)
        hasher.combine(boxes.count)
        for b in boxes {
            hasher.combine(b.r0); hasher.combine(b.c0); hasher.combine(b.r1); hasher.combine(b.c1)
        }
        hasher.combine(frameEdits.count)
        for e in frameEdits {
            hasher.combine(e.skip)
            hasher.combine(e.orient.rotate); hasher.combine(e.orient.flipH); hasher.combine(e.orient.flipV)
            hasher.combine(e.adjust.red); hasher.combine(e.adjust.green); hasher.combine(e.adjust.blue)
            hasher.combine(e.adjust.brightness); hasher.combine(e.adjust.contrast); hasher.combine(e.adjust.saturation)
            hasher.combine(e.adjust.lights); hasher.combine(e.adjust.darks)
            hasher.combine(e.adjust.whites); hasher.combine(e.adjust.blacks)
            hasher.combine(e.adjust.sharpness)
            hasher.combine(e.adjust.clahe)
            hasher.combine(e.adjust.highlightRed); hasher.combine(e.adjust.highlightGreen); hasher.combine(e.adjust.highlightBlue)
            hasher.combine(e.adjust.shadowRed); hasher.combine(e.adjust.shadowGreen); hasher.combine(e.adjust.shadowBlue)
            hasher.combine(e.adjust.frontierHighlights); hasher.combine(e.adjust.frontierShadows)
            hasher.combine(e.adjust.frontierShadowSlope); hasher.combine(e.adjust.frontierMidtoneSlope); hasher.combine(e.adjust.frontierHighlightSlope)
        }
        return hasher.finalize()
    }

    public func closeRoll() {
        labDirectorBeforeImages.removeAll()
        guard !export.isExporting, !isBusy else { return }
        flushPendingSidecarSave()
        prescanCancelFlag?.value = true
        prescanCancelFlag = nil
        rollSessionGen &+= 1
        isRestoringEdits = true
        isApplyingInferredSelection = true
        userModifiedFilm = false
        userModifiedFormat = false
        userModifiedEngine = false
        userModifiedPrintLut = false
        printLut = settingsController.settings.printLut
        frontierSettings = FrontierRollSettings()
        engine = Self.sanitizedEngine(engine, film: film, repoRoot: paths.resourceRoot)
        isApplyingInferredSelection = false
        openedURL = nil
        isPlanarRoll = false
        inferredFilm = nil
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
        adjustPageStart = 0
        rollEdgeInset = 0
        dxFilmOverride = ""
        dxIsoOverride = ""
        lastError = nil
        previewer = nil
        previewerSignature = nil
        previewRenderInFlight = false
        dirtyPreviewIndices.removeAll()
        inFlightDirtyIndices.removeAll()
        focusedPreviewRequest = nil
        _ = previewGen.next()
        _ = previewDiscardGen.next()
        _ = originalGen.next()
        cancelActiveVisuals()
        _ = loupeGen.next()
        _ = eyedropperGen.next()
        resetAutoGradeSessionState()
        export.resetForNewRoll(defaultOrderName: "")
        isRestoringEdits = false
        resetUndoHistory()
    }

    public func cancelPrescan() {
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
        isRestoringEdits = true
        isApplyingInferredSelection = true
        defer {
            isRestoringEdits = false
            isApplyingInferredSelection = false
        }
        if let saved = savedEdits {
            if !userModifiedEngine, let eng = ColorEngineKind(rawValue: saved.colorEngine) {
                engine = eng
            }
            if !userModifiedPrintLut {
                printLut = Self.resolvedPersistedPrintLut(saved.printLut)
            }
            frontierSettings = FrontierRollSettings(
                faceDetector: saved.frontierFaceDetector ?? true,
                underOver: saved.frontierUnderOver.flatMap(FrontierUnderOverLevel.init(rawValue:)) ?? .normal,
                look: saved.frontierLook.flatMap(FrontierLook.init(rawValue:)) ?? .standard
            )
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
        _ = originalGen.next()
        resetUndoHistory()
    }

    static func resizedEdits(_ edits: [FrameEdit], toCount count: Int) -> [FrameEdit] {
        if edits.count == count { return edits }
        if edits.count > count { return Array(edits.prefix(count)) }
        var out = edits
        out.append(contentsOf: repeatElement(FrameEdit(), count: count - edits.count))
        return out
    }


    // MARK: - Auto Grade (V2 Pooled + Closed-Loop Analysis)

    public func applyAutoGradeResults(_ grades: [Int: AutoGrade.Result]) {
        guard !grades.isEmpty else { return }
        let isFrontier = (engine == .frontier && !film.isGrey && film != .slide)
        let satRange = isFrontier ? Adjust.frontierSaturationRange : Adjust.saturationRange
        var edits = frameEdits
        var editsChanged = false
        var dirtyIndices: Set<Int> = []
        let preSnapshot = (continuousEditDepth == 0) ? currentAdjustSnapshot() : nil

        for (idx, grade) in grades where edits.indices.contains(idx) {
            let old = edits[idx]
            var next = old
            next.adjust.red = min(max(grade.red, -500), 500)
            next.adjust.green = min(max(grade.green, -500), 500)
            next.adjust.blue = min(max(grade.blue, -500), 500)
            next.adjust.brightness = min(max(grade.brightness, -500), 500)
            next.adjust.contrast = min(max(grade.contrast, -500), 500)
            next.adjust.saturation = min(max(grade.saturation, satRange.lowerBound), satRange.upperBound)
            if isFrontier {
                next.adjust.lights = 0
                next.adjust.darks = 0
                next.adjust.whites = 0
                next.adjust.blacks = 0
                next.adjust.highlightRed = 0
                next.adjust.highlightGreen = 0
                next.adjust.highlightBlue = 0
                next.adjust.shadowRed = 0
                next.adjust.shadowGreen = 0
                next.adjust.shadowBlue = 0
                next.adjust.clahe = 0
                next.adjust.shadowToe = nil
                next.adjust.frontierHighlights = 0
                next.adjust.frontierShadows = 0
                next.adjust.frontierShadowSlope = 0
                next.adjust.frontierMidtoneSlope = 0
                next.adjust.frontierHighlightSlope = 0
            } else {
                next.adjust.lights = min(max(grade.lights, -500), 500)
                next.adjust.darks = min(max(grade.darks, -500), 500)
                next.adjust.whites = min(max(grade.whites, -500), 500)
                next.adjust.blacks = min(max(grade.blacks, -500), 500)
                next.adjust.highlightRed = min(max(grade.highlightRed, -500), 500)
                next.adjust.highlightGreen = min(max(grade.highlightGreen, -500), 500)
                next.adjust.highlightBlue = min(max(grade.highlightBlue, -500), 500)
                next.adjust.shadowRed = min(max(grade.shadowRed, -500), 500)
                next.adjust.shadowGreen = min(max(grade.shadowGreen, -500), 500)
                next.adjust.shadowBlue = min(max(grade.shadowBlue, -500), 500)
                next.adjust.shadowToe = grade.shadowToe
            }
            // Preserve sharpness, clahe, tone, orient, and skip untouched.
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
        isRestoringEdits = true
        self.openedURL = openedURL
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
        _ = previewGen.next()
        _ = previewDiscardGen.next()
        _ = originalGen.next()
        cancelActiveVisuals()
        _ = loupeGen.next()
        _ = eyedropperGen.next()
        isRestoringEdits = false
        resetUndoHistory()
    }
}
