import Foundation
import CoreGraphics
import ImageIO
import Combine
import PakonProto
@preconcurrency import PakonImage
import PakonScan
import PakonSidecar

public struct FrameEdit: Codable, Equatable, Sendable {
    public static let defaultSharpness: Int32 = 67

    public var adjust: Adjust
    public var orient: Orient
    public var skip: Bool

    public init(adjust: Adjust = Adjust(sharpness: FrameEdit.defaultSharpness), orient: Orient = Orient(), skip: Bool = false) {
        self.adjust = adjust
        self.orient = orient
        self.skip = skip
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
    public var colourLock: Bool
    public var anchorBlackPoint: Bool
    public var dxFilmOverride: String?
    public var dxIsoOverride: String?
    public var frames: [FrameEdit]

    public init(
        colorEngine: String = ColorEngineKind.psi3.rawValue,
        colourLock: Bool = false,
        anchorBlackPoint: Bool = false,
        dxFilmOverride: String? = nil,
        dxIsoOverride: String? = nil,
        frames: [FrameEdit] = []
    ) {
        self.colorEngine = colorEngine
        self.colourLock = colourLock
        self.anchorBlackPoint = anchorBlackPoint
        self.dxFilmOverride = dxFilmOverride
        self.dxIsoOverride = dxIsoOverride
        self.frames = frames
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.colorEngine = try c.decodeIfPresent(String.self, forKey: .colorEngine) ?? ColorEngineKind.psi3.rawValue
        self.colourLock = try c.decodeIfPresent(Bool.self, forKey: .colourLock) ?? false
        self.anchorBlackPoint = try c.decodeIfPresent(Bool.self, forKey: .anchorBlackPoint) ?? false
        self.dxFilmOverride = try c.decodeIfPresent(String.self, forKey: .dxFilmOverride)
        self.dxIsoOverride = try c.decodeIfPresent(String.self, forKey: .dxIsoOverride)
        self.frames = try c.decodeIfPresent([FrameEdit].self, forKey: .frames) ?? []
    }
}

public enum AdjustViewMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case one
    case two
    case four
    case roll

    public var id: String { rawValue }
}

public struct FrameUndoSnapshot: Equatable, Sendable {
    public var boxes: [FrameBox]
    public var frameEdits: [FrameEdit]
    public var selectedBoxIndex: Int?

    public init(boxes: [FrameBox], frameEdits: [FrameEdit], selectedBoxIndex: Int?) {
        self.boxes = boxes
        self.frameEdits = frameEdits
        self.selectedBoxIndex = selectedBoxIndex
    }
}

public struct AdjustUndoSnapshot: Equatable, Sendable {
    public var frameEdits: [FrameEdit]
    public var colourLock: Bool
    public var colorEngine: ColorEngineKind
    public var anchorBlackPoint: Bool

    public init(frameEdits: [FrameEdit], colourLock: Bool, colorEngine: ColorEngineKind, anchorBlackPoint: Bool) {
        self.frameEdits = frameEdits
        self.colourLock = colourLock
        self.colorEngine = colorEngine
        self.anchorBlackPoint = anchorBlackPoint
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
    case saturation
    case sharpness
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

private final class TileBatchStreamer: @unchecked Sendable {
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
    private static let maxUndoDepth = 50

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
                        colourLock: colourLock,
                        colorEngine: oldValue,
                        anchorBlackPoint: blackPoint
                    ))
                }
                scheduleSidecarEditsSave()
            }
        }
    }
    @Published public var useICE: Bool = true {
        didSet {
            if useICE != oldValue && !isRestoringEdits && previewer != nil {
                refreshAllPreviews()
            }
        }
    }
    @Published public var rawBorders: Bool = false
    @Published public var colourLock: Bool = false {
        didSet {
            if colourLock != oldValue && !isRestoringEdits && !isApplyingUndoRedo && meta != nil {
                if continuousEditDepth == 0 {
                    pushAdjustUndo(AdjustUndoSnapshot(
                        frameEdits: frameEdits,
                        colourLock: oldValue,
                        colorEngine: engine,
                        anchorBlackPoint: blackPoint
                    ))
                }
                scheduleSidecarEditsSave()
            }
        }
    }
    @Published public var blackPoint: Bool = false {
        didSet {
            if blackPoint != oldValue && !isRestoringEdits && !isApplyingUndoRedo && meta != nil {
                if continuousEditDepth == 0 {
                    pushAdjustUndo(AdjustUndoSnapshot(
                        frameEdits: frameEdits,
                        colourLock: colourLock,
                        colorEngine: engine,
                        anchorBlackPoint: oldValue
                    ))
                }
                scheduleSidecarEditsSave()
            }
        }
    }

    // Tab-persistent UI state
    @Published public var adjustViewMode: AdjustViewMode = .roll
    @Published public var adjustPageStart: Int = 0
    @Published public var exportOrderName: String = ""
    @Published public var jpegQuality: Int = 95
    @Published public var autoGradeFlavor: AutoGrade.Flavor = .pakon
    @Published public var autoGradeMoodMode: AutoGrade.MoodMode = .natural
    @Published public var autoGradeBWGrade: BWGrade = .classic25
    @Published public var autoGradeScope: AutoGrade.AutoGradeScope = .all
    @Published public var autoGradeUseVision: Bool = true
    @Published public var autoGradeUseLabDirector: Bool = true
    @Published public var autoGradeEnableLabLookDNA: Bool = true
    @Published public var autoGradePersonalTasteEnabled: Bool = true
    @Published public var autoGradeDiagnoses: [Int: AutoGrade.AutoGradeDiagnosis] = [:]
    @Published public var autoGradeAnchorFrames: Set<Int> = []
    @Published public var autoGradeSessionSummary: AutoGrade.AutoGradeSessionSummary? = nil
    @Published public var ringAroundCandidates: [AutoGrade.RingAroundCandidate] = []
    @Published public var showRingAroundSheet: Bool = false
    @Published public var isGeneratingRingAround: Bool = false
    @Published public var labDirectorBarVisible: Bool = false
    @Published public var labDirectorPrompt: String = ""
    @Published public var isRunningLabDirector: Bool = false
    @Published public var lastLabDirectorNote: AutoGrade.LabDirectorNote? = nil
    @Published public var labDirectorAvailabilityText: String = ""
    @Published public var isSegmentingTapTarget: Bool = false
    @Published public var tapBalanceOverlayText: String? = nil
    @Published public var learnedTasteSummary: AutoGrade.TasteProfileSummary = .empty
    @Published public var autoGradeStatusText: String? = nil
    @Published public var lastAutoGradeResults: [Int: AutoGrade.Result] = [:]

    public var effectivePreviewICE: Bool {
        useICE && (meta?.ir == true)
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
            }
        }
    }
    @Published public var advancedFormatsExpanded: Bool = false
    @Published public var rollEdgeInset: Int = 0

    @Published public private(set) var isBusy: Bool = false
    @Published public private(set) var busyTitle: String = "PRESCAN / PROCESSING"
    @Published public private(set) var progressStep: String = ""
    @Published public private(set) var progressFraction: Double = 0.0
    @Published public private(set) var lastError: String?

    @Published public private(set) var meta: RollMeta?
    @Published public private(set) var previewStripImage: CGImage?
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
    @Published public private(set) var adjustImages: [Int: CGImage] = [:]
    @Published public private(set) var originalAdjustImages: [Int: CGImage] = [:]
    @Published public var showOriginal: Bool = false

    @Published public private(set) var canUndoFrames: Bool = false
    @Published public private(set) var canRedoFrames: Bool = false
    @Published public private(set) var canUndoAdjust: Bool = false
    @Published public private(set) var canRedoAdjust: Bool = false
    @Published public private(set) var copiedGrade: GradeClipboard?

    public var hasCopiedGrade: Bool { copiedGrade != nil }

    @Published public internal(set) var isAutoGrading: Bool = false
    @Published public private(set) var hasPreviewer: Bool = false

    public var canAutoGrade: Bool {
        !isAutoGrading && !isBusy && hasPreviewer && !boxes.isEmpty && !selectedFrameIndices.isEmpty
    }

    @Published public private(set) var isExporting: Bool = false
    @Published public private(set) var exportProgressStep: String = ""
    @Published public private(set) var exportProgressFraction: Double = 0.0
    @Published public private(set) var exportedFrames: [FrameFiles] = []
    @Published public private(set) var exportedOrderDir: URL?
    @Published public private(set) var contactSheetURL: URL?
    @Published public private(set) var contactSheetImage: CGImage?

    public let paths: AppPaths
    public let settingsStore: SettingsStore
    public var workDirProvider: (() -> URL)?
    public var onExportComplete: (() -> Void)?
    public var preferBigSinglePreview: Bool = true
    public var boxesDirty: Bool = false

    private struct FocusedPreviewRequest {
        var indices: [Int]
        var preferBig: Bool
    }

    var rollSessionGen: UInt64 = 0
    private var userModifiedFilm: Bool = false
    private var userModifiedFormat: Bool = false
    private var userModifiedEngine: Bool = false
    private var isApplyingInferredSelection: Bool = false
    private var isRestoringEdits: Bool = false
    private var isApplyingUndoRedo: Bool = false
    private var isSyncingBoxSelection: Bool = false

    private var frameUndoStack: [FrameUndoSnapshot] = []
    private var frameRedoStack: [FrameUndoSnapshot] = []
    private var adjustUndoStack: [AdjustUndoSnapshot] = []
    private var adjustRedoStack: [AdjustUndoSnapshot] = []
    var continuousEditDepth: Int = 0
    private var pendingContinuousAdjustSnapshot: AdjustUndoSnapshot?

    private var prescanCancelFlag: AtomicFlag?
    private var exportCancelFlag: AtomicFlag?

    private var pendingSidecarSaveWorkItem: DispatchWorkItem?
    private var hasPendingSidecarSave: Bool = false

    var previewer: RollPreviewer? {
        didSet {
            let available = previewer != nil
            if hasPreviewer != available {
                hasPreviewer = available
            }
            if previewer !== oldValue {
                _ = autoGradeGen.next()
                if isAutoGrading {
                    isAutoGrading = false
                }
            }
        }
    }
    private var previewerSignature: String?
    private let previewGen = PreviewGenCounter()
    private let originalGen = PreviewGenCounter()
    private let visualsGen = PreviewGenCounter()
    private let loupeGen = PreviewGenCounter()
    private let eyedropperGen = PreviewGenCounter()
    let autoGradeGen = PreviewGenCounter()
    private var previewRenderInFlight: Bool = false
    private var dirtyPreviewIndices: Set<Int> = []
    private var inFlightDirtyIndices: Set<Int> = []
    private var focusedPreviewRequest: FocusedPreviewRequest?
    private var persistBoxesInFlight: Bool = false
    private var pendingBoxesPersist: (url: URL, rows: Int, cols: Int, boxes: [[Int]])?
    let previewQueue = DispatchQueue(label: "pakon.roll.preview", qos: .userInitiated, attributes: .concurrent)
    let rollJobQueue = DispatchQueue(label: "pakon.roll.jobs", qos: .userInitiated)
    let sidecarQueue = DispatchQueue(label: "pakon.roll.sidecar", qos: .utility)

    public init(paths: AppPaths, settingsStore: SettingsStore) {
        self.paths = paths
        self.settingsStore = settingsStore
        let s = settingsStore.loadSettings()
        self.film = s.filmKind
        self.format = s.frameFormat
        self.engine = s.colorEngine
        self.useICE = s.lastIce
        self.rawBorders = s.rawBorders
        self.colourLock = s.colourLock
        self.jpegQuality = s.jpegQuality
        self.autoGradeFlavor = s.resolvedAutoGradeFlavor
        self.autoGradeMoodMode = s.resolvedAutoGradeMoodMode
        self.autoGradeBWGrade = s.resolvedAutoGradeBWGrade
        self.autoGradeUseVision = s.autoGradeUseVision
        self.autoGradeUseLabDirector = s.autoGradeUseLabDirector
        self.autoGradeEnableLabLookDNA = s.autoGradeEnableLabLookDNA
        self.autoGradePersonalTasteEnabled = s.autoGradePersonalTasteEnabled
    }

    public func clearTempDirAsync(full: Bool = true) {
        let tempDir = paths.tempDir
        rollJobQueue.async {
            AppPaths.clearTempDir(tempDir, full: full)
        }
    }

    private var resolvedWorkDir: URL {
        workDirProvider?() ?? settingsStore.loadSettings().resolvedWorkDir
    }

    public var rollContainerFolder: URL? {
        guard let url = openedURL else { return nil }
        let workDir = resolvedWorkDir
        if isPlanarRoll {
            return AppState.nestedRollFolder(for: url.appendingPathComponent("placeholder.raw"), in: workDir)
        }
        return AppState.nestedRollFolder(for: url, in: workDir)
    }

    private static func sanitizeOrderSlug(_ rawName: String) -> String {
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
        } else if let workDir, let folder = AppState.nestedRollFolder(for: url, in: workDir) {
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

    public func previewExportDestination(
        baseDir: URL,
        customName: String,
        selectedFormats: Set<ExportFormat> = Set(ExportFormat.allCases)
    ) -> ExportDestinationPreview {
        let fm = FileManager.default
        let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let seq = OrderManager.nextSequentialOrderURL(in: baseDir, fileManager: fm)
            return ExportDestinationPreview(
                directory: seq,
                directoryExists: false,
                existingFormats: [],
                overwrittenFormats: [],
                label: "New folder: \(seq.lastPathComponent)"
            )
        }
        let baseName: String
        if let valid = try? OrderManager.validateCustomName(trimmed) {
            baseName = valid
        } else {
            let fallback = Self.sanitizeOrderSlug(trimmed)
            baseName = fallback.isEmpty
                ? OrderManager.nextSequentialOrderURL(in: baseDir, fileManager: fm).lastPathComponent
                : fallback
        }
        let direct = baseDir.appendingPathComponent(baseName)
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: direct.path, isDirectory: &isDir)
        if !exists {
            return ExportDestinationPreview(
                directory: direct,
                directoryExists: false,
                existingFormats: [],
                overwrittenFormats: [],
                label: "New folder: \(direct.lastPathComponent)"
            )
        }
        let existing = isDir.boolValue ? OrderManager.existingExportFormats(in: direct, fileManager: fm) : []
        let overwritten = existing.intersection(selectedFormats)
        let label: String
        if !overwritten.isEmpty {
            label = "Existing \(OrderManager.formatListDescription(overwritten)) in \(direct.lastPathComponent) will be overwritten."
        } else if !existing.isEmpty {
            label = "\(direct.lastPathComponent) already contains \(OrderManager.formatListDescription(existing)) — new exports will be added alongside them."
        } else {
            label = "Exporting into existing folder: \(direct.lastPathComponent)"
        }
        return ExportDestinationPreview(
            directory: direct,
            directoryExists: true,
            existingFormats: existing,
            overwrittenFormats: overwritten,
            label: label
        )
    }

    private func resetUndoHistory() {
        frameUndoStack.removeAll()
        frameRedoStack.removeAll()
        adjustUndoStack.removeAll()
        adjustRedoStack.removeAll()
        continuousEditDepth = 0
        pendingContinuousAdjustSnapshot = nil
        syncUndoAvailability()
    }

    private func syncUndoAvailability() {
        canUndoFrames = !frameUndoStack.isEmpty
        canRedoFrames = !frameRedoStack.isEmpty
        canUndoAdjust = !adjustUndoStack.isEmpty
        canRedoAdjust = !adjustRedoStack.isEmpty
    }

    func scheduleSidecarEditsSave() {
        guard !isRestoringEdits, !isPlanarRoll, meta != nil, openedURL != nil else { return }
        pendingSidecarSaveWorkItem?.cancel()
        hasPendingSidecarSave = true
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.flushPendingSidecarSave()
            }
        }
        pendingSidecarSaveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    public func flushPendingSidecarSave() {
        pendingSidecarSaveWorkItem?.cancel()
        pendingSidecarSaveWorkItem = nil
        guard hasPendingSidecarSave else { return }
        hasPendingSidecarSave = false
        guard !isPlanarRoll, let url = openedURL, meta != nil else { return }
        let filmOvr = dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let isoOvr = dxIsoOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = PersistedRollEdits(
            colorEngine: engine.rawValue,
            colourLock: colourLock,
            anchorBlackPoint: blackPoint,
            dxFilmOverride: filmOvr.isEmpty ? nil : filmOvr,
            dxIsoOverride: isoOvr.isEmpty ? nil : isoOvr,
            frames: frameEdits
        )
        sidecarQueue.async {
            guard let jsonData = try? JSONEncoder().encode(payload),
                  let dict = (try? JSONSerialization.jsonObject(with: jsonData, options: [])) as? [String: Any] else {
                return
            }
            try? Sidecar.set(url, section: .edits, value: dict)
        }
    }

    public func openRaw(_ url: URL) {
        flushPendingSidecarSave()
        prescanCancelFlag?.value = true
        prescanCancelFlag = nil
        exportCancelFlag?.value = true
        exportCancelFlag = nil
        rollSessionGen &+= 1
        let sessionGen = rollSessionGen
        isRestoringEdits = true
        userModifiedFilm = false
        userModifiedFormat = false
        userModifiedEngine = false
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
        exportOrderName = Self.defaultOrderSlug(for: url, isPlanar: false, workDir: workDir)
        previewer = nil
        previewerSignature = nil
        previewRenderInFlight = false
        dirtyPreviewIndices.removeAll()
        inFlightDirtyIndices.removeAll()
        focusedPreviewRequest = nil
        _ = previewGen.next()
        _ = originalGen.next()
        _ = visualsGen.next()
        _ = loupeGen.next()
        _ = eyedropperGen.next()
        _ = autoGradeGen.next()
        isAutoGrading = false
        exportedFrames = []
        exportedOrderDir = nil
        contactSheetURL = nil
        contactSheetImage = nil
        isRestoringEdits = false
        resetUndoHistory()

        let expectedURL = url
        rollJobQueue.async { [weak self] in
            self?.sidecarQueue.sync {}
            _ = try? Sidecar.consolidate(url)
            let sideFilm = Sidecar.getString(url, section: .film).flatMap(FilmKind.init(name:))
            let flatFilm = (Sidecar.getDict(url, section: .flat)?["film"] as? String).flatMap(FilmKind.init(name:))
            let classifiedFilm: FilmKind? = (sideFilm == nil && flatFilm == nil) ? FilmClassifier.inferFilmKindFromRaw(url) : nil
            let resolvedFilm = sideFilm ?? flatFilm ?? classifiedFilm
            let detectedFilm = flatFilm ?? classifiedFilm ?? sideFilm
            let sideFmt = Sidecar.getString(url, section: .format).flatMap(FrameFormat.init(rawValue:))
            let savedEdits: PersistedRollEdits? = Self.loadPersistedEdits(for: url)
            Task { @MainActor [weak self] in
                guard let self, self.rollSessionGen == sessionGen, self.openedURL == expectedURL else { return }
                self.isApplyingInferredSelection = true
                self.isRestoringEdits = true
                defer {
                    self.isApplyingInferredSelection = false
                    self.isRestoringEdits = false
                }
                if let detectedFilm {
                    self.inferredFilm = detectedFilm
                }
                if !self.userModifiedFilm, let resolvedFilm {
                    self.film = resolvedFilm
                    if resolvedFilm == .bw {
                        self.useICE = false
                    } else if resolvedFilm == .bwc41 {
                        self.useICE = true
                    } else {
                        self.useICE = self.settingsStore.loadSettings().lastIce
                    }
                }
                if !self.userModifiedFormat, let sideFmt {
                    self.format = sideFmt
                }
                if let savedEdits {
                    if !self.userModifiedEngine, let eng = ColorEngineKind(rawValue: savedEdits.colorEngine) {
                        self.engine = eng
                    }
                    self.colourLock = savedEdits.colourLock
                    self.blackPoint = savedEdits.anchorBlackPoint
                    self.dxFilmOverride = savedEdits.dxFilmOverride ?? ""
                    self.dxIsoOverride = savedEdits.dxIsoOverride ?? ""
                }
                AppLogger.shared.info("openRaw \(url.lastPathComponent) film=\(self.film.name) inferred=\(self.inferredFilm?.name ?? "nil") format=\(self.format.rawValue)", category: "image")
            }
        }
    }

    public func openPlanarFolder(_ dir: URL) {
        flushPendingSidecarSave()
        lastError = nil
        let files = PlanarFolder.planarFiles(in: dir)
        guard !files.isEmpty else {
            lastError = "No planar RAWs found in \(dir.path)"
            AppLogger.shared.warn("openPlanarFolder empty: \(dir.path)", category: "image")
            return
        }
        prescanCancelFlag?.value = true
        prescanCancelFlag = nil
        exportCancelFlag?.value = true
        exportCancelFlag = nil
        rollSessionGen &+= 1
        isRestoringEdits = true
        userModifiedFilm = false
        userModifiedFormat = false
        userModifiedEngine = false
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
        exportOrderName = Self.defaultOrderSlug(for: dir, isPlanar: true, workDir: workDir)
        previewer = nil
        previewerSignature = nil
        previewRenderInFlight = false
        dirtyPreviewIndices.removeAll()
        inFlightDirtyIndices.removeAll()
        focusedPreviewRequest = nil
        _ = previewGen.next()
        _ = originalGen.next()
        _ = visualsGen.next()
        _ = loupeGen.next()
        _ = eyedropperGen.next()
        _ = autoGradeGen.next()
        isAutoGrading = false
        exportedFrames = []
        exportedOrderDir = nil
        contactSheetURL = nil
        contactSheetImage = nil
        isRestoringEdits = false
        resetUndoHistory()
        AppLogger.shared.info("openPlanarFolder \(dir.lastPathComponent) (\(files.count) files)", category: "image")
    }

    private func buildEnv() -> RollEnv {
        let eepDir = RollEnv.findEepromDir(eepromRoot: paths.eepromDir)
        return RollEnv(repoRoot: paths.resourceRoot, tempDir: paths.tempDir, eepromDir: eepDir)
    }

    nonisolated private static func loadPersistedEdits(for rawURL: URL) -> PersistedRollEdits? {
        guard let dict = Sidecar.getDict(rawURL, section: .edits),
              let data = try? JSONSerialization.data(withJSONObject: dict, options: []) else {
            return nil
        }
        return try? JSONDecoder().decode(PersistedRollEdits.self, from: data)
    }

    nonisolated private static func loadCGImageUncached(from url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url),
              let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    public func cancelPrescan() {
        prescanCancelFlag?.value = true
        if isBusy {
            progressStep = "Cancelling..."
        }
    }

    nonisolated private static func restoreSavedBoxes(
        url: URL,
        meta m: RollMeta
    ) -> [FrameBox]? {
        guard let saved = Sidecar.getDict(url, section: .crops),
              let savedRows = saved["rows"] as? Int else {
            return nil
        }

        let rowSamples = Flat.flatRowLayout(url)?.0
            ?? (Sidecar.getDict(url, section: .strips)?["row_samples"] as? Int)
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

    private func restoreEditsAfterPrescan(_ savedEdits: PersistedRollEdits?) {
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
            colourLock = saved.colourLock
            blackPoint = saved.anchorBlackPoint
            dxFilmOverride = saved.dxFilmOverride ?? ""
            dxIsoOverride = saved.dxIsoOverride ?? ""
            frameEdits = Self.resizedEdits(saved.frames, toCount: boxes.count)
        } else {
            frameEdits = (0..<boxes.count).map { _ in FrameEdit() }
        }
        selectedFrameIndices = boxes.isEmpty ? [] : [0]
        primarySelectedFrameIndex = boxes.isEmpty ? nil : 0
        originalAdjustImages = [:]
        _ = originalGen.next()
        resetUndoHistory()
    }

    private static func resizedEdits(_ edits: [FrameEdit], toCount count: Int) -> [FrameEdit] {
        if edits.count == count { return edits }
        if edits.count > count { return Array(edits.prefix(count)) }
        var out = edits
        out.append(contentsOf: repeatElement(FrameEdit(), count: count - edits.count))
        return out
    }

    public func runPrescan(onReady: (() -> Void)? = nil) {
        guard let url = openedURL, !isBusy else { return }
        rollSessionGen &+= 1
        let sessionGen = rollSessionGen
        let cancelFlag = AtomicFlag(false)
        prescanCancelFlag = cancelFlag
        isBusy = true
        busyTitle = "PRESCAN / PROCESSING"
        lastError = nil
        progressStep = "Starting prescan..."
        progressFraction = 0.0

        let tempDir = paths.tempDir
        let env = buildEnv()
        let curFilm = film
        let curFmt = format
        let isPlanar = isPlanarRoll
        let t0 = Date()
        isRestoringEdits = true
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
        previewer = nil
        previewerSignature = nil
        previewRenderInFlight = false
        dirtyPreviewIndices.removeAll()
        inFlightDirtyIndices.removeAll()
        focusedPreviewRequest = nil
        showOriginal = false
        isRestoringEdits = false
        _ = previewGen.next()
        _ = originalGen.next()
        _ = visualsGen.next()
        _ = loupeGen.next()
        _ = eyedropperGen.next()
        _ = autoGradeGen.next()
        isAutoGrading = false
        resetUndoHistory()
        AppLogger.shared.info("prescan start url=\(url.lastPathComponent) planar=\(isPlanar) film=\(curFilm.name) format=\(curFmt.rawValue)", category: "image")

        rollJobQueue.async { [weak self] in
            self?.sidecarQueue.sync {}
            AppPaths.clearTempDir(tempDir, full: true)
            if !isPlanar {
                try? Sidecar.set(url, section: .film, value: curFilm.name)
                try? Sidecar.set(url, section: .format, value: curFmt.rawValue)
            }
            do {
                let m: RollMeta
                if isPlanar {
                    m = try PlanarFolder.assemblePlanarRoll(env: env, dir: url, film: curFilm, cancel: cancelFlag) { step, frac in
                        Task { @MainActor [weak self] in
                            guard let self, self.rollSessionGen == sessionGen else { return }
                            self.progressStep = step
                            self.progressFraction = frac
                        }
                    }
                } else {
                    m = try RollEngine.prescan(env: env, rawURL: url, film: curFilm, format: curFmt, cancel: cancelFlag) { step, frac in
                        Task { @MainActor [weak self] in
                            guard let self, self.rollSessionGen == sessionGen else { return }
                            self.progressStep = step
                            self.progressFraction = frac
                        }
                    }
                }

                var initialBoxes = m.boxes.map { FrameBox(r0: $0[0], c0: $0[1], r1: $0[2], c1: $0[3]) }
                if !isPlanar, let restored = Self.restoreSavedBoxes(url: url, meta: m) {
                    initialBoxes = restored
                }
                initialBoxes.sort { ($0.r0, $0.r1) < ($1.r0, $1.r1) }

                let savedEdits: PersistedRollEdits? = isPlanar ? nil : Self.loadPersistedEdits(for: url)
                let stripCG = Self.loadCGImageUncached(from: m.preview)

                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(
                    String(format: "prescan ready in %.2fs rows=%d cols=%d boxes=%d ir=%d oem=%d",
                           dt, m.rows, m.cols, initialBoxes.count, m.ir ? 1 : 0, m.oem ? 1 : 0),
                    category: "image"
                )
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.prescanCancelFlag = nil
                    self.meta = m
                    self.previewStripImage = stripCG
                    self.boxes = initialBoxes
                    self.boxesDirty = false
                    self.selectedBoxID = initialBoxes.first?.id
                    self.restoreEditsAfterPrescan(savedEdits)
                    self.isBusy = false
                    self.progressStep = "Ready"
                    self.progressFraction = 1.0
                    onReady?()
                }
            } catch PakonImageError.cancelled {
                AppLogger.shared.info("prescan cancelled", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.prescanCancelFlag = nil
                    self.isBusy = false
                    self.progressStep = "Cancelled"
                    self.progressFraction = 0.0
                    self.lastError = nil
                }
            } catch {
                AppLogger.shared.error("prescan failed: \(error.localizedDescription)", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.prescanCancelFlag = nil
                    self.isBusy = false
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    public func reframeForFormat(_ newFormat: FrameFormat) {
        isApplyingInferredSelection = true
        format = newFormat
        isApplyingInferredSelection = false

        let rawURL = isPlanarRoll ? nil : openedURL
        if let rawURL {
            sidecarQueue.async {
                try? Sidecar.set(rawURL, section: .format, value: newFormat.rawValue)
            }
        }
        guard let m = meta, !isBusy, !isExporting else { return }

        let sessionGen = rollSessionGen
        let hadPreviewer = (previewer != nil)
        let curFilm = film
        let inset = rollEdgeInset
        isBusy = true
        busyTitle = "PRESCAN / PROCESSING"
        lastError = nil
        progressStep = "Reframing..."
        progressFraction = 0.2
        AppLogger.shared.info("reframeForFormat format=\(newFormat.rawValue) film=\(curFilm.name)", category: "image")

        rollJobQueue.async { [weak self] in
            do {
                let af = try RollEngine.autoframe(ribbonURL: m.ribbon, film: curFilm, format: newFormat, strips: m.strips)
                let minSpan = min(64, m.cols)
                let maxInset = max(0, (m.cols - minSpan) / 2)
                let clampedInset = max(0, min(inset, maxInset))
                let newBoxes = af.boxes
                    .map { b -> FrameBox in
                        let c0 = clampedInset > 0 ? clampedInset : b[1]
                        let c1 = clampedInset > 0 ? (m.cols - clampedInset) : b[3]
                        return FrameBox(r0: b[0], c0: c0, r1: b[2], c1: c1)
                    }
                    .sorted { ($0.r0, $0.r1) < ($1.r0, $1.r1) }
                AppLogger.shared.info("reframeForFormat found \(newBoxes.count) frames (len=\(af.length) pitch=\(af.pitch))", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    if !self.boxes.isEmpty {
                        self.pushFrameUndoSnapshot()
                    }
                    self.boxes = newBoxes
                    self.isRestoringEdits = true
                    self.frameEdits = Self.resizedEdits(self.frameEdits, toCount: newBoxes.count)
                    self.isRestoringEdits = false
                    self.selectedBoxID = newBoxes.first?.id
                    self.selectedFrameIndices = newBoxes.isEmpty ? [] : [0]
                    self.primarySelectedFrameIndex = newBoxes.isEmpty ? nil : 0
                    self.adjustImages = [:]
                    self.originalAdjustImages = [:]
                    self.previewer = nil
                    self.previewerSignature = nil
                    self.dirtyPreviewIndices.removeAll()
                    self.inFlightDirtyIndices.removeAll()
                    self.focusedPreviewRequest = nil
                    _ = self.previewGen.next()
                    _ = self.originalGen.next()
                    _ = self.visualsGen.next()
                    _ = self.loupeGen.next()
                    _ = self.eyedropperGen.next()
                    self.persistBoxes()
                    self.scheduleSidecarEditsSave()
                    self.isBusy = false
                    self.progressStep = "Ready"
                    self.progressFraction = 1.0
                    if hadPreviewer && !newBoxes.isEmpty {
                        self.preparePreviewer()
                    }
                }
            } catch {
                AppLogger.shared.error("reframeForFormat failed: \(error.localizedDescription)", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.isBusy = false
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    public func changeFilmKind(_ newFilm: FilmKind) {
        let oldFilm = film
        let polarityFlipped = oldFilm.isNegative != newFilm.isNegative
        isApplyingInferredSelection = true
        film = newFilm
        isApplyingInferredSelection = false

        if newFilm == .bw {
            useICE = false
        } else if newFilm == .bwc41 {
            useICE = true
        } else if oldFilm.isGrey {
            useICE = settingsStore.loadSettings().lastIce
        }

        let rawURL = isPlanarRoll ? nil : openedURL
        if let rawURL {
            sidecarQueue.async {
                try? Sidecar.set(rawURL, section: .film, value: newFilm.name)
            }
        }

        previewer = nil
        previewerSignature = nil
        adjustImages = [:]
        originalAdjustImages = [:]
        dirtyPreviewIndices.removeAll()
        inFlightDirtyIndices.removeAll()
        focusedPreviewRequest = nil
        _ = previewGen.next()
        _ = originalGen.next()
        _ = visualsGen.next()
        _ = loupeGen.next()
        _ = eyedropperGen.next()

        guard oldFilm != newFilm, let m = meta, !isBusy, !isExporting else { return }

        let sessionGen = rollSessionGen
        let env = buildEnv()
        let curFmt = format
        let inset = rollEdgeInset
        isBusy = true
        busyTitle = "PRESCAN / PROCESSING"
        lastError = nil
        progressStep = "Updating film preview..."
        progressFraction = 0.2
        AppLogger.shared.info("changeFilmKind \(oldFilm.name) -> \(newFilm.name) polarityFlipped=\(polarityFlipped)", category: "image")

        rollJobQueue.async { [weak self] in
            do {
                let previewURL = try RollEngine.rerenderPreviewStrip(env: env, meta: m, film: newFilm)
                let stripCG = Self.loadCGImageUncached(from: previewURL)
                let engines = RollEngine.engines(env: env, film: newFilm)

                var reframedBoxes: [FrameBox]?
                if polarityFlipped {
                    let af = try RollEngine.autoframe(ribbonURL: m.ribbon, film: newFilm, format: curFmt, strips: m.strips)
                    let minSpan = min(64, m.cols)
                    let maxInset = max(0, (m.cols - minSpan) / 2)
                    let clampedInset = max(0, min(inset, maxInset))
                    reframedBoxes = af.boxes
                        .map { b -> FrameBox in
                            let c0 = clampedInset > 0 ? clampedInset : b[1]
                            let c1 = clampedInset > 0 ? (m.cols - clampedInset) : b[3]
                            return FrameBox(r0: b[0], c0: c0, r1: b[2], c1: c1)
                        }
                        .sorted { ($0.r0, $0.r1) < ($1.r0, $1.r1) }
                }

                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.meta?.preview = previewURL
                    self.meta?.engines = engines
                    self.previewStripImage = stripCG
                    if let newBoxes = reframedBoxes {
                        if !self.boxes.isEmpty {
                            self.pushFrameUndoSnapshot()
                        }
                        self.boxes = newBoxes
                        self.isRestoringEdits = true
                        self.frameEdits = Self.resizedEdits(self.frameEdits, toCount: newBoxes.count)
                        self.isRestoringEdits = false
                        self.selectedBoxID = newBoxes.first?.id
                        self.selectedFrameIndices = newBoxes.isEmpty ? [] : [0]
                        self.primarySelectedFrameIndex = newBoxes.isEmpty ? nil : 0
                        self.persistBoxes()
                        self.scheduleSidecarEditsSave()
                    }
                    self.previewer = nil
                    self.previewerSignature = nil
                    self.isBusy = false
                    self.progressStep = "Ready"
                    self.progressFraction = 1.0
                }
            } catch {
                AppLogger.shared.error("changeFilmKind failed: \(error.localizedDescription)", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.isBusy = false
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    public func autoframeBoxes() {
        guard let m = meta, !isBusy else { return }
        let sessionGen = rollSessionGen
        isBusy = true
        busyTitle = "PRESCAN / PROCESSING"
        let curFilm = film
        let curFmt = format
        let inset = rollEdgeInset
        AppLogger.shared.info("autoframe start film=\(curFilm.name) format=\(curFmt.rawValue)", category: "image")
        rollJobQueue.async { [weak self] in
            do {
                let af = try RollEngine.autoframe(ribbonURL: m.ribbon, film: curFilm, format: curFmt, strips: m.strips)
                let minSpan = min(64, m.cols)
                let maxInset = max(0, (m.cols - minSpan) / 2)
                let clampedInset = max(0, min(inset, maxInset))
                let newBoxes = af.boxes
                    .map { b -> FrameBox in
                        let c0 = clampedInset > 0 ? clampedInset : b[1]
                        let c1 = clampedInset > 0 ? (m.cols - clampedInset) : b[3]
                        return FrameBox(r0: b[0], c0: c0, r1: b[2], c1: c1)
                    }
                    .sorted { ($0.r0, $0.r1) < ($1.r0, $1.r1) }
                AppLogger.shared.info("autoframe found \(newBoxes.count) frames (len=\(af.length) pitch=\(af.pitch))", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    if !self.boxes.isEmpty {
                        self.pushFrameUndoSnapshot()
                    }
                    self.boxes = newBoxes
                    self.boxesDirty = true
                    self.selectedBoxID = newBoxes.first?.id
                    self.previewer = nil
                    self.previewerSignature = nil
                    self.adjustImages = [:]
                    self.dirtyPreviewIndices.removeAll()
                    self.inFlightDirtyIndices.removeAll()
                    self.focusedPreviewRequest = nil
                    _ = self.previewGen.next()
                    _ = self.originalGen.next()
                    _ = self.visualsGen.next()
                    _ = self.loupeGen.next()
                    _ = self.eyedropperGen.next()
                    self.persistBoxes()
                    self.resetEditsToBoxCount()
                    self.isBusy = false
                }
            } catch {
                AppLogger.shared.error("autoframe failed: \(error.localizedDescription)", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.isBusy = false
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    private func sortBoxesPreservingEdits(trackingBoxID: UUID? = nil) {
        isRestoringEdits = true
        var syncedEdits = Self.resizedEdits(frameEdits, toCount: boxes.count)
        let indexed = boxes.enumerated().map { (idx: $0.offset, box: $0.element, edit: syncedEdits[$0.offset]) }
        let sorted = indexed.sorted { a, b in
            if a.box.r0 != b.box.r0 { return a.box.r0 < b.box.r0 }
            if a.box.r1 != b.box.r1 { return a.box.r1 < b.box.r1 }
            return a.idx < b.idx
        }

        var oldToNew: [Int: Int] = [:]
        oldToNew.reserveCapacity(sorted.count)
        for (newIdx, item) in sorted.enumerated() {
            oldToNew[item.idx] = newIdx
        }

        boxes = sorted.map(\.box)
        syncedEdits = sorted.map(\.edit)
        frameEdits = syncedEdits
        isRestoringEdits = false

        var newAdjust: [Int: CGImage] = [:]
        for (oldIdx, img) in adjustImages {
            if let ni = oldToNew[oldIdx] { newAdjust[ni] = img }
        }
        adjustImages = newAdjust

        var newOrig: [Int: CGImage] = [:]
        for (oldIdx, img) in originalAdjustImages {
            if let ni = oldToNew[oldIdx] { newOrig[ni] = img }
        }
        originalAdjustImages = newOrig

        selectedFrameIndices = Set(selectedFrameIndices.compactMap { oldToNew[$0] })
        if let primary = primarySelectedFrameIndex {
            primarySelectedFrameIndex = oldToNew[primary] ?? selectedFrameIndices.sorted().first
        }

        let targetID = trackingBoxID ?? selectedBoxID
        if let targetID, let newBoxIdx = boxes.firstIndex(where: { $0.id == targetID }) {
            isSyncingBoxSelection = true
            selectedBoxID = targetID
            selectedBoxIndex = newBoxIdx
            isSyncingBoxSelection = false
        } else {
            isSyncingBoxSelection = true
            selectedBoxID = boxes.first?.id
            selectedBoxIndex = boxes.isEmpty ? nil : 0
            isSyncingBoxSelection = false
        }
    }

    private func preferredFrameLength(meta m: RollMeta) -> Int {
        guard !boxes.isEmpty else {
            return Framing.geometry(width: m.cols, format: format).length
        }
        let lengths = boxes.map { max(100, $0.r1 - $0.r0) }.sorted()
        let mid = lengths.count / 2
        if lengths.count % 2 == 1 {
            return lengths[mid]
        }
        return (lengths[mid - 1] + lengths[mid]) / 2
    }

    public func addDefaultBox() {
        guard let m = meta else { return }
        pushFrameUndoSnapshot()
        let len = preferredFrameLength(meta: m)
        let start = boxes.last.map { min($0.r1 + 80, max(0, m.rows - len)) } ?? 0
        let minSpan = min(64, m.cols)
        let inset = max(0, min(rollEdgeInset, max(0, (m.cols - minSpan) / 2)))
        let box = FrameBox(r0: start, c0: inset, r1: min(start + len, m.rows), c1: m.cols - inset)
        isRestoringEdits = true
        frameEdits = Self.resizedEdits(frameEdits, toCount: boxes.count)
        boxes.append(box)
        frameEdits.append(FrameEdit())
        isRestoringEdits = false
        sortBoxesPreservingEdits(trackingBoxID: box.id)
        let newIdx = selectedBoxIndex ?? (boxes.count - 1)
        selectedFrameIndices = [newIdx]
        primarySelectedFrameIndex = newIdx
        boxesDirty = true
        previewerSignature = nil
        _ = previewGen.next()
        _ = originalGen.next()
        persistBoxes()
        scheduleSidecarEditsSave()
    }

    public func addBox(atRow row: Int) {
        guard let m = meta else { return }
        pushFrameUndoSnapshot()
        let len = preferredFrameLength(meta: m)
        let half = len / 2
        let r0 = min(max(0, row - half), max(0, m.rows - len))
        let r1 = min(m.rows, r0 + len)
        let minSpan = min(64, m.cols)
        let inset = max(0, min(rollEdgeInset, max(0, (m.cols - minSpan) / 2)))
        let box = FrameBox(r0: r0, c0: inset, r1: r1, c1: m.cols - inset)
        isRestoringEdits = true
        frameEdits = Self.resizedEdits(frameEdits, toCount: boxes.count)
        boxes.append(box)
        frameEdits.append(FrameEdit())
        isRestoringEdits = false
        sortBoxesPreservingEdits(trackingBoxID: box.id)
        if let newIdx = selectedBoxIndex {
            selectedFrameIndices = [newIdx]
            primarySelectedFrameIndex = newIdx
        }
        boxesDirty = true
        previewerSignature = nil
        _ = previewGen.next()
        _ = originalGen.next()
        persistBoxes()
        scheduleSidecarEditsSave()
    }

    public func deleteSelectedBox() {
        guard let sid = selectedBoxID, let idx = boxes.firstIndex(where: { $0.id == sid }) else { return }
        pushFrameUndoSnapshot()
        boxes.remove(at: idx)
        isRestoringEdits = true
        if idx < frameEdits.count {
            frameEdits.remove(at: idx)
        } else if frameEdits.count > boxes.count {
            frameEdits = Array(frameEdits.prefix(boxes.count))
        }
        isRestoringEdits = false

        var newAdjust: [Int: CGImage] = [:]
        newAdjust.reserveCapacity(adjustImages.count)
        for (k, v) in adjustImages {
            if k < idx {
                newAdjust[k] = v
            } else if k > idx {
                newAdjust[k - 1] = v
            }
        }
        adjustImages = newAdjust

        var newOrig: [Int: CGImage] = [:]
        newOrig.reserveCapacity(originalAdjustImages.count)
        for (k, v) in originalAdjustImages {
            if k < idx {
                newOrig[k] = v
            } else if k > idx {
                newOrig[k - 1] = v
            }
        }
        originalAdjustImages = newOrig

        let remapped: Set<Int> = Set(selectedFrameIndices.compactMap { k in
            if k == idx { return nil }
            return k > idx ? k - 1 : k
        })
        if boxes.isEmpty {
            selectedBoxID = nil
            selectedFrameIndices = []
            primarySelectedFrameIndex = nil
            previewer = nil
            adjustImages = [:]
            originalAdjustImages = [:]
            dirtyPreviewIndices.removeAll()
            inFlightDirtyIndices.removeAll()
            focusedPreviewRequest = nil
        } else {
            let fallbackIdx = min(idx, boxes.count - 1)
            selectedBoxID = boxes[fallbackIdx].id
            selectedFrameIndices = remapped.isEmpty ? [fallbackIdx] : remapped
            if let primary = primarySelectedFrameIndex {
                if primary == idx {
                    primarySelectedFrameIndex = selectedFrameIndices.sorted().first
                } else if primary > idx {
                    primarySelectedFrameIndex = primary - 1
                }
            } else {
                primarySelectedFrameIndex = selectedFrameIndices.sorted().first
            }
        }
        boxesDirty = true
        previewerSignature = nil
        _ = previewGen.next()
        _ = originalGen.next()
        persistBoxes()
        scheduleSidecarEditsSave()
    }

    public func rippleMoveBox(at index: Int, deltaRow: Int) {
        guard let m = meta, boxes.indices.contains(index), deltaRow != 0 else { return }
        pushFrameUndoSnapshot()
        let trackedID = selectedBoxID ?? boxes[index].id
        for i in index..<boxes.count {
            let len = boxes[i].r1 - boxes[i].r0
            let maxR0 = max(0, m.rows - len)
            let newR0 = min(max(0, boxes[i].r0 + deltaRow), maxR0)
            boxes[i].r0 = newR0
            boxes[i].r1 = min(m.rows, newR0 + len)
        }
        sortBoxesPreservingEdits(trackingBoxID: trackedID)
        boxesDirty = true
        previewerSignature = nil
        _ = previewGen.next()
        _ = originalGen.next()
        persistBoxes()
    }

    public func updateBoxVerticalCrop(at index: Int, c0: Int, c1: Int) {
        guard let m = meta, boxes.indices.contains(index) else { return }
        let minSpan = min(64, m.cols)
        let clampedC0 = max(0, min(c0, m.cols - minSpan))
        let clampedC1 = min(m.cols, max(c1, clampedC0 + minSpan))
        if boxes[index].c0 == clampedC0 && boxes[index].c1 == clampedC1 { return }
        pushFrameUndoSnapshot()
        boxes[index].c0 = clampedC0
        boxes[index].c1 = clampedC1
        boxesDirty = true
        previewerSignature = nil
        _ = previewGen.next()
        _ = originalGen.next()
        persistBoxes()
    }

    public func applyRollEdgeInset(_ inset: Int) {
        guard let m = meta else {
            rollEdgeInset = max(0, inset)
            return
        }
        let minSpan = min(64, m.cols)
        let maxInset = max(0, (m.cols - minSpan) / 2)
        let clamped = max(0, min(inset, maxInset))
        let targetC0 = clamped
        let targetC1 = m.cols - clamped
        let anyChanged = boxes.contains { $0.c0 != targetC0 || $0.c1 != targetC1 }
        if anyChanged {
            pushFrameUndoSnapshot()
            for i in boxes.indices {
                boxes[i].c0 = targetC0
                boxes[i].c1 = targetC1
            }
            boxesDirty = true
            previewerSignature = nil
            _ = previewGen.next()
            _ = originalGen.next()
            persistBoxes()
        }
        rollEdgeInset = clamped
    }

    public func persistBoxes() {
        sortBoxesPreservingEdits()
        boxesDirty = false
        previewerSignature = nil
        guard !isPlanarRoll, let url = openedURL, let m = meta else { return }
        pendingBoxesPersist = (url: url, rows: m.rows, cols: m.cols, boxes: boxes.map(\.asArray))
        drainPendingBoxesPersist()
    }

    private func drainPendingBoxesPersist() {
        guard !persistBoxesInFlight, let snap = pendingBoxesPersist else { return }
        pendingBoxesPersist = nil
        persistBoxesInFlight = true
        sidecarQueue.async { [weak self] in
            let payload: [String: Any] = [
                "rows": snap.rows,
                "cols": snap.cols,
                "boxes": snap.boxes,
            ]
            try? Sidecar.set(snap.url, section: .crops, value: payload)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.persistBoxesInFlight = false
                self.drainPendingBoxesPersist()
            }
        }
    }

    public func resetEditsToBoxCount() {
        isRestoringEdits = true
        frameEdits = (0..<boxes.count).map { _ in FrameEdit() }
        isRestoringEdits = false
        selectedFrameIndices = boxes.isEmpty ? [] : [0]
        primarySelectedFrameIndex = boxes.isEmpty ? nil : 0
        originalAdjustImages = [:]
        _ = originalGen.next()
    }

    // MARK: - Undo / Redo

    private func currentFrameSnapshot() -> FrameUndoSnapshot {
        FrameUndoSnapshot(boxes: boxes, frameEdits: frameEdits, selectedBoxIndex: selectedBoxIndex)
    }

    func currentAdjustSnapshot() -> AdjustUndoSnapshot {
        AdjustUndoSnapshot(frameEdits: frameEdits, colourLock: colourLock, colorEngine: engine, anchorBlackPoint: blackPoint)
    }

    public func recordFrameUndoSnapshot() {
        pushFrameUndoSnapshot()
    }

    private func pushFrameUndoSnapshot() {
        let snap = currentFrameSnapshot()
        if frameUndoStack.count >= Self.maxUndoDepth {
            frameUndoStack.removeFirst(frameUndoStack.count - Self.maxUndoDepth + 1)
        }
        frameUndoStack.append(snap)
        frameRedoStack.removeAll()
        syncUndoAvailability()
    }

    func pushAdjustUndo(_ snap: AdjustUndoSnapshot) {
        if adjustUndoStack.count >= Self.maxUndoDepth {
            adjustUndoStack.removeFirst(adjustUndoStack.count - Self.maxUndoDepth + 1)
        }
        adjustUndoStack.append(snap)
        adjustRedoStack.removeAll()
        syncUndoAvailability()
    }

    public func beginContinuousEdit() {
        if continuousEditDepth == 0 {
            pendingContinuousAdjustSnapshot = currentAdjustSnapshot()
        }
        continuousEditDepth += 1
    }

    public func commitContinuousEdit() {
        guard continuousEditDepth > 0 else { return }
        continuousEditDepth -= 1
        if continuousEditDepth == 0, let pre = pendingContinuousAdjustSnapshot {
            pendingContinuousAdjustSnapshot = nil
            if pre != currentAdjustSnapshot() {
                pushAdjustUndo(pre)
            }
        }
    }

    public func undoFrames() {
        guard let snap = frameUndoStack.popLast() else { return }
        let redoSnap = currentFrameSnapshot()
        if frameRedoStack.count >= Self.maxUndoDepth {
            frameRedoStack.removeFirst(frameRedoStack.count - Self.maxUndoDepth + 1)
        }
        frameRedoStack.append(redoSnap)
        applyFrameSnapshot(snap)
        syncUndoAvailability()
    }

    public func redoFrames() {
        guard let snap = frameRedoStack.popLast() else { return }
        let undoSnap = currentFrameSnapshot()
        if frameUndoStack.count >= Self.maxUndoDepth {
            frameUndoStack.removeFirst(frameUndoStack.count - Self.maxUndoDepth + 1)
        }
        frameUndoStack.append(undoSnap)
        applyFrameSnapshot(snap)
        syncUndoAvailability()
    }

    private func applyFrameSnapshot(_ snap: FrameUndoSnapshot) {
        isRestoringEdits = true
        boxes = snap.boxes
        frameEdits = Self.resizedEdits(snap.frameEdits, toCount: snap.boxes.count)
        isRestoringEdits = false

        isSyncingBoxSelection = true
        if let idx = snap.selectedBoxIndex, boxes.indices.contains(idx) {
            selectedBoxIndex = idx
            selectedBoxID = boxes[idx].id
        } else if !boxes.isEmpty {
            selectedBoxIndex = 0
            selectedBoxID = boxes[0].id
        } else {
            selectedBoxIndex = nil
            selectedBoxID = nil
        }
        isSyncingBoxSelection = false

        let validSel = Set(selectedFrameIndices.filter { boxes.indices.contains($0) })
        if validSel.isEmpty {
            selectedFrameIndices = boxes.isEmpty ? [] : [selectedBoxIndex ?? 0]
        } else {
            selectedFrameIndices = validSel
        }
        if let p = primarySelectedFrameIndex, !boxes.indices.contains(p) {
            primarySelectedFrameIndex = selectedFrameIndices.sorted().first
        }

        boxesDirty = true
        previewer = nil
        previewerSignature = nil
        adjustImages = [:]
        originalAdjustImages = [:]
        _ = previewGen.next()
        _ = originalGen.next()
        persistBoxes()
        scheduleSidecarEditsSave()
    }

    public func undoAdjust() {
        guard let snap = adjustUndoStack.popLast() else { return }
        let redoSnap = currentAdjustSnapshot()
        if adjustRedoStack.count >= Self.maxUndoDepth {
            adjustRedoStack.removeFirst(adjustRedoStack.count - Self.maxUndoDepth + 1)
        }
        adjustRedoStack.append(redoSnap)
        applyAdjustSnapshot(snap)
        syncUndoAvailability()
    }

    public func redoAdjust() {
        guard let snap = adjustRedoStack.popLast() else { return }
        let undoSnap = currentAdjustSnapshot()
        if adjustUndoStack.count >= Self.maxUndoDepth {
            adjustUndoStack.removeFirst(adjustUndoStack.count - Self.maxUndoDepth + 1)
        }
        adjustUndoStack.append(undoSnap)
        applyAdjustSnapshot(snap)
        syncUndoAvailability()
    }

    private func applyAdjustSnapshot(_ snap: AdjustUndoSnapshot) {
        let needsRebuild = (engine != snap.colorEngine || blackPoint != snap.anchorBlackPoint)
        let lockChanged = (colourLock != snap.colourLock)

        isApplyingUndoRedo = true
        isApplyingInferredSelection = true
        isRestoringEdits = true
        frameEdits = Self.resizedEdits(snap.frameEdits, toCount: boxes.count)
        colourLock = snap.colourLock
        engine = snap.colorEngine
        blackPoint = snap.anchorBlackPoint
        isRestoringEdits = false
        isApplyingInferredSelection = false
        isApplyingUndoRedo = false

        originalAdjustImages = [:]
        _ = originalGen.next()
        scheduleSidecarEditsSave()

        if needsRebuild {
            previewer = nil
            previewerSignature = nil
            adjustImages = [:]
            dirtyPreviewIndices.removeAll()
            inFlightDirtyIndices.removeAll()
            focusedPreviewRequest = nil
            _ = previewGen.next()
        } else {
            if lockChanged {
                previewer?.setColourLock(colourLock)
            }
            if previewer != nil {
                refreshAllPreviews()
                if showOriginal {
                    ensureOriginalPreviewsLoaded()
                }
            }
        }
    }

    // MARK: - Copy / Paste Grade & Multi-Selection Adjust Helpers

    public func copyGradeFromSelection() {
        let valid = selectedFrameIndices.filter { $0 >= 0 && $0 < frameEdits.count }.sorted()
        guard let idx = (primarySelectedFrameIndex.flatMap { valid.contains($0) ? $0 : nil }) ?? valid.first else { return }
        let edit = frameEdits[idx]
        copiedGrade = GradeClipboard(adjust: edit.adjust, orient: edit.orient, skip: edit.skip)
    }

    public func pasteGradeToSelection(colourOnly: Bool = false) {
        guard let clip = copiedGrade, !selectedFrameIndices.isEmpty else { return }
        applyEditToSelection { edit in
            edit.adjust = clip.adjust
            if !colourOnly {
                edit.orient = clip.orient
                edit.skip = clip.skip
            }
        }
    }

    private static func fieldRange(for field: AdjustField) -> ClosedRange<Int32> {
        switch field {
        case .cyan, .magenta, .yellow,
             .highlightCyan, .highlightMagenta, .highlightYellow,
             .shadowCyan, .shadowMagenta, .shadowYellow,
             .density, .lights, .darks, .whites, .blacks, .contrast:
            return -500...500
        case .saturation:
            return -5...5
        case .sharpness:
            return 0...200
        }
    }

    private static func defaultFieldValue(for field: AdjustField) -> Int {
        field == .sharpness ? Int(FrameEdit.defaultSharpness) : 0
    }

    private static func value(for field: AdjustField, in edit: FrameEdit) -> Int {
        switch field {
        case .cyan: return Int(edit.adjust.red)
        case .magenta: return Int(edit.adjust.green)
        case .yellow: return Int(edit.adjust.blue)
        case .highlightCyan: return Int(edit.adjust.highlightRed)
        case .highlightMagenta: return Int(edit.adjust.highlightGreen)
        case .highlightYellow: return Int(edit.adjust.highlightBlue)
        case .shadowCyan: return Int(edit.adjust.shadowRed)
        case .shadowMagenta: return Int(edit.adjust.shadowGreen)
        case .shadowYellow: return Int(edit.adjust.shadowBlue)
        case .density: return Int(edit.adjust.brightness)
        case .lights: return Int(edit.adjust.lights)
        case .darks: return Int(edit.adjust.darks)
        case .whites: return Int(edit.adjust.whites)
        case .blacks: return Int(edit.adjust.blacks)
        case .contrast: return Int(edit.adjust.contrast)
        case .saturation: return Int(edit.adjust.saturation)
        case .sharpness: return Int(edit.adjust.sharpness)
        }
    }

    private static func setValue(_ val: Int32, for field: AdjustField, in edit: inout FrameEdit) {
        let r = fieldRange(for: field)
        let clamped = min(max(val, r.lowerBound), r.upperBound)
        switch field {
        case .cyan: edit.adjust.red = clamped
        case .magenta: edit.adjust.green = clamped
        case .yellow: edit.adjust.blue = clamped
        case .highlightCyan: edit.adjust.highlightRed = clamped
        case .highlightMagenta: edit.adjust.highlightGreen = clamped
        case .highlightYellow: edit.adjust.highlightBlue = clamped
        case .shadowCyan: edit.adjust.shadowRed = clamped
        case .shadowMagenta: edit.adjust.shadowGreen = clamped
        case .shadowYellow: edit.adjust.shadowBlue = clamped
        case .density: edit.adjust.brightness = clamped
        case .lights: edit.adjust.lights = clamped
        case .darks: edit.adjust.darks = clamped
        case .whites: edit.adjust.whites = clamped
        case .blacks: edit.adjust.blacks = clamped
        case .contrast: edit.adjust.contrast = clamped
        case .saturation: edit.adjust.saturation = clamped
        case .sharpness: edit.adjust.sharpness = clamped
        }
    }

    public func selectionFieldState(for field: AdjustField) -> SelectionValueState {
        let valid = selectedFrameIndices.filter { $0 >= 0 && $0 < frameEdits.count }.sorted()
        guard !valid.isEmpty else {
            return .uniform(Self.defaultFieldValue(for: field))
        }
        let primary = (primarySelectedFrameIndex.flatMap { valid.contains($0) ? $0 : nil }) ?? valid[0]
        let primaryVal = Self.value(for: field, in: frameEdits[primary])
        let allSame = valid.allSatisfy { Self.value(for: field, in: frameEdits[$0]) == primaryVal }
        return allSame ? .uniform(primaryVal) : .mixed(primary: primaryVal)
    }

    public func nudgeSelectedFrames(field: AdjustField, delta: Int) {
        guard delta != 0 else { return }
        applyEditToSelection { edit in
            let cur = Int32(Self.value(for: field, in: edit))
            Self.setValue(cur + Int32(delta), for: field, in: &edit)
        }
    }

    public func resetSelectedField(_ field: AdjustField) {
        let def = Int32(Self.defaultFieldValue(for: field))
        applyEditToSelection { edit in
            Self.setValue(def, for: field, in: &edit)
        }
    }

    public func selectionHasActiveColor(in zone: ColorBalanceZone) -> Bool {
        let f = zone.fields
        let valid = selectedFrameIndices.filter { $0 >= 0 && $0 < frameEdits.count }
        return valid.contains { idx in
            let edit = frameEdits[idx]
            return Self.value(for: f.cyan, in: edit) != 0
                || Self.value(for: f.magenta, in: edit) != 0
                || Self.value(for: f.yellow, in: edit) != 0
        }
    }

    public func resetSelectedColorZone(_ zone: ColorBalanceZone) {
        let f = zone.fields
        applyEditToSelection { edit in
            Self.setValue(0, for: f.cyan, in: &edit)
            Self.setValue(0, for: f.magenta, in: &edit)
            Self.setValue(0, for: f.yellow, in: &edit)
        }
    }

    // MARK: - Histogram & Neutral WB Eyedropper

    nonisolated public static func computeHistogram(from img: ImageU8) -> HistogramData {
        let totalPx = img.rows * img.cols
        guard totalPx > 0, img.channels > 0, img.data.count >= totalPx * img.channels else {
            return HistogramData()
        }
        let strideStep = max(1, Int(sqrt(Double(totalPx) / 250_000.0)))
        var rBins = [Int](repeating: 0, count: 64)
        var gBins = [Int](repeating: 0, count: 64)
        var bBins = [Int](repeating: 0, count: 64)
        var yBins = [Int](repeating: 0, count: 64)
        var lowClip = 0
        var highClip = 0
        var samples = 0

        let ch = img.channels
        let cols = img.cols
        let rows = img.rows
        img.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            var y = 0
            while y < rows {
                let rowOff = y * cols * ch
                var x = 0
                while x < cols {
                    let off = rowOff + x * ch
                    let r: Int
                    let g: Int
                    let b: Int
                    let luma: Int
                    if ch >= 3 {
                        r = Int(ptr[off])
                        g = Int(ptr[off + 1])
                        b = Int(ptr[off + 2])
                        luma = min(255, (54 * r + 183 * g + 19 * b) >> 8)
                    } else {
                        let v = Int(ptr[off])
                        r = v; g = v; b = v; luma = v
                    }
                    rBins[r >> 2] += 1
                    gBins[g >> 2] += 1
                    bBins[b >> 2] += 1
                    yBins[luma >> 2] += 1
                    if r == 0 && g == 0 && b == 0 { lowClip += 1 }
                    if r == 255 && g == 255 && b == 255 { highClip += 1 }
                    samples += 1
                    x += strideStep
                }
                y += strideStep
            }
        }

        guard samples > 0 else { return HistogramData() }
        var peak = 1
        for i in 0..<64 {
            peak = max(peak, rBins[i], gBins[i], bBins[i], yBins[i])
        }
        let invPeak = 1.0 / Float(peak)
        return HistogramData(
            r: rBins.map { Float($0) * invPeak },
            g: gBins.map { Float($0) * invPeak },
            b: bBins.map { Float($0) * invPeak },
            luma: yBins.map { Float($0) * invPeak },
            clippedLowPct: Double(lowClip) * 100.0 / Double(samples),
            clippedHighPct: Double(highClip) * 100.0 / Double(samples)
        )
    }

    nonisolated public static func makeClippingOverlay(from img: ImageU8) -> CGImage? {
        let w = img.cols
        let h = img.rows
        let ch = img.channels
        guard w > 0, h > 0, ch > 0, img.data.count >= w * h * ch else { return nil }

        let totalPixels = w * h
        var rgba = [UInt8](repeating: 0, count: totalPixels * 4)
        var hasClipped = false

        img.data.withUnsafeBufferPointer { srcBuf in
            rgba.withUnsafeMutableBufferPointer { dstBuf in
                guard let sp = srcBuf.baseAddress, let dp = dstBuf.baseAddress else { return }
                if ch >= 3 {
                    for i in 0..<totalPixels {
                        let s = i * ch
                        let r = sp[s]
                        let g = sp[s + 1]
                        let b = sp[s + 2]
                        if r >= 254 && g >= 254 && b >= 254 {
                            let d = i * 4
                            dp[d] = 210
                            dp[d + 1] = 28
                            dp[d + 2] = 36
                            dp[d + 3] = 210
                            hasClipped = true
                        } else if r <= 1 && g <= 1 && b <= 1 {
                            let d = i * 4
                            dp[d] = 24
                            dp[d + 1] = 92
                            dp[d + 2] = 210
                            dp[d + 3] = 210
                            hasClipped = true
                        }
                    }
                } else {
                    for i in 0..<totalPixels {
                        let v = sp[i * ch]
                        if v >= 254 {
                            let d = i * 4
                            dp[d] = 210
                            dp[d + 1] = 28
                            dp[d + 2] = 36
                            dp[d + 3] = 210
                            hasClipped = true
                        } else if v <= 1 {
                            let d = i * 4
                            dp[d] = 24
                            dp[d + 1] = 92
                            dp[d + 2] = 210
                            dp[d + 3] = 210
                            hasClipped = true
                        }
                    }
                }
            }
        }

        guard hasClipped else { return nil }
        let data = Data(rgba) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    public func cancelActiveVisuals() {
        _ = visualsGen.next()
    }

    public func requestActiveVisuals(
        image cg: CGImage?,
        computeHistogram needHistogram: Bool,
        computeClipping needClipping: Bool,
        completion: @escaping @MainActor (HistogramData?, CGImage?) -> Void
    ) {
        let counter = visualsGen
        let gen = counter.next()
        let sessionGen = rollSessionGen
        guard let cg, needHistogram || needClipping else { return }

        previewQueue.async { [weak self] in
            guard counter.current() == gen else { return }
            guard let u8 = Self.imageU8(from: cg, maxSide: needClipping ? 1200 : 640) else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.rollSessionGen == sessionGen, counter.current() == gen else { return }
                        completion(needHistogram ? HistogramData() : nil, nil)
                    }
                }
                return
            }
            guard counter.current() == gen else { return }
            let hist = needHistogram ? Self.computeHistogram(from: u8) : nil
            guard counter.current() == gen else { return }
            let clip = needClipping ? Self.makeClippingOverlay(from: u8) : nil
            guard counter.current() == gen else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.rollSessionGen == sessionGen, counter.current() == gen else { return }
                    completion(hist, clip)
                }
            }
        }
    }

    public func applyNeutralEyedropper(normalizedPoint: CGPoint, for index: Int) {
        guard let prev = previewer, boxes.indices.contains(index) else { return }
        let sessionGen = rollSessionGen
        let counter = eyedropperGen
        let gen = counter.next()
        let expectedBox = boxes[index]
        let crop = makeFrameCrop(at: index)
        let useIce = effectivePreviewICE
        let nx = min(max(Double(normalizedPoint.x), 0.0), 1.0)
        let ny = min(max(Double(normalizedPoint.y), 0.0), 1.0)

        previewQueue.async { [weak self] in
            guard counter.current() == gen else { return }
            guard let img = try? prev.frameImageU8(index: index, size: "big", crop: crop, original: false, icePreview: useIce),
                  img.rows > 0, img.cols > 0, img.channels >= 3 else {
                return
            }
            guard counter.current() == gen else { return }

            let cx = min(max(Int((nx * Double(img.cols)).rounded(.down)), 0), img.cols - 1)
            let cy = min(max(Int((ny * Double(img.rows)).rounded(.down)), 0), img.rows - 1)

            let y0 = max(0, cy - 2), y1 = min(img.rows - 1, cy + 2)
            let x0 = max(0, cx - 2), x1 = min(img.cols - 1, cx + 2)
            var sumR = 0.0, sumG = 0.0, sumB = 0.0
            var count = 0
            for y in y0...y1 {
                for x in x0...x1 {
                    sumR += Double(img[y, x, 0])
                    sumG += Double(img[y, x, 1])
                    sumB += Double(img[y, x, 2])
                    count += 1
                }
            }
            guard count > 0 else { return }

            let mr = max(sumR / Double(count), 1.0)
            let mg = max(sumG / Double(count), 1.0)
            let mb = max(sumB / Double(count), 1.0)

            let lr = 2.2 * log10(mr / 255.0)
            let lg = 2.2 * log10(mg / 255.0)
            let lb = 2.2 * log10(mb / 255.0)
            let lMean = (lr + lg + lb) / 3.0

            let scale = 500.0
            let dR = Int32(((lMean - lr) * scale).rounded())
            let dG = Int32(((lMean - lg) * scale).rounded())
            let dB = Int32(((lMean - lb) * scale).rounded())
            guard dR != 0 || dG != 0 || dB != 0 else { return }

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self,
                          self.rollSessionGen == sessionGen,
                          counter.current() == gen,
                          self.previewer === prev,
                          self.boxes.indices.contains(index),
                          self.boxes[index] == expectedBox else {
                        return
                    }
                    if !self.selectedFrameIndices.contains(index) {
                        self.selectedFrameIndices = [index]
                        self.primarySelectedFrameIndex = index
                    }
                    self.applyEditToSelection { edit in
                        edit.adjust.red = min(max(edit.adjust.red + dR, -500), 500)
                        edit.adjust.green = min(max(edit.adjust.green + dG, -500), 500)
                        edit.adjust.blue = min(max(edit.adjust.blue + dB, -500), 500)
                    }
                }
            }
        }
    }

    // MARK: - Previewer & Convenience Image Accessors

    public func currentPreviewSignature() -> String {
        let boxStr = boxes.map { "\($0.r0),\($0.c0),\($0.r1),\($0.c1)" }.joined(separator: ";")
        return "\(meta?.ribbon.path ?? "")|\(film.name)|\(engine.rawValue)|\(useICE)|\(rawBorders)|\(blackPoint)|\(boxStr)"
    }

    private var activePreviewerIfMatching: RollPreviewer? {
        guard let prev = previewer, previewerSignature == currentPreviewSignature() else {
            return nil
        }
        prev.setColourLock(colourLock)
        return prev
    }

    public func ensurePreviewerReady() {
        guard let m = meta, !m.ribbon.path.isEmpty, !boxes.isEmpty, !isBusy else { return }
        let sig = currentPreviewSignature()
        if previewerSignature == sig && (previewer != nil || !adjustImages.isEmpty) {
            return
        }
        preparePreviewer()
    }

    public func preparePreviewer(onReady: (() -> Void)? = nil) {
        guard let m = meta, !isBusy else { return }
        prescanCancelFlag?.value = true
        let cancelFlag = AtomicFlag(false)
        prescanCancelFlag = cancelFlag
        let sessionGen = rollSessionGen
        isBusy = true
        busyTitle = "PREPARING PREVIEWS"
        lastError = nil
        progressStep = "Loading frame previews..."
        progressFraction = 0.0
        if frameEdits.count != boxes.count {
            resetEditsToBoxCount()
        }
        let crops = makeFrameCrops(forAll: true)
        let env = buildEnv()
        let sig = currentPreviewSignature()
        let curColourLock = colourLock
        let t0 = Date()
        AppLogger.shared.info("preparePreviewer frames=\(crops.count) engine=\(engine.rawValue) ice=\(useICE && m.ir)", category: "image")
        let req = ExportRequest(
            ribbonURL: m.ribbon,
            irRibbonURL: m.irRibbon,
            irNoiseURL: m.irNoise,
            outDir: paths.tempDir,
            film: film,
            engine: engine,
            frames: crops,
            dmin: m.dmin,
            formats: [.jpeg],
            useICE: useICE && m.ir,
            blackPoint: blackPoint,
            rawBorders: rawBorders,
            colourLock: nil,
            rawURL: openedURL,
            baseK: m.baseK
        )

        rollJobQueue.async { [weak self] in
            do {
                let prev = try RollEngine.previewer(env: env, req: req, meta: m, cancel: cancelFlag) { step, frac in
                    Task { @MainActor [weak self] in
                        guard let self, self.rollSessionGen == sessionGen else { return }
                        self.progressStep = step
                        self.progressFraction = frac
                    }
                }
                if cancelFlag.value { throw PakonImageError.cancelled }
                prev.setColourLock(curColourLock)
                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(String(format: "previewer ready in %.2fs", dt), category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.prescanCancelFlag = nil
                    prev.setColourLock(self.colourLock)
                    self.previewer = prev
                    self.previewerSignature = sig
                    self.originalAdjustImages = [:]
                    _ = self.originalGen.next()
                    self.isBusy = false
                    self.refreshAllPreviews()
                    onReady?()
                }
            } catch PakonImageError.cancelled {
                AppLogger.shared.info("preparePreviewer cancelled", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.prescanCancelFlag = nil
                    self.isBusy = false
                    self.progressStep = "Cancelled"
                    self.progressFraction = 0.0
                    self.lastError = nil
                }
            } catch {
                AppLogger.shared.error("preparePreviewer failed: \(error.localizedDescription)", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.prescanCancelFlag = nil
                    self.isBusy = false
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    public func previewImageU8(for index: Int, size: String = "big", original: Bool = false, icePreview: Bool? = nil) -> ImageU8? {
        if let prev = previewer {
            guard boxes.indices.contains(index) else { return nil }
            let crop = makeFrameCrop(at: index)
            let useIce = icePreview ?? effectivePreviewICE
            return try? prev.frameImageU8(index: index, size: size, crop: crop, original: original, icePreview: useIce)
        }
        guard let cg = original ? (originalAdjustImages[index] ?? adjustImages[index]) : adjustImages[index] else {
            return nil
        }
        return Self.imageU8(from: cg)
    }

    private nonisolated static func imageU8(from cg: CGImage, maxSide: Int? = nil) -> ImageU8? {
        let srcW = cg.width
        let srcH = cg.height
        guard srcW > 0, srcH > 0 else { return nil }
        let w: Int
        let h: Int
        if let maxSide, maxSide > 0, max(srcW, srcH) > maxSide {
            let scale = Double(maxSide) / Double(max(srcW, srcH))
            w = min(maxSide, max(1, Int((Double(srcW) * scale).rounded())))
            h = min(maxSide, max(1, Int((Double(srcH) * scale).rounded())))
        } else {
            w = srcW
            h = srcH
        }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let drew: Bool = rgba.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w * 4,
                      space: cs,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drew else { return nil }

        let count = w * h
        var out = ImageU8(uninitializedRows: h, cols: w, channels: 3)
        rgba.withUnsafeBufferPointer { srcBuf in
            out.data.withUnsafeMutableBufferPointer { dstBuf in
                guard let sp = srcBuf.baseAddress, let dp = dstBuf.baseAddress else { return }
                for i in 0..<count {
                    let s = i * 4
                    let d = i * 3
                    dp[d] = sp[s]
                    dp[d + 1] = sp[s + 1]
                    dp[d + 2] = sp[s + 2]
                }
            }
        }
        return out
    }

    public func previewImage(for index: Int, size: String = "big", original: Bool = false, icePreview: Bool? = nil) -> CGImage? {
        if let prev = previewer, boxes.indices.contains(index) {
            let crop = makeFrameCrop(at: index)
            let useIce = icePreview ?? effectivePreviewICE
            return try? prev.frameCGImage(index: index, size: size, crop: crop, original: original, icePreview: useIce)
        }
        return original ? originalAdjustImages[index] : adjustImages[index]
    }

    public func loupeImage(for index: Int, icePreview: Bool? = nil) -> CGImage? {
        guard let prev = previewer, boxes.indices.contains(index) else {
            return displayImage(for: index)
        }
        let crop = makeFrameCrop(at: index)
        let useIce = icePreview ?? effectivePreviewICE
        guard let u8 = try? prev.renderFullResForLoupe(index: index, crop: crop, icePreview: useIce) else {
            return nil
        }
        return Output.cgImage(fromRGB8: u8)
    }

    public func cancelLoupeRequests() {
        _ = loupeGen.next()
    }

    public func requestLoupeImage(
        for index: Int,
        icePreview: Bool? = nil,
        completion: @escaping @MainActor (CGImage?) -> Void
    ) {
        let counter = loupeGen
        let gen = counter.next()
        let sessionGen = rollSessionGen
        guard let prev = previewer, boxes.indices.contains(index) else {
            completion(displayImage(for: index))
            return
        }
        let crop = makeFrameCrop(at: index)
        let useIce = icePreview ?? effectivePreviewICE
        previewQueue.async { [weak self] in
            guard counter.current() == gen else { return }
            guard let u8 = try? prev.renderFullResForLoupe(index: index, crop: crop, icePreview: useIce) else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.rollSessionGen == sessionGen, counter.current() == gen else { return }
                        completion(nil)
                    }
                }
                return
            }
            guard counter.current() == gen else { return }
            let cg = Output.cgImage(fromRGB8: u8)
            guard counter.current() == gen else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.rollSessionGen == sessionGen, counter.current() == gen else { return }
                    completion(cg)
                }
            }
        }
    }

    public func displayImage(for index: Int) -> CGImage? {
        if showOriginal, let orig = originalAdjustImages[index] {
            return orig
        }
        return adjustImages[index]
    }

    public func setShowOriginal(_ on: Bool) {
        guard showOriginal != on else { return }
        showOriginal = on
        if on {
            ensureOriginalPreviewsLoaded()
        }
    }

    private func priorityVisibleIndices() -> [Int] {
        guard !boxes.isEmpty else { return [] }
        switch adjustViewMode {
        case .one:
            let idx = min(max(0, primarySelectedFrameIndex ?? adjustPageStart), boxes.count - 1)
            return [idx]
        case .two, .four:
            let per = (adjustViewMode == .two) ? 2 : 4
            let start = min(max(0, adjustPageStart), max(0, boxes.count - 1))
            let end = min(boxes.count, start + per)
            var list = Array(start..<end)
            if let p = primarySelectedFrameIndex, boxes.indices.contains(p), !list.contains(p) {
                list.insert(p, at: 0)
            }
            return list
        case .roll:
            if let p = primarySelectedFrameIndex, boxes.indices.contains(p) {
                return [p]
            }
            return []
        }
    }

    public func ensureOriginalPreviewsLoaded() {
        guard let prev = previewer, !boxes.isEmpty else { return }
        let missingSet = Set((0..<boxes.count).filter { originalAdjustImages[$0] == nil })
        guard !missingSet.isEmpty else { return }

        let priorityOrder = priorityVisibleIndices().filter { missingSet.contains($0) }
        let prioritySet = Set(priorityOrder)
        let remainingOrder = missingSet.subtracting(prioritySet).sorted()

        let priorityItems: [(Int, FrameCrop)] = priorityOrder.map { ($0, makeFrameCrop(at: $0)) }
        let remainingItems: [(Int, FrameCrop)] = remainingOrder.map { ($0, makeFrameCrop(at: $0)) }

        let sessionGen = rollSessionGen
        let counter = originalGen
        let gen = counter.next()

        previewQueue.async { [weak self] in
            let streamer = TileBatchStreamer { batch in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.rollSessionGen == sessionGen, counter.current() == gen else { return }
                        var updated = self.originalAdjustImages
                        for (k, v) in batch {
                            updated[k] = v
                        }
                        self.originalAdjustImages = updated
                    }
                }
            }

            Self.renderBatch(
                items: priorityItems.map { ($0.0, $0.1, "big") },
                prev: prev,
                original: true,
                icePreview: false,
                counter: counter,
                gen: gen,
                streamer: streamer,
                flushAfterCompletion: true
            )
            Self.renderBatch(
                items: remainingItems.map { ($0.0, $0.1, "big") },
                prev: prev,
                original: true,
                icePreview: false,
                counter: counter,
                gen: gen,
                streamer: streamer,
                flushAfterCompletion: true
            )
        }
    }

    nonisolated private static func renderBatch(
        items: [(index: Int, crop: FrameCrop, size: String)],
        prev: RollPreviewer,
        original: Bool,
        icePreview: Bool,
        counter: PreviewGenCounter,
        gen: UInt64,
        streamer: TileBatchStreamer,
        flushAfterCompletion: Bool
    ) {
        guard !items.isEmpty, counter.current() == gen else { return }
        if items.count == 1 {
            let item = items[0]
            if counter.current() == gen,
               let cg = try? prev.frameCGImage(index: item.index, size: item.size, crop: item.crop, original: original, icePreview: icePreview),
               counter.current() == gen {
                streamer.record(item.index, image: cg, forceFlush: flushAfterCompletion)
            }
        } else {
            let maxWorkers = min(items.count, min(max(2, ProcessInfo.processInfo.activeProcessorCount / 2), 6))
            let nextIdx = WorkIndexCounter(count: items.count)
            ParallelContext.withOuterParallelism {
                DispatchQueue.concurrentPerform(iterations: maxWorkers) { _ in
                    ParallelContext.withOuterParallelism {
                        while counter.current() == gen, let k = nextIdx.next() {
                            let item = items[k]
                            if let cg = try? prev.frameCGImage(index: item.index, size: item.size, crop: item.crop, original: original, icePreview: icePreview),
                               counter.current() == gen {
                                streamer.record(item.index, image: cg, forceFlush: false)
                            }
                        }
                    }
                }
            }
            if flushAfterCompletion && counter.current() == gen {
                streamer.flush()
            }
        }
    }

    public func refreshAllPreviews() {
        guard previewer != nil else { return }
        _ = previewGen.next()
        dirtyPreviewIndices = Set(0..<boxes.count)
        let focus = priorityVisibleIndices()
        if !focus.isEmpty {
            focusedPreviewRequest = FocusedPreviewRequest(
                indices: focus,
                preferBig: (adjustViewMode == .one && preferBigSinglePreview)
            )
        } else {
            focusedPreviewRequest = nil
        }
        drainPendingPreviewRender()
    }

    public func refreshSelectedPreviews(preferBig: Bool? = nil) {
        guard previewer != nil else { return }
        let validSelected = selectedFrameIndices.filter { boxes.indices.contains($0) }.sorted()
        if let explicitBig = preferBig {
            // Navigation / focus request: last-wins replacement, never union aborted frames or pollute dirtyPreviewIndices.
            let targetIndices: [Int]
            if adjustViewMode == .one {
                let idx = min(max(0, primarySelectedFrameIndex ?? adjustPageStart), max(0, boxes.count - 1))
                targetIndices = boxes.indices.contains(idx) ? [idx] : validSelected
            } else {
                targetIndices = validSelected
            }
            guard !targetIndices.isEmpty else { return }
            _ = previewGen.next()
            focusedPreviewRequest = FocusedPreviewRequest(indices: targetIndices, preferBig: explicitBig)
            drainPendingPreviewRender()
        } else {
            guard !validSelected.isEmpty else { return }
            refreshEditedPreviews(editedIndices: Set(validSelected))
        }
    }

    public func reprioritizeVisiblePreviewsIfDirty() {
        guard previewer != nil else { return }
        guard !dirtyPreviewIndices.isEmpty || !inFlightDirtyIndices.isEmpty else { return }
        let vis = priorityVisibleIndices()
        guard !vis.isEmpty else { return }
        let dirtyPool = dirtyPreviewIndices.union(inFlightDirtyIndices)
        guard vis.contains(where: { dirtyPool.contains($0) }) else { return }
        _ = previewGen.next()
        focusedPreviewRequest = FocusedPreviewRequest(
            indices: vis,
            preferBig: (adjustViewMode == .one && preferBigSinglePreview)
        )
        drainPendingPreviewRender()
    }

    func refreshEditedPreviews(editedIndices: Set<Int>) {
        guard previewer != nil else { return }
        let validEdited = editedIndices.filter { boxes.indices.contains($0) }
        guard !validEdited.isEmpty else { return }
        _ = previewGen.next()
        dirtyPreviewIndices.formUnion(validEdited)
        if adjustViewMode == .one {
            let idx = min(max(0, primarySelectedFrameIndex ?? adjustPageStart), max(0, boxes.count - 1))
            if boxes.indices.contains(idx) && dirtyPreviewIndices.contains(idx) {
                focusedPreviewRequest = FocusedPreviewRequest(indices: [idx], preferBig: preferBigSinglePreview)
            }
        } else {
            let vis = priorityVisibleIndices().filter { dirtyPreviewIndices.contains($0) }
            if !vis.isEmpty {
                focusedPreviewRequest = FocusedPreviewRequest(indices: vis, preferBig: false)
            }
        }
        drainPendingPreviewRender()
    }

    private func drainPendingPreviewRender() {
        guard !previewRenderInFlight else { return }
        guard focusedPreviewRequest != nil || !dirtyPreviewIndices.isEmpty else { return }
        guard let prev = previewer, !boxes.isEmpty else {
            focusedPreviewRequest = nil
            dirtyPreviewIndices.removeAll()
            return
        }

        let focused = focusedPreviewRequest
        focusedPreviewRequest = nil

        let dirty = dirtyPreviewIndices.filter { boxes.indices.contains($0) }
        dirtyPreviewIndices.removeAll()

        var bigSet = Set<Int>()
        var priorityOrder: [Int] = []
        var seenPriority = Set<Int>()

        if let focused {
            let validFocused = focused.indices.filter { boxes.indices.contains($0) }
            if focused.preferBig, let primaryBig = validFocused.first {
                bigSet.insert(primaryBig)
            }
            for i in validFocused where seenPriority.insert(i).inserted {
                priorityOrder.append(i)
            }
        }

        for i in priorityVisibleIndices() where (dirty.contains(i) || bigSet.contains(i)) && seenPriority.insert(i).inserted {
            priorityOrder.append(i)
        }

        let remainingDirty = dirty.filter { !seenPriority.contains($0) }.sorted()

        let priorityItems: [(index: Int, crop: FrameCrop, size: String)] = priorityOrder.map { i in
            (i, makeFrameCrop(at: i), "big")
        }
        let backgroundItems: [(index: Int, crop: FrameCrop, size: String)] = remainingDirty.map { i in
            (i, makeFrameCrop(at: i), "big")
        }

        guard !priorityItems.isEmpty || !backgroundItems.isEmpty else { return }

        previewRenderInFlight = true
        inFlightDirtyIndices = dirty
        let sessionGen = rollSessionGen
        let counter = previewGen
        let gen = counter.current()
        let useIce = effectivePreviewICE

        previewQueue.async { [weak self] in
            let streamer = TileBatchStreamer { batch in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.rollSessionGen == sessionGen, counter.current() == gen else { return }
                        var updated = self.adjustImages
                        for (k, v) in batch {
                            updated[k] = v
                            self.inFlightDirtyIndices.remove(k)
                        }
                        self.adjustImages = updated
                    }
                }
            }

            Self.renderBatch(
                items: priorityItems,
                prev: prev,
                original: false,
                icePreview: useIce,
                counter: counter,
                gen: gen,
                streamer: streamer,
                flushAfterCompletion: true
            )
            Self.renderBatch(
                items: backgroundItems,
                prev: prev,
                original: false,
                icePreview: useIce,
                counter: counter,
                gen: gen,
                streamer: streamer,
                flushAfterCompletion: true
            )

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    if counter.current() != gen, !self.inFlightDirtyIndices.isEmpty {
                        self.dirtyPreviewIndices.formUnion(self.inFlightDirtyIndices)
                    }
                    self.inFlightDirtyIndices.removeAll()
                    self.previewRenderInFlight = false
                    self.drainPendingPreviewRender()
                }
            }
        }
    }

    public func setColourLock(_ on: Bool) {
        colourLock = on
        previewer?.setColourLock(on)
        refreshAllPreviews()
    }

    public func selectFrame(index i: Int, shift: Bool, command: Bool) {
        guard i >= 0 && i < boxes.count else { return }
        if command {
            if selectedFrameIndices.contains(i) {
                selectedFrameIndices.remove(i)
                if primarySelectedFrameIndex == i {
                    primarySelectedFrameIndex = selectedFrameIndices.sorted().first
                }
            } else {
                selectedFrameIndices.insert(i)
                primarySelectedFrameIndex = i
            }
        } else if shift, let anchor = primarySelectedFrameIndex {
            let lo = min(anchor, i), hi = max(anchor, i)
            selectedFrameIndices = Set(lo...hi)
        } else {
            selectedFrameIndices = [i]
            primarySelectedFrameIndex = i
        }
    }

    public func selectFrameRange(anchor: Int, active: Int) {
        guard !boxes.isEmpty else { return }
        let a = min(max(0, anchor), boxes.count - 1)
        let b = min(max(0, active), boxes.count - 1)
        selectedFrameIndices = Set(min(a, b)...max(a, b))
        primarySelectedFrameIndex = b
    }

    public func selectAllFrames() {
        selectedFrameIndices = Set(0..<boxes.count)
        if primarySelectedFrameIndex == nil && !boxes.isEmpty {
            primarySelectedFrameIndex = 0
        }
    }

    public func setSkipForSelection(_ skip: Bool) {
        var edits = frameEdits
        var changed = false
        for i in selectedFrameIndices where i < edits.count {
            if edits[i].skip != skip {
                edits[i].skip = skip
                changed = true
            }
        }
        if changed {
            if continuousEditDepth == 0 {
                pushAdjustUndo(currentAdjustSnapshot())
            }
            frameEdits = edits
        }
    }

    public func applyEditToSelection(_ mutate: (inout FrameEdit) -> Void) {
        var edits = frameEdits
        var origImages = originalAdjustImages
        var editsChanged = false
        var dirtyIndices: Set<Int> = []
        var invalidatedOriginal = false
        let preSnapshot = (continuousEditDepth == 0) ? currentAdjustSnapshot() : nil
        for i in selectedFrameIndices where i < edits.count {
            let old = edits[i]
            mutate(&edits[i])
            let new = edits[i]
            if new != old {
                editsChanged = true
            }
            if new.orient != old.orient {
                origImages.removeValue(forKey: i)
                invalidatedOriginal = true
                dirtyIndices.insert(i)
            } else if new.adjust != old.adjust {
                dirtyIndices.insert(i)
            }
        }
        if editsChanged {
            if let preSnapshot {
                pushAdjustUndo(preSnapshot)
            }
            frameEdits = edits
        }
        if invalidatedOriginal {
            originalAdjustImages = origImages
            _ = originalGen.next()
        }
        if !dirtyIndices.isEmpty {
            refreshEditedPreviews(editedIndices: dirtyIndices)
        }
        if invalidatedOriginal && showOriginal {
            ensureOriginalPreviewsLoaded()
        }
    }

    public func resetSelectedEdits() {
        applyEditToSelection { edit in
            edit = FrameEdit()
        }
    }

    // MARK: - Auto Grade (NLP-Style Pooled Analysis)

    public func autoGradeSelectedFrames(flavor: AutoGrade.Flavor? = nil, onComplete: (() -> Void)? = nil) {
        guard !isAutoGrading, !isBusy, let prev = previewer, !boxes.isEmpty else {
            return
        }
        let indices = selectedFrameIndices
            .filter { boxes.indices.contains($0) && $0 < frameEdits.count }
            .sorted()
        guard !indices.isEmpty else { return }

        let activeFlavor = flavor ?? autoGradeFlavor
        if autoGradeFlavor != activeFlavor {
            autoGradeFlavor = activeFlavor
        }
        let sessionGen = rollSessionGen
        let counter = autoGradeGen
        let gen = counter.next()
        let isGrey = film.isGrey
        let items: [(index: Int, crop: FrameCrop, expectedBox: FrameBox)] = indices.map { idx in
            let b = boxes[idx]
            let orient = frameEdits[idx].orient
            return (
                index: idx,
                crop: FrameCrop(r0: b.r0, c0: b.c0, r1: b.r1, c1: b.c1, orient: orient, adj: nil),
                expectedBox: b
            )
        }

        isAutoGrading = true
        let t0 = Date()
        AppLogger.shared.info("autoGrade start count=\(items.count) grey=\(isGrey) flavor=\(activeFlavor.rawValue)", category: "image")

        previewQueue.async { [weak self] in
            var statsByPos = [AutoGrade.FrameStats?](repeating: nil, count: items.count)
            let statsLock = NSLock()
            let maxWorkers = min(items.count, min(max(2, ProcessInfo.processInfo.activeProcessorCount / 2), 6))

            if items.count == 1 {
                if counter.current() == gen {
                    let item = items[0]
                    if let img = try? prev.frameImageU8(
                        index: item.index,
                        size: "small",
                        crop: item.crop,
                        original: false,
                        icePreview: false
                    ) {
                        statsByPos[0] = AutoGrade.analyze(image: img)
                    }
                }
            } else {
                let nextIdx = WorkIndexCounter(count: items.count)
                ParallelContext.withOuterParallelism {
                    DispatchQueue.concurrentPerform(iterations: maxWorkers) { _ in
                        ParallelContext.withOuterParallelism {
                            while counter.current() == gen, let pos = nextIdx.next() {
                                let item = items[pos]
                                guard let img = try? prev.frameImageU8(
                                    index: item.index,
                                    size: "small",
                                    crop: item.crop,
                                    original: false,
                                    icePreview: false
                                ) else { continue }
                                let st = AutoGrade.analyze(image: img)
                                statsLock.lock()
                                statsByPos[pos] = st
                                statsLock.unlock()
                            }
                        }
                    }
                }
            }

            guard counter.current() == gen else { return }

            var analyzed: [(index: Int, stats: AutoGrade.FrameStats)] = []
            analyzed.reserveCapacity(items.count)
            for (pos, st) in statsByPos.enumerated() {
                if let st {
                    analyzed.append((index: items[pos].index, stats: st))
                }
            }

            let grades = AutoGrade.solve(frames: analyzed, isGrey: isGrey, flavor: activeFlavor)
            let dt = Date().timeIntervalSince(t0)

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.rollSessionGen == sessionGen, counter.current() == gen else { return }
                    self.isAutoGrading = false
                    guard self.previewer === prev else { return }
                    for item in items {
                        guard self.boxes.indices.contains(item.index),
                              self.boxes[item.index] == item.expectedBox else {
                            return
                        }
                    }
                    AppLogger.shared.info(
                        String(format: "autoGrade solved %d frames in %.3fs", grades.count, dt),
                        category: "image"
                    )
                    self.applyAutoGradeResults(grades)
                    onComplete?()
                }
            }
        }
    }

    public func applyAutoGradeResults(_ grades: [Int: AutoGrade.Result]) {
        guard !grades.isEmpty else { return }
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
            next.adjust.saturation = min(max(grade.saturation, -5), 5)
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
            // Preserve sharpness, tone, orient, and skip untouched.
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

    private func makeFrameCrop(at index: Int) -> FrameCrop {
        let b = boxes[index]
        let edit = index < frameEdits.count ? frameEdits[index] : FrameEdit()
        return FrameCrop(r0: b.r0, c0: b.c0, r1: b.r1, c1: b.c1, orient: edit.orient, adj: edit.adjust.cleaned)
    }

    public func makeFrameCrops(forAll: Bool = false) -> [FrameCrop] {
        var out: [FrameCrop] = []
        out.reserveCapacity(boxes.count)
        for (i, b) in boxes.enumerated() {
            let edit = i < frameEdits.count ? frameEdits[i] : FrameEdit()
            if !forAll && edit.skip { continue }
            out.append(FrameCrop(r0: b.r0, c0: b.c0, r1: b.r1, c1: b.c1, orient: edit.orient, adj: edit.adjust.cleaned))
        }
        return out
    }

    private func parsedDxOverride(meta m: RollMeta) -> FilmInfo? {
        let trimmedName = dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIso = dxIsoOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let isoVal = UInt32(trimmedIso)
        if !trimmedName.isEmpty {
            return FilmInfo(
                name: trimmedName,
                iso: isoVal ?? m.dx?.iso ?? 0,
                product: m.dx?.product ?? 0,
                generation: m.dx?.generation ?? 0
            )
        }
        if let isoVal {
            return FilmInfo(
                name: m.dx?.name,
                iso: isoVal,
                product: m.dx?.product ?? 0,
                generation: m.dx?.generation ?? 0
            )
        }
        return nil
    }

    private func buildContactSheetHeader(outDir: URL, meta m: RollMeta, dxOverride: FilmInfo?, frameCount: Int) -> ContactSheetHeader {
        let filmLine: String = {
            if let name = dxOverride?.name, !name.isEmpty {
                return dxOverride!.iso > 0 ? "\(name) (\(dxOverride!.iso))" : name
            }
            if let dx = m.dx, let name = dx.name, !name.isEmpty {
                return dx.iso > 0 ? "\(name) (\(dx.iso))" : name
            }
            return film.name.uppercased()
        }()
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return ContactSheetHeader(
            orderName: outDir.lastPathComponent,
            filmLine: filmLine,
            frameCount: frameCount,
            dateString: df.string(from: Date())
        )
    }

    public func cancelExport() {
        exportCancelFlag?.value = true
        if isExporting {
            exportProgressStep = "Cancelling..."
        }
    }

    public func runExport(requestedOrderName: String?, formats: Set<ExportFormat>, destinationRoot: URL? = nil) {
        guard let m = meta, !isExporting, !isBusy else { return }
        flushPendingSidecarSave()
        let sessionGen = rollSessionGen
        lastError = nil
        let outDir: URL
        do {
            let destRoot = destinationRoot ?? settingsStore.loadSettings().resolvedExportDir
            outDir = try OrderManager.resolveOrderDirectory(
                in: destRoot,
                requestedName: requestedOrderName,
                overwriteExisting: true
            )
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            OrderManager.cleanupStaleFrames(in: outDir, formats: formats)
        } catch {
            lastError = error.localizedDescription
            return
        }

        let cancelFlag = AtomicFlag(false)
        exportCancelFlag = cancelFlag
        let tempDir = paths.tempDir
        isExporting = true
        exportProgressStep = "Exporting..."
        exportProgressFraction = 0.0
        contactSheetImage = nil
        let crops = makeFrameCrops(forAll: false)
        let env = buildEnv()
        let t0 = Date()
        let dxOverride = parsedDxOverride(meta: m)
        let header = buildContactSheetHeader(outDir: outDir, meta: m, dxOverride: dxOverride, frameCount: crops.count)
        let quality = min(max(jpegQuality, 1), 100)
        let matchedPreviewer = activePreviewerIfMatching
        let fmtNames = formats.map(\.rawValue).sorted().joined(separator: ",")
        AppLogger.shared.info("export start outDir=\(outDir.path) frames=\(crops.count) formats=[\(fmtNames)] quality=\(quality)", category: "image")
        let req = ExportRequest(
            ribbonURL: m.ribbon,
            irRibbonURL: m.irRibbon,
            irNoiseURL: m.irNoise,
            outDir: outDir,
            film: film,
            engine: engine,
            frames: crops,
            dmin: m.dmin,
            formats: formats,
            useICE: useICE && m.ir,
            blackPoint: blackPoint,
            rawBorders: rawBorders,
            lockRollColour: colourLock,
            rawURL: openedURL,
            baseK: m.baseK,
            jpegQuality: quality,
            dxFilmOverride: dxOverride,
            contactHeader: header
        )

        rollJobQueue.async { [weak self] in
            self?.sidecarQueue.sync {}
            AppPaths.clearTempDir(tempDir, full: false)
            do {
                let files = try RollEngine.exportFrames(
                    env: env,
                    req: req,
                    previewer: matchedPreviewer,
                    cancel: cancelFlag
                ) { step, frac in
                    Task { @MainActor [weak self] in
                        guard let self, self.rollSessionGen == sessionGen else { return }
                        self.exportProgressStep = step
                        self.exportProgressFraction = frac
                    }
                }
                let cs = formats.contains(.contact) ? outDir.appendingPathComponent("contact_sheet.jpg") : nil
                let csCG = cs.flatMap { Self.loadCGImageUncached(from: $0) }
                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(String(format: "export finished in %.2fs frames=%d dir=%@", dt, files.count, outDir.lastPathComponent), category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.exportCancelFlag = nil
                    self.exportedFrames = files
                    self.exportedOrderDir = outDir
                    self.contactSheetURL = cs
                    self.contactSheetImage = csCG
                    self.isExporting = false
                    self.exportProgressStep = "Export complete"
                    self.exportProgressFraction = 1.0
                    self.onExportComplete?()
                }
            } catch PakonImageError.cancelled {
                AppLogger.shared.info("export cancelled", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.exportCancelFlag = nil
                    self.isExporting = false
                    self.exportProgressStep = "Cancelled"
                    self.exportProgressFraction = 0.0
                    self.lastError = nil
                }
            } catch {
                AppLogger.shared.error("export failed: \(error.localizedDescription)", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.exportCancelFlag = nil
                    self.isExporting = false
                    self.lastError = error.localizedDescription
                }
            }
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
        contactSheetImage: CGImage? = nil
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
        self.originalAdjustImages = originalAdjustImages
        self.showOriginal = false
        self.exportedFrames = exportedFrames
        self.exportedOrderDir = exportedOrderDir
        self.contactSheetURL = contactSheetURL
        if let contactSheetImage {
            self.contactSheetImage = contactSheetImage
        } else if let cs = contactSheetURL,
                  let src = CGImageSourceCreateWithURL(cs as CFURL, nil) {
            self.contactSheetImage = CGImageSourceCreateImageAtIndex(src, 0, nil)
        } else {
            self.contactSheetImage = nil
        }
        self.previewerSignature = currentPreviewSignature()
        self.dirtyPreviewIndices.removeAll()
        self.inFlightDirtyIndices.removeAll()
        self.focusedPreviewRequest = nil
        _ = previewGen.next()
        _ = originalGen.next()
        _ = visualsGen.next()
        _ = loupeGen.next()
        _ = eyedropperGen.next()
        isRestoringEdits = false
        resetUndoHistory()
    }
}
