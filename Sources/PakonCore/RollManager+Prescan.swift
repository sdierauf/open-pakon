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


@MainActor
extension RollManager {
    public func runPrescan(onReady: (() -> Void)? = nil) {
        guard let url = openedURL, !isBusy, !export.isExporting else { return }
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
        let userSetFilm = userModifiedFilm
        let userSetFmt = userModifiedFormat
        let userSetEngine = userModifiedEngine
        let userSetPrintLut = userModifiedPrintLut
        let fallbackFilm = film
        let fallbackFmt = format
        let defaultIce = settingsController.settings.lastIce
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
        _ = previewDiscardGen.next()
        _ = originalGen.next()
        cancelActiveVisuals()
        _ = loupeGen.next()
        _ = eyedropperGen.next()
        resetAutoGradeSessionState()
        resetUndoHistory()
        AppLogger.shared.info("prescan start url=\(url.lastPathComponent) planar=\(isPlanar) film=\(fallbackFilm.name) format=\(fallbackFmt.rawValue)", category: "image")

        let scStore = self.sidecarStore
        rollJobQueue.async { [weak self] in
            scStore.drain()
            AppPaths.clearTempDir(tempDir, full: true)
            let resolved: ResolvedRawSidecarMetadata? = isPlanar
                ? nil
                : Self.resolveRawSidecarMetadata(url: url, sidecarStore: scStore)
            let effectiveFilm = userSetFilm ? fallbackFilm : (resolved?.resolvedFilm ?? fallbackFilm)
            let effectiveFmt = userSetFmt ? fallbackFmt : (resolved?.sideFmt ?? fallbackFmt)
            if !isPlanar {
                if userSetFilm || resolved?.sideFilm == nil {
                    scStore.writeSection(url, section: .film, value: effectiveFilm.name)
                }
                if userSetFmt || resolved?.sideFmt == nil {
                    scStore.writeSection(url, section: .format, value: effectiveFmt.rawValue)
                }
            }
            do {
                let m: RollMeta
                if isPlanar {
                    m = try PlanarFolder.assemblePlanarRoll(env: env, dir: url, film: effectiveFilm, cancel: cancelFlag) { step, frac in
                        Task { @MainActor [weak self] in
                            guard let self, self.rollSessionGen == sessionGen else { return }
                            self.progressStep = step
                            self.progressFraction = frac
                        }
                    }
                } else {
                    m = try RollEngine.prescan(env: env, rawURL: url, film: effectiveFilm, format: effectiveFmt, cancel: cancelFlag) { step, frac in
                        Task { @MainActor [weak self] in
                            guard let self, self.rollSessionGen == sessionGen else { return }
                            self.progressStep = step
                            self.progressFraction = frac
                        }
                    }
                }

                let sidecarSnap: SidecarSnapshot? = isPlanar ? nil : scStore.readSnapshot(for: url)
                var initialBoxes = m.boxes.map { FrameBox(r0: $0[0], c0: $0[1], r1: $0[2], c1: $0[3]) }
                if !isPlanar, let restored = Self.restoreSavedBoxes(url: url, meta: m, snapshot: sidecarSnap) {
                    initialBoxes = restored
                }
                initialBoxes.sort { ($0.r0, $0.r1) < ($1.r0, $1.r1) }

                let savedEdits: PersistedRollEdits? = sidecarSnap.flatMap { Self.loadPersistedEdits(from: $0) }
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
                    if let resolved {
                        self.applyResolvedSidecarMetadata(
                            resolved,
                            respectCapturedFlags: true,
                            userSetFilm: userSetFilm,
                            userSetFormat: userSetFmt,
                            userSetEngine: userSetEngine,
                            userSetPrintLut: userSetPrintLut,
                            defaultIce: defaultIce,
                            applyEdits: savedEdits == nil
                        )
                    }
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
        guard !isBusy, !export.isExporting else { return }
        let oldFormat = format
        isApplyingInferredSelection = true
        format = newFormat
        isApplyingInferredSelection = false

        let rawURL = isPlanarRoll ? nil : openedURL
        if let rawURL {
            sidecarStore.enqueueSection(rawURL, section: .format, value: newFormat.rawValue)
        }
        guard let m = meta else { return }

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
                        var snap = self.currentFrameSnapshot()
                        snap.format = oldFormat
                        self.pushFrameUndoSnapshot(snap)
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
                    _ = self.previewDiscardGen.next()
                    _ = self.originalGen.next()
                    self.cancelActiveVisuals()
                    _ = self.loupeGen.next()
                    _ = self.eyedropperGen.next()
                    self.resetAutoGradeSessionState()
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
                    self.isApplyingInferredSelection = true
                    self.format = oldFormat
                    self.isApplyingInferredSelection = false
                    if let rawURL {
                        self.sidecarStore.enqueueSection(rawURL, section: .format, value: oldFormat.rawValue)
                    }
                    self.isBusy = false
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    public func changeFilmKind(_ newFilm: FilmKind) {
        guard !isBusy, !export.isExporting else { return }
        let oldFilm = film
        let oldEngine = engine
        let oldFrontierSettings = frontierSettings
        let oldUseICE = useICE
        guard oldFilm != newFilm else { return }
        let polarityFlipped = oldFilm.isNegative != newFilm.isNegative
        isApplyingInferredSelection = true
        isRestoringEdits = true
        film = newFilm
        let sanitized = Self.sanitizedEngine(engine, film: newFilm, repoRoot: paths.resourceRoot)
        let engineSanitized = (sanitized != oldEngine)
        if sanitized != engine {
            engine = sanitized
            frontierSettings = FrontierRollSettings()
        }
        isRestoringEdits = false
        isApplyingInferredSelection = false

        if newFilm == .bw {
            useICE = false
        } else if newFilm == .bwc41 {
            useICE = true
        } else if oldFilm.isGrey {
            useICE = settingsController.settings.lastIce
        }

        let rawURL = isPlanarRoll ? nil : openedURL
        if let rawURL {
            sidecarStore.enqueueSection(rawURL, section: .film, value: newFilm.name)
        }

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
        cancelActiveVisuals()
        _ = loupeGen.next()
        _ = eyedropperGen.next()
        let preservedAutoOriented = polarityFlipped ? Set<UUID>() : autoGrade.runtime.autoOrientedBoxIDsSnapshot()
        resetAutoGradeSessionState()
        if !preservedAutoOriented.isEmpty {
            autoGrade.runtime.markAutoOrientedBoxes(Array(preservedAutoOriented))
        }

        guard let m = meta else { return }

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
                        self.resetAutoGradeSessionState()
                        self.persistBoxes()
                        self.scheduleSidecarEditsSave()
                    } else if engineSanitized {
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
                    self.isApplyingInferredSelection = true
                    self.isRestoringEdits = true
                    self.film = oldFilm
                    self.engine = oldEngine
                    self.frontierSettings = oldFrontierSettings
                    self.isRestoringEdits = false
                    self.isApplyingInferredSelection = false
                    self.useICE = oldUseICE
                    if let rawURL {
                        self.sidecarStore.enqueueSection(rawURL, section: .film, value: oldFilm.name)
                    }
                    self.isBusy = false
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    public func autoframeBoxes() {
        guard let m = meta, !isBusy, !export.isExporting else { return }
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
                    _ = self.previewDiscardGen.next()
                    _ = self.originalGen.next()
                    self.cancelActiveVisuals()
                    _ = self.loupeGen.next()
                    _ = self.eyedropperGen.next()
                    self.resetAutoGradeSessionState()
                    self.persistBoxes()
                    self.resetEditsToBoxCount()
                    self.scheduleSidecarEditsSave()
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

    @discardableResult
    func sortBoxesPreservingEdits(trackingBoxID: UUID? = nil) -> Bool {
        cancelLabDirector()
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
        let reordered = oldToNew.contains { $0.key != $0.value }

        boxes = sorted.map(\.box)
        syncedEdits = sorted.map(\.edit)
        frameEdits = syncedEdits
        isRestoringEdits = false

        var newAdjust: [Int: CGImage] = [:]
        for (oldIdx, img) in adjustImages {
            if let ni = oldToNew[oldIdx] { newAdjust[ni] = img }
        }
        adjustImages = newAdjust

        var newHighResOrig = Set<Int>()
        for oldIdx in highResOriginalIndices {
            if let ni = oldToNew[oldIdx] { newHighResOrig.insert(ni) }
        }
        highResOriginalIndices = newHighResOrig

        var newOrig: [Int: CGImage] = [:]
        for (oldIdx, img) in originalAdjustImages {
            if let ni = oldToNew[oldIdx] { newOrig[ni] = img }
        }
        originalAdjustImages = newOrig
        remapAutoGradeState(oldToNew)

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
        return reordered
    }

    func preferredFrameLength(meta m: RollMeta) -> Int {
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
        _ = previewDiscardGen.next()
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
        _ = previewDiscardGen.next()
        _ = originalGen.next()
        persistBoxes()
        scheduleSidecarEditsSave()
    }

    public func deleteSelectedBox() {
        guard let sid = selectedBoxID, let idx = boxes.firstIndex(where: { $0.id == sid }) else { return }
        cancelLabDirector()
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

        var newHighResOrig = Set<Int>()
        for k in highResOriginalIndices {
            if k < idx {
                newHighResOrig.insert(k)
            } else if k > idx {
                newHighResOrig.insert(k - 1)
            }
        }
        highResOriginalIndices = newHighResOrig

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

        var delMap: [Int: Int] = [:]
        for k in 0..<(boxes.count + 1) {
            if k < idx { delMap[k] = k }
            else if k > idx { delMap[k] = k - 1 }
        }
        remapAutoGradeState(delMap)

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
        _ = previewDiscardGen.next()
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
        let reordered = sortBoxesPreservingEdits(trackingBoxID: trackedID)
        boxesDirty = true
        previewerSignature = nil
        _ = previewGen.next()
        _ = previewDiscardGen.next()
        _ = originalGen.next()
        persistBoxes()
        if reordered {
            scheduleSidecarEditsSave()
        }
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
        _ = previewDiscardGen.next()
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
            _ = previewDiscardGen.next()
            _ = originalGen.next()
            persistBoxes()
        }
        rollEdgeInset = clamped
    }

    public func persistBoxes() {
        let reordered = sortBoxesPreservingEdits()
        boxesDirty = false
        previewerSignature = nil
        guard !isPlanarRoll, let url = openedURL, let m = meta else { return }
        sidecarStore.enqueueCrops(url: url, rows: m.rows, cols: m.cols, boxes: boxes.map(\.asArray))
        if reordered {
            scheduleSidecarEditsSave()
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


}
