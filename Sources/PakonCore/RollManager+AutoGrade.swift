import Foundation
import CoreGraphics
@preconcurrency import PakonImage
import PakonImageVision
import PakonImageLabDirector
import PakonCoreBase

@MainActor
extension RollManager {
    private var tasteStore: TasteProfileStore {
        autoGrade.tasteStore
    }

    public func autoGradeSelectedFrames(
        flavor: AutoGrade.Flavor? = nil,
        scope: AutoGrade.AutoGradeScope? = nil,
        moodMode: AutoGrade.MoodMode? = nil,
        bwGrade: BWGrade? = nil,
        onComplete: (() -> Void)? = nil
    ) {
        guard !autoGrade.isAutoGrading, !isBusy, let prev = previewer, !boxes.isEmpty else {
            return
        }
        let indices = selectedFrameIndices
            .filter { boxes.indices.contains($0) && $0 < frameEdits.count }
            .sorted()
        guard !indices.isEmpty else { return }

        let activeFlavor = flavor ?? autoGrade.flavor
        let activeScope = scope ?? autoGrade.scope
        let activeMood = moodMode ?? autoGrade.moodMode
        let activeBWGrade = bwGrade ?? autoGrade.bwGrade
        if autoGrade.flavor != activeFlavor { autoGrade.flavor = activeFlavor }
        if autoGrade.scope != activeScope { autoGrade.scope = activeScope }
        if autoGrade.moodMode != activeMood { autoGrade.moodMode = activeMood }
        if autoGrade.bwGrade != activeBWGrade { autoGrade.bwGrade = activeBWGrade }

        let useVision = autoGrade.useVision
        let enableLabLookDNA = autoGrade.enableLabLookDNA
        let personalTasteEnabled = autoGrade.personalTasteEnabled
        let isGrey = film.isGrey
        let isSlide = (film == .slide)
        let stock = resolvedStockIdentity()
        let isECN2 = stock.displayName.localizedCaseInsensitiveContains("vision3")
            || stock.displayName.localizedCaseInsensitiveContains("ecn")
            || stock.displayName.localizedCaseInsensitiveContains("500t")
            || stock.displayName.localizedCaseInsensitiveContains("250d")
            || stock.displayName.localizedCaseInsensitiveContains("50d")
            || stock.displayName.localizedCaseInsensitiveContains("cinestill")
        let nominalISO: UInt32? = UInt32(dxIsoOverride.trimmingCharacters(in: .whitespacesAndNewlines)) ?? meta?.dx?.iso
        let dminFloats: [Float]? = meta?.dmin.map(Float.init)
        let activeAnchors = autoGrade.anchorFrames.filter { indices.contains($0) }.sorted()
        let tasteBias: AutoGrade.TasteBias = personalTasteEnabled
            ? tasteStore.tasteBias(for: stock.key)
            : .zero

        let options = AutoGrade.SolveOptions(
            flavor: activeFlavor,
            isGrey: isGrey,
            isSlide: isSlide,
            moodMode: activeMood,
            bwGrade: activeBWGrade,
            scope: activeScope,
            useClosedLoop: true,
            useSessionGraph: true,
            useLabLookDNA: enableLabLookDNA,
            filmPhysics: AutoGrade.FilmPhysicsInput(
                filmStockName: stock.displayName,
                nominalISO: nominalISO,
                dmin: dminFloats,
                isGrey: isGrey,
                isSlide: isSlide,
                isECN2: isECN2,
                engineKind: engine
            ),
            tasteBias: personalTasteEnabled ? tasteBias : nil,
            anchorFrameIndices: activeAnchors
        )

        let sessionGen = rollSessionGen
        let counter = autoGrade.generation
        let gen = counter.next()
        let items: [(index: Int, crop: FrameCrop, expectedBox: FrameBox)] = indices.map { idx in
            let b = boxes[idx]
            let orient = frameEdits[idx].orient
            return (
                index: idx,
                crop: FrameCrop(r0: b.r0, c0: b.c0, r1: b.r1, c1: b.c1, orient: orient, adj: nil),
                expectedBox: b
            )
        }

        autoGrade.isAutoGrading = true
        autoGrade.statusText = "Analyzing \(items.count) frame\(items.count == 1 ? "" : "s")…"
        let t0 = Date()
        AppLogger.shared.info(
            "autoGradeV2 start count=\(items.count) grey=\(isGrey) slide=\(isSlide) vision=\(useVision) flavor=\(activeFlavor.rawValue) scope=\(activeScope.rawValue) mood=\(activeMood.rawValue) bw=\(activeBWGrade.rawValue)",
            category: "image"
        )

        let visionService = autoGrade.services.vision
        previewQueue.async { [weak self] in
            var statsByPos = [AutoGrade.FrameStats?](repeating: nil, count: items.count)
            var imagesByPos = [ImageU8?](repeating: nil, count: items.count)
            var rpdsByPos = [ImageF32?](repeating: nil, count: items.count)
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
                        let rpd = (!isGrey && !isSlide)
                            ? prev.framePostPfdRpd(index: item.index, size: "small", crop: item.crop, icePreview: false)
                            : nil
                        imagesByPos[0] = img
                        rpdsByPos[0] = rpd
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
                                let rpd = (!isGrey && !isSlide)
                                    ? prev.framePostPfdRpd(index: item.index, size: "small", crop: item.crop, icePreview: false)
                                    : nil
                                let st = AutoGrade.analyze(image: img)
                                statsLock.lock()
                                imagesByPos[pos] = img
                                rpdsByPos[pos] = rpd
                                statsByPos[pos] = st
                                statsLock.unlock()
                            }
                        }
                    }
                }
            }

            guard counter.current() == gen else { return }

            var analyzedEntries: [(index: Int, stats: AutoGrade.FrameStats, image: ImageU8, rpd: ImageF32?)] = []
            analyzedEntries.reserveCapacity(items.count)
            for pos in 0..<items.count {
                if let st = statsByPos[pos], let img = imagesByPos[pos] {
                    analyzedEntries.append((index: items[pos].index, stats: st, image: img, rpd: rpdsByPos[pos]))
                }
            }

            guard !analyzedEntries.isEmpty else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.rollSessionGen == sessionGen, counter.current() == gen else { return }
                        self.autoGrade.isAutoGrading = false
                        self.autoGrade.statusText = "Auto Grade could not analyze selected frames"
                    }
                }
                return
            }

            // Transition cleanly off `previewQueue` into structured async work for Vision + V2 solving.
            Task.detached(priority: .userInitiated) { [weak self] in
                guard counter.current() == gen else { return }

                // WS-2: Vision Semantics (faces, skin/subject/sky masks, FeaturePrint, aesthetics, smudge)
                var semanticContexts: [Int: AutoGrade.SemanticFrameContext] = [:]
                var aestheticsByFrame: [Int: Double] = [:]
                var faceFrameCount = 0

                if useVision {
                    let visionConcurrency = min(4, analyzedEntries.count)
                    await withTaskGroup(of: (Int, AutoGrade.SemanticFrameContext).self) { group in
                        var nextPos = 0
                        while nextPos < visionConcurrency {
                            let entry = analyzedEntries[nextPos]
                            nextPos += 1
                            group.addTask {
                                let hints = await visionService.analyze(image: entry.image)
                                return (entry.index, AutoGrade.SemanticFrameContext.from(visionHints: hints))
                            }
                        }
                        for await (frameIdx, context) in group {
                            semanticContexts[frameIdx] = context
                            if let aes = context.aestheticsScore {
                                aestheticsByFrame[frameIdx] = aes
                            }
                            if context.hasFaces {
                                faceFrameCount += 1
                            }
                            if counter.current() == gen, nextPos < analyzedEntries.count {
                                let entry = analyzedEntries[nextPos]
                                nextPos += 1
                                group.addTask {
                                    let hints = await visionService.analyze(image: entry.image)
                                    return (entry.index, AutoGrade.SemanticFrameContext.from(visionHints: hints))
                                }
                            }
                        }
                    }
                }

                guard counter.current() == gen else { return }

                // Skip wasted discard-all GPU upload in MetalAutoBatch during auto-grade;
                // batch metrics are reserved for explicit benchmark/telemetry paths.
                let metalBackendNote: String? = nil

                let frameInputs: [AutoGrade.FrameInputV2] = analyzedEntries.map { entry in
                    AutoGrade.FrameInputV2(
                        index: entry.index,
                        stats: entry.stats,
                        image: entry.image,
                        semantic: semanticContexts[entry.index],
                        postPfdRpd: entry.rpd
                    )
                }

                // Route B&W -> WS-4 BWZoneSystem, Slide -> WS-4 SlideAutoGrade, Color Neg -> WS-1 AutoGrade.solveV2
                // Reuse solveV2's built-in sessionSummary on color-neg rolls to avoid running ColorConstancy + RollSessionGraph twice.
                let sessionSummary: AutoGrade.AutoGradeSessionSummary
                var solvedResults: [Int: AutoGrade.AutoGradeResultV2] = [:]
                solvedResults.reserveCapacity(frameInputs.count)

                if isGrey {
                    sessionSummary = AutoGrade.buildSessionSummary(frames: frameInputs, options: options)
                    var sessionByFrame: [Int: Int] = [:]
                    for cluster in sessionSummary.sessions {
                        for frameIdx in cluster.frameIndices { sessionByFrame[frameIdx] = cluster.sessionID }
                    }
                    for input in frameInputs {
                        let zoneMetrics = input.image.map { BWZoneMetrics.compute(from: $0) }
                        var v2 = BWZoneSystem.solve(
                            stats: input.stats,
                            grade: options.bwGrade,
                            moodMode: options.moodMode,
                            scope: options.scope,
                            tasteBias: options.tasteBias,
                            zoneMetrics: zoneMetrics
                        )
                        v2.diagnosis.sessionID = sessionByFrame[input.index] ?? 0
                        v2.labLook = .none
                        solvedResults[input.index] = v2
                    }
                } else if isSlide {
                    sessionSummary = AutoGrade.buildSessionSummary(frames: frameInputs, options: options)
                    var sessionByFrame: [Int: Int] = [:]
                    for cluster in sessionSummary.sessions {
                        for frameIdx in cluster.frameIndices { sessionByFrame[frameIdx] = cluster.sessionID }
                    }
                    for input in frameInputs {
                        var v2 = SlideAutoGrade.solve(
                            stats: input.stats,
                            moodMode: options.moodMode,
                            scope: options.scope,
                            filmPhysics: options.filmPhysics,
                            tasteBias: options.tasteBias,
                            semanticContext: input.semantic
                        )
                        v2.diagnosis.sessionID = sessionByFrame[input.index] ?? 0
                        solvedResults[input.index] = v2
                    }
                } else {
                    let v2Output = AutoGrade.solveV2(frames: frameInputs, options: options)
                    solvedResults = v2Output.results
                    sessionSummary = v2Output.sessionSummary ?? AutoGrade.AutoGradeSessionSummary(sessions: [])
                }

                var statsByFrame: [Int: AutoGrade.FrameStats] = [:]
                statsByFrame.reserveCapacity(analyzedEntries.count)
                for entry in analyzedEntries {
                    statsByFrame[entry.index] = entry.stats
                }
                let cachedMetrics = AutoGradeRuntimeState.CachedMetrics(
                    sessionGen: sessionGen,
                    statsByFrame: statsByFrame,
                    aestheticsByFrame: aestheticsByFrame,
                    faceFrameCount: faceFrameCount
                )

                let finalResults = solvedResults
                let finalBackendNote = metalBackendNote
                let dt = Date().timeIntervalSince(t0)

                await MainActor.run { [weak self] in
                    guard let self, self.rollSessionGen == sessionGen, counter.current() == gen else { return }
                    self.autoGrade.isAutoGrading = false
                    guard self.previewer === prev else { return }
                    for item in items {
                        guard self.boxes.indices.contains(item.index),
                              self.boxes[item.index] == item.expectedBox else {
                            return
                        }
                    }

                    self.autoGrade.runtime.storeLabDirectorMetrics(cachedMetrics)

                    var rawResults: [Int: AutoGrade.Result] = [:]
                    var newDiagnoses = self.autoGrade.diagnoses
                    for (idx, v2) in finalResults {
                        rawResults[idx] = v2.result
                        newDiagnoses[idx] = v2.diagnosis
                    }

                    self.autoGrade.diagnoses = newDiagnoses
                    self.autoGrade.sessionSummary = sessionSummary
                    if self.autoGrade.recordedTasteSessionGen != self.rollSessionGen {
                        self.autoGrade.recordedTasteAdjusts.removeAll()
                        self.autoGrade.recordedTasteSessionGen = self.rollSessionGen
                    }
                    var mergedLast = self.autoGrade.lastResults
                    for (idx, res) in rawResults {
                        mergedLast[idx] = res
                        self.autoGrade.recordedTasteAdjusts.removeValue(forKey: idx)
                    }
                    self.autoGrade.lastResults = mergedLast

                    self.clearLabDirectorCompare()
                    self.applyAutoGradeOutputV2(
                        finalResults,
                        scope: activeScope,
                        enableLabLookDNA: enableLabLookDNA,
                        isGrey: isGrey,
                        isSlide: isSlide,
                        bwGrade: activeBWGrade
                    )

                    let elapsedStr = String(format: "%.2fs", dt)
                    let lookLabel = (enableLabLookDNA && !isGrey && !isSlide) ? " · \(activeFlavor.displayName) DNA" : ""
                    let scopeLabel = activeScope == .all ? "" : " · \(activeScope.displayName)"
                    let sessionLabel = sessionSummary.sessions.count > 1 ? " · \(sessionSummary.sessions.count) sessions" : ""
                    self.autoGrade.statusText = "Graded \(rawResults.count) frame\(rawResults.count == 1 ? "" : "s")\(scopeLabel)\(lookLabel)\(sessionLabel) in \(elapsedStr)"
                    AppLogger.shared.info(
                        String(
                            format: "autoGradeV2 solved %d frames in %.3fs (sessions=%d, vision=%@, batch=%@)",
                            rawResults.count,
                            dt,
                            sessionSummary.sessions.count,
                            useVision ? "on" : "off",
                            finalBackendNote ?? "cpu"
                        ),
                        category: "image"
                    )
                    onComplete?()
                }
            }
        }
    }

    public func toggleAnchorFrame(_ index: Int) {
        if autoGrade.anchorFrames.contains(index) {
            autoGrade.anchorFrames.remove(index)
        } else if boxes.indices.contains(index) {
            autoGrade.anchorFrames.insert(index)
        } else {
            return
        }

        if var summary = autoGrade.sessionSummary {
            for i in summary.sessions.indices {
                if summary.sessions[i].frameIndices.contains(index) {
                    if autoGrade.anchorFrames.contains(index) {
                        summary.sessions[i].anchorFrameIndex = index
                    } else if summary.sessions[i].anchorFrameIndex == index {
                        summary.sessions[i].anchorFrameIndex = summary.sessions[i].frameIndices
                            .first(where: { autoGrade.anchorFrames.contains($0) })
                    }
                }
            }
            autoGrade.sessionSummary = summary
        }
    }

    public func propagateAnchorToSession(_ index: Int) {
        guard boxes.indices.contains(index), frameEdits.indices.contains(index) else { return }

        if !autoGrade.anchorFrames.contains(index) {
            toggleAnchorFrame(index)
        }

        let targetIndices: [Int] = {
            if let summary = autoGrade.sessionSummary,
               let cluster = summary.sessions.first(where: { $0.frameIndices.contains(index) }) {
                return cluster.frameIndices.filter { $0 != index && frameEdits.indices.contains($0) }
            }
            if selectedFrameIndices.count > 1 && selectedFrameIndices.contains(index) {
                return selectedFrameIndices.filter { $0 != index && frameEdits.indices.contains($0) }.sorted()
            }
            return frameEdits.indices.filter { $0 != index }
        }()

        guard !targetIndices.isEmpty else {
            autoGrade.statusText = "No other frames in session to propagate anchor #\(index + 1)"
            return
        }

        let anchorAdj = frameEdits[index].adjust
        let baseAuto = autoGrade.lastResults[index]
        let isGrey = film.isGrey
        let isSlide = (film == .slide)
        let applyLook = autoGrade.enableLabLookDNA && !isGrey && !isSlide

        var edits = frameEdits
        var editsChanged = false
        var dirtyIndices: Set<Int> = []
        let preSnapshot = (continuousEditDepth == 0) ? currentAdjustSnapshot() : nil

        for targetIdx in targetIndices {
            let old = edits[targetIdx]
            var next = old

            if let base = baseAuto {
                // Propagate the anchor's relative color/tone/whites/blacks balance over each target's grade.
                let dR = anchorAdj.red - base.red
                let dG = anchorAdj.green - base.green
                let dB = anchorAdj.blue - base.blue
                let dBr = anchorAdj.brightness - base.brightness
                let dC = anchorAdj.contrast - base.contrast
                let dS = anchorAdj.saturation - base.saturation
                let dL = anchorAdj.lights - base.lights
                let dD = anchorAdj.darks - base.darks
                let dW = anchorAdj.whites - base.whites
                let dK = anchorAdj.blacks - base.blacks
                let dHR = anchorAdj.highlightRed - base.highlightRed
                let dHG = anchorAdj.highlightGreen - base.highlightGreen
                let dHB = anchorAdj.highlightBlue - base.highlightBlue
                let dSR = anchorAdj.shadowRed - base.shadowRed
                let dSG = anchorAdj.shadowGreen - base.shadowGreen
                let dSB = anchorAdj.shadowBlue - base.shadowBlue

                if !isGrey {
                    next.adjust.red = Self.clamp500(next.adjust.red + dR)
                    next.adjust.green = Self.clamp500(next.adjust.green + dG)
                    next.adjust.blue = Self.clamp500(next.adjust.blue + dB)
                    next.adjust.saturation = Self.clampSat(next.adjust.saturation + dS)
                    next.adjust.highlightRed = Self.clamp500(next.adjust.highlightRed + dHR)
                    next.adjust.highlightGreen = Self.clamp500(next.adjust.highlightGreen + dHG)
                    next.adjust.highlightBlue = Self.clamp500(next.adjust.highlightBlue + dHB)
                    next.adjust.shadowRed = Self.clamp500(next.adjust.shadowRed + dSR)
                    next.adjust.shadowGreen = Self.clamp500(next.adjust.shadowGreen + dSG)
                    next.adjust.shadowBlue = Self.clamp500(next.adjust.shadowBlue + dSB)
                }
                next.adjust.brightness = Self.clamp500(next.adjust.brightness + dBr)
                next.adjust.contrast = Self.clamp500(next.adjust.contrast + dC)
                next.adjust.lights = Self.clamp500(next.adjust.lights + dL)
                next.adjust.darks = Self.clamp500(next.adjust.darks + dD)
                next.adjust.whites = Self.clamp500(next.adjust.whites + dW)
                next.adjust.blacks = Self.clamp500(next.adjust.blacks + dK)
            } else {
                // No Auto Grade baseline on anchor: copy full anchor color/tone/whites/blacks balance directly.
                if !isGrey {
                    next.adjust.red = Self.clamp500(anchorAdj.red)
                    next.adjust.green = Self.clamp500(anchorAdj.green)
                    next.adjust.blue = Self.clamp500(anchorAdj.blue)
                    next.adjust.saturation = Self.clampSat(anchorAdj.saturation)
                    next.adjust.highlightRed = Self.clamp500(anchorAdj.highlightRed)
                    next.adjust.highlightGreen = Self.clamp500(anchorAdj.highlightGreen)
                    next.adjust.highlightBlue = Self.clamp500(anchorAdj.highlightBlue)
                    next.adjust.shadowRed = Self.clamp500(anchorAdj.shadowRed)
                    next.adjust.shadowGreen = Self.clamp500(anchorAdj.shadowGreen)
                    next.adjust.shadowBlue = Self.clamp500(anchorAdj.shadowBlue)
                }
                next.adjust.brightness = Self.clamp500(anchorAdj.brightness)
                next.adjust.contrast = Self.clamp500(anchorAdj.contrast)
                next.adjust.lights = Self.clamp500(anchorAdj.lights)
                next.adjust.darks = Self.clamp500(anchorAdj.darks)
                next.adjust.whites = Self.clamp500(anchorAdj.whites)
                next.adjust.blacks = Self.clamp500(anchorAdj.blacks)
            }

            if applyLook {
                next.adjust.labLook = anchorAdj.labLook
            } else if isGrey || isSlide {
                next.adjust.labLook = .none
            }

            if next != old {
                edits[targetIdx] = next
                editsChanged = true
                dirtyIndices.insert(targetIdx)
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
            autoGrade.statusText = "Propagated anchor #\(index + 1) balance to \(dirtyIndices.count) frame\(dirtyIndices.count == 1 ? "" : "s")"
        } else {
            autoGrade.statusText = "Session frames already match anchor #\(index + 1)"
        }
    }

    public func openRingAroundSheet(for index: Int? = nil) {
        let fallbackIdx = primarySelectedFrameIndex ?? selectedFrameIndices.sorted().first ?? 0
        let targetIdx = index ?? fallbackIdx
        autoGrade.showRingAroundSheet = true
        let runtime = autoGrade.runtime
        runtime.setRingAroundTargetIndex(targetIdx)
        let gen = runtime.ringAroundGen.next()

        guard boxes.indices.contains(targetIdx), frameEdits.indices.contains(targetIdx) else {
            autoGrade.ringAroundCandidates = []
            autoGrade.isGeneratingRingAround = false
            return
        }

        let baseEdit = frameEdits[targetIdx]
        let box = boxes[targetIdx]
        let isGrey = film.isGrey
        let isSlide = (film == .slide)
        let activeFlavor = autoGrade.flavor
        let activeMood = autoGrade.moodMode
        let enableLabLookDNA = autoGrade.enableLabLookDNA
        let sessionGen = rollSessionGen
        let stock = resolvedStockIdentity()
        let tasteBias: AutoGrade.TasteBias? = autoGrade.personalTasteEnabled
            ? tasteStore.tasteBias(for: stock.key)
            : nil

        guard let prev = previewer else {
            // No previewer loaded: provide instant metadata-only candidates without hanging.
            autoGrade.ringAroundCandidates = Self.buildStaticRingAroundCandidates(
                baseAdjust: baseEdit.adjust,
                isGrey: isGrey,
                isSlide: isSlide,
                activeFlavor: activeFlavor,
                enableLabLookDNA: enableLabLookDNA
            )
            autoGrade.isGeneratingRingAround = false
            return
        }

        autoGrade.ringAroundCandidates = []
        autoGrade.isGeneratingRingAround = true

        previewQueue.async { [weak self] in
            let unadjCrop = FrameCrop(r0: box.r0, c0: box.c0, r1: box.r1, c1: box.c1, orient: baseEdit.orient, adj: nil)
            let img = try? prev.frameImageU8(
                index: targetIdx,
                size: "small",
                crop: unadjCrop,
                original: false,
                icePreview: false
            )
            let stats = img.map(AutoGrade.analyze(image:))

            guard runtime.ringAroundGen.current() == gen else { return }

            let specs = Self.buildRingAroundSpecs(
                baseAdjust: baseEdit.adjust,
                image: img,
                stats: stats,
                isGrey: isGrey,
                isSlide: isSlide,
                activeFlavor: activeFlavor,
                activeMood: activeMood,
                enableLabLookDNA: enableLabLookDNA,
                tasteBias: tasteBias
            )

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self,
                          self.rollSessionGen == sessionGen,
                          runtime.ringAroundGen.current() == gen,
                          self.previewer === prev else { return }
                    self.autoGrade.ringAroundCandidates = specs
                    if specs.isEmpty {
                        self.autoGrade.isGeneratingRingAround = false
                    }
                }
            }

            var renderedCandidates = specs
            for i in specs.indices {
                guard runtime.ringAroundGen.current() == gen else { return }
                let spec = specs[i]
                let crop = FrameCrop(
                    r0: box.r0,
                    c0: box.c0,
                    r1: box.r1,
                    c1: box.c1,
                    orient: baseEdit.orient,
                    adj: spec.adjust.cleaned
                )
                let cg = try? prev.frameCGImage(
                    index: targetIdx,
                    size: "small",
                    crop: crop,
                    original: false,
                    icePreview: false
                )
                var candidate = spec
                candidate.image = cg
                renderedCandidates[i] = candidate
                let snapshot = renderedCandidates
                let isLast = (i == specs.count - 1)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self,
                              self.rollSessionGen == sessionGen,
                              runtime.ringAroundGen.current() == gen,
                              self.previewer === prev else { return }
                        self.autoGrade.ringAroundCandidates = snapshot
                        if isLast {
                            self.autoGrade.isGeneratingRingAround = false
                        }
                    }
                }
            }
        }
    }

    public func dismissRingAroundSheet() {
        _ = autoGrade.runtime.ringAroundGen.next()
        autoGrade.showRingAroundSheet = false
        autoGrade.isGeneratingRingAround = false
    }

    public func applyRingAroundCandidate(_ candidate: AutoGrade.RingAroundCandidate, applyToSelection: Bool = false) {
        let targets: [Int]
        if applyToSelection {
            targets = selectedFrameIndices.filter { frameEdits.indices.contains($0) }.sorted()
        } else if let target = autoGrade.runtime.ringAroundTargetIndex(), frameEdits.indices.contains(target) {
            targets = [target]
        } else {
            targets = selectedFrameIndices.filter { frameEdits.indices.contains($0) }.sorted()
        }

        guard !targets.isEmpty else {
            dismissRingAroundSheet()
            return
        }

        if let flavor = candidate.flavor {
            autoGrade.flavor = flavor
        }
        if let bwGrade = candidate.bwGrade {
            autoGrade.bwGrade = bwGrade
        }

        var edits = frameEdits
        var editsChanged = false
        var dirtyIndices: Set<Int> = []
        let preSnapshot = (continuousEditDepth == 0) ? currentAdjustSnapshot() : nil
        let isGrey = film.isGrey
        let isSlide = (film == .slide)

        for idx in targets {
            let old = edits[idx]
            var next = old
            next.adjust.red = Self.clamp500(candidate.adjust.red)
            next.adjust.green = Self.clamp500(candidate.adjust.green)
            next.adjust.blue = Self.clamp500(candidate.adjust.blue)
            next.adjust.brightness = Self.clamp500(candidate.adjust.brightness)
            next.adjust.contrast = Self.clamp500(candidate.adjust.contrast)
            next.adjust.saturation = Self.clampSat(candidate.adjust.saturation)
            next.adjust.lights = Self.clamp500(candidate.adjust.lights)
            next.adjust.darks = Self.clamp500(candidate.adjust.darks)
            next.adjust.whites = Self.clamp500(candidate.adjust.whites)
            next.adjust.blacks = Self.clamp500(candidate.adjust.blacks)
            next.adjust.highlightRed = Self.clamp500(candidate.adjust.highlightRed)
            next.adjust.highlightGreen = Self.clamp500(candidate.adjust.highlightGreen)
            next.adjust.highlightBlue = Self.clamp500(candidate.adjust.highlightBlue)
            next.adjust.shadowRed = Self.clamp500(candidate.adjust.shadowRed)
            next.adjust.shadowGreen = Self.clamp500(candidate.adjust.shadowGreen)
            next.adjust.shadowBlue = Self.clamp500(candidate.adjust.shadowBlue)
            if isGrey, let bwGrade = candidate.bwGrade {
                next.adjust.tone = BWZoneSystem.recommendedTone(for: bwGrade)
            }
            next.adjust.labLook = (autoGrade.enableLabLookDNA && !isGrey && !isSlide) ? candidate.adjust.labLook : .none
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
            clearLabDirectorCompare()
            if let preSnapshot {
                pushAdjustUndo(preSnapshot)
            }
            frameEdits = edits
            refreshEditedPreviews(editedIndices: dirtyIndices)
        }
        autoGrade.statusText = "Applied \(candidate.title)"
        dismissRingAroundSheet()
    }

    public func toggleLabDirectorBefore() {
        setLabDirectorBefore(!autoGrade.isShowingLabDirectorBefore)
    }

    public func setLabDirectorBefore(_ on: Bool) {
        if on {
            guard autoGrade.hasLabDirectorCompare, !labDirectorBeforeImages.isEmpty else { return }
            if showOriginal {
                showOriginal = false
            }
            if !autoGrade.isShowingLabDirectorBefore {
                autoGrade.isShowingLabDirectorBefore = true
            }
        } else if autoGrade.isShowingLabDirectorBefore {
            autoGrade.isShowingLabDirectorBefore = false
        }
    }

    public func clearLabDirectorCompare() {
        if autoGrade.isShowingLabDirectorBefore {
            autoGrade.isShowingLabDirectorBefore = false
        }
        if autoGrade.hasLabDirectorCompare {
            autoGrade.hasLabDirectorCompare = false
        }
        if !labDirectorBeforeImages.isEmpty {
            labDirectorBeforeImages.removeAll()
        }
        labDirectorCompareEpoch &+= 1
    }

    public func cancelLabDirector() {
        guard autoGrade.isRunningLabDirector else { return }
        _ = autoGrade.runtime.labDirectorGen.next()
        let done = autoGrade.labDirectorCompletedCount
        let total = autoGrade.labDirectorTotalCount
        let prompt = autoGrade.labDirectorPrompt
        let existingBadges = autoGrade.lastLabDirectorNote?.appliedDeltaBadges ?? []
        let existingUsedAI = autoGrade.lastLabDirectorNote?.usedAppleIntelligence ?? false
        let summary = total > 0 ? "Cancelled after \(done) / \(total) frames" : "Cancelled"
        var rationale = autoGrade.lastLabDirectorNote?.rationale ?? []
        if !rationale.contains(summary) {
            rationale.insert(summary, at: 0)
        }
        autoGrade.isRunningLabDirector = false
        autoGrade.labDirectorActiveFrameNumber = nil
        autoGrade.lastLabDirectorNote = AutoGrade.LabDirectorNote(
            prompt: prompt,
            summary: summary,
            rationale: Array(rationale.prefix(6)),
            appliedDeltaBadges: existingBadges,
            usedAppleIntelligence: existingUsedAI
        )
        autoGrade.statusText = summary
    }

    public func submitLabDirectorPrompt(_ prompt: String? = nil) {
        let trimmed = (prompt ?? autoGrade.labDirectorPrompt).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        autoGrade.labDirectorPrompt = trimmed
        if autoGrade.isShowingLabDirectorBefore {
            autoGrade.isShowingLabDirectorBefore = false
        }

        let labDirectorService = autoGrade.services.labDirector
        let avail = labDirectorService.availability()
        let useAppleIntelligence = autoGrade.useLabDirector && avail.isAvailable
        autoGrade.labDirectorAvailabilityText = Self.formatLabDirectorAvailability(
            avail,
            enabled: autoGrade.useLabDirector
        )

        let targetIndices = labDirectorTargetIndices(for: trimmed)
        guard !targetIndices.isEmpty else {
            _ = autoGrade.runtime.labDirectorGen.next()
            autoGrade.isRunningLabDirector = false
            autoGrade.labDirectorCompletedCount = 0
            autoGrade.labDirectorTotalCount = 0
            autoGrade.labDirectorActiveFrameNumber = nil
            autoGrade.lastLabDirectorNote = AutoGrade.LabDirectorNote(
                prompt: trimmed,
                summary: "No frames available to direct.",
                rationale: [],
                appliedDeltaBadges: [],
                usedAppleIntelligence: false
            )
            autoGrade.statusText = "No frames available to direct."
            return
        }

        // Snapshot before-state for Undo, Before/After compare, box identity, and manual-edit conflict detection.
        var beforeImgs: [Int: CGImage] = [:]
        beforeImgs.reserveCapacity(targetIndices.count)
        var initialEdits: [Int: FrameEdit] = [:]
        initialEdits.reserveCapacity(targetIndices.count)
        var expectedBoxIDs: [Int: UUID] = [:]
        expectedBoxIDs.reserveCapacity(targetIndices.count)
        var sessionIDs: [Int: Int?] = [:]
        var sceneSummaries: [Int: String?] = [:]
        for idx in targetIndices {
            if let img = adjustImages[idx] {
                beforeImgs[idx] = img
            }
            initialEdits[idx] = frameEdits[idx]
            if boxes.indices.contains(idx) {
                expectedBoxIDs[idx] = boxes[idx].id
            }
            let diag = autoGrade.diagnoses[idx]
            sessionIDs[idx] = diag?.sessionID
            sceneSummaries[idx] = diag?.summary
        }

        let sampleImages = Self.evenlySampleImages(from: beforeImgs, targetIndices: targetIndices, maxFrames: 9)
        let basePacket = buildRollContextPacket(targetIndices: targetIndices)
        let isGrey = film.isGrey
        let isSlide = (film == .slide)
        let enableLabLookDNA = autoGrade.enableLabLookDNA
        let sessionGen = rollSessionGen
        let runtime = autoGrade.runtime
        let gen = runtime.labDirectorGen.next()
        let total = targetIndices.count

        // Offline / deterministic path stays synchronous on @MainActor.
        if !useAppleIntelligence {
            let preSnapshot = (continuousEditDepth == 0) ? currentAdjustSnapshot() : nil
            autoGrade.isRunningLabDirector = true
            autoGrade.labDirectorCompletedCount = 0
            autoGrade.labDirectorTotalCount = total
            autoGrade.labDirectorActiveFrameNumber = targetIndices.first.map { $0 + 1 }

            let enrichedRoll = Self.enrichContextWithLiveTelemetry(basePacket, from: sampleImages)
            var edits = frameEdits
            var editsChanged = false
            var dirtyIndices: Set<Int> = []
            var updatedBeforeImages: [Int: CGImage] = [:]
            var appliedDirectives: [AutoGrade.DirectorRollDirective] = []
            var firstStyleApplied = false
            var lastAnchorBySession: [Int: String] = [:]
            var lastUnclusteredAnchor: String? = nil

            for (pos, idx) in targetIndices.enumerated() {
                let telemetry = beforeImgs[idx].flatMap { Self.measureLiveFrameTelemetry(from: [$0]) }
                let sid = sessionIDs[idx] ?? nil
                let anchor = sid.flatMap { lastAnchorBySession[$0] } ?? (sid == nil ? lastUnclusteredAnchor : nil)
                let fCtx = Self.makeFrameDirectorContext(
                    frameIndex: idx,
                    positionInBatch: pos + 1,
                    totalTargets: total,
                    currentAdjust: initialEdits[idx]?.adjust ?? edits[idx].adjust,
                    sessionID: sid,
                    sceneSummary: sceneSummaries[idx] ?? nil,
                    telemetry: telemetry,
                    previousFrameAnchor: anchor,
                    rollContext: enrichedRoll
                )
                let framePacket = Self.framePacketForDeterministic(from: fCtx)
                let directive = labDirectorService.parseDeterministicDirective(prompt: trimmed, context: framePacket)
                let updatedAdjust = LabDirector.applyDirective(directive, to: fCtx.currentAdjust, isGrey: isGrey)

                let old = edits[idx]
                var next = old
                next.adjust = updatedAdjust
                if !isGrey && !isSlide {
                    if let flavor = directive.suggestedFlavor, enableLabLookDNA {
                        next.adjust.labLook = flavor.labLookKind
                    }
                } else {
                    next.adjust.labLook = .none
                }

                if next != old {
                    if !firstStyleApplied {
                        if let flavor = directive.suggestedFlavor { autoGrade.flavor = flavor }
                        if let mood = directive.suggestedMoodMode { autoGrade.moodMode = mood }
                        if let bw = directive.suggestedBWGrade { autoGrade.bwGrade = bw }
                        firstStyleApplied = true
                    }
                    edits[idx] = next
                    editsChanged = true
                    dirtyIndices.insert(idx)
                    if let before = beforeImgs[idx] {
                        updatedBeforeImages[idx] = before
                    }
                }
                appliedDirectives.append(directive)
                let frameResult = AutoGrade.DirectorFrameResult(
                    frameIndex: idx,
                    updatedAdjust: next.adjust,
                    appliedDelta: directive,
                    summary: directive.summary,
                    usedAppleIntelligence: false,
                    confidence: directive.confidence
                )
                let newAnchor = Self.formatFrameAnchor(frameNumber: idx + 1, result: frameResult)
                if let sid {
                    lastAnchorBySession[sid] = newAnchor
                } else {
                    lastUnclusteredAnchor = newAnchor
                }
            }

            if showOriginal && editsChanged {
                setShowOriginal(false)
            }
            if editsChanged {
                if let preSnapshot {
                    pushAdjustUndo(preSnapshot)
                }
                labDirectorCompareEpoch &+= 1
                labDirectorBeforeImages = updatedBeforeImages
                autoGrade.hasLabDirectorCompare = !updatedBeforeImages.isEmpty
                autoGrade.isShowingLabDirectorBefore = false
                frameEdits = edits
                refreshEditedPreviews(editedIndices: dirtyIndices)
            }

            let finalSummary: String
            let aggregated: AutoGrade.DirectorRollDirective
            if total == 1, let single = appliedDirectives.first {
                finalSummary = single.summary
                aggregated = single
            } else {
                let changedCount = dirtyIndices.count
                let baseSummary = appliedDirectives.first(where: { !$0.summary.isEmpty })?.summary ?? "Directed \(changedCount) / \(total) frames."
                finalSummary = changedCount == 0 ? baseSummary : "Directed \(changedCount) / \(total) frames · \(baseSummary)"
                let rationales = Self.collectUniqueRationales(from: appliedDirectives)
                aggregated = Self.aggregateDirective(
                    appliedDirectives,
                    summary: finalSummary,
                    rationale: rationales,
                    usedAppleIntelligence: false
                )
            }

            autoGrade.labDirectorCompletedCount = total
            autoGrade.labDirectorActiveFrameNumber = nil
            autoGrade.isRunningLabDirector = false
            autoGrade.labDirectorAvailabilityText = Self.formatLabDirectorAvailability(
                avail,
                enabled: autoGrade.useLabDirector
            )
            autoGrade.lastLabDirectorNote = AutoGrade.LabDirectorNote(
                prompt: trimmed,
                summary: finalSummary,
                rationale: aggregated.rationale,
                appliedDeltaBadges: LabDirectorTools.formatAppliedDeltaBadges(aggregated),
                usedAppleIntelligence: false
            )
            autoGrade.statusText = finalSummary
            return
        }

        // Apple Intelligence progressive per-frame path.
        autoGrade.isRunningLabDirector = true
        autoGrade.labDirectorCompletedCount = 0
        autoGrade.labDirectorTotalCount = total
        autoGrade.labDirectorActiveFrameNumber = targetIndices.first.map { $0 + 1 }
        autoGrade.lastLabDirectorNote = AutoGrade.LabDirectorNote(
            prompt: trimmed,
            summary: total > 1
                ? "Directing frame #\(targetIndices[0] + 1) (0/\(total) done)…"
                : "Consulting Apple Intelligence Lab Director…",
            rationale: [],
            appliedDeltaBadges: [],
            usedAppleIntelligence: true
        )

        Task.detached(priority: .userInitiated) { [weak self] in
            let enrichedRoll = Self.enrichContextWithLiveTelemetry(basePacket, from: sampleImages)
            var lastAnchorBySession: [Int: String] = [:]
            var lastUnclusteredAnchor: String? = nil

            var batchUndoEpoch: UInt64? = nil
            var batchCompareEpoch: UInt64? = nil
            var firstStyleApplied = false
            var appliedDirectives: [AutoGrade.DirectorRollDirective] = []
            var changedCount = 0
            var skippedManualCount = 0
            var anyUsedAI = false

            for (pos, idx) in targetIndices.enumerated() {
                guard runtime.labDirectorGen.current() == gen else { return }

                let rawBefore = beforeImgs[idx]
                let telemetry = rawBefore.flatMap { Self.measureLiveFrameTelemetry(from: [$0]) }
                let visionImg = rawBefore.map { Self.resizeForVision($0, maxEdge: 512) }
                let sid = sessionIDs[idx] ?? nil
                let anchor = sid.flatMap { lastAnchorBySession[$0] } ?? (sid == nil ? lastUnclusteredAnchor : nil)
                let initialAdj = initialEdits[idx]?.adjust ?? Adjust()
                let fCtx = Self.makeFrameDirectorContext(
                    frameIndex: idx,
                    positionInBatch: pos + 1,
                    totalTargets: total,
                    currentAdjust: initialAdj,
                    sessionID: sid,
                    sceneSummary: sceneSummaries[idx] ?? nil,
                    telemetry: telemetry,
                    previousFrameAnchor: anchor,
                    rollContext: enrichedRoll
                )

                let result = await labDirectorService.directFrame(
                    prompt: trimmed,
                    frameContext: fCtx,
                    frameImage: visionImg,
                    enableAppleIntelligence: true
                )

                guard runtime.labDirectorGen.current() == gen else { return }

                let expectedUndoEpoch = batchUndoEpoch
                let expectedCompareEpoch = batchCompareEpoch
                let alreadyAppliedStyle = firstStyleApplied
                let expectedBoxID = expectedBoxIDs[idx]
                let outcome = await MainActor.run { [weak self] () -> (applied: Bool, changed: Bool, skippedManual: Bool, nextUndoEpoch: UInt64?, nextCompareEpoch: UInt64?, appliedStyle: Bool) in
                    guard let self,
                          self.rollSessionGen == sessionGen,
                          runtime.labDirectorGen.current() == gen,
                          self.frameEdits.indices.contains(idx) else {
                        return (false, false, false, expectedUndoEpoch, expectedCompareEpoch, false)
                    }

                    if let expectedBoxID {
                        guard self.boxes.indices.contains(idx), self.boxes[idx].id == expectedBoxID else {
                            return (false, false, false, expectedUndoEpoch, expectedCompareEpoch, false)
                        }
                    }

                    if let expectedInitial = initialEdits[idx], self.frameEdits[idx] != expectedInitial {
                        return (false, false, true, expectedUndoEpoch, expectedCompareEpoch, false)
                    }

                    let old = self.frameEdits[idx]
                    var next = old
                    next.adjust = result.updatedAdjust
                    if !isGrey && !isSlide {
                        if let flavor = result.appliedDelta.suggestedFlavor, enableLabLookDNA {
                            next.adjust.labLook = flavor.labLookKind
                        }
                    } else {
                        next.adjust.labLook = .none
                    }

                    var didChange = false
                    var nextUndoEpoch = expectedUndoEpoch
                    var nextCompareEpoch = expectedCompareEpoch
                    var didApplyStyle = false
                    if next != old {
                        didChange = true
                        if expectedUndoEpoch == nil || self.adjustUndoEpoch != expectedUndoEpoch {
                            if self.continuousEditDepth == 0 {
                                self.pushAdjustUndo(self.currentAdjustSnapshot())
                                nextUndoEpoch = self.adjustUndoEpoch
                            }
                        }
                        if self.showOriginal {
                            self.setShowOriginal(false)
                        }
                        if !alreadyAppliedStyle {
                            if let flavor = result.appliedDelta.suggestedFlavor { self.autoGrade.flavor = flavor }
                            if let mood = result.appliedDelta.suggestedMoodMode { self.autoGrade.moodMode = mood }
                            if let bw = result.appliedDelta.suggestedBWGrade { self.autoGrade.bwGrade = bw }
                            didApplyStyle = true
                        }
                        self.frameEdits[idx] = next
                        if let before = beforeImgs[idx] {
                            if expectedCompareEpoch == nil || self.labDirectorCompareEpoch != expectedCompareEpoch {
                                self.labDirectorCompareEpoch &+= 1
                                self.labDirectorBeforeImages = [idx: before]
                                nextCompareEpoch = self.labDirectorCompareEpoch
                            } else {
                                self.labDirectorBeforeImages[idx] = before
                            }
                            self.autoGrade.hasLabDirectorCompare = true
                            self.autoGrade.isShowingLabDirectorBefore = false
                        }
                        self.refreshEditedPreviews(editedIndices: [idx])
                    }
                    return (true, didChange, false, nextUndoEpoch, nextCompareEpoch, didApplyStyle)
                }

                guard runtime.labDirectorGen.current() == gen else { return }

                batchUndoEpoch = outcome.nextUndoEpoch
                batchCompareEpoch = outcome.nextCompareEpoch

                if outcome.skippedManual {
                    skippedManualCount += 1
                } else if outcome.applied {
                    appliedDirectives.append(result.appliedDelta)
                    if result.usedAppleIntelligence {
                        anyUsedAI = true
                    }
                    if outcome.changed {
                        changedCount += 1
                        if outcome.appliedStyle { firstStyleApplied = true }
                        let newAnchor = Self.formatFrameAnchor(frameNumber: idx + 1, result: result)
                        if let sid {
                            lastAnchorBySession[sid] = newAnchor
                        } else {
                            lastUnclusteredAnchor = newAnchor
                        }
                    }
                }

                let done = pos + 1
                let nextActive = done < total ? (targetIndices[done] + 1) : nil
                let progAgg = Self.aggregateDirective(
                    appliedDirectives,
                    summary: result.summary,
                    rationale: Self.collectUniqueRationales(from: appliedDirectives),
                    usedAppleIntelligence: anyUsedAI
                )
                let progSummary: String
                if let nextActive, total > 1 {
                    progSummary = "Directed \(done)/\(total) · next #\(nextActive)…"
                } else {
                    progSummary = result.summary
                }
                let progNote = AutoGrade.LabDirectorNote(
                    prompt: trimmed,
                    summary: progSummary,
                    rationale: progAgg.rationale,
                    appliedDeltaBadges: LabDirectorTools.formatAppliedDeltaBadges(progAgg),
                    usedAppleIntelligence: anyUsedAI
                )
                await MainActor.run { [weak self] in
                    guard let self,
                          self.rollSessionGen == sessionGen,
                          runtime.labDirectorGen.current() == gen else { return }
                    self.autoGrade.labDirectorCompletedCount = done
                    self.autoGrade.labDirectorActiveFrameNumber = nextActive
                    self.autoGrade.lastLabDirectorNote = progNote
                }
            }

            let finalApplied = appliedDirectives
            let finalChanged = changedCount
            let finalSkipped = skippedManualCount
            let finalUsedAI = anyUsedAI

            await MainActor.run { [weak self] in
                guard let self,
                      self.rollSessionGen == sessionGen,
                      runtime.labDirectorGen.current() == gen else { return }

                self.autoGrade.isRunningLabDirector = false
                self.autoGrade.labDirectorActiveFrameNumber = nil

                var rationales = Self.collectUniqueRationales(from: finalApplied)
                if finalSkipped > 0 {
                    let msg = "Skipped \(finalSkipped) frame\(finalSkipped == 1 ? "" : "s") edited manually during batch."
                    rationales.insert(msg, at: 0)
                }

                let finalSummary: String
                if total == 1, let single = finalApplied.first {
                    finalSummary = single.summary
                } else if finalSkipped > 0 {
                    finalSummary = "Directed \(finalChanged) / \(total) frames (\(finalSkipped) skipped — manual edit)."
                } else if let firstNonEmpty = finalApplied.first(where: { !$0.summary.isEmpty })?.summary, finalChanged > 0 {
                    finalSummary = "Directed \(finalChanged) / \(total) frames · \(firstNonEmpty)"
                } else {
                    finalSummary = "Directed \(finalChanged) / \(total) frames."
                }

                let aggregated = Self.aggregateDirective(
                    finalApplied,
                    summary: finalSummary,
                    rationale: Array(rationales.prefix(8)),
                    usedAppleIntelligence: finalUsedAI
                )

                self.autoGrade.labDirectorAvailabilityText = finalUsedAI
                    ? "Apple Intelligence"
                    : Self.formatLabDirectorAvailability(avail, enabled: self.autoGrade.useLabDirector)
                self.autoGrade.lastLabDirectorNote = AutoGrade.LabDirectorNote(
                    prompt: trimmed,
                    summary: finalSummary,
                    rationale: aggregated.rationale,
                    appliedDeltaBadges: LabDirectorTools.formatAppliedDeltaBadges(aggregated),
                    usedAppleIntelligence: finalUsedAI
                )
                self.autoGrade.statusText = finalSummary
            }
        }
    }

    public func toggleLabDirectorBar() {
        autoGrade.labDirectorBarVisible.toggle()
        if autoGrade.labDirectorBarVisible {
            autoGrade.labDirectorAvailabilityText = Self.formatLabDirectorAvailability(
                autoGrade.services.labDirector.availability(),
                enabled: autoGrade.useLabDirector
            )
        }
    }

    public func tapToBalanceRegion(at normalizedPoint: CGPoint, frameIndex: Int) {
        guard boxes.indices.contains(frameIndex), frameEdits.indices.contains(frameIndex) else {
            return
        }
        guard !film.isGrey else {
            autoGrade.tapBalanceOverlayText = "Tap-to-balance disabled for B&W film"
            return
        }
        guard let prev = previewer else {
            autoGrade.tapBalanceOverlayText = "Load a frame preview before tap-to-balance"
            return
        }

        let clampedPoint = CGPoint(
            x: min(max(Double(normalizedPoint.x), 0.0), 1.0),
            y: min(max(Double(normalizedPoint.y), 0.0), 1.0)
        )
        let box = boxes[frameIndex]
        let currentEdit = frameEdits[frameIndex]
        let sessionGen = rollSessionGen
        let useIce = effectivePreviewICE
        let useVision = autoGrade.useVision
        let runtime = autoGrade.runtime
        let gen = runtime.tapSegmentGen.next()

        let tapSegmenter = autoGrade.services.tapSegmenter
        autoGrade.isSegmentingTapTarget = true
        autoGrade.tapBalanceOverlayText = "Segmenting neutral region…"

        previewQueue.async { [weak self] in
            let crop = FrameCrop(
                r0: box.r0,
                c0: box.c0,
                r1: box.r1,
                c1: box.c1,
                orient: currentEdit.orient,
                adj: currentEdit.adjust.cleaned
            )
            guard let img = try? prev.frameImageU8(
                index: frameIndex,
                size: "small",
                crop: crop,
                original: false,
                icePreview: useIce
            ) else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self,
                              self.rollSessionGen == sessionGen,
                              runtime.tapSegmentGen.current() == gen else { return }
                        self.autoGrade.isSegmentingTapTarget = false
                        self.autoGrade.tapBalanceOverlayText = "Could not sample frame image"
                    }
                }
                return
            }

            Task.detached(priority: .userInitiated) { [weak self] in
                guard runtime.tapSegmentGen.current() == gen else { return }

                let seg = await tapSegmenter.segment(
                    image: img,
                    normalizedPoint: clampedPoint,
                    allowVision: useVision
                )

                await MainActor.run { [weak self] in
                    guard let self,
                          self.rollSessionGen == sessionGen,
                          runtime.tapSegmentGen.current() == gen,
                          self.previewer === prev,
                          self.frameEdits.indices.contains(frameIndex) else { return }
                    self.autoGrade.isSegmentingTapTarget = false

                    guard seg.coverageFraction > 0.0, seg.meanLuma >= 0.04 else {
                        self.autoGrade.tapBalanceOverlayText = "Selected region too dark or empty"
                        return
                    }

                    let delta = (seg.redOffset, seg.greenOffset, seg.blueOffset)
                    if delta.0 == 0 && delta.1 == 0 && delta.2 == 0 {
                        self.autoGrade.tapBalanceOverlayText = "Region already neutral · \(seg.exposureNote)"
                        return
                    }

                    var edits = self.frameEdits
                    let old = edits[frameIndex]
                    var next = old
                    next.adjust.red = Self.clamp500(next.adjust.red + delta.0)
                    next.adjust.green = Self.clamp500(next.adjust.green + delta.1)
                    next.adjust.blue = Self.clamp500(next.adjust.blue + delta.2)

                    if next != old {
                        self.clearLabDirectorCompare()
                        if self.continuousEditDepth == 0 {
                            self.pushAdjustUndo(self.currentAdjustSnapshot())
                        }
                        if self.showOriginal {
                            self.setShowOriginal(false)
                        }
                        edits[frameIndex] = next
                        self.frameEdits = edits
                        self.refreshEditedPreviews(editedIndices: [frameIndex])
                    }
                    self.autoGrade.tapBalanceOverlayText = String(
                        format: "Balanced region (%+dR / %+dG / %+dB) · %@",
                        delta.0, delta.1, delta.2, seg.exposureNote
                    )
                }
            }
        }
    }

    public func autoOrientSelectedFrames() {
        let indices = selectedFrameIndices
            .filter { boxes.indices.contains($0) && $0 < frameEdits.count }
            .sorted()
        runAutoOrient(for: indices, markChecked: true, emptyStatusText: nil)
    }

    public func autoOrientFramesOnEnterAdjust(force: Bool = false) {
        guard autoGrade.autoOrientOnAdjust || force else { return }
        guard !isBusy, previewer != nil, !boxes.isEmpty else { return }
        let runtime = autoGrade.runtime
        let defaultOrient = Orient()
        let indices = boxes.indices.filter { idx in
            guard frameEdits.indices.contains(idx) else { return false }
            let edit = frameEdits[idx]
            guard !edit.skip, edit.orient == defaultOrient else { return false }
            return force || !runtime.hasAutoOrientedBox(boxes[idx].id)
        }
        guard !indices.isEmpty else { return }
        runAutoOrient(for: indices, markChecked: true, emptyStatusText: nil)
    }

    private func runAutoOrient(
        for indices: [Int],
        markChecked: Bool,
        emptyStatusText: String?
    ) {
        guard !isBusy, let prev = previewer, !boxes.isEmpty else { return }
        guard !indices.isEmpty else {
            if let emptyStatusText {
                autoGrade.statusText = emptyStatusText
            }
            return
        }

        let sessionGen = rollSessionGen
        let runtime = autoGrade.runtime
        let gen = runtime.autoOrientGen.next()
        let items: [(index: Int, crop: FrameCrop, expectedBox: FrameBox, baseOrient: Orient)] = indices.map { idx in
            let b = boxes[idx]
            let orient = frameEdits[idx].orient
            return (
                index: idx,
                crop: FrameCrop(r0: b.r0, c0: b.c0, r1: b.r1, c1: b.c1, orient: orient, adj: nil),
                expectedBox: b,
                baseOrient: orient
            )
        }

        autoGrade.statusText = "Checking orientation on \(items.count) frame\(items.count == 1 ? "" : "s")…"
        let autoOrienter = autoGrade.services.autoOrienter

        previewQueue.async { [weak self] in
            var imagesByPos = [ImageU8?](repeating: nil, count: items.count)
            for (pos, item) in items.enumerated() {
                guard runtime.autoOrientGen.current() == gen else { return }
                imagesByPos[pos] = try? prev.frameImageU8(
                    index: item.index,
                    size: "small",
                    crop: item.crop,
                    original: false,
                    icePreview: false
                )
            }

            let fetched: [(index: Int, image: ImageU8, baseOrient: Orient)] = items.enumerated().compactMap { pos, item in
                guard let img = imagesByPos[pos] else { return nil }
                return (index: item.index, image: img, baseOrient: item.baseOrient)
            }

            guard !fetched.isEmpty else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self,
                              self.rollSessionGen == sessionGen,
                              runtime.autoOrientGen.current() == gen else { return }
                        self.autoGrade.statusText = "Auto-orient could not read selected frames"
                    }
                }
                return
            }

            Task.detached(priority: .userInitiated) { [weak self] in
                var updates: [Int: Orient] = [:]
                let maxConcurrency = min(4, fetched.count)

                await withTaskGroup(of: (Int, Orient, AutoOrientSuggestion).self) { group in
                    var nextPos = 0
                    while nextPos < maxConcurrency {
                        let entry = fetched[nextPos]
                        nextPos += 1
                        group.addTask {
                            let suggestion = await autoOrienter.detect(image: entry.image)
                            return (entry.index, entry.baseOrient, suggestion)
                        }
                    }
                    for await (frameIdx, baseOrient, suggestion) in group {
                        if suggestion.quarterTurnsCW != 0 && suggestion.confidence >= 0.35 {
                            // Respect dihedral parity when a single mirror flip is active (`R * M = M * R^-1`).
                            let turnsCW = (baseOrient.flipH != baseOrient.flipV)
                                ? posMod(4 - suggestion.quarterTurnsCW, 4)
                                : suggestion.quarterTurnsCW
                            var nextOrient = baseOrient
                            nextOrient.rotate = Int32(posMod(Int(baseOrient.rotate) + turnsCW * 90, 360))
                            updates[frameIdx] = nextOrient
                        }
                        if runtime.autoOrientGen.current() == gen, nextPos < fetched.count {
                            let entry = fetched[nextPos]
                            nextPos += 1
                            group.addTask {
                                let suggestion = await autoOrienter.detect(image: entry.image)
                                return (entry.index, entry.baseOrient, suggestion)
                            }
                        }
                    }
                }

                let finalUpdates = updates

                await MainActor.run { [weak self] in
                    guard let self,
                          self.rollSessionGen == sessionGen,
                          runtime.autoOrientGen.current() == gen,
                          self.previewer === prev else { return }
                    for item in items {
                        guard self.boxes.indices.contains(item.index),
                              self.boxes[item.index] == item.expectedBox else {
                            return
                        }
                    }

                    if markChecked {
                        runtime.markAutoOrientedBoxes(items.map(\.expectedBox.id))
                    }

                    let rotatedCount = self.applyOrientations(finalUpdates)
                    if rotatedCount > 0 {
                        self.autoGrade.statusText = "Auto-oriented \(rotatedCount) frame\(rotatedCount == 1 ? "" : "s")"
                    } else if items.count == 1 {
                        self.autoGrade.statusText = "Selected frame already upright"
                    } else {
                        self.autoGrade.statusText = "All \(items.count) frames already upright"
                    }
                }
            }
        }
    }

    public func refreshLearnedTasteSummary() {
        autoGrade.learnedTasteSummary = tasteStore.summary()
    }

    public func resetLearnedTasteProfile() {
        tasteStore.reset()
        autoGrade.recordedTasteAdjusts.removeAll()
        autoGrade.learnedTasteSummary = .empty
        autoGrade.statusText = "Cleared Personal Lab Tech taste profile"
    }

    public func recordTasteFeedbackForSelectedFrames() {
        if autoGrade.recordedTasteSessionGen != rollSessionGen {
            autoGrade.recordedTasteAdjusts.removeAll()
            autoGrade.recordedTasteSessionGen = rollSessionGen
        }
        let stock = resolvedStockIdentity()
        var batch: [(stockKey: String, displayName: String, autoGrade: AutoGrade.Result, finalAdjust: Adjust)] = []
        for idx in selectedFrameIndices.sorted() where frameEdits.indices.contains(idx) {
            guard !frameEdits[idx].skip else { continue }
            guard let base = autoGrade.lastResults[idx] else { continue }
            let finalAdj = frameEdits[idx].adjust
            guard Self.adjustDiffersFromAutoGrade(finalAdj, base: base) else { continue }
            guard autoGrade.recordedTasteAdjusts[idx] != finalAdj else { continue }
            batch.append((stockKey: stock.key, displayName: stock.displayName, autoGrade: base, finalAdjust: finalAdj))
            autoGrade.recordedTasteAdjusts[idx] = finalAdj
        }
        let recorded = batch.count
        if !batch.isEmpty {
            tasteStore.recordFeedbackBatch(batch)
        }
        autoGrade.learnedTasteSummary = tasteStore.summary()
        if recorded > 0 {
            autoGrade.statusText = "Learned taste from \(recorded) frame\(recorded == 1 ? "" : "s") (\(stock.displayName))"
        } else {
            autoGrade.statusText = "Adjust an auto-graded frame first to teach Personal Lab Tech"
        }
    }

    /// Silently records Personal Lab Tech taste feedback for any user-tweaked, non-skipped auto-graded frames
    /// in the current roll, deduplicating repeated exports of unchanged adjustments.
    public func recordTasteFeedbackForAutoGradedRoll() {
        guard autoGrade.personalTasteEnabled else { return }
        if autoGrade.recordedTasteSessionGen != rollSessionGen {
            autoGrade.recordedTasteAdjusts.removeAll()
            autoGrade.recordedTasteSessionGen = rollSessionGen
        }
        let stock = resolvedStockIdentity()
        var batch: [(stockKey: String, displayName: String, autoGrade: AutoGrade.Result, finalAdjust: Adjust)] = []
        for (idx, base) in autoGrade.lastResults where frameEdits.indices.contains(idx) {
            guard !frameEdits[idx].skip else { continue }
            let finalAdj = frameEdits[idx].adjust
            guard Self.adjustDiffersFromAutoGrade(finalAdj, base: base) else { continue }
            guard autoGrade.recordedTasteAdjusts[idx] != finalAdj else { continue }
            batch.append((stockKey: stock.key, displayName: stock.displayName, autoGrade: base, finalAdjust: finalAdj))
            autoGrade.recordedTasteAdjusts[idx] = finalAdj
        }
        if !batch.isEmpty {
            tasteStore.recordFeedbackBatch(batch)
            autoGrade.learnedTasteSummary = tasteStore.summary()
        }
    }

    public func setAutoGradeSettings(
        moodMode: AutoGrade.MoodMode? = nil,
        bwGrade: BWGrade? = nil,
        useVision: Bool? = nil,
        useLabDirector: Bool? = nil,
        enableLabLookDNA: Bool? = nil,
        personalTasteEnabled: Bool? = nil,
        autoOrientOnAdjust: Bool? = nil,
        persist: Bool = true
    ) {
        if let moodMode { autoGrade.moodMode = moodMode }
        if let bwGrade { autoGrade.bwGrade = bwGrade }
        if let useVision { autoGrade.useVision = useVision }
        if let useLabDirector { autoGrade.useLabDirector = useLabDirector }
        if let enableLabLookDNA { autoGrade.enableLabLookDNA = enableLabLookDNA }
        if let personalTasteEnabled { autoGrade.personalTasteEnabled = personalTasteEnabled }
        if let autoOrientOnAdjust { autoGrade.autoOrientOnAdjust = autoOrientOnAdjust }

        if persist {
            settingsController.update(persist: true) { s in
                s.autoGradeFlavor = autoGrade.flavor.rawValue
                s.autoGradeMoodMode = autoGrade.moodMode.rawValue
                s.autoGradeBWGrade = autoGrade.bwGrade.rawValue
                s.autoGradeUseVision = autoGrade.useVision
                s.autoGradeUseLabDirector = autoGrade.useLabDirector
                s.autoGradeEnableLabLookDNA = autoGrade.enableLabLookDNA
                s.autoGradePersonalTasteEnabled = autoGrade.personalTasteEnabled
                s.autoOrientOnAdjust = autoGrade.autoOrientOnAdjust
            }
        }

        if personalTasteEnabled == true {
            refreshLearnedTasteSummary()
        }
        if useLabDirector != nil && autoGrade.labDirectorBarVisible {
            autoGrade.labDirectorAvailabilityText = Self.formatLabDirectorAvailability(
                autoGrade.services.labDirector.availability(),
                enabled: autoGrade.useLabDirector
            )
        }
    }

    // MARK: - Private Helpers

    private func resolvedStockIdentity() -> (key: String, displayName: String) {
        let ovr = dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let dxName = !ovr.isEmpty ? ovr : meta?.dx?.name
        return TasteProfileStore.resolveStockIdentity(dxName: dxName, filmKind: film.name)
    }

    private func labDirectorTargetIndices(for prompt: String) -> [Int] {
        let lower = prompt.lowercased()
        let rollWidePhrases = ["adjust all", "all frames", "whole roll", "entire roll", "every frame", "apply to all", "all photos", "all shots"]
        if rollWidePhrases.contains(where: { lower.contains($0) }) {
            return Array(frameEdits.indices)
        }
        if !selectedFrameIndices.isEmpty {
            return selectedFrameIndices.filter { frameEdits.indices.contains($0) }.sorted()
        }
        return Array(frameEdits.indices)
    }

    private func summarizeCurrentAdjust(for indices: [Int]) -> String? {
        guard !indices.isEmpty else { return nil }
        let edits = indices.compactMap { frameEdits.indices.contains($0) ? frameEdits[$0].adjust : nil }
        guard !edits.isEmpty else { return nil }
        func med(_ values: [Int32]) -> Int {
            Int(Self.median(values.map(Double.init)).rounded())
        }
        let r = med(edits.map(\.red))
        let g = med(edits.map(\.green))
        let b = med(edits.map(\.blue))
        let d = med(edits.map(\.brightness))
        let l = med(edits.map(\.lights))
        let dk = med(edits.map(\.darks))
        let w = med(edits.map(\.whites))
        let bk = med(edits.map(\.blacks))
        let c = med(edits.map(\.contrast))
        let s = med(edits.map(\.saturation))
        let hr = med(edits.map(\.highlightRed))
        let hg = med(edits.map(\.highlightGreen))
        let hb = med(edits.map(\.highlightBlue))
        return String(format: "RGB(%+d,%+d,%+d) HI(%+d,%+d,%+d) D:%+d L:%+d Dk:%+d W:%+d Bk:%+d C:%+d S:%+d", r, g, b, hr, hg, hb, d, l, dk, w, bk, c, s)
    }

    private func buildRollContextPacket(targetIndices: [Int] = []) -> AutoGrade.RollContextPacket {
        let stock = resolvedStockIdentity()
        let nominalISO: UInt32? = UInt32(dxIsoOverride.trimmingCharacters(in: .whitespacesAndNewlines)) ?? meta?.dx?.iso
        let cached = autoGrade.runtime.labDirectorMetrics(forSessionGen: rollSessionGen)

        let statsList = cached.map { Array($0.statsByFrame.values) } ?? []
        let medY02 = statsList.isEmpty ? 8.0 : Self.median(statsList.map(\.y02))
        let medY25 = statsList.isEmpty ? 42.0 : Self.median(statsList.map(\.y25))
        let medY50 = statsList.isEmpty ? 128.0 : Self.median(statsList.map(\.y50))
        let medY98 = statsList.isEmpty ? 240.0 : Self.median(statsList.map(\.y98))
        let medSpan = statsList.isEmpty ? 200.0 : Self.median(statsList.map { max(0.0, $0.y98 - $0.y02) })
        let medCastR = statsList.isEmpty ? 0.0 : Self.median(statsList.map(\.castR))
        let medCastG = statsList.isEmpty ? 0.0 : Self.median(statsList.map(\.castG))
        let medCastB = statsList.isEmpty ? 0.0 : Self.median(statsList.map(\.castB))

        let aesValues = cached.map { Array($0.aestheticsByFrame.values) } ?? []
        let aesAvg: Double? = aesValues.isEmpty
            ? nil
            : aesValues.reduce(0.0, +) / Double(aesValues.count)

        let diagFaces = autoGrade.diagnoses.values.filter(\.skinProtected).count
        let faceCount = max(cached?.faceFrameCount ?? 0, diagFaces)
        let sessionCount = max(1, autoGrade.sessionSummary?.sessions.count ?? 1)
        let sceneSummaries = autoGrade.diagnoses
            .sorted { $0.key < $1.key }
            .prefix(8)
            .map(\.value.summary)
            .filter { !$0.isEmpty }
        let adjIndices = targetIndices.isEmpty ? Array(frameEdits.indices) : targetIndices

        return AutoGrade.RollContextPacket(
            frameCount: max(boxes.count, frameEdits.count),
            filmStockName: stock.displayName,
            iso: nominalISO,
            isGrey: film.isGrey,
            isSlide: film == .slide,
            currentFlavor: autoGrade.flavor,
            currentMoodMode: autoGrade.moodMode,
            medianY02: medY02,
            medianY25: medY25,
            medianY50: medY50,
            medianY98: medY98,
            medianSpan: medSpan,
            medianCastR: medCastR,
            medianCastG: medCastG,
            medianCastB: medCastB,
            currentAdjustSummary: summarizeCurrentAdjust(for: adjIndices),
            faceFrameCount: faceCount,
            sessionCount: sessionCount,
            sceneSummaries: sceneSummaries,
            aestheticsAverage: aesAvg
        )
    }

    public nonisolated static func measureLiveFrameTelemetry(from images: [CGImage]) -> (
        y02: Double,
        y25: Double,
        y50: Double,
        y98: Double,
        span: Double,
        midCast: (r: Double, g: Double, b: Double),
        hiCast: (r: Double, g: Double, b: Double),
        shCast: (r: Double, g: Double, b: Double),
        hiClipPct: Double,
        shClipPct: Double
    )? {
        guard !images.isEmpty else { return nil }
        let sampleW = 64
        let sampleH = 48
        let pixelCount = sampleW * sampleH
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var buf = [UInt8](repeating: 0, count: pixelCount * 4)

        var y02s: [Double] = []
        var y25s: [Double] = []
        var y50s: [Double] = []
        var y98s: [Double] = []
        var spans: [Double] = []
        var mRs: [Double] = []; var mGs: [Double] = []; var mBs: [Double] = []
        var hRs: [Double] = []; var hGs: [Double] = []; var hBs: [Double] = []
        var sRs: [Double] = []; var sGs: [Double] = []; var sBs: [Double] = []
        var hiClips: [Double] = []
        var shClips: [Double] = []

        for img in images {
            let drew = buf.withUnsafeMutableBytes { ptr -> Bool in
                guard let ctx = CGContext(
                    data: ptr.baseAddress,
                    width: sampleW,
                    height: sampleH,
                    bitsPerComponent: 8,
                    bytesPerRow: sampleW * 4,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                ctx.interpolationQuality = .low
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
                return true
            }
            guard drew else { continue }

            var lumas: [Double] = []
            lumas.reserveCapacity(pixelCount)
            var midR = 0.0, midG = 0.0, midB = 0.0; var midN = 0
            var hiR = 0.0, hiG = 0.0, hiB = 0.0; var hiN = 0
            var shR = 0.0, shG = 0.0, shB = 0.0; var shN = 0
            var hiClip = 0, shClip = 0

            for i in 0..<pixelCount {
                let r = Double(buf[i * 4])
                let g = Double(buf[i * 4 + 1])
                let b = Double(buf[i * 4 + 2])
                let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                lumas.append(y)
                if r >= 253 || g >= 253 || b >= 253 { hiClip += 1 }
                if r <= 2 && g <= 2 && b <= 2 { shClip += 1 }
                if y >= 50 && y <= 200 {
                    midR += r; midG += g; midB += b; midN += 1
                }
                if y > 175 && y < 248 {
                    hiR += r; hiG += g; hiB += b; hiN += 1
                }
                if y >= 15 && y < 80 {
                    shR += r; shG += g; shB += b; shN += 1
                }
            }
            lumas.sort()
            let y02 = lumas[min(lumas.count - 1, Int(Double(lumas.count) * 0.02))]
            let y25 = lumas[min(lumas.count - 1, Int(Double(lumas.count) * 0.25))]
            let y50 = lumas[lumas.count / 2]
            let y98 = lumas[min(lumas.count - 1, Int(Double(lumas.count) * 0.98))]
            y02s.append(y02)
            y25s.append(y25)
            y50s.append(y50)
            y98s.append(y98)
            spans.append(max(0.0, y98 - y02))
            hiClips.append(Double(hiClip) * 100.0 / Double(pixelCount))
            shClips.append(Double(shClip) * 100.0 / Double(pixelCount))

            func logCast(_ sumR: Double, _ sumG: Double, _ sumB: Double, _ count: Int) -> (Double, Double, Double) {
                guard count > 0 else { return (0, 0, 0) }
                let lr = log10(max(sumR / Double(count), 1.0))
                let lg = log10(max(sumG / Double(count), 1.0))
                let lb = log10(max(sumB / Double(count), 1.0))
                let mean = (lr + lg + lb) / 3.0
                return (lr - mean, lg - mean, lb - mean)
            }
            let mc = logCast(midR, midG, midB, midN)
            let hc = logCast(hiR, hiG, hiB, hiN)
            let sc = logCast(shR, shG, shB, shN)
            mRs.append(mc.0); mGs.append(mc.1); mBs.append(mc.2)
            hRs.append(hc.0); hGs.append(hc.1); hBs.append(hc.2)
            sRs.append(sc.0); sGs.append(sc.1); sBs.append(sc.2)
        }

        guard !y50s.isEmpty else { return nil }
        return (
            y02: Self.median(y02s),
            y25: Self.median(y25s),
            y50: Self.median(y50s),
            y98: Self.median(y98s),
            span: Self.median(spans),
            midCast: (Self.median(mRs), Self.median(mGs), Self.median(mBs)),
            hiCast: (Self.median(hRs), Self.median(hGs), Self.median(hBs)),
            shCast: (Self.median(sRs), Self.median(sGs), Self.median(sBs)),
            hiClipPct: Self.median(hiClips),
            shClipPct: Self.median(shClips)
        )
    }

    private nonisolated static func enrichContextWithLiveTelemetry(
        _ base: AutoGrade.RollContextPacket,
        from images: [CGImage]
    ) -> AutoGrade.RollContextPacket {
        guard !base.isGrey, let m = measureLiveFrameTelemetry(from: images) else {
            return base
        }
        var out = base
        out.medianY02 = m.y02
        out.medianY25 = m.y25
        out.medianY50 = m.y50
        out.medianY98 = m.y98
        out.medianSpan = m.span
        out.medianCastR = m.midCast.r
        out.medianCastG = m.midCast.g
        out.medianCastB = m.midCast.b
        out.highlightCastR = m.hiCast.r
        out.highlightCastG = m.hiCast.g
        out.highlightCastB = m.hiCast.b
        out.shadowCastR = m.shCast.r
        out.shadowCastG = m.shCast.g
        out.shadowCastB = m.shCast.b
        out.highlightClipPct = m.hiClipPct
        out.shadowClipPct = m.shClipPct
        out.hasLivePreviewTelemetry = true
        return out
    }

    public nonisolated static func resizeForVision(_ image: CGImage, maxEdge: Int = 512) -> CGImage {
        let w = image.width
        let h = image.height
        let longest = max(w, h)
        guard longest > maxEdge, maxEdge > 0 else { return image }
        let scale = Double(maxEdge) / Double(longest)
        let targetW = max(1, Int((Double(w) * scale).rounded()))
        let targetH = max(1, Int((Double(h) * scale).rounded()))
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: targetW,
                  height: targetH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? image
    }

    private nonisolated static func evenlySampleImages(
        from imagesByIndex: [Int: CGImage],
        targetIndices: [Int],
        maxFrames: Int
    ) -> [CGImage] {
        let pool = targetIndices.filter { imagesByIndex[$0] != nil }
        guard !pool.isEmpty else { return [] }
        let selectedPool: [Int]
        if pool.count <= maxFrames {
            selectedPool = pool
        } else {
            selectedPool = (0..<maxFrames).map { i in
                let pos = Int((Double(i) * Double(pool.count - 1) / Double(max(1, maxFrames - 1))).rounded())
                return pool[min(max(0, pos), pool.count - 1)]
            }
        }
        return selectedPool.compactMap { imagesByIndex[$0] }
    }

    private typealias LiveFrameTelemetry = (
        y02: Double,
        y25: Double,
        y50: Double,
        y98: Double,
        span: Double,
        midCast: (r: Double, g: Double, b: Double),
        hiCast: (r: Double, g: Double, b: Double),
        shCast: (r: Double, g: Double, b: Double),
        hiClipPct: Double,
        shClipPct: Double
    )

    private nonisolated static func makeFrameDirectorContext(
        frameIndex: Int,
        positionInBatch: Int,
        totalTargets: Int,
        currentAdjust: Adjust,
        sessionID: Int?,
        sceneSummary: String?,
        telemetry: LiveFrameTelemetry?,
        previousFrameAnchor: String?,
        rollContext: AutoGrade.RollContextPacket
    ) -> AutoGrade.FrameDirectorContext {
        if let m = telemetry {
            return AutoGrade.FrameDirectorContext(
                frameIndex: frameIndex,
                frameNumber: frameIndex + 1,
                positionInBatch: positionInBatch,
                totalTargets: totalTargets,
                currentAdjust: currentAdjust,
                sessionID: sessionID,
                sceneSummary: sceneSummary,
                y02: m.y02,
                y25: m.y25,
                y50: m.y50,
                y98: m.y98,
                span: m.span,
                hiClipPct: m.hiClipPct,
                shClipPct: m.shClipPct,
                midCastR: m.midCast.r,
                midCastG: m.midCast.g,
                midCastB: m.midCast.b,
                hiCastR: m.hiCast.r,
                hiCastG: m.hiCast.g,
                hiCastB: m.hiCast.b,
                shCastR: m.shCast.r,
                shCastG: m.shCast.g,
                shCastB: m.shCast.b,
                hasLivePreviewTelemetry: true,
                previousFrameAnchor: previousFrameAnchor,
                rollContext: rollContext
            )
        }
        return AutoGrade.FrameDirectorContext(
            frameIndex: frameIndex,
            frameNumber: frameIndex + 1,
            positionInBatch: positionInBatch,
            totalTargets: totalTargets,
            currentAdjust: currentAdjust,
            sessionID: sessionID,
            sceneSummary: sceneSummary,
            y02: rollContext.medianY02,
            y25: rollContext.medianY25,
            y50: rollContext.medianY50,
            y98: rollContext.medianY98,
            span: rollContext.medianSpan,
            hiClipPct: rollContext.highlightClipPct,
            shClipPct: rollContext.shadowClipPct,
            midCastR: rollContext.medianCastR,
            midCastG: rollContext.medianCastG,
            midCastB: rollContext.medianCastB,
            hiCastR: rollContext.highlightCastR,
            hiCastG: rollContext.highlightCastG,
            hiCastB: rollContext.highlightCastB,
            shCastR: rollContext.shadowCastR,
            shCastG: rollContext.shadowCastG,
            shCastB: rollContext.shadowCastB,
            hasLivePreviewTelemetry: false,
            previousFrameAnchor: previousFrameAnchor,
            rollContext: rollContext
        )
    }

    private nonisolated static func framePacketForDeterministic(
        from fc: AutoGrade.FrameDirectorContext
    ) -> AutoGrade.RollContextPacket {
        var packet = fc.rollContext
        packet.medianY02 = fc.y02
        packet.medianY25 = fc.y25
        packet.medianY50 = fc.y50
        packet.medianY98 = fc.y98
        packet.medianSpan = fc.span
        packet.highlightClipPct = fc.hiClipPct
        packet.shadowClipPct = fc.shClipPct
        packet.medianCastR = fc.midCastR
        packet.medianCastG = fc.midCastG
        packet.medianCastB = fc.midCastB
        packet.highlightCastR = fc.hiCastR
        packet.highlightCastG = fc.hiCastG
        packet.highlightCastB = fc.hiCastB
        packet.shadowCastR = fc.shCastR
        packet.shadowCastG = fc.shCastG
        packet.shadowCastB = fc.shCastB
        packet.hasLivePreviewTelemetry = fc.hasLivePreviewTelemetry
        packet.currentAdjustSummary = LabDirectorTools.formatAdjustState(fc.currentAdjust)
        return packet
    }

    private nonisolated static func formatFrameAnchor(
        frameNumber: Int,
        result: AutoGrade.DirectorFrameResult
    ) -> String {
        let badges = LabDirectorTools.formatAppliedDeltaBadges(result.appliedDelta)
        if badges.isEmpty {
            return "Frame #\(frameNumber): kept neutral"
        }
        let deltaSummary = badges.prefix(4).joined(separator: ", ")
        return "Frame #\(frameNumber): \(deltaSummary)"
    }

    private nonisolated static func collectUniqueRationales(
        from directives: [AutoGrade.DirectorRollDirective]
    ) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for d in directives {
            for r in d.rationale {
                let t = r.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && seen.insert(t).inserted {
                    out.append(t)
                    if out.count >= 6 { return out }
                }
            }
        }
        return out
    }

    private nonisolated static func aggregateDirective(
        _ directives: [AutoGrade.DirectorRollDirective],
        summary: String,
        rationale: [String],
        usedAppleIntelligence: Bool
    ) -> AutoGrade.DirectorRollDirective {
        guard !directives.isEmpty else {
            return AutoGrade.DirectorRollDirective(
                summary: summary,
                rationale: rationale,
                usedAppleIntelligence: usedAppleIntelligence,
                confidence: 0.0
            )
        }
        let n = Double(directives.count)
        func meanInt(_ kp: KeyPath<AutoGrade.DirectorRollDirective, Int>) -> Int {
            Int((directives.reduce(0.0) { $0 + Double($1[keyPath: kp]) } / n).rounded())
        }
        let meanConf = directives.reduce(0.0) { $0 + $1.confidence } / n
        return AutoGrade.DirectorRollDirective(
            summary: summary,
            suggestedFlavor: directives.compactMap(\.suggestedFlavor).first,
            suggestedMoodMode: directives.compactMap(\.suggestedMoodMode).first,
            suggestedBWGrade: directives.compactMap(\.suggestedBWGrade).first,
            redDelta: meanInt(\.redDelta),
            greenDelta: meanInt(\.greenDelta),
            blueDelta: meanInt(\.blueDelta),
            brightnessDelta: meanInt(\.brightnessDelta),
            contrastDelta: meanInt(\.contrastDelta),
            saturationDelta: meanInt(\.saturationDelta),
            lightsDelta: meanInt(\.lightsDelta),
            darksDelta: meanInt(\.darksDelta),
            whitesDelta: meanInt(\.whitesDelta),
            blacksDelta: meanInt(\.blacksDelta),
            highlightRedDelta: meanInt(\.highlightRedDelta),
            highlightGreenDelta: meanInt(\.highlightGreenDelta),
            highlightBlueDelta: meanInt(\.highlightBlueDelta),
            shadowRedDelta: meanInt(\.shadowRedDelta),
            shadowGreenDelta: meanInt(\.shadowGreenDelta),
            shadowBlueDelta: meanInt(\.shadowBlueDelta),
            rationale: rationale,
            usedAppleIntelligence: usedAppleIntelligence,
            confidence: meanConf
        )
    }

    private func applyLabDirectorDirective(_ directive: AutoGrade.DirectorRollDirective, prompt: String) {
        if let flavor = directive.suggestedFlavor {
            autoGrade.flavor = flavor
        }
        if let mood = directive.suggestedMoodMode {
            autoGrade.moodMode = mood
        }
        if let bw = directive.suggestedBWGrade {
            autoGrade.bwGrade = bw
        }

        let targetIndices: [Int]
        if let explicit = directive.targetFrameIndices, !explicit.isEmpty {
            targetIndices = explicit.filter { frameEdits.indices.contains($0) }
        } else if !selectedFrameIndices.isEmpty {
            targetIndices = selectedFrameIndices.filter { frameEdits.indices.contains($0) }.sorted()
        } else {
            targetIndices = Array(frameEdits.indices)
        }

        var beforeSnapshotImages: [Int: CGImage] = [:]
        beforeSnapshotImages.reserveCapacity(targetIndices.count)
        for idx in targetIndices {
            if let img = adjustImages[idx] {
                beforeSnapshotImages[idx] = img
            }
        }

        var edits = frameEdits
        var editsChanged = false
        var dirtyIndices: Set<Int> = []
        let preSnapshot = (continuousEditDepth == 0) ? currentAdjustSnapshot() : nil
        let isGrey = film.isGrey
        let isSlide = (film == .slide)

        for idx in targetIndices {
            let old = edits[idx]
            var next = old
            next.adjust = LabDirector.applyDirective(directive, to: old.adjust, isGrey: isGrey)
            if !isGrey && !isSlide {
                if let flavor = directive.suggestedFlavor, autoGrade.enableLabLookDNA {
                    next.adjust.labLook = flavor.labLookKind
                }
            } else {
                next.adjust.labLook = .none
            }

            if next != old {
                edits[idx] = next
                editsChanged = true
                dirtyIndices.insert(idx)
            }
        }

        if showOriginal && editsChanged {
            setShowOriginal(false)
        }
        if editsChanged {
            if let preSnapshot {
                pushAdjustUndo(preSnapshot)
            }
            labDirectorCompareEpoch &+= 1
            labDirectorBeforeImages = beforeSnapshotImages
            autoGrade.hasLabDirectorCompare = !beforeSnapshotImages.isEmpty
            autoGrade.isShowingLabDirectorBefore = false
            frameEdits = edits
            refreshEditedPreviews(editedIndices: dirtyIndices)
        }

        autoGrade.labDirectorAvailabilityText = directive.usedAppleIntelligence
            ? "Apple Intelligence"
            : Self.formatLabDirectorAvailability(autoGrade.services.labDirector.availability(), enabled: autoGrade.useLabDirector)
        autoGrade.lastLabDirectorNote = AutoGrade.LabDirectorNote(
            prompt: prompt,
            summary: directive.summary,
            rationale: directive.rationale,
            appliedDeltaBadges: LabDirectorTools.formatAppliedDeltaBadges(directive),
            usedAppleIntelligence: directive.usedAppleIntelligence
        )
        autoGrade.statusText = directive.summary
    }

    private func snapshotAdjustImagesForContactSheet(indices: [Int], maxFrames: Int) -> [CGImage] {
        let pool = (indices.isEmpty ? adjustImages.keys.sorted() : indices)
            .filter { adjustImages[$0] != nil }
        guard !pool.isEmpty else { return [] }
        let selectedPool: [Int]
        if pool.count <= maxFrames {
            selectedPool = pool
        } else {
            selectedPool = (0..<maxFrames).map { i in
                let pos = Int((Double(i) * Double(pool.count - 1) / Double(max(1, maxFrames - 1))).rounded())
                return pool[min(max(0, pos), pool.count - 1)]
            }
        }
        return selectedPool.compactMap { adjustImages[$0] }
    }

    private nonisolated static func composeContactSheet(from images: [CGImage]) -> CGImage? {
        guard !images.isEmpty else { return nil }
        if images.count == 1 { return images[0] }

        let count = min(images.count, 9)
        let cols = count <= 4 ? 2 : 3
        let rows = (count + cols - 1) / cols
        let cellW = 320
        let cellH = 214
        let pad = 8
        let sheetW = cols * cellW + (cols + 1) * pad
        let sheetH = rows * cellH + (rows + 1) * pad

        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: sheetW,
                  height: sheetH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return images.first
        }

        ctx.setFillColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))
        ctx.interpolationQuality = .high

        for i in 0..<count {
            let img = images[i]
            let r = i / cols
            let c = i % cols
            let cellX = CGFloat(pad + c * (cellW + pad))
            let cellY = CGFloat(sheetH - pad - (r + 1) * cellH - r * pad)
            let aspect = CGFloat(img.width) / max(1.0, CGFloat(img.height))
            let targetAspect = CGFloat(cellW) / CGFloat(cellH)
            let drawRect: CGRect
            if aspect >= targetAspect {
                let h = CGFloat(cellW) / max(aspect, 0.1)
                drawRect = CGRect(x: cellX, y: cellY + (CGFloat(cellH) - h) * 0.5, width: CGFloat(cellW), height: h)
            } else {
                let w = CGFloat(cellH) * aspect
                drawRect = CGRect(x: cellX + (CGFloat(cellW) - w) * 0.5, y: cellY, width: w, height: CGFloat(cellH))
            }
            ctx.draw(img, in: drawRect)
        }
        return ctx.makeImage()
    }

    private nonisolated static func formatLabDirectorAvailability(
        _ availability: AutoGrade.LabDirectorAvailability,
        enabled: Bool
    ) -> String {
        guard enabled else {
            return "Local darkroom parser (Apple Intelligence off)"
        }
        switch availability {
        case .available:
            return "Apple Intelligence ready"
        case .unavailable(let reason):
            return "Local darkroom parser · \(reason)"
        }
    }

    private func applyAutoGradeOutputV2(
        _ results: [Int: AutoGrade.AutoGradeResultV2],
        scope: AutoGrade.AutoGradeScope,
        enableLabLookDNA: Bool,
        isGrey: Bool,
        isSlide: Bool = false,
        bwGrade: BWGrade? = nil
    ) {
        guard !results.isEmpty else { return }
        var edits = frameEdits
        var editsChanged = false
        var dirtyIndices: Set<Int> = []
        let preSnapshot = (continuousEditDepth == 0) ? currentAdjustSnapshot() : nil

        for (idx, v2) in results where edits.indices.contains(idx) {
            let grade = v2.result
            let old = edits[idx]
            var next = old

            switch scope {
            case .all:
                next.adjust.red = Self.clamp500(grade.red)
                next.adjust.green = Self.clamp500(grade.green)
                next.adjust.blue = Self.clamp500(grade.blue)
                next.adjust.brightness = Self.clamp500(grade.brightness)
                next.adjust.contrast = Self.clamp500(grade.contrast)
                next.adjust.saturation = Self.clampSat(grade.saturation)
                next.adjust.lights = Self.clamp500(grade.lights)
                next.adjust.darks = Self.clamp500(grade.darks)
                next.adjust.whites = Self.clamp500(grade.whites)
                next.adjust.blacks = Self.clamp500(grade.blacks)
                next.adjust.highlightRed = Self.clamp500(grade.highlightRed)
                next.adjust.highlightGreen = Self.clamp500(grade.highlightGreen)
                next.adjust.highlightBlue = Self.clamp500(grade.highlightBlue)
                next.adjust.shadowRed = Self.clamp500(grade.shadowRed)
                next.adjust.shadowGreen = Self.clamp500(grade.shadowGreen)
                next.adjust.shadowBlue = Self.clamp500(grade.shadowBlue)
                if isGrey, let bwGrade {
                    next.adjust.tone = BWZoneSystem.recommendedTone(for: bwGrade)
                }
                next.adjust.labLook = (enableLabLookDNA && !isGrey && !isSlide) ? v2.labLook : .none

            case .colorOnly:
                next.adjust.red = Self.clamp500(grade.red)
                next.adjust.green = Self.clamp500(grade.green)
                next.adjust.blue = Self.clamp500(grade.blue)
                next.adjust.saturation = Self.clampSat(grade.saturation)

            case .toneOnly:
                next.adjust.brightness = Self.clamp500(grade.brightness)
                next.adjust.contrast = Self.clamp500(grade.contrast)
                next.adjust.lights = Self.clamp500(grade.lights)
                next.adjust.darks = Self.clamp500(grade.darks)
                next.adjust.whites = Self.clamp500(grade.whites)
                next.adjust.blacks = Self.clamp500(grade.blacks)

            case .crossoverOnly:
                next.adjust.highlightRed = Self.clamp500(grade.highlightRed)
                next.adjust.highlightGreen = Self.clamp500(grade.highlightGreen)
                next.adjust.highlightBlue = Self.clamp500(grade.highlightBlue)
                next.adjust.shadowRed = Self.clamp500(grade.shadowRed)
                next.adjust.shadowGreen = Self.clamp500(grade.shadowGreen)
                next.adjust.shadowBlue = Self.clamp500(grade.shadowBlue)

            case .wbOnly:
                next.adjust.red = Self.clamp500(grade.red)
                next.adjust.green = Self.clamp500(grade.green)
                next.adjust.blue = Self.clamp500(grade.blue)
            }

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

    private nonisolated static func buildStaticRingAroundCandidates(
        baseAdjust: Adjust,
        isGrey: Bool,
        isSlide: Bool = false,
        activeFlavor: AutoGrade.Flavor,
        enableLabLookDNA: Bool
    ) -> [AutoGrade.RingAroundCandidate] {
        var out: [AutoGrade.RingAroundCandidate] = [
            AutoGrade.RingAroundCandidate(
                title: "Current",
                subtitle: "Active frame grade",
                adjust: baseAdjust,
                isCurrentBaseline: true
            )
        ]
        if isGrey {
            let neutralStats = AutoGrade.FrameStats(
                y01: 12, y02: 18, y05: 30, y10: 48, y25: 82, y50: 128,
                y75: 172, y90: 210, y95: 228, y98: 238, y99: 244,
                r50: 128, g50: 128, b50: 128, r98: 238, g98: 238, b98: 238,
                c50: 0, c85: 0, castR: 0, castG: 0, castB: 0, wbConfidence: 0.9,
                shadowCastR: 0, shadowCastG: 0, shadowCastB: 0, shadowWbConfidence: 0,
                highlightCastR: 0, highlightCastG: 0, highlightCastB: 0, highlightWbConfidence: 0
            )
            for grade in BWGrade.allCases {
                let v2 = BWZoneSystem.solve(stats: neutralStats, grade: grade)
                let tone = BWZoneSystem.recommendedTone(for: grade)
                out.append(AutoGrade.RingAroundCandidate(
                    title: grade.displayName,
                    subtitle: "B&W Zone grade",
                    bwGrade: grade,
                    adjust: adjustFromResult(v2.result, preserving: baseAdjust, labLook: .none, toneOverride: tone)
                ))
            }
        } else {
            let allowLabLook = enableLabLookDNA && !isSlide
            for flavor in AutoGrade.Flavor.allCases {
                var adj = baseAdjust
                adj.labLook = allowLabLook ? flavor.labLookKind : .none
                out.append(AutoGrade.RingAroundCandidate(
                    title: flavor.displayName,
                    subtitle: flavor.subtitle,
                    flavor: flavor,
                    labLook: adj.labLook,
                    adjust: adj
                ))
            }
            out.append(AutoGrade.RingAroundCandidate(
                title: "Neutral WB",
                subtitle: "\(activeFlavor.displayName) · 100% neutral",
                flavor: activeFlavor,
                labLook: allowLabLook ? activeFlavor.labLookKind : .none,
                adjust: baseAdjust
            ))
            out.append(AutoGrade.RingAroundCandidate(
                title: "Preserve Mood",
                subtitle: "\(activeFlavor.displayName) · ambient cast kept",
                flavor: activeFlavor,
                labLook: allowLabLook ? activeFlavor.labLookKind : .none,
                adjust: baseAdjust
            ))
        }
        return out
    }

    private nonisolated static func buildRingAroundSpecs(
        baseAdjust: Adjust,
        image: ImageU8?,
        stats: AutoGrade.FrameStats?,
        isGrey: Bool,
        isSlide: Bool,
        activeFlavor: AutoGrade.Flavor,
        activeMood: AutoGrade.MoodMode,
        enableLabLookDNA: Bool,
        tasteBias: AutoGrade.TasteBias?
    ) -> [AutoGrade.RingAroundCandidate] {
        guard let stats else {
            return buildStaticRingAroundCandidates(
                baseAdjust: baseAdjust,
                isGrey: isGrey,
                isSlide: isSlide,
                activeFlavor: activeFlavor,
                enableLabLookDNA: enableLabLookDNA
            )
        }
        var out: [AutoGrade.RingAroundCandidate] = [
            AutoGrade.RingAroundCandidate(
                title: "Current",
                subtitle: "Active frame grade",
                adjust: baseAdjust,
                isCurrentBaseline: true
            )
        ]

        if isGrey {
            let zoneMetrics = image.map { BWZoneMetrics.compute(from: $0) }
            for grade in BWGrade.allCases {
                let v2 = BWZoneSystem.solve(
                    stats: stats,
                    grade: grade,
                    moodMode: activeMood,
                    scope: .all,
                    tasteBias: tasteBias,
                    zoneMetrics: zoneMetrics
                )
                let tone = BWZoneSystem.recommendedTone(for: grade)
                out.append(AutoGrade.RingAroundCandidate(
                    title: grade.displayName,
                    subtitle: "B&W Zone grade",
                    bwGrade: grade,
                    adjust: adjustFromResult(v2.result, preserving: baseAdjust, labLook: .none, toneOverride: tone)
                ))
            }
        } else if isSlide {
            for moodVariant in [AutoGrade.MoodMode.neutral, .natural, .preserveMood] {
                let v2 = SlideAutoGrade.solve(
                    stats: stats,
                    moodMode: moodVariant,
                    scope: .all,
                    tasteBias: tasteBias
                )
                out.append(AutoGrade.RingAroundCandidate(
                    title: "Slide · \(moodVariant.displayName)",
                    subtitle: v2.diagnosis.summary,
                    labLook: LabLookKind.none,
                    adjust: adjustFromResult(v2.result, preserving: baseAdjust, labLook: .none)
                ))
            }
            let input = AutoGrade.FrameInputV2(index: 0, stats: stats, image: image)
            for flavor in AutoGrade.Flavor.allCases {
                let solved = AutoGrade.solveV2(
                    frames: [input],
                    options: AutoGrade.SolveOptions(
                        flavor: flavor,
                        isGrey: false,
                        isSlide: true,
                        moodMode: activeMood,
                        useClosedLoop: true,
                        useSessionGraph: false,
                        useLabLookDNA: false,
                        tasteBias: tasteBias
                    )
                ).results[0]
                let res = solved?.result ?? AutoGrade.Result()
                // Never attach C-41 LabLookKind DNA to E-6 slide rolls.
                let look: LabLookKind = .none
                out.append(AutoGrade.RingAroundCandidate(
                    title: flavor.displayName,
                    subtitle: flavor.subtitle,
                    flavor: flavor,
                    labLook: look,
                    adjust: adjustFromResult(res, preserving: baseAdjust, labLook: look)
                ))
            }
        } else {
            let input = AutoGrade.FrameInputV2(index: 0, stats: stats, image: image)
            for flavor in AutoGrade.Flavor.allCases {
                let solved = AutoGrade.solveV2(
                    frames: [input],
                    options: AutoGrade.SolveOptions(
                        flavor: flavor,
                        isGrey: false,
                        moodMode: activeMood,
                        useClosedLoop: true,
                        useSessionGraph: false,
                        useLabLookDNA: false,
                        tasteBias: tasteBias
                    )
                ).results[0]
                let res = solved?.result ?? AutoGrade.Result()
                // Never attach C-41 LabLookKind DNA to E-6 slide rolls.
                let look: LabLookKind = .none
                out.append(AutoGrade.RingAroundCandidate(
                    title: flavor.displayName,
                    subtitle: flavor.subtitle,
                    flavor: flavor,
                    labLook: look,
                    adjust: adjustFromResult(res, preserving: baseAdjust, labLook: look)
                ))
            }

            for moodVariant in [AutoGrade.MoodMode.neutral, .preserveMood] {
                let solved = AutoGrade.solveV2(
                    frames: [input],
                    options: AutoGrade.SolveOptions(
                        flavor: activeFlavor,
                        isGrey: false,
                        moodMode: moodVariant,
                        useClosedLoop: true,
                        useSessionGraph: false,
                        useLabLookDNA: enableLabLookDNA,
                        tasteBias: tasteBias
                    )
                ).results[0]
                let res = solved?.result ?? AutoGrade.Result()
                let look: LabLookKind = enableLabLookDNA ? activeFlavor.labLookKind : .none
                out.append(AutoGrade.RingAroundCandidate(
                    title: moodVariant.displayName,
                    subtitle: "\(activeFlavor.displayName) · \(moodVariant.displayName)",
                    flavor: activeFlavor,
                    labLook: look,
                    adjust: adjustFromResult(res, preserving: baseAdjust, labLook: look)
                ))
            }
        }

        return out
    }

    private nonisolated static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return (sorted.count % 2 == 1) ? sorted[mid] : 0.5 * (sorted[mid - 1] + sorted[mid])
    }

    private nonisolated static func adjustFromResult(
        _ grade: AutoGrade.Result,
        preserving base: Adjust,
        labLook: LabLookKind,
        toneOverride: Tone? = nil
    ) -> Adjust {
        Adjust(
            red: clamp500(grade.red),
            green: clamp500(grade.green),
            blue: clamp500(grade.blue),
            brightness: clamp500(grade.brightness),
            contrast: clamp500(grade.contrast),
            sharpness: base.sharpness,
            saturation: clampSat(grade.saturation),
            tone: toneOverride ?? base.tone,
            labLook: labLook,
            lights: clamp500(grade.lights),
            darks: clamp500(grade.darks),
            whites: clamp500(grade.whites),
            blacks: clamp500(grade.blacks),
            highlightRed: clamp500(grade.highlightRed),
            highlightGreen: clamp500(grade.highlightGreen),
            highlightBlue: clamp500(grade.highlightBlue),
            shadowRed: clamp500(grade.shadowRed),
            shadowGreen: clamp500(grade.shadowGreen),
            shadowBlue: clamp500(grade.shadowBlue)
        )
    }

    private nonisolated static func adjustDiffersFromAutoGrade(_ adj: Adjust, base: AutoGrade.Result) -> Bool {
        adj.red != base.red
            || adj.green != base.green
            || adj.blue != base.blue
            || adj.brightness != base.brightness
            || adj.contrast != base.contrast
            || adj.saturation != base.saturation
            || adj.lights != base.lights
            || adj.darks != base.darks
            || adj.whites != base.whites
            || adj.blacks != base.blacks
            || adj.highlightRed != base.highlightRed
            || adj.highlightGreen != base.highlightGreen
            || adj.highlightBlue != base.highlightBlue
            || adj.shadowRed != base.shadowRed
            || adj.shadowGreen != base.shadowGreen
            || adj.shadowBlue != base.shadowBlue
    }

    private nonisolated static func clamp500(_ v: Int32) -> Int32 {
        min(max(v, -500), 500)
    }

    private nonisolated static func clampSat(_ v: Int32) -> Int32 {
        min(max(v, -5), 5)
    }
}
