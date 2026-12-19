import Foundation
import CoreGraphics
import ImageIO
import Combine
import PakonProto
@preconcurrency import PakonImage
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

private final class PreviewGenCounter: @unchecked Sendable {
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

@MainActor
public final class RollManager: ObservableObject {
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
    @Published public var engine: ColorEngineKind = .psi3
    @Published public var useICE: Bool = true
    @Published public var rawBorders: Bool = false
    @Published public var colourLock: Bool = false
    @Published public var blackPoint: Bool = false

    @Published public private(set) var isBusy: Bool = false
    @Published public private(set) var progressStep: String = ""
    @Published public private(set) var progressFraction: Double = 0.0
    @Published public private(set) var lastError: String?

    @Published public private(set) var meta: RollMeta?
    @Published public private(set) var previewStripImage: CGImage?
    @Published public var boxes: [FrameBox] = []
    @Published public var selectedBoxID: UUID?

    @Published public var frameEdits: [FrameEdit] = []
    @Published public var selectedFrameIndices: Set<Int> = []
    @Published public var primarySelectedFrameIndex: Int?
    @Published public private(set) var adjustImages: [Int: CGImage] = [:]
    @Published public private(set) var originalAdjustImages: [Int: CGImage] = [:]
    @Published public var showOriginal: Bool = false

    @Published public private(set) var isExporting: Bool = false
    @Published public private(set) var exportProgressStep: String = ""
    @Published public private(set) var exportProgressFraction: Double = 0.0
    @Published public private(set) var exportedFrames: [FrameFiles] = []
    @Published public private(set) var exportedOrderDir: URL?
    @Published public private(set) var contactSheetURL: URL?
    @Published public private(set) var contactSheetImage: CGImage?

    public let paths: AppPaths
    public let settingsStore: SettingsStore
    public var onExportComplete: (() -> Void)?
    public var preferBigSinglePreview: Bool = false
    public var boxesDirty: Bool = false

    private enum PendingPreviewRequest {
        case all
        case selected(indices: Set<Int>, preferBig: Bool)
    }

    private var rollSessionGen: UInt64 = 0
    private var userModifiedFilm: Bool = false
    private var userModifiedFormat: Bool = false
    private var isApplyingInferredSelection: Bool = false
    private var previewer: RollPreviewer?
    private var previewerSignature: String?
    private let previewGen = PreviewGenCounter()
    private let originalGen = PreviewGenCounter()
    private var previewRenderInFlight: Bool = false
    private var inFlightPreviewRequest: PendingPreviewRequest?
    private var pendingPreviewRequest: PendingPreviewRequest?
    private var persistBoxesInFlight: Bool = false
    private var pendingBoxesPersist: (url: URL, rows: Int, cols: Int, boxes: [[Int]])?
    private let bgQueue = DispatchQueue(label: "pakon.roll.worker", qos: .userInitiated)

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
    }

    public func clearTempDirAsync(full: Bool = true) {
        let tempDir = paths.tempDir
        bgQueue.async {
            AppPaths.clearTempDir(tempDir, full: full)
        }
    }

    public func openRaw(_ url: URL) {
        rollSessionGen &+= 1
        let sessionGen = rollSessionGen
        userModifiedFilm = false
        userModifiedFormat = false
        isBusy = false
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
        previewer = nil
        previewerSignature = nil
        previewRenderInFlight = false
        inFlightPreviewRequest = nil
        pendingPreviewRequest = nil
        _ = previewGen.next()
        _ = originalGen.next()
        exportedFrames = []
        exportedOrderDir = nil
        contactSheetURL = nil
        contactSheetImage = nil

        let expectedURL = url
        bgQueue.async { [weak self] in
            let sideFilm = Sidecar.getString(url, section: .film).flatMap(FilmKind.init(name:))
            let inf: FilmKind? = sideFilm == nil ? FilmClassifier.inferFilmKindFromRaw(url) : nil
            let sideFmt = Sidecar.getString(url, section: .format).flatMap(FrameFormat.init(rawValue:))
            Task { @MainActor [weak self] in
                guard let self, self.rollSessionGen == sessionGen, self.openedURL == expectedURL else { return }
                self.isApplyingInferredSelection = true
                defer { self.isApplyingInferredSelection = false }
                if !self.userModifiedFilm {
                    if let sideFilm {
                        self.film = sideFilm
                    } else if let inf {
                        self.inferredFilm = inf
                        self.film = inf
                    }
                }
                if !self.userModifiedFormat, let sideFmt {
                    self.format = sideFmt
                }
                AppLogger.shared.info("openRaw \(url.lastPathComponent) film=\(self.film.name) inferred=\(self.inferredFilm?.name ?? "nil") format=\(self.format.rawValue)", category: "image")
            }
        }
    }

    public func openPlanarFolder(_ dir: URL) {
        lastError = nil
        let files = PlanarFolder.planarFiles(in: dir)
        guard !files.isEmpty else {
            lastError = "No planar RAWs found in \(dir.path)"
            AppLogger.shared.warn("openPlanarFolder empty: \(dir.path)", category: "image")
            return
        }
        rollSessionGen &+= 1
        userModifiedFilm = false
        userModifiedFormat = false
        isBusy = false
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
        previewer = nil
        previewerSignature = nil
        previewRenderInFlight = false
        inFlightPreviewRequest = nil
        pendingPreviewRequest = nil
        _ = previewGen.next()
        _ = originalGen.next()
        exportedFrames = []
        exportedOrderDir = nil
        contactSheetURL = nil
        contactSheetImage = nil
        AppLogger.shared.info("openPlanarFolder \(dir.lastPathComponent) (\(files.count) files)", category: "image")
    }

    private func buildEnv() -> RollEnv {
        let eepDir = RollEnv.findEepromDir(eepromRoot: paths.eepromDir)
        return RollEnv(repoRoot: paths.resourceRoot, tempDir: paths.tempDir, eepromDir: eepDir)
    }

    public func runPrescan(onReady: (() -> Void)? = nil) {
        guard let url = openedURL, !isBusy else { return }
        rollSessionGen &+= 1
        let sessionGen = rollSessionGen
        isBusy = true
        lastError = nil
        progressStep = "Starting prescan..."
        progressFraction = 0.0

        let tempDir = paths.tempDir
        let env = buildEnv()
        let curFilm = film
        let curFmt = format
        let isPlanar = isPlanarRoll
        let t0 = Date()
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
        inFlightPreviewRequest = nil
        pendingPreviewRequest = nil
        showOriginal = false
        _ = previewGen.next()
        _ = originalGen.next()
        AppLogger.shared.info("prescan start url=\(url.lastPathComponent) planar=\(isPlanar) film=\(curFilm.name) format=\(curFmt.rawValue)", category: "image")

        bgQueue.async { [weak self] in
            AppPaths.clearTempDir(tempDir, full: true)
            if !isPlanar {
                try? Sidecar.set(url, section: .film, value: curFilm.name)
                try? Sidecar.set(url, section: .format, value: curFmt.rawValue)
            }
            do {
                let m: RollMeta
                if isPlanar {
                    m = try PlanarFolder.assemblePlanarRoll(env: env, dir: url, film: curFilm) { step, frac in
                        Task { @MainActor [weak self] in
                            guard let self, self.rollSessionGen == sessionGen else { return }
                            self.progressStep = step
                            self.progressFraction = frac
                        }
                    }
                } else {
                    m = try RollEngine.prescan(env: env, rawURL: url, film: curFilm, format: curFmt) { step, frac in
                        Task { @MainActor [weak self] in
                            guard let self, self.rollSessionGen == sessionGen else { return }
                            self.progressStep = step
                            self.progressFraction = frac
                        }
                    }
                }

                // Restore saved crops from sidecar if matching dimensions and valid bounds
                var initialBoxes = m.boxes.map { FrameBox(r0: $0[0], c0: $0[1], r1: $0[2], c1: $0[3]) }
                if !isPlanar, let saved = Sidecar.getDict(url, section: .crops),
                   saved["rows"] as? Int == m.rows,
                   saved["cols"] as? Int == m.cols,
                   let arr = saved["boxes"] as? [[Int]], !arr.isEmpty {
                    let restored: [FrameBox] = arr.compactMap { b in
                        guard b.count == 4 else { return nil }
                        let (r0, c0, r1, c1) = (b[0], b[1], b[2], b[3])
                        guard 0 <= r0, r0 < r1, r1 <= m.rows,
                              0 <= c0, c0 < c1, c1 <= m.cols else { return nil }
                        return FrameBox(r0: r0, c0: c0, r1: r1, c1: c1)
                    }
                    if !restored.isEmpty {
                        initialBoxes = restored
                    }
                }

                var stripCG: CGImage?
                if let src = CGImageSourceCreateWithURL(m.preview as CFURL, nil) {
                    stripCG = CGImageSourceCreateImageAtIndex(src, 0, nil)
                }

                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(
                    String(format: "prescan ready in %.2fs rows=%d cols=%d boxes=%d ir=%d oem=%d",
                           dt, m.rows, m.cols, initialBoxes.count, m.ir ? 1 : 0, m.oem ? 1 : 0),
                    category: "image"
                )
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.meta = m
                    self.previewStripImage = stripCG
                    self.boxes = initialBoxes
                    self.boxesDirty = false
                    self.selectedBoxID = initialBoxes.first?.id
                    self.resetEditsToBoxCount()
                    self.isBusy = false
                    self.progressStep = "Ready"
                    self.progressFraction = 1.0
                    onReady?()
                }
            } catch {
                AppLogger.shared.error("prescan failed: \(error.localizedDescription)", category: "image")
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
        let curFilm = film
        let curFmt = format
        AppLogger.shared.info("autoframe start film=\(curFilm.name) format=\(curFmt.rawValue)", category: "image")
        bgQueue.async { [weak self] in
            do {
                let af = try RollEngine.autoframe(ribbonURL: m.ribbon, film: curFilm, format: curFmt, strips: m.strips)
                let newBoxes = af.boxes.map { FrameBox(r0: $0[0], c0: $0[1], r1: $0[2], c1: $0[3]) }
                AppLogger.shared.info("autoframe found \(newBoxes.count) frames (len=\(af.length) pitch=\(af.pitch))", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.boxes = newBoxes
                    self.boxesDirty = true
                    self.selectedBoxID = newBoxes.first?.id
                    self.previewerSignature = nil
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

    public func addDefaultBox() {
        guard let m = meta else { return }
        let len = Framing.geometry(width: m.cols, format: format).length
        let start = boxes.last.map { min($0.r1 + 80, max(0, m.rows - len)) } ?? 0
        let box = FrameBox(r0: start, c0: 0, r1: min(start + len, m.rows), c1: m.cols)
        boxes.append(box)
        let newIdx = boxes.count - 1
        if frameEdits.count == newIdx {
            frameEdits.append(FrameEdit())
        } else {
            var edits = frameEdits
            if edits.count < boxes.count {
                edits.append(contentsOf: repeatElement(FrameEdit(), count: boxes.count - edits.count))
            } else if edits.count > boxes.count {
                edits = Array(edits.prefix(boxes.count))
            }
            frameEdits = edits
        }
        selectedBoxID = box.id
        selectedFrameIndices = [newIdx]
        primarySelectedFrameIndex = newIdx
        boxesDirty = true
        previewerSignature = nil
        _ = previewGen.next()
        _ = originalGen.next()
        persistBoxes()
    }

    public func deleteSelectedBox() {
        guard let sid = selectedBoxID, let idx = boxes.firstIndex(where: { $0.id == sid }) else { return }
        boxes.remove(at: idx)
        if idx < frameEdits.count {
            frameEdits.remove(at: idx)
        } else if frameEdits.count > boxes.count {
            frameEdits = Array(frameEdits.prefix(boxes.count))
        }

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
            pendingPreviewRequest = nil
            inFlightPreviewRequest = nil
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
    }

    public func persistBoxes() {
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
        bgQueue.async { [weak self] in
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
        frameEdits = (0..<boxes.count).map { _ in FrameEdit() }
        selectedFrameIndices = boxes.isEmpty ? [] : [0]
        primarySelectedFrameIndex = boxes.isEmpty ? nil : 0
        originalAdjustImages = [:]
        _ = originalGen.next()
    }

    public func currentPreviewSignature() -> String {
        let boxStr = boxes.map { "\($0.r0),\($0.c0),\($0.r1),\($0.c1)" }.joined(separator: ";")
        return "\(meta?.ribbon.path ?? "")|\(film.name)|\(engine.rawValue)|\(useICE)|\(rawBorders)|\(blackPoint)|\(boxStr)"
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
        let sessionGen = rollSessionGen
        isBusy = true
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

        bgQueue.async { [weak self] in
            do {
                let prev = try RollEngine.previewer(env: env, req: req, meta: m) { step, frac in
                    Task { @MainActor [weak self] in
                        guard let self, self.rollSessionGen == sessionGen else { return }
                        self.progressStep = step
                        self.progressFraction = frac
                    }
                }
                prev.setColourLock(curColourLock)
                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(String(format: "previewer ready in %.2fs", dt), category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    prev.setColourLock(self.colourLock)
                    self.previewer = prev
                    self.previewerSignature = sig
                    self.originalAdjustImages = [:]
                    _ = self.originalGen.next()
                    self.isBusy = false
                    self.refreshAllPreviews()
                    onReady?()
                }
            } catch {
                AppLogger.shared.error("preparePreviewer failed: \(error.localizedDescription)", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.isBusy = false
                    self.lastError = error.localizedDescription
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

    public func ensureOriginalPreviewsLoaded() {
        guard let prev = previewer, !boxes.isEmpty else { return }
        let missing = (0..<boxes.count).filter { originalAdjustImages[$0] == nil }
        guard !missing.isEmpty else { return }
        let items: [(Int, FrameCrop)] = missing.map { ($0, makeFrameCrop(at: $0)) }
        let sessionGen = rollSessionGen
        let counter = originalGen
        let gen = counter.next()
        bgQueue.async { [weak self] in
            let lock = NSLock()
            var rendered: [Int: CGImage] = [:]
            rendered.reserveCapacity(items.count)
            if items.count == 1 {
                let (i, crop) = items[0]
                if counter.current() == gen,
                   let cg = try? prev.frameCGImage(index: i, size: "small", crop: crop, original: true) {
                    rendered[i] = cg
                }
            } else {
                ParallelContext.withOuterParallelism {
                    DispatchQueue.concurrentPerform(iterations: items.count) { k in
                        if counter.current() != gen { return }
                        ParallelContext.withOuterParallelism {
                            let (i, crop) = items[k]
                            if let cg = try? prev.frameCGImage(index: i, size: "small", crop: crop, original: true) {
                                lock.lock()
                                rendered[i] = cg
                                lock.unlock()
                            }
                        }
                    }
                }
            }
            if counter.current() != gen { return }
            Task { @MainActor [weak self] in
                guard let self, self.rollSessionGen == sessionGen, counter.current() == gen else { return }
                var updated = self.originalAdjustImages
                for (k, v) in rendered {
                    updated[k] = v
                }
                self.originalAdjustImages = updated
            }
        }
    }

    public func refreshAllPreviews() {
        guard previewer != nil else { return }
        _ = previewGen.next()
        pendingPreviewRequest = .all
        drainPendingPreviewRender()
    }

    public func refreshSelectedPreviews(preferBig: Bool? = nil) {
        guard previewer != nil else { return }
        let wantBig = preferBig ?? preferBigSinglePreview
        let indices = selectedFrameIndices
        guard !indices.isEmpty else { return }
        _ = previewGen.next()
        switch pendingPreviewRequest {
        case .all:
            break
        case .selected(let prevIndices, _):
            pendingPreviewRequest = .selected(indices: prevIndices.union(indices), preferBig: wantBig)
        case .none:
            pendingPreviewRequest = .selected(indices: indices, preferBig: wantBig)
        }
        drainPendingPreviewRender()
    }

    private func mergePendingPreviewRequest(_ req: PendingPreviewRequest) {
        switch (pendingPreviewRequest, req) {
        case (.all, _), (_, .all):
            pendingPreviewRequest = .all
        case (.selected(let pendingIdx, let pendingBig), .selected(let abortedIdx, _)):
            pendingPreviewRequest = .selected(indices: pendingIdx.union(abortedIdx), preferBig: pendingBig)
        case (.none, let aborted):
            pendingPreviewRequest = aborted
        }
    }

    private func drainPendingPreviewRender() {
        guard !previewRenderInFlight, let req = pendingPreviewRequest else { return }
        guard let prev = previewer else {
            pendingPreviewRequest = nil
            return
        }
        pendingPreviewRequest = nil

        let items: [(Int, FrameCrop)]
        let size: String
        let replaceAll: Bool
        switch req {
        case .all:
            items = (0..<boxes.count).map { ($0, makeFrameCrop(at: $0)) }
            size = "small"
            replaceAll = true
        case .selected(let indices, let wantBig):
            let valid = indices.filter { $0 >= 0 && $0 < boxes.count }.sorted()
            guard !valid.isEmpty else { return }
            items = valid.map { ($0, makeFrameCrop(at: $0)) }
            size = (valid.count == 1 && wantBig) ? "big" : "small"
            replaceAll = false
        }

        previewRenderInFlight = true
        inFlightPreviewRequest = req
        let sessionGen = rollSessionGen
        let counter = previewGen
        let gen = counter.current()
        bgQueue.async { [weak self] in
            var rendered: [Int: CGImage] = [:]
            rendered.reserveCapacity(items.count)
            if items.count == 1 {
                let (i, crop) = items[0]
                if counter.current() == gen,
                   let cg = try? prev.frameCGImage(index: i, size: size, crop: crop, original: false) {
                    rendered[i] = cg
                }
            } else if items.count > 1 {
                let lock = NSLock()
                ParallelContext.withOuterParallelism {
                    DispatchQueue.concurrentPerform(iterations: items.count) { k in
                        if counter.current() != gen { return }
                        ParallelContext.withOuterParallelism {
                            let (i, crop) = items[k]
                            if let cg = try? prev.frameCGImage(index: i, size: size, crop: crop, original: false) {
                                lock.lock()
                                rendered[i] = cg
                                lock.unlock()
                            }
                        }
                    }
                }
            }
            Task { @MainActor [weak self] in
                guard let self, self.rollSessionGen == sessionGen else { return }
                let abortedReq = self.inFlightPreviewRequest
                self.inFlightPreviewRequest = nil
                if counter.current() == gen {
                    if replaceAll {
                        self.adjustImages = rendered
                    } else {
                        var updated = self.adjustImages
                        for (k, v) in rendered {
                            updated[k] = v
                        }
                        self.adjustImages = updated
                    }
                } else if let abortedReq {
                    self.mergePendingPreviewRequest(abortedReq)
                }
                self.previewRenderInFlight = false
                self.drainPendingPreviewRender()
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
            frameEdits = edits
        }
    }

    public func applyEditToSelection(_ mutate: (inout FrameEdit) -> Void) {
        var edits = frameEdits
        var origImages = originalAdjustImages
        var editsChanged = false
        var needsPreviewRefresh = false
        var invalidatedOriginal = false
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
                needsPreviewRefresh = true
            } else if new.adjust != old.adjust {
                needsPreviewRefresh = true
            }
        }
        if editsChanged {
            frameEdits = edits
        }
        if invalidatedOriginal {
            originalAdjustImages = origImages
            _ = originalGen.next()
        }
        if needsPreviewRefresh {
            refreshSelectedPreviews()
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

    public func runExport(requestedOrderName: String?, formats: Set<ExportFormat>, destinationRoot: URL? = nil) {
        guard let m = meta, !isExporting, !isBusy else { return }
        let sessionGen = rollSessionGen
        lastError = nil
        let destRoot = destinationRoot ?? settingsStore.loadSettings().resolvedExportDir
        let outDir: URL
        do {
            outDir = try OrderManager.resolveOrderDirectory(in: destRoot, requestedName: requestedOrderName)
            OrderManager.cleanupStaleFrames(in: outDir)
        } catch {
            lastError = error.localizedDescription
            return
        }

        let tempDir = paths.tempDir
        isExporting = true
        exportProgressStep = "Exporting..."
        exportProgressFraction = 0.0
        contactSheetImage = nil
        let crops = makeFrameCrops(forAll: false)
        let env = buildEnv()
        let t0 = Date()
        let fmtNames = formats.map(\.rawValue).sorted().joined(separator: ",")
        AppLogger.shared.info("export start outDir=\(outDir.path) frames=\(crops.count) formats=[\(fmtNames)]", category: "image")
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
            baseK: m.baseK
        )

        bgQueue.async { [weak self] in
            AppPaths.clearTempDir(tempDir, full: false)
            do {
                let files = try RollEngine.exportFrames(env: env, req: req) { step, frac in
                    Task { @MainActor [weak self] in
                        guard let self, self.rollSessionGen == sessionGen else { return }
                        self.exportProgressStep = step
                        self.exportProgressFraction = frac
                    }
                }
                let cs = formats.contains(.contact) ? outDir.appendingPathComponent("contact_sheet.jpg") : nil
                var csCG: CGImage?
                if let cs, let src = CGImageSourceCreateWithURL(cs as CFURL, nil) {
                    csCG = CGImageSourceCreateImageAtIndex(src, 0, nil)
                }
                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(String(format: "export finished in %.2fs frames=%d dir=%@", dt, files.count, outDir.lastPathComponent), category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.exportedFrames = files
                    self.exportedOrderDir = outDir
                    self.contactSheetURL = cs
                    self.contactSheetImage = csCG
                    self.isExporting = false
                    self.exportProgressStep = "Export complete"
                    self.exportProgressFraction = 1.0
                    self.onExportComplete?()
                }
            } catch {
                AppLogger.shared.error("export failed: \(error.localizedDescription)", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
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
    }
}
