import Foundation
import CoreGraphics
import ImageIO
import PakonProto
@preconcurrency import PakonImage
import PakonImageVision
import PakonImageLabDirector
import PakonScan
import PakonSidecar


@MainActor
extension RollManager {
    // MARK: - Previewer & Convenience Image Accessors

    public func currentPreviewSignature() -> String {
        let boxStr = boxes.map { "\($0.r0),\($0.c0),\($0.r1),\($0.c1)" }.joined(separator: ";")
        let frontierKey: String
        if engine == .frontier && film == .c41 {
            let dxKey = frontierSettings.filmChannel == .auto
                ? dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            frontierKey = "|\(frontierSettings.filmChannel.rawValue)|\(dxKey)"
        } else {
            frontierKey = ""
        }
        return "\(meta?.ribbon.path ?? "")|\(film.name)|\(engine.rawValue)|\(useICE)|\(boxStr)\(frontierKey)"
    }

    func resolvedFilmISO(overrideText: String, meta m: RollMeta? = nil) -> UInt32? {
        let trimmedIso = overrideText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let isoVal = UInt32(trimmedIso), isoVal > 0 {
            return isoVal
        }
        if let dxIso = (m ?? meta)?.dx?.iso, dxIso > 0 {
            return dxIso
        }
        return nil
    }

    func resolvedFilmISO(meta m: RollMeta? = nil) -> UInt32? {
        resolvedFilmISO(overrideText: dxIsoOverride, meta: m)
    }

    var activePreviewerIfMatching: (any RollPreviewing)? {
        guard let prev = previewer, previewerSignature == currentPreviewSignature() else {
            return nil
        }
        prev.setFilmISO(resolvedFilmISO())
        prev.setPrintLut(printLut)
        prev.setFrontierSettings(frontierSettings)
        return prev
    }

    public func ensurePreviewerReady() {
        guard let m = meta, !m.ribbon.path.isEmpty, !boxes.isEmpty, !isBusy else { return }
        let sig = currentPreviewSignature()
        if previewerSignature == sig && (previewer != nil || !adjustImages.isEmpty) {
            if autoGrade.pendingAutoOrientOnAdjust {
                autoGrade.pendingAutoOrientOnAdjust = false
                autoOrientFramesOnEnterAdjust()
            }
            return
        }
        let shouldAutoOrient = autoGrade.pendingAutoOrientOnAdjust
        autoGrade.pendingAutoOrientOnAdjust = false
        if shouldAutoOrient {
            preparePreviewer { [weak self] in
                guard let self else { return }
                self.autoOrientFramesOnEnterAdjust()
            }
        } else {
            preparePreviewer()
        }
    }

    func makePreviewExportRequest(meta m: RollMeta, crops: [FrameCrop]) -> ExportRequest {
        ExportRequest(
            ribbonURL: m.ribbon,
            irRibbonURL: m.irRibbon,
            irNoiseURL: m.irNoise,
            outDir: paths.tempDir,
            film: film,
            engine: engine,
            printLut: printLut,
            frames: crops,
            dmin: m.dmin,
            formats: [.jpeg],
            useICE: film.effectiveICE(requested: useICE, hasIR: m.ir),
            blackPoint: false,
            colourLock: nil,
            rawURL: openedURL,
            baseK: m.baseK,
            dxFilmOverride: parsedDxOverride(meta: m),
            leader: m.leader,
            dutyRatio: m.dutyRatio,
            allRollBoxes: boxes.map(\.asArray),
            frontierSettings: frontierSettings
        )
    }

    public func preparePreviewer(onReady: (@MainActor @Sendable () -> Void)? = nil) {
        guard let m = meta, !isBusy else { return }
        cancelTransientAdjustWork()
        prescanCancelFlag?.value = true
        let cancelFlag = AtomicFlag(false)
        prescanCancelFlag = cancelFlag
        let sessionGen = rollSessionGen
        setActivityPhase(.preparingPreviews)
        lastError = nil
        progressStep = "Loading frame previews..."
        progressFraction = 0.0
        if frameEdits.count != boxes.count {
            resetEditsToBoxCount()
        }
        let crops = makeFrameCrops(forAll: true)
        let env = buildEnv()
        let sig = currentPreviewSignature()
        let curFilmISO = resolvedFilmISO(meta: m)
        let curPrintLut = printLut
        let curFrontierSettings = frontierSettings
        let req = makePreviewExportRequest(meta: m, crops: crops)
        let t0 = Date()
        AppLogger.shared.info("preparePreviewer frames=\(crops.count) engine=\(engine.rawValue) lut=\(curPrintLut.rawValue) ice=\(req.useICE)", category: "image")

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
                prev.setFilmISO(curFilmISO)
                prev.setPrintLut(curPrintLut)
                prev.setFrontierSettings(curFrontierSettings)
                let dt = Date().timeIntervalSince(t0)
                AppLogger.shared.info(String(format: "previewer ready in %.2fs", dt), category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.prescanCancelFlag = nil
                    guard self.currentPreviewSignature() == sig else {
                        self.setActivityPhase(.idle)
                        if self.pendingPreviewerRebuild {
                            self.pendingPreviewerRebuild = false
                            self.ensurePreviewerReady()
                        }
                        return
                    }
                    self.pendingPreviewerRebuild = false
                    prev.setFilmISO(self.resolvedFilmISO(meta: m))
                    prev.setPrintLut(self.printLut)
                    prev.setFrontierSettings(self.frontierSettings)
                    self.previewer = prev
                    self.previewerSignature = sig
                    self.originalAdjustImages = [:]
                    _ = self.cancellationTokens.original.next()
                    self.setActivityPhase(.idle)
                    self.refreshAllPreviews()
                    if self.showOriginal {
                        self.ensureOriginalPreviewsLoaded()
                    }
                    onReady?()
                }
            } catch PakonImageError.cancelled {
                AppLogger.shared.info("preparePreviewer cancelled", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.prescanCancelFlag = nil
                    self.setActivityPhase(.idle)
                    self.progressStep = "Cancelled"
                    self.progressFraction = 0.0
                    self.lastError = nil
                    if self.pendingPreviewerRebuild {
                        self.pendingPreviewerRebuild = false
                        self.ensurePreviewerReady()
                    }
                }
            } catch {
                AppLogger.shared.error("preparePreviewer failed: \(error.localizedDescription)", category: "image")
                Task { @MainActor [weak self] in
                    guard let self, self.rollSessionGen == sessionGen else { return }
                    self.prescanCancelFlag = nil
                    self.setActivityPhase(.idle)
                    let shouldRebuild = self.pendingPreviewerRebuild && self.currentPreviewSignature() != sig
                    self.pendingPreviewerRebuild = false
                    if shouldRebuild {
                        self.ensurePreviewerReady()
                    } else {
                        self.lastError = error.localizedDescription
                    }
                }
            }
        }
    }

    nonisolated static func imageU8(from cg: CGImage, maxSide: Int? = nil) -> ImageU8? {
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

    public func cancelLoupeRequests() {
        _ = cancellationTokens.loupe.next()
    }

    public func requestLoupeImage(
        for index: Int,
        icePreview: Bool? = nil,
        completion: @escaping @MainActor (CGImage?) -> Void
    ) {
        let counter = cancellationTokens.loupe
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
            guard let u8 = try? prev.frameImageU8(index: index, size: "big", crop: crop, original: false, icePreview: useIce) else {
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
        if autoGrade.isShowingLabDirectorBefore, let before = labDirectorBeforeImages[index] {
            return before
        }
        return adjustImages[index]
    }

    public func setShowOriginal(_ on: Bool) {
        if on && autoGrade.isShowingLabDirectorBefore {
            autoGrade.isShowingLabDirectorBefore = false
        }
        guard showOriginal != on else { return }
        showOriginal = on
        if on {
            ensureOriginalPreviewsLoaded()
        }
    }

    func priorityVisibleIndices() -> [Int] {
        guard !boxes.isEmpty else { return [] }
        switch adjustViewMode {
        case .one:
            let idx = min(max(0, primarySelectedFrameIndex ?? adjustPageStart), boxes.count - 1)
            return [idx]
        case .roll:
            if let p = primarySelectedFrameIndex, boxes.indices.contains(p) {
                return [p]
            }
            return []
        }
    }

    public func ensureOriginalPreviewsLoaded() {
        guard let prev = previewer, !boxes.isEmpty else { return }
        let visible = priorityVisibleIndices()
        let isOneUp = (adjustViewMode == .one)
        let activeFocusIndex = isOneUp ? visible.first : nil

        let missingSet = Set((0..<boxes.count).filter { originalAdjustImages[$0] == nil })
        let needsHighResActive = activeFocusIndex.map { !highResOriginalIndices.contains($0) } ?? false
        guard !missingSet.isEmpty || needsHighResActive else { return }

        var priorityOrder: [Int] = []
        var seenPriority = Set<Int>()
        if let activeFocusIndex, needsHighResActive || missingSet.contains(activeFocusIndex) {
            priorityOrder.append(activeFocusIndex)
            seenPriority.insert(activeFocusIndex)
        }
        for idx in visible where missingSet.contains(idx) && seenPriority.insert(idx).inserted {
            priorityOrder.append(idx)
        }
        let remainingOrder = missingSet.subtracting(seenPriority).sorted()

        let priorityItems: [(Int, FrameCrop)] = priorityOrder.map { ($0, makeFrameCrop(at: $0)) }
        let remainingItems: [(Int, FrameCrop)] = remainingOrder.map { ($0, makeFrameCrop(at: $0)) }

        let sessionGen = rollSessionGen
        let counter = cancellationTokens.original
        let gen = counter.next()
        let useIce = effectivePreviewICE

        let prioritySizes: [(Int, FrameCrop, String)] = priorityItems.map { item in
            (item.0, item.1, (isOneUp && item.0 == activeFocusIndex) ? "big" : "small")
        }
        let remainingSizes: [(Int, FrameCrop, String)] = remainingItems.map { item in
            (item.0, item.1, "small")
        }
        let highResTargets = Set(prioritySizes.filter { $0.2 == "big" }.map(\.0))

        previewQueue.async { [weak self] in
            let streamer = TileBatchStreamer { batch in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.rollSessionGen == sessionGen, counter.current() == gen else { return }
                        var updated = self.originalAdjustImages
                        for (k, v) in batch {
                            updated[k] = v
                            if highResTargets.contains(k) {
                                self.highResOriginalIndices.insert(k)
                            }
                        }
                        self.originalAdjustImages = updated
                    }
                }
            }

            Self.renderBatch(
                items: prioritySizes,
                prev: prev,
                original: true,
                icePreview: useIce,
                counter: counter,
                gen: gen,
                streamer: streamer,
                flushAfterCompletion: true
            )
            Self.renderBatch(
                items: remainingSizes,
                prev: prev,
                original: true,
                icePreview: useIce,
                counter: counter,
                gen: gen,
                streamer: streamer,
                flushAfterCompletion: true
            )
        }
    }

    nonisolated static func renderBatch(
        items: [(index: Int, crop: FrameCrop, size: String)],
        prev: any RollPreviewing,
        original: Bool,
        icePreview: Bool,
        counter: PreviewGenCounter,
        gen: UInt64,
        discardCounter: PreviewGenCounter? = nil,
        discardGen: UInt64 = 0,
        streamer: TileBatchStreamer,
        flushAfterCompletion: Bool
    ) {
        guard !items.isEmpty, counter.current() == gen else { return }
        @inline(__always)
        @Sendable func mayDeliver() -> Bool {
            if let dc = discardCounter {
                return dc.current() == discardGen
            }
            return counter.current() == gen
        }
        if items.count == 1 {
            let item = items[0]
            if counter.current() == gen,
               let cg = try? prev.frameCGImage(index: item.index, size: item.size, crop: item.crop, original: original, icePreview: icePreview),
               mayDeliver() {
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
                               mayDeliver() {
                                streamer.record(item.index, image: cg, forceFlush: false)
                            }
                        }
                    }
                }
            }
            if flushAfterCompletion && mayDeliver() {
                streamer.flush()
            }
        }
    }

    public func refreshAllPreviews() {
        guard previewer != nil else { return }
        cancellationTokens.invalidatePreviews(includeOriginal: false)
        dirtyPreviewIndices = Set(0..<boxes.count)
        let focus = priorityVisibleIndices()
        if !focus.isEmpty {
            focusedPreviewRequest = FocusedPreviewRequest(indices: focus)
        } else {
            focusedPreviewRequest = nil
        }
        drainPendingPreviewRender()
    }

    public func refreshSelectedPreviews(focused: Bool = false) {
        guard previewer != nil else { return }
        let validSelected = selectedFrameIndices.filter { boxes.indices.contains($0) }.sorted()
        if focused {
            // Navigation / focus request: last-wins replacement, never union aborted frames or pollute dirtyPreviewIndices.
            let targetIndices: [Int]
            if adjustViewMode == .one {
                let idx = min(max(0, primarySelectedFrameIndex ?? adjustPageStart), max(0, boxes.count - 1))
                targetIndices = boxes.indices.contains(idx) ? [idx] : validSelected
            } else {
                targetIndices = validSelected
            }
            guard !targetIndices.isEmpty else { return }
            cancellationTokens.invalidatePreviews(includeOriginal: false)
            focusedPreviewRequest = FocusedPreviewRequest(indices: targetIndices)
            drainPendingPreviewRender()
            if showOriginal {
                ensureOriginalPreviewsLoaded()
            }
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
        cancellationTokens.invalidatePreviews(includeOriginal: false)
        focusedPreviewRequest = FocusedPreviewRequest(indices: vis)
        drainPendingPreviewRender()
    }

    func refreshEditedPreviews(editedIndices: Set<Int>) {
        guard previewer != nil else { return }
        let validEdited = editedIndices.filter { boxes.indices.contains($0) }
        guard !validEdited.isEmpty else { return }
        _ = cancellationTokens.preview.next()
        dirtyPreviewIndices.formUnion(validEdited)
        if adjustViewMode == .one {
            let idx = min(max(0, primarySelectedFrameIndex ?? adjustPageStart), max(0, boxes.count - 1))
            if boxes.indices.contains(idx) && dirtyPreviewIndices.contains(idx) {
                focusedPreviewRequest = FocusedPreviewRequest(indices: [idx])
            }
        } else {
            let vis = priorityVisibleIndices().filter { dirtyPreviewIndices.contains($0) }
            if !vis.isEmpty {
                focusedPreviewRequest = FocusedPreviewRequest(indices: vis)
            }
        }
        drainPendingPreviewRender()
    }

    func drainPendingPreviewRender() {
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

        var priorityOrder: [Int] = []
        var seenPriority = Set<Int>()

        if let focused {
            let validFocused = focused.indices.filter { boxes.indices.contains($0) }
            for i in validFocused where seenPriority.insert(i).inserted {
                priorityOrder.append(i)
            }
        }

        for i in priorityVisibleIndices() where dirty.contains(i) && seenPriority.insert(i).inserted {
            priorityOrder.append(i)
        }

        let remainingDirty = dirty.filter { !seenPriority.contains($0) }.sorted()

        let isActiveHighRes = (adjustViewMode == .one)
        let activeIdx = priorityOrder.first
        let priorityItems: [(index: Int, crop: FrameCrop, size: String)] = priorityOrder.map { i in
            (i, makeFrameCrop(at: i), (isActiveHighRes && i == activeIdx) ? "big" : "small")
        }
        let backgroundItems: [(index: Int, crop: FrameCrop, size: String)] = remainingDirty.map { i in
            (i, makeFrameCrop(at: i), "small")
        }

        guard !priorityItems.isEmpty || !backgroundItems.isEmpty else { return }

        previewRenderInFlight = true
        inFlightDirtyIndices = dirty
        let sessionGen = rollSessionGen
        let counter = cancellationTokens.preview
        let gen = counter.current()
        let discardCounter = cancellationTokens.previewDiscard
        let discardGen = discardCounter.current()
        let useIce = effectivePreviewICE

        previewQueue.async { [weak self] in
            let streamer = TileBatchStreamer { batch in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.rollSessionGen == sessionGen, discardCounter.current() == discardGen else { return }
                        let isLatestGen = (counter.current() == gen)
                        var updated = self.adjustImages
                        for (k, v) in batch {
                            updated[k] = v
                            if isLatestGen {
                                self.inFlightDirtyIndices.remove(k)
                            }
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
                discardCounter: discardCounter,
                discardGen: discardGen,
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
                discardCounter: discardCounter,
                discardGen: discardGen,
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

    /// Cancels in-flight adjust-stage background work (Lab Director, loupe, eyedropper,
    /// tap-to-balance, and active histogram/clipping overlays) when roll-wide
    /// rendering state (`printLut`, `engine`, `frontierSettings`) changes.
    func cancelTransientAdjustWork() {
        cancelLabDirector()
        clearLabDirectorCompare()
        cancellationTokens.invalidateVisuals()
        pendingVisualsRequest = nil
        _ = autoGrade.runtime.tapSegmentGen.next()
        autoGrade.isSegmentingTapTarget = false
        if autoGrade.tapBalanceOverlayText == "Segmenting neutral region…" {
            autoGrade.tapBalanceOverlayText = nil
        }
    }

    /// Tears down the cached previewer and original/adjusted caches, cancels any in-flight
    /// previewer build, and optionally schedules a fresh rebuild (queued via
    /// `pendingPreviewerRebuild` if a previous build is currently cancelling).
    func invalidatePreviewer(rebuild: Bool) {
        previewer = nil
        previewerSignature = nil
        adjustImages = [:]
        originalAdjustImages = [:]
        dirtyPreviewIndices.removeAll()
        inFlightDirtyIndices.removeAll()
        focusedPreviewRequest = nil
        cancellationTokens.invalidatePreviews()
        if activityPhase == .preparingPreviews {
            pendingPreviewerRebuild = rebuild
            prescanCancelFlag?.value = true
        } else {
            pendingPreviewerRebuild = false
            if rebuild {
                ensurePreviewerReady()
            }
        }
    }

    public func setFrontierSettings(_ settings: FrontierRollSettings) {
        guard frontierSettings != settings else { return }
        let needsRebuild = (engine == .frontier && film == .c41 && frontierSettings.requiresRollRebuild(comparedTo: settings))
        frontierSettings = settings
        _ = autoGrade.generation.next()
        autoGrade.isAutoGrading = false
        cancelTransientAdjustWork()
        if needsRebuild {
            invalidatePreviewer(rebuild: true)
            return
        }
        originalAdjustImages = [:]
        _ = cancellationTokens.original.next()
        previewer?.setFrontierSettings(settings)
        refreshAllPreviews()
        if showOriginal {
            ensureOriginalPreviewsLoaded()
        }
    }

    /// Switches the active 52^3 print LUT (`Modern` vs `Kodak RA-4`) instantly on the live
    /// previewer without rebuilding prescan/balance/post-PFD caches.
    public func setPrintLut(_ lut: PrintLutKind) {
        guard printLut != lut else { return }
        printLut = lut
        _ = autoGrade.generation.next()
        autoGrade.isAutoGrading = false
        cancelTransientAdjustWork()
        previewer?.setPrintLut(lut)
        originalAdjustImages = [:]
        _ = cancellationTokens.original.next()
        refreshAllPreviews()
        if showOriginal {
            ensureOriginalPreviewsLoaded()
        }
    }

    public func selectFrame(index i: Int, shift: Bool, command: Bool) {
        guard i >= 0 && i < boxes.count else { return }
        if command {
            if selectedFrameIndices.contains(i) {
                // Keep at least one frame selected so Histogram/Inspector never show phantom Frame #1.
                if selectedFrameIndices.count > 1 {
                    selectedFrameIndices.remove(i)
                    if primarySelectedFrameIndex == i {
                        primarySelectedFrameIndex = selectedFrameIndices.sorted().first
                    }
                }
            } else {
                selectedFrameIndices.insert(i)
                primarySelectedFrameIndex = i
            }
        } else if shift, let anchor = primarySelectedFrameIndex {
            let lo = min(anchor, i), hi = max(anchor, i)
            selectedFrameIndices = Set(lo...hi)
            primarySelectedFrameIndex = i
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
        for i in selectedFrameIndices where edits.indices.contains(i) {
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

    public func toggleSkipForSelection() {
        let valid = selectedFrameIndices.filter { frameEdits.indices.contains($0) }.sorted()
        guard let idx = (primarySelectedFrameIndex.flatMap { valid.contains($0) ? $0 : nil }) ?? valid.first else {
            return
        }
        setSkipForSelection(!frameEdits[idx].skip)
    }

    public func applyEditToSelection(_ mutate: (inout FrameEdit) -> Void) {
        _ = applyEditToSelectionImpl(clearNudgeCoalesce: true, mutate)
    }

    @discardableResult
    func applyEditToSelectionImpl(clearNudgeCoalesce: Bool, _ mutate: (inout FrameEdit) -> Void) -> Bool {
        if clearNudgeCoalesce {
            lastNudgeUndoField = nil
            lastNudgeUndoSelection = []
            lastNudgeUndoTime = nil
        }
        var edits = frameEdits
        var origImages = originalAdjustImages
        var editsChanged = false
        var dirtyIndices: Set<Int> = []
        var invalidatedOriginal = false
        var orientedBoxIDs: [UUID] = []
        let preSnapshot = (continuousEditDepth == 0) ? currentAdjustSnapshot() : nil
        for i in selectedFrameIndices where i < edits.count {
            let old = edits[i]
            mutate(&edits[i])
            let new = edits[i]
            if new != old {
                editsChanged = true
            }
            if new.orient != old.orient {
                if boxes.indices.contains(i) {
                    orientedBoxIDs.append(boxes[i].id)
                }
                origImages.removeValue(forKey: i)
                invalidatedOriginal = true
                dirtyIndices.insert(i)
            } else if new.adjust != old.adjust {
                dirtyIndices.insert(i)
            }
        }
        if !orientedBoxIDs.isEmpty {
            autoGrade.runtime.markAutoOrientedBoxes(orientedBoxIDs)
        }
        if editsChanged {
            clearLabDirectorCompare()
            if showOriginal {
                setShowOriginal(false)
            }
            if let preSnapshot {
                pushAdjustUndo(preSnapshot, clearNudgeCoalesce: clearNudgeCoalesce)
            }
            frameEdits = edits
        }
        if invalidatedOriginal {
            originalAdjustImages = origImages
            _ = cancellationTokens.original.next()
        }
        if !dirtyIndices.isEmpty {
            refreshEditedPreviews(editedIndices: dirtyIndices)
        }
        if invalidatedOriginal && showOriginal {
            ensureOriginalPreviewsLoaded()
        }
        return editsChanged
    }

    public func resetSelectedEdits() {
        applyEditToSelection { edit in
            edit = FrameEdit()
        }
    }

    internal func applyOrientations(_ updates: [Int: Orient]) -> Int {
        guard !updates.isEmpty else { return 0 }
        var edits = frameEdits
        var origImages = originalAdjustImages
        var dirtyIndices: Set<Int> = []
        let preSnapshot = (continuousEditDepth == 0) ? currentAdjustSnapshot() : nil

        for (i, newOrient) in updates where edits.indices.contains(i) {
            if edits[i].orient != newOrient {
                edits[i].orient = newOrient
                origImages.removeValue(forKey: i)
                dirtyIndices.insert(i)
            }
        }

        guard !dirtyIndices.isEmpty else { return 0 }
        if let preSnapshot {
            pushAdjustUndo(preSnapshot)
        }
        frameEdits = edits
        originalAdjustImages = origImages
        _ = cancellationTokens.original.next()
        refreshEditedPreviews(editedIndices: dirtyIndices)
        if showOriginal {
            ensureOriginalPreviewsLoaded()
        }
        return dirtyIndices.count
    }


}
