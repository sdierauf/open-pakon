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
    // MARK: - Undo / Redo

    func currentFrameSnapshot() -> FrameUndoSnapshot {
        FrameUndoSnapshot(
            boxes: boxes,
            frameEdits: frameEdits,
            selectedBoxIndex: selectedBoxIndex,
            format: format,
            rollEdgeInset: rollEdgeInset,
            autoOrientedBoxIDs: autoGrade.runtime.autoOrientedBoxIDsSnapshot()
        )
    }

    func currentAdjustSnapshot() -> AdjustUndoSnapshot {
        AdjustUndoSnapshot(
            frameEdits: frameEdits,
            colorEngine: engine,
            printLut: printLut,
            frontierSettings: frontierSettings
        )
    }

    public func recordFrameUndoSnapshot() {
        pushFrameUndoSnapshot()
    }

    func pushFrameUndoSnapshot(_ snap: FrameUndoSnapshot? = nil) {
        let resolved = snap ?? currentFrameSnapshot()
        if frameUndoStack.count >= Self.maxUndoDepth {
            frameUndoStack.removeFirst(frameUndoStack.count - Self.maxUndoDepth + 1)
        }
        frameUndoStack.append(resolved)
        frameRedoStack.removeAll()
        syncUndoAvailability()
    }

    func pushAdjustUndo(_ snap: AdjustUndoSnapshot, clearNudgeCoalesce: Bool = true) {
        if clearNudgeCoalesce {
            lastNudgeUndoField = nil
            lastNudgeUndoSelection = []
            lastNudgeUndoTime = nil
        }
        if adjustUndoStack.count >= Self.maxUndoDepth {
            adjustUndoStack.removeFirst(adjustUndoStack.count - Self.maxUndoDepth + 1)
        }
        adjustUndoStack.append(snap)
        adjustUndoEpoch &+= 1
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

    func applyFrameSnapshot(_ snap: FrameUndoSnapshot) {
        isRestoringEdits = true
        boxes = snap.boxes
        frameEdits = Self.resizedEdits(snap.frameEdits, toCount: snap.boxes.count)
        if let f = snap.format {
            format = f
            if !isPlanarRoll, let rawURL = openedURL {
                sidecarStore.enqueueSection(rawURL, section: .format, value: f.rawValue)
            }
        }
        if let inset = snap.rollEdgeInset { rollEdgeInset = inset }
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
        if !snap.autoOrientedBoxIDs.isEmpty {
            autoGrade.runtime.markAutoOrientedBoxes(Array(snap.autoOrientedBoxIDs))
        }
        persistBoxes()
        scheduleSidecarEditsSave()
    }

    public func undoAdjust() {
        cancelLabDirector()
        guard let snap = adjustUndoStack.popLast() else { return }
        clearLabDirectorCompare()
        lastNudgeUndoField = nil
        lastNudgeUndoSelection = []
        lastNudgeUndoTime = nil
        let redoSnap = currentAdjustSnapshot()
        if adjustRedoStack.count >= Self.maxUndoDepth {
            adjustRedoStack.removeFirst(adjustRedoStack.count - Self.maxUndoDepth + 1)
        }
        adjustRedoStack.append(redoSnap)
        applyAdjustSnapshot(snap)
        syncUndoAvailability()
    }

    public func redoAdjust() {
        cancelLabDirector()
        guard let snap = adjustRedoStack.popLast() else { return }
        clearLabDirectorCompare()
        lastNudgeUndoField = nil
        lastNudgeUndoSelection = []
        lastNudgeUndoTime = nil
        let undoSnap = currentAdjustSnapshot()
        if adjustUndoStack.count >= Self.maxUndoDepth {
            adjustUndoStack.removeFirst(adjustUndoStack.count - Self.maxUndoDepth + 1)
        }
        adjustUndoStack.append(undoSnap)
        applyAdjustSnapshot(snap)
        syncUndoAvailability()
    }

    func applyAdjustSnapshot(_ snap: AdjustUndoSnapshot) {
        let needsRebuild = (engine != snap.colorEngine)
        let lutChanged = (printLut != snap.printLut)
        let frontierSettingsChanged = (frontierSettings != snap.frontierSettings)

        isApplyingUndoRedo = true
        isApplyingInferredSelection = true
        isRestoringEdits = true
        frameEdits = Self.resizedEdits(snap.frameEdits, toCount: boxes.count)
        engine = snap.colorEngine
        printLut = snap.printLut
        frontierSettings = snap.frontierSettings
        isRestoringEdits = false
        isApplyingInferredSelection = false
        isApplyingUndoRedo = false

        originalAdjustImages = [:]
        _ = originalGen.next()
        if frontierSettingsChanged || lutChanged || needsRebuild {
            cancelTransientAdjustWork()
        }
        scheduleSidecarEditsSave()

        if needsRebuild {
            previewer = nil
            previewerSignature = nil
            adjustImages = [:]
            dirtyPreviewIndices.removeAll()
            inFlightDirtyIndices.removeAll()
            focusedPreviewRequest = nil
            _ = previewGen.next()
            _ = previewDiscardGen.next()
            ensurePreviewerReady()
        } else {
            if lutChanged {
                previewer?.setPrintLut(printLut)
            }
            if frontierSettingsChanged {
                previewer?.setFrontierSettings(frontierSettings)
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
        let activeEngine = engine
        applyEditToSelection { edit in
            var adj = clip.adjust
            if activeEngine == .frontier {
                adj.lights = 0
                adj.darks = 0
                adj.whites = 0
                adj.blacks = 0
                adj.clahe = 0
                adj.shadowToe = nil
                adj.saturation = min(
                    max(adj.saturation, Adjust.frontierSaturationRange.lowerBound),
                    Adjust.frontierSaturationRange.upperBound
                )
                adj.frontierHighlights = min(
                    max(adj.frontierHighlights, Adjust.frontierHyperToneRange.lowerBound),
                    Adjust.frontierHyperToneRange.upperBound
                )
                adj.frontierShadows = min(
                    max(adj.frontierShadows, Adjust.frontierHyperToneRange.lowerBound),
                    Adjust.frontierHyperToneRange.upperBound
                )
                adj.frontierShadowSlope = min(
                    max(adj.frontierShadowSlope, Adjust.frontierSlopeRange.lowerBound),
                    Adjust.frontierSlopeRange.upperBound
                )
                adj.frontierMidtoneSlope = min(
                    max(adj.frontierMidtoneSlope, Adjust.frontierSlopeRange.lowerBound),
                    Adjust.frontierSlopeRange.upperBound
                )
                adj.frontierHighlightSlope = min(
                    max(adj.frontierHighlightSlope, Adjust.frontierSlopeRange.lowerBound),
                    Adjust.frontierSlopeRange.upperBound
                )
            } else {
                adj.frontierHighlights = 0
                adj.frontierShadows = 0
                adj.frontierShadowSlope = 0
                adj.frontierMidtoneSlope = 0
                adj.frontierHighlightSlope = 0
            }
            edit.adjust = adj
            if !colourOnly {
                edit.orient = clip.orient
                edit.skip = clip.skip
            }
        }
    }

    public func selectionFieldState(for field: AdjustField) -> SelectionValueState {
        let valid = selectedFrameIndices.filter { $0 >= 0 && $0 < frameEdits.count }.sorted()
        guard !valid.isEmpty else {
            return .uniform(AdjustFieldOps.defaultValue(for: field))
        }
        let primary = (primarySelectedFrameIndex.flatMap { valid.contains($0) ? $0 : nil }) ?? valid[0]
        let primaryVal = AdjustFieldOps.value(for: field, in: frameEdits[primary])
        let allSame = valid.allSatisfy { AdjustFieldOps.value(for: field, in: frameEdits[$0]) == primaryVal }
        return allSame ? .uniform(primaryVal) : .mixed(primary: primaryVal)
    }

    public func nudgeSelectedFrames(field: AdjustField, delta: Int) {
        guard delta != 0 else { return }
        let activeEngine = engine
        let now = Date()
        let selection = selectedFrameIndices
        let shouldCoalesce = !adjustUndoStack.isEmpty
            && (lastNudgeUndoField == field)
            && (lastNudgeUndoSelection == selection)
            && (lastNudgeUndoTime.map { now.timeIntervalSince($0) < 0.6 } ?? false)
        let changed: Bool
        if shouldCoalesce {
            continuousEditDepth += 1
            defer { continuousEditDepth -= 1 }
            changed = applyEditToSelectionImpl(clearNudgeCoalesce: false) { edit in
                AdjustFieldOps.nudge(field, by: delta, in: &edit, engine: activeEngine)
            }
        } else {
            changed = applyEditToSelectionImpl(clearNudgeCoalesce: false) { edit in
                AdjustFieldOps.nudge(field, by: delta, in: &edit, engine: activeEngine)
            }
        }
        if changed {
            lastNudgeUndoField = field
            lastNudgeUndoSelection = selection
            lastNudgeUndoTime = now
        }
    }

    public func resetSelectedField(_ field: AdjustField) {
        let activeEngine = engine
        applyEditToSelection { edit in
            AdjustFieldOps.reset(field, in: &edit, engine: activeEngine)
        }
    }

    public func selectionHasActiveColor(in zone: ColorBalanceZone) -> Bool {
        let f = zone.fields
        let valid = selectedFrameIndices.filter { $0 >= 0 && $0 < frameEdits.count }
        return valid.contains { idx in
            let edit = frameEdits[idx]
            return AdjustFieldOps.value(for: f.cyan, in: edit) != 0
                || AdjustFieldOps.value(for: f.magenta, in: edit) != 0
                || AdjustFieldOps.value(for: f.yellow, in: edit) != 0
        }
    }

    public func resetSelectedColorZone(_ zone: ColorBalanceZone) {
        let f = zone.fields
        applyEditToSelection { edit in
            AdjustFieldOps.setValue(0, for: f.cyan, in: &edit)
            AdjustFieldOps.setValue(0, for: f.magenta, in: &edit)
            AdjustFieldOps.setValue(0, for: f.yellow, in: &edit)
        }
    }

    // MARK: - Histogram & Neutral WB Eyedropper

    private nonisolated static func normalizeHistogram(_ stats: ImageVisuals.HistogramStats) -> HistogramData {
        var peak = 1
        for i in 0..<64 {
            peak = max(peak, stats.r[i], stats.g[i], stats.b[i], stats.luma[i])
        }
        let invPeak = 1.0 / Float(peak)
        return HistogramData(
            r: stats.r.map { Float($0) * invPeak },
            g: stats.g.map { Float($0) * invPeak },
            b: stats.b.map { Float($0) * invPeak },
            luma: stats.luma.map { Float($0) * invPeak },
            clippedLowPct: stats.shadowClipPct,
            clippedHighPct: stats.highlightClipPct
        )
    }

    nonisolated public static func computeHistogram(from img: ImageU8) -> HistogramData {
        let totalPx = img.rows * img.cols
        guard totalPx > 0 else { return HistogramData() }
        let strideStep = max(1, Int(sqrt(Double(totalPx) / 250_000.0)))
        guard let stats = ImageVisuals.computeHistogram(from: img, stride: strideStep) else {
            return HistogramData()
        }
        return normalizeHistogram(stats)
    }

    nonisolated public static func computeHistogram(from cg: CGImage) -> HistogramData {
        let w = cg.width
        let h = cg.height
        let totalPx = w * h
        guard totalPx > 0 else { return HistogramData() }
        let strideStep = max(1, Int(sqrt(Double(totalPx) / 250_000.0)))

        // Fast zero-copy path for packed 8-bit Grayscale / RGB / RGBX CGImages (matches Output.cgImage(fromRGB8:)).
        if cg.bitsPerComponent == 8,
           !cg.bitmapInfo.contains(.floatComponents),
           cg.bitsPerPixel % 8 == 0,
           let cfData = cg.dataProvider?.data,
           let basePtr = CFDataGetBytePtr(cfData) {
            let bpp = cg.bitsPerPixel / 8
            let alpha = cg.alphaInfo
            let byteOrder = cg.byteOrderInfo
            let isDefaultOrder = (byteOrder == .orderDefault || byteOrder == .order32Big)
            let directIsGrey: Bool?
            if bpp == 1 && alpha == .none {
                directIsGrey = true
            } else if bpp == 3 && alpha == .none && isDefaultOrder {
                directIsGrey = false
            } else if bpp == 4 && alpha == .noneSkipLast && isDefaultOrder {
                directIsGrey = false
            } else {
                directIsGrey = nil
            }
            if let isGrey = directIsGrey,
               let stats = ImageVisuals.computeHistogram(
                   bytes: basePtr,
                   byteCount: CFDataGetLength(cfData),
                   width: w,
                   height: h,
                   bytesPerRow: cg.bytesPerRow,
                   bytesPerPixel: bpp,
                   isGrey: isGrey,
                   stride: strideStep
               ) {
                return normalizeHistogram(stats)
            }
        }

        guard let u8 = Self.imageU8(from: cg, maxSide: 640) else {
            return HistogramData()
        }
        return computeHistogram(from: u8)
    }

    nonisolated public static func makeClippingOverlay(from img: ImageU8) -> CGImage? {
        guard let overlay = ImageVisuals.makeClippingOverlayRGBA(from: img) else { return nil }
        let data = Data(overlay.data) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: overlay.cols,
            height: overlay.rows,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: overlay.cols * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    public func cancelActiveVisuals() {
        _ = visualsGen.next()
        pendingVisualsRequest = nil
    }

    public func requestActiveVisuals(
        image cg: CGImage?,
        computeHistogram needHistogram: Bool,
        computeClipping needClipping: Bool,
        completion: @escaping @MainActor (HistogramData?, CGImage?) -> Void
    ) {
        guard let cg, needHistogram || needClipping else {
            cancelActiveVisuals()
            return
        }
        pendingVisualsRequest = PendingVisualsRequest(
            image: cg,
            computeHistogram: needHistogram,
            computeClipping: needClipping,
            completion: completion
        )
        drainPendingVisuals()
    }

    private func drainPendingVisuals() {
        guard !visualsInFlight, let req = pendingVisualsRequest else { return }
        pendingVisualsRequest = nil
        visualsInFlight = true
        let counter = visualsGen
        let gen = counter.current()
        let sessionGen = rollSessionGen
        let cg = req.image
        let needHistogram = req.computeHistogram
        let needClipping = req.computeClipping
        let completion = req.completion

        previewQueue.async { [weak self] in
            var hist: HistogramData? = nil
            var clip: CGImage? = nil
            if counter.current() == gen {
                if needHistogram {
                    hist = Self.computeHistogram(from: cg)
                }
                if needClipping && counter.current() == gen {
                    if let u8 = Self.imageU8(from: cg, maxSide: 1200), counter.current() == gen {
                        clip = Self.makeClippingOverlay(from: u8)
                    }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.visualsInFlight = false
                    if self.rollSessionGen == sessionGen, counter.current() == gen {
                        completion(hist, clip)
                    }
                    self.drainPendingVisuals()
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
                    if self.showOriginal {
                        self.setShowOriginal(false)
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


}
