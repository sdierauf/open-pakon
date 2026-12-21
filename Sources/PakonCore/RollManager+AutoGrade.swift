import Foundation
import CoreGraphics
@preconcurrency import PakonImage
import PakonCoreBase

private final class AutoGradeAuxCounter: @unchecked Sendable {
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

private enum TasteStoreRegistry {
    private static let lock = NSLock()
    private static var stores: [URL: TasteProfileStore] = [:]

    static func store(for paths: AppPaths) -> TasteProfileStore {
        let key = paths.appSupportDir.standardizedFileURL
        lock.lock()
        defer { lock.unlock() }
        if let existing = stores[key] {
            return existing
        }
        let created = TasteProfileStore(paths: paths)
        stores[key] = created
        return created
    }
}

private enum RingAroundCoordinator {
    static let counter = AutoGradeAuxCounter()
    private static let lock = NSLock()
    private static var targetIndices: [ObjectIdentifier: Int] = [:]

    static func setTargetIndex(_ index: Int?, for owner: AnyObject) {
        lock.lock()
        defer { lock.unlock() }
        let key = ObjectIdentifier(owner)
        if let index {
            targetIndices[key] = index
        } else {
            targetIndices.removeValue(forKey: key)
        }
    }

    static func targetIndex(for owner: AnyObject) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return targetIndices[ObjectIdentifier(owner)]
    }
}

@MainActor
extension RollManager {
    private var tasteStore: TasteProfileStore {
        TasteStoreRegistry.store(for: paths)
    }

    // INTEGRATION_HOOK: Merge Manager — RollManager.swift:2931 still declares the 2-arg
    // `autoGradeSelectedFrames(flavor:onComplete:)`. Forward that method to this V2 overload
    // (or remove the duplicate V1 body) during Wave 2 merge so 0-arg callers (Cmd+Shift+G) run V2.
    public func autoGradeSelectedFrames(
        flavor: AutoGrade.Flavor? = nil,
        scope: AutoGrade.AutoGradeScope? = nil,
        moodMode: AutoGrade.MoodMode? = nil,
        bwGrade: BWGrade? = nil,
        onComplete: (() -> Void)? = nil
    ) {
        guard !isAutoGrading, !isBusy, let prev = previewer, !boxes.isEmpty else {
            return
        }
        let indices = selectedFrameIndices
            .filter { boxes.indices.contains($0) && $0 < frameEdits.count }
            .sorted()
        guard !indices.isEmpty else { return }

        let activeFlavor = flavor ?? autoGradeFlavor
        let activeScope = scope ?? autoGradeScope
        let activeMood = moodMode ?? autoGradeMoodMode
        let activeBWGrade = bwGrade ?? autoGradeBWGrade
        if autoGradeFlavor != activeFlavor { autoGradeFlavor = activeFlavor }
        if autoGradeScope != activeScope { autoGradeScope = activeScope }
        if autoGradeMoodMode != activeMood { autoGradeMoodMode = activeMood }
        if autoGradeBWGrade != activeBWGrade { autoGradeBWGrade = activeBWGrade }

        let useVision = autoGradeUseVision
        let useLabDirector = autoGradeUseLabDirector
        let enableLabLookDNA = autoGradeEnableLabLookDNA
        let personalTasteEnabled = autoGradePersonalTasteEnabled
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
        let activeAnchors = autoGradeAnchorFrames.filter { indices.contains($0) }.sorted()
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
        let counter = autoGradeGen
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

        isAutoGrading = true
        autoGradeStatusText = "Analyzing \(items.count) frame\(items.count == 1 ? "" : "s")…"
        let t0 = Date()
        AppLogger.shared.info(
            "autoGradeV2 start count=\(items.count) grey=\(isGrey) slide=\(isSlide) flavor=\(activeFlavor.rawValue) scope=\(activeScope.rawValue) mood=\(activeMood.rawValue) bw=\(activeBWGrade.rawValue)",
            category: "image"
        )

        previewQueue.async { [weak self] in
            var statsByPos = [AutoGrade.FrameStats?](repeating: nil, count: items.count)
            var imagesByPos = [ImageU8?](repeating: nil, count: items.count)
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
                        imagesByPos[0] = img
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
                                imagesByPos[pos] = img
                                statsByPos[pos] = st
                                statsLock.unlock()
                            }
                        }
                    }
                }
            }

            guard counter.current() == gen else { return }

            var analyzed: [(index: Int, stats: AutoGrade.FrameStats)] = []
            var semanticContexts: [Int: AutoGrade.SemanticFrameContext] = [:]
            analyzed.reserveCapacity(items.count)
            for (pos, st) in statsByPos.enumerated() {
                if let st {
                    let frameIdx = items[pos].index
                    analyzed.append((index: frameIdx, stats: st))
                    if useVision, imagesByPos[pos] != nil {
                        // INTEGRATION_HOOK: WS-2 VisionSemanticsAnalyzer — analyze `imagesByPos[pos]!`
                        // asynchronously (checking `req.assetStatus == .ready`) and map into
                        // `semanticContexts[frameIdx] = AutoGrade.SemanticFrameContext.from(visionHints: hints)`.
                        semanticContexts[frameIdx] = AutoGrade.SemanticFrameContext()
                    }
                }
            }

            guard !analyzed.isEmpty else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.rollSessionGen == sessionGen, counter.current() == gen else { return }
                        self.isAutoGrading = false
                        self.autoGradeStatusText = "Auto Grade could not analyze selected frames"
                    }
                }
                return
            }

            // INTEGRATION_HOOK: WS-4 MetalAutoBatch — optionally batch-evaluate preview candidates on Metal 4
            // (`device.supportsFamily(.metal4)` with Metal 3 / CPU fallback) when `analyzed.count >= 4`.
            //
            // INTEGRATION_HOOK: WS-4 BWZoneSystem / SlideAutoGrade — when `isGrey`, route through
            // `BWZoneSystem.solve(frames:bwGrade:)` for Zone System contrast curves and split-grade toning;
            // when `isSlide`, route through `SlideAutoGrade.solve(frames:options:)` for positive Dmax/highlight care.
            //
            // INTEGRATION_HOOK: WS-1 AutoGrade.solveV2 — replace fallback `solveV2Fallback` call below with:
            // `let v2Output = AutoGrade.solveV2(frames: analyzed, semantics: semanticContexts, options: options, renderProbe: ...)`
            let v2Output = Self.solveV2Fallback(
                analyzed: analyzed,
                semantics: semanticContexts,
                options: options
            )

            // INTEGRATION_HOOK: WS-3 LabDirector — when `useLabDirector` is enabled and Apple Intelligence
            // is available, optionally enrich `v2Output.rollSummary` / director notes from RollContextPacket.
            _ = useLabDirector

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

                    var rawResults: [Int: AutoGrade.Result] = [:]
                    var newDiagnoses = self.autoGradeDiagnoses
                    for (idx, v2) in v2Output.results {
                        rawResults[idx] = v2.result
                        newDiagnoses[idx] = v2.diagnosis
                    }

                    self.autoGradeDiagnoses = newDiagnoses
                    self.autoGradeSessionSummary = v2Output.sessionSummary
                    var mergedLast = self.lastAutoGradeResults
                    for (idx, res) in rawResults {
                        mergedLast[idx] = res
                    }
                    self.lastAutoGradeResults = mergedLast

                    self.applyAutoGradeOutputV2(
                        v2Output.results,
                        scope: activeScope,
                        enableLabLookDNA: enableLabLookDNA,
                        isGrey: isGrey
                    )

                    let elapsedStr = String(format: "%.2fs", dt)
                    let lookLabel = (enableLabLookDNA && !isGrey) ? " · \(activeFlavor.displayName) DNA" : ""
                    let scopeLabel = activeScope == .all ? "" : " · \(activeScope.displayName)"
                    self.autoGradeStatusText = "Graded \(rawResults.count) frame\(rawResults.count == 1 ? "" : "s")\(scopeLabel)\(lookLabel) in \(elapsedStr)"
                    AppLogger.shared.info(
                        String(format: "autoGradeV2 solved %d frames in %.3fs", rawResults.count, dt),
                        category: "image"
                    )
                    onComplete?()
                }
            }
        }
    }

    public func toggleAnchorFrame(_ index: Int) {
        if autoGradeAnchorFrames.contains(index) {
            autoGradeAnchorFrames.remove(index)
        } else if boxes.indices.contains(index) {
            autoGradeAnchorFrames.insert(index)
        } else {
            return
        }

        if var summary = autoGradeSessionSummary {
            for i in summary.sessions.indices {
                if summary.sessions[i].frameIndices.contains(index) {
                    if autoGradeAnchorFrames.contains(index) {
                        summary.sessions[i].anchorFrameIndex = index
                    } else if summary.sessions[i].anchorFrameIndex == index {
                        summary.sessions[i].anchorFrameIndex = summary.sessions[i].frameIndices
                            .first(where: { autoGradeAnchorFrames.contains($0) })
                    }
                }
            }
            autoGradeSessionSummary = summary
        }
    }

    public func propagateAnchorToSession(_ index: Int) {
        guard boxes.indices.contains(index), frameEdits.indices.contains(index) else { return }

        if !autoGradeAnchorFrames.contains(index) {
            toggleAnchorFrame(index)
        }

        let targetIndices: [Int] = {
            if let summary = autoGradeSessionSummary,
               let cluster = summary.sessions.first(where: { $0.frameIndices.contains(index) }) {
                return cluster.frameIndices.filter { $0 != index && frameEdits.indices.contains($0) }
            }
            if selectedFrameIndices.count > 1 && selectedFrameIndices.contains(index) {
                return selectedFrameIndices.filter { $0 != index && frameEdits.indices.contains($0) }.sorted()
            }
            return frameEdits.indices.filter { $0 != index }
        }()

        guard !targetIndices.isEmpty else {
            autoGradeStatusText = "No other frames in session to propagate anchor #\(index + 1)"
            return
        }

        let anchorAdj = frameEdits[index].adjust
        let baseAuto = lastAutoGradeResults[index]
        let isGrey = film.isGrey
        let applyLook = autoGradeEnableLabLookDNA && !isGrey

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
            } else if isGrey {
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
            autoGradeStatusText = "Propagated anchor #\(index + 1) balance to \(dirtyIndices.count) frame\(dirtyIndices.count == 1 ? "" : "s")"
        } else {
            autoGradeStatusText = "Session frames already match anchor #\(index + 1)"
        }
    }

    public func openRingAroundSheet(for index: Int? = nil) {
        let fallbackIdx = primarySelectedFrameIndex ?? selectedFrameIndices.sorted().first ?? 0
        let targetIdx = index ?? fallbackIdx
        showRingAroundSheet = true
        RingAroundCoordinator.setTargetIndex(targetIdx, for: self)
        let gen = RingAroundCoordinator.counter.next()

        guard boxes.indices.contains(targetIdx), frameEdits.indices.contains(targetIdx) else {
            ringAroundCandidates = []
            isGeneratingRingAround = false
            return
        }

        let baseEdit = frameEdits[targetIdx]
        let box = boxes[targetIdx]
        let isGrey = film.isGrey
        let activeFlavor = autoGradeFlavor
        let activeMood = autoGradeMoodMode
        let enableLabLookDNA = autoGradeEnableLabLookDNA
        let sessionGen = rollSessionGen

        guard let prev = previewer else {
            // No previewer loaded: provide instant metadata-only candidates without hanging.
            ringAroundCandidates = Self.buildStaticRingAroundCandidates(
                baseAdjust: baseEdit.adjust,
                isGrey: isGrey,
                activeFlavor: activeFlavor,
                enableLabLookDNA: enableLabLookDNA
            )
            isGeneratingRingAround = false
            return
        }

        ringAroundCandidates = []
        isGeneratingRingAround = true

        previewQueue.async { [weak self] in
            let unadjCrop = FrameCrop(r0: box.r0, c0: box.c0, r1: box.r1, c1: box.c1, orient: baseEdit.orient, adj: nil)
            let stats: AutoGrade.FrameStats? = (try? prev.frameImageU8(
                index: targetIdx,
                size: "small",
                crop: unadjCrop,
                original: false,
                icePreview: false
            )).map(AutoGrade.analyze(image:))

            guard RingAroundCoordinator.counter.current() == gen else { return }

            let specs = Self.buildRingAroundSpecs(
                baseAdjust: baseEdit.adjust,
                stats: stats,
                isGrey: isGrey,
                activeFlavor: activeFlavor,
                activeMood: activeMood,
                enableLabLookDNA: enableLabLookDNA
            )

            var renderedCandidates: [AutoGrade.RingAroundCandidate] = []
            renderedCandidates.reserveCapacity(specs.count)
            for spec in specs {
                guard RingAroundCoordinator.counter.current() == gen else { return }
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
                renderedCandidates.append(candidate)
            }

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self,
                          self.rollSessionGen == sessionGen,
                          RingAroundCoordinator.counter.current() == gen,
                          self.previewer === prev else { return }
                    self.ringAroundCandidates = renderedCandidates
                    self.isGeneratingRingAround = false
                }
            }
        }
    }

    public func dismissRingAroundSheet() {
        _ = RingAroundCoordinator.counter.next()
        showRingAroundSheet = false
        isGeneratingRingAround = false
    }

    public func applyRingAroundCandidate(_ candidate: AutoGrade.RingAroundCandidate, applyToSelection: Bool = false) {
        let targets: [Int]
        if applyToSelection {
            targets = selectedFrameIndices.filter { frameEdits.indices.contains($0) }.sorted()
        } else if let target = RingAroundCoordinator.targetIndex(for: self), frameEdits.indices.contains(target) {
            targets = [target]
        } else {
            targets = selectedFrameIndices.filter { frameEdits.indices.contains($0) }.sorted()
        }

        guard !targets.isEmpty else {
            dismissRingAroundSheet()
            return
        }

        if let flavor = candidate.flavor {
            autoGradeFlavor = flavor
        }
        if let bwGrade = candidate.bwGrade {
            autoGradeBWGrade = bwGrade
        }

        var edits = frameEdits
        var editsChanged = false
        var dirtyIndices: Set<Int> = []
        let preSnapshot = (continuousEditDepth == 0) ? currentAdjustSnapshot() : nil
        let isGrey = film.isGrey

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
            next.adjust.labLook = (autoGradeEnableLabLookDNA && !isGrey) ? candidate.adjust.labLook : .none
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
        autoGradeStatusText = "Applied \(candidate.title)"
        dismissRingAroundSheet()
    }

    public func submitLabDirectorPrompt(_ prompt: String? = nil) {
        let trimmed = (prompt ?? labDirectorPrompt).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        labDirectorPrompt = trimmed
        isRunningLabDirector = true

        // INTEGRATION_HOOK: WS-3 LabDirector — build `AutoGrade.RollContextPacket` from current roll
        // stats/diagnoses and call `await LabDirector.direct(prompt: trimmed, context: packet)` when
        // `autoGradeUseLabDirector` is enabled and Apple Intelligence is available.
        let directive = Self.parseLocalDirectorIntent(
            prompt: trimmed,
            isGrey: film.isGrey,
            currentFlavor: autoGradeFlavor,
            currentMood: autoGradeMoodMode,
            currentBWGrade: autoGradeBWGrade
        )

        if let flavor = directive.suggestedFlavor {
            autoGradeFlavor = flavor
        }
        if let mood = directive.suggestedMoodMode {
            autoGradeMoodMode = mood
        }
        if let bw = directive.suggestedBWGrade {
            autoGradeBWGrade = bw
        }

        let targetIndices: [Int]
        if let explicit = directive.targetFrameIndices, !explicit.isEmpty {
            targetIndices = explicit.filter { frameEdits.indices.contains($0) }
        } else if !selectedFrameIndices.isEmpty {
            targetIndices = selectedFrameIndices.filter { frameEdits.indices.contains($0) }.sorted()
        } else {
            targetIndices = Array(frameEdits.indices)
        }

        var edits = frameEdits
        var editsChanged = false
        var dirtyIndices: Set<Int> = []
        let preSnapshot = (continuousEditDepth == 0) ? currentAdjustSnapshot() : nil
        let isGrey = film.isGrey

        for idx in targetIndices {
            let old = edits[idx]
            var next = old
            if !isGrey {
                next.adjust.red = Self.clamp500(next.adjust.red + Int32(directive.redDelta))
                next.adjust.green = Self.clamp500(next.adjust.green + Int32(directive.greenDelta))
                next.adjust.blue = Self.clamp500(next.adjust.blue + Int32(directive.blueDelta))
                next.adjust.saturation = Self.clampSat(next.adjust.saturation + Int32(directive.saturationDelta))
                next.adjust.highlightRed = Self.clamp500(next.adjust.highlightRed + Int32(directive.highlightRedDelta))
                next.adjust.highlightGreen = Self.clamp500(next.adjust.highlightGreen + Int32(directive.highlightGreenDelta))
                next.adjust.highlightBlue = Self.clamp500(next.adjust.highlightBlue + Int32(directive.highlightBlueDelta))
                next.adjust.shadowRed = Self.clamp500(next.adjust.shadowRed + Int32(directive.shadowRedDelta))
                next.adjust.shadowGreen = Self.clamp500(next.adjust.shadowGreen + Int32(directive.shadowGreenDelta))
                next.adjust.shadowBlue = Self.clamp500(next.adjust.shadowBlue + Int32(directive.shadowBlueDelta))
                if let flavor = directive.suggestedFlavor, autoGradeEnableLabLookDNA {
                    next.adjust.labLook = flavor.labLookKind
                }
            } else {
                next.adjust.labLook = .none
            }
            next.adjust.brightness = Self.clamp500(next.adjust.brightness + Int32(directive.brightnessDelta))
            next.adjust.contrast = Self.clamp500(next.adjust.contrast + Int32(directive.contrastDelta))
            next.adjust.lights = Self.clamp500(next.adjust.lights + Int32(directive.lightsDelta))
            next.adjust.darks = Self.clamp500(next.adjust.darks + Int32(directive.darksDelta))
            next.adjust.whites = Self.clamp500(next.adjust.whites + Int32(directive.whitesDelta))
            next.adjust.blacks = Self.clamp500(next.adjust.blacks + Int32(directive.blacksDelta))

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
            frameEdits = edits
            refreshEditedPreviews(editedIndices: dirtyIndices)
        }

        labDirectorAvailabilityText = "Local intent parser"
        lastLabDirectorNote = AutoGrade.LabDirectorNote(
            prompt: trimmed,
            summary: directive.summary,
            rationale: directive.rationale,
            usedAppleIntelligence: directive.usedAppleIntelligence
        )
        autoGradeStatusText = directive.summary
        isRunningLabDirector = false
    }

    public func toggleLabDirectorBar() {
        labDirectorBarVisible.toggle()
        if labDirectorBarVisible && labDirectorAvailabilityText.isEmpty {
            // INTEGRATION_HOOK: WS-3 LabDirector — query `LabDirector.availability()` to report
            // Apple Intelligence readiness vs local intent fallback.
            labDirectorAvailabilityText = "Local intent parser ready"
        }
    }

    public func tapToBalanceRegion(at normalizedPoint: CGPoint, frameIndex: Int) {
        guard boxes.indices.contains(frameIndex), frameEdits.indices.contains(frameIndex) else {
            return
        }
        guard !film.isGrey else {
            tapBalanceOverlayText = "Tap-to-balance disabled for B&W film"
            return
        }
        guard let prev = previewer else {
            tapBalanceOverlayText = "Load a frame preview before tap-to-balance"
            return
        }

        let clampedX = min(max(Double(normalizedPoint.x), 0.0), 1.0)
        let clampedY = min(max(Double(normalizedPoint.y), 0.0), 1.0)
        let box = boxes[frameIndex]
        let currentEdit = frameEdits[frameIndex]
        let sessionGen = rollSessionGen
        let useIce = effectivePreviewICE

        isSegmentingTapTarget = true
        tapBalanceOverlayText = "Sampling neutral region…"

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
                        guard let self, self.rollSessionGen == sessionGen else { return }
                        self.isSegmentingTapTarget = false
                        self.tapBalanceOverlayText = "Could not sample frame image"
                    }
                }
                return
            }

            // INTEGRATION_HOOK: WS-2 VisionTapSegmenter — pass `(img, normalizedPoint)` to segment the
            // tapped object mask (`[Float]`) and compute masked mean RGB when available; falls back to
            // a local trimmed-mean patch sample below.
            guard let meanRGB = Self.samplePatchMeanRGB(
                image: img,
                normalizedX: clampedX,
                normalizedY: clampedY
            ) else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.rollSessionGen == sessionGen else { return }
                        self.isSegmentingTapTarget = false
                        self.tapBalanceOverlayText = "Selected region too dark or empty"
                    }
                }
                return
            }

            let lr = log10(max(meanRGB.r, 4.0) / 255.0)
            let lg = log10(max(meanRGB.g, 4.0) / 255.0)
            let lb = log10(max(meanRGB.b, 4.0) / 255.0)
            let lMean = (lr + lg + lb) / 3.0
            let delta = Self.snapZeroCenteredRGB(
                -(lr - lMean) * 1100.0,
                -(lg - lMean) * 1100.0,
                -(lb - lMean) * 1100.0,
                limit: 200,
                deadzone: 4.0
            )

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self,
                          self.rollSessionGen == sessionGen,
                          self.previewer === prev,
                          self.frameEdits.indices.contains(frameIndex) else { return }
                    self.isSegmentingTapTarget = false

                    if delta.0 == 0 && delta.1 == 0 && delta.2 == 0 {
                        self.tapBalanceOverlayText = "Sampled region is already neutral"
                        return
                    }

                    var edits = self.frameEdits
                    let old = edits[frameIndex]
                    var next = old
                    next.adjust.red = Self.clamp500(next.adjust.red + delta.0)
                    next.adjust.green = Self.clamp500(next.adjust.green + delta.1)
                    next.adjust.blue = Self.clamp500(next.adjust.blue + delta.2)

                    if next != old {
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
                    self.tapBalanceOverlayText = String(
                        format: "Balanced region (%+dR / %+dG / %+dB)",
                        delta.0, delta.1, delta.2
                    )
                }
            }
        }
    }

    public func autoOrientSelectedFrames() {
        guard !isBusy, previewer != nil, !boxes.isEmpty else { return }
        let indices = selectedFrameIndices
            .filter { boxes.indices.contains($0) && $0 < frameEdits.count }
            .sorted()
        guard !indices.isEmpty else { return }

        // INTEGRATION_HOOK: WS-2 AutoOrientDetector — dispatch onto `previewQueue`, fetch `small`
        // `ImageU8` for each index, run `await AutoOrientDetector.detect(image:)` (checking
        // `req.assetStatus == .ready`), then apply confident quarter-turn CW deltas to
        // `frameEdits[idx].orient.rotate` with a single undo snapshot.
        autoGradeStatusText = "Auto-orient awaits Vision detector integration (WS-2)"
    }

    public func refreshLearnedTasteSummary() {
        learnedTasteSummary = tasteStore.summary()
    }

    public func resetLearnedTasteProfile() {
        tasteStore.reset()
        learnedTasteSummary = .empty
        autoGradeStatusText = "Cleared Personal Lab Tech taste profile"
    }

    public func recordTasteFeedbackForSelectedFrames() {
        let stock = resolvedStockIdentity()
        var recorded = 0
        for idx in selectedFrameIndices.sorted() where frameEdits.indices.contains(idx) {
            guard let base = lastAutoGradeResults[idx] else { continue }
            let finalAdj = frameEdits[idx].adjust
            guard Self.adjustDiffersFromAutoGrade(finalAdj, base: base) else { continue }
            tasteStore.recordFeedback(
                stockKey: stock.key,
                displayName: stock.displayName,
                autoGrade: base,
                finalAdjust: finalAdj
            )
            recorded += 1
        }
        learnedTasteSummary = tasteStore.summary()
        if recorded > 0 {
            autoGradeStatusText = "Learned taste from \(recorded) frame\(recorded == 1 ? "" : "s") (\(stock.displayName))"
        } else {
            autoGradeStatusText = "Adjust an auto-graded frame first to teach Personal Lab Tech"
        }
    }

    public func setAutoGradeSettings(
        moodMode: AutoGrade.MoodMode? = nil,
        bwGrade: BWGrade? = nil,
        useVision: Bool? = nil,
        useLabDirector: Bool? = nil,
        enableLabLookDNA: Bool? = nil,
        personalTasteEnabled: Bool? = nil
    ) {
        if let moodMode { autoGradeMoodMode = moodMode }
        if let bwGrade { autoGradeBWGrade = bwGrade }
        if let useVision { autoGradeUseVision = useVision }
        if let useLabDirector { autoGradeUseLabDirector = useLabDirector }
        if let enableLabLookDNA { autoGradeEnableLabLookDNA = enableLabLookDNA }
        if let personalTasteEnabled { autoGradePersonalTasteEnabled = personalTasteEnabled }

        var s = settingsStore.loadSettings()
        s.autoGradeFlavor = autoGradeFlavor.rawValue
        s.autoGradeMoodMode = autoGradeMoodMode.rawValue
        s.autoGradeBWGrade = autoGradeBWGrade.rawValue
        s.autoGradeUseVision = autoGradeUseVision
        s.autoGradeUseLabDirector = autoGradeUseLabDirector
        s.autoGradeEnableLabLookDNA = autoGradeEnableLabLookDNA
        s.autoGradePersonalTasteEnabled = autoGradePersonalTasteEnabled
        do {
            try settingsStore.saveSettings(s)
        } catch {
            AppLogger.shared.error("Failed to save Auto Grade settings: \(error.localizedDescription)", category: "image")
        }

        if personalTasteEnabled == true {
            refreshLearnedTasteSummary()
        }
    }

    // MARK: - Private Helpers

    private func resolvedStockIdentity() -> (key: String, displayName: String) {
        let ovr = dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let dxName = !ovr.isEmpty ? ovr : meta?.dx?.name
        return TasteProfileStore.resolveStockIdentity(dxName: dxName, filmKind: film.name)
    }

    private func applyAutoGradeOutputV2(
        _ results: [Int: AutoGrade.AutoGradeResultV2],
        scope: AutoGrade.AutoGradeScope,
        enableLabLookDNA: Bool,
        isGrey: Bool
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
                next.adjust.labLook = (enableLabLookDNA && !isGrey) ? v2.labLook : .none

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

    private struct LocalSolveOutput {
        var results: [Int: AutoGrade.AutoGradeResultV2]
        var sessionSummary: AutoGrade.AutoGradeSessionSummary
    }

    private nonisolated static func solveV2Fallback(
        analyzed: [(index: Int, stats: AutoGrade.FrameStats)],
        semantics: [Int: AutoGrade.SemanticFrameContext],
        options: AutoGrade.SolveOptions
    ) -> LocalSolveOutput {
        let baseGrades = AutoGrade.solve(
            frames: analyzed,
            isGrey: options.isGrey,
            flavor: options.flavor
        )
        let moodCCT = options.moodMode.cctAdaptationFactor
        let bias = options.tasteBias ?? .zero
        let labLook: LabLookKind = (options.useLabLookDNA && !options.isGrey)
            ? options.flavor.labLookKind
            : .none

        let frameIndices = analyzed.map(\.index).sorted()
        let anchorInSession = frameIndices.first(where: { options.anchorFrameIndices.contains($0) })
        let session = AutoGrade.SessionClusterSummary(
            sessionID: 0,
            label: options.isGrey ? "B&W Roll" : (options.isSlide ? "Slide Roll" : "Session 1"),
            frameIndices: frameIndices,
            anchorFrameIndex: anchorInSession
        )

        var out: [Int: AutoGrade.AutoGradeResultV2] = [:]
        out.reserveCapacity(analyzed.count)

        for item in analyzed {
            let idx = item.index
            let st = item.stats
            var res = baseGrades[idx] ?? AutoGrade.Result()
            let scene = AutoGrade.understandScene(st)
            let sem = semantics[idx]

            // Apply Mood damping on global WB and optional BW grade tone curve fallback.
            if !options.isGrey && moodCCT < 0.999 {
                let rgb = snapZeroCenteredRGB(
                    Double(res.red) * moodCCT,
                    Double(res.green) * moodCCT,
                    Double(res.blue) * moodCCT,
                    limit: 200,
                    deadzone: 4.0
                )
                res.red = rgb.0
                res.green = rgb.1
                res.blue = rgb.2
            } else if options.isGrey {
                res = applyBWGradeFallback(res, bwGrade: options.bwGrade)
            }

            // Apply Personal Lab Tech taste offsets safely.
            if bias != .zero {
                if !options.isGrey {
                    let gRGB = snapZeroCenteredRGB(
                        Double(res.red) + bias.redOffset,
                        Double(res.green) + bias.greenOffset,
                        Double(res.blue) + bias.blueOffset,
                        limit: 240,
                        deadzone: 4.0
                    )
                    res.red = gRGB.0
                    res.green = gRGB.1
                    res.blue = gRGB.2
                    let hRGB = snapZeroCenteredRGB(
                        Double(res.highlightRed) + bias.highlightRedOffset,
                        Double(res.highlightGreen) + bias.highlightGreenOffset,
                        Double(res.highlightBlue) + bias.highlightBlueOffset,
                        limit: 140,
                        deadzone: 4.0
                    )
                    res.highlightRed = hRGB.0
                    res.highlightGreen = hRGB.1
                    res.highlightBlue = hRGB.2
                    let sRGB = snapZeroCenteredRGB(
                        Double(res.shadowRed) + bias.shadowRedOffset,
                        Double(res.shadowGreen) + bias.shadowGreenOffset,
                        Double(res.shadowBlue) + bias.shadowBlueOffset,
                        limit: 120,
                        deadzone: 4.0
                    )
                    res.shadowRed = sRGB.0
                    res.shadowGreen = sRGB.1
                    res.shadowBlue = sRGB.2
                    res.saturation = clampSat(Int32((Double(res.saturation) + bias.saturationOffset).rounded()))
                }
                res.brightness = clamp500(Int32((Double(res.brightness) + bias.brightnessOffset).rounded()))
                res.contrast = clamp500(Int32((Double(res.contrast) + bias.contrastOffset).rounded()))
                res.lights = clamp500(Int32((Double(res.lights) + bias.lightsOffset).rounded()))
                res.darks = clamp500(Int32((Double(res.darks) + bias.darksOffset).rounded()))
                res.whites = clamp500(Int32((Double(res.whites) + bias.whitesOffset).rounded()))
                res.blacks = clamp500(Int32((Double(res.blacks) + bias.blacksOffset).rounded()))
            }

            var tags: [String] = [scene.kind.rawValue, options.moodMode.rawValue]
            if options.isGrey { tags.append(options.bwGrade.rawValue) }
            if labLook != .none { tags.append(labLook.rawValue) }
            let crossoverActive = (res.highlightRed != 0 || res.highlightGreen != 0 || res.highlightBlue != 0
                || res.shadowRed != 0 || res.shadowGreen != 0 || res.shadowBlue != 0)
            if crossoverActive { tags.append("crossover") }

            let evShift = Double(res.brightness) / 240.0
            let diag = AutoGrade.AutoGradeDiagnosis(
                summary: options.isGrey
                    ? "\(options.bwGrade.displayName) · \(scene.kind.rawValue)"
                    : "\(options.flavor.displayName) · \(options.moodMode.displayName) · \(scene.kind.rawValue)",
                exposureNote: String(format: "Est. %+.2f EV (Density %+d)", evShift, res.brightness),
                illuminantNote: options.isGrey ? "Monochrome" : String(format: "WB %+dR / %+dG / %+dB", res.red, res.green, res.blue),
                crossoverNote: crossoverActive ? "Highlight/shadow crossover corrected" : nil,
                skinNote: (sem?.hasFaces == true) ? "Face skin region present" : nil,
                stockNote: options.filmPhysics?.filmStockName,
                detailLines: [
                    "Endpoints: Whites \(res.whites), Blacks \(res.blacks)",
                    "Midtone/Zone: Lights \(res.lights), Darks \(res.darks), Contrast \(res.contrast)",
                ],
                tags: tags,
                confidence: st.wbConfidence,
                sessionID: 0,
                estimatedEVShift: evShift,
                estimatedCCTKelvin: nil,
                skinProtected: sem?.hasFaces == true,
                filmAgingScore: 0.0,
                crossoverCorrected: crossoverActive,
                closedLoopResidualDeltaE: nil
            )

            out[idx] = AutoGrade.AutoGradeResultV2(result: res, labLook: labLook, diagnosis: diag)
        }

        return LocalSolveOutput(
            results: out,
            sessionSummary: AutoGrade.AutoGradeSessionSummary(sessions: [session])
        )
    }

    private nonisolated static func applyBWGradeFallback(_ base: AutoGrade.Result, bwGrade: BWGrade) -> AutoGrade.Result {
        var r = base
        r.red = 0; r.green = 0; r.blue = 0
        r.saturation = 0
        r.highlightRed = 0; r.highlightGreen = 0; r.highlightBlue = 0
        r.shadowRed = 0; r.shadowGreen = 0; r.shadowBlue = 0
        switch bwGrade {
        case .soft15:
            r.contrast = clamp500(r.contrast - 45)
            r.darks = clamp500(r.darks + 25)
            r.blacks = clamp500(r.blacks + 15)
        case .classic25:
            break
        case .punch35:
            r.contrast = clamp500(r.contrast + 55)
            r.whites = clamp500(r.whites + 20)
            r.blacks = clamp500(r.blacks - 25)
        case .highKey:
            r.brightness = clamp500(r.brightness + 45)
            r.lights = clamp500(r.lights + 30)
            r.darks = clamp500(r.darks + 20)
            r.whites = clamp500(r.whites + 15)
        case .seleniumSplit:
            r.contrast = clamp500(r.contrast + 30)
            r.blacks = clamp500(r.blacks - 15)
            r.shadowBlue = 10
            r.shadowRed = -5
            r.shadowGreen = -5
        }
        return r
    }

    private nonisolated static func buildStaticRingAroundCandidates(
        baseAdjust: Adjust,
        isGrey: Bool,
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
            for grade in BWGrade.allCases {
                let adj = adjustFromResult(
                    applyBWGradeFallback(resultFromAdjust(baseAdjust), bwGrade: grade),
                    preserving: baseAdjust,
                    labLook: .none
                )
                out.append(AutoGrade.RingAroundCandidate(
                    title: grade.displayName,
                    subtitle: "B&W Zone grade",
                    bwGrade: grade,
                    adjust: adj
                ))
            }
        } else {
            for flavor in AutoGrade.Flavor.allCases {
                var adj = baseAdjust
                adj.labLook = enableLabLookDNA ? flavor.labLookKind : .none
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
                labLook: enableLabLookDNA ? activeFlavor.labLookKind : .none,
                adjust: baseAdjust
            ))
            out.append(AutoGrade.RingAroundCandidate(
                title: "Preserve Mood",
                subtitle: "\(activeFlavor.displayName) · ambient cast kept",
                flavor: activeFlavor,
                labLook: enableLabLookDNA ? activeFlavor.labLookKind : .none,
                adjust: baseAdjust
            ))
        }
        return out
    }

    private nonisolated static func buildRingAroundSpecs(
        baseAdjust: Adjust,
        stats: AutoGrade.FrameStats?,
        isGrey: Bool,
        activeFlavor: AutoGrade.Flavor,
        activeMood: AutoGrade.MoodMode,
        enableLabLookDNA: Bool
    ) -> [AutoGrade.RingAroundCandidate] {
        guard let stats else {
            return buildStaticRingAroundCandidates(
                baseAdjust: baseAdjust,
                isGrey: isGrey,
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
            let solved = AutoGrade.solve(frames: [(index: 0, stats: stats)], isGrey: true, flavor: activeFlavor)[0] ?? AutoGrade.Result()
            for grade in BWGrade.allCases {
                let adj = adjustFromResult(
                    applyBWGradeFallback(solved, bwGrade: grade),
                    preserving: baseAdjust,
                    labLook: .none
                )
                out.append(AutoGrade.RingAroundCandidate(
                    title: grade.displayName,
                    subtitle: "B&W Zone grade",
                    bwGrade: grade,
                    adjust: adj
                ))
            }
        } else {
            for flavor in AutoGrade.Flavor.allCases {
                let solved = solveV2Fallback(
                    analyzed: [(index: 0, stats: stats)],
                    semantics: [:],
                    options: AutoGrade.SolveOptions(
                        flavor: flavor,
                        isGrey: false,
                        moodMode: activeMood,
                        useLabLookDNA: enableLabLookDNA
                    )
                ).results[0]
                let res = solved?.result ?? AutoGrade.Result()
                let look: LabLookKind = enableLabLookDNA ? flavor.labLookKind : .none
                out.append(AutoGrade.RingAroundCandidate(
                    title: flavor.displayName,
                    subtitle: flavor.subtitle,
                    flavor: flavor,
                    labLook: look,
                    adjust: adjustFromResult(res, preserving: baseAdjust, labLook: look)
                ))
            }

            for moodVariant in [AutoGrade.MoodMode.neutral, .preserveMood] {
                let solved = solveV2Fallback(
                    analyzed: [(index: 0, stats: stats)],
                    semantics: [:],
                    options: AutoGrade.SolveOptions(
                        flavor: activeFlavor,
                        isGrey: false,
                        moodMode: moodVariant,
                        useLabLookDNA: enableLabLookDNA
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

    private nonisolated static func parseLocalDirectorIntent(
        prompt: String,
        isGrey: Bool,
        currentFlavor: AutoGrade.Flavor,
        currentMood: AutoGrade.MoodMode,
        currentBWGrade: BWGrade
    ) -> AutoGrade.DirectorRollDirective {
        let lower = prompt.lowercased()
        var directive = AutoGrade.DirectorRollDirective(summary: "", rationale: [], usedAppleIntelligence: false, confidence: 0.6)
        var changes: [String] = []

        if lower.contains("frontier") {
            directive.suggestedFlavor = .frontier
            changes.append("Frontier look")
        } else if lower.contains("noritsu") {
            directive.suggestedFlavor = .noritsu
            changes.append("Noritsu look")
        } else if lower.contains("pakon") {
            directive.suggestedFlavor = .pakon
            changes.append("Pakon look")
        } else if lower.contains("nlp") {
            directive.suggestedFlavor = .nlp
            changes.append("NLP look")
        } else if lower.contains("carmencita") {
            directive.suggestedFlavor = .carmencita
            changes.append("Carmencita look")
        } else if lower.contains("ecn2") || lower.contains("ecn-2") || lower.contains("cinema") {
            directive.suggestedFlavor = .ecn2
            changes.append("ECN-2 Cinema look")
        }

        if lower.contains("preserve mood") || lower.contains("keep mood") || lower.contains("ambient") {
            directive.suggestedMoodMode = .preserveMood
            changes.append("Preserve Mood")
        } else if lower.contains("neutral wb") || lower.contains("neutralize") || lower.contains("strict neutral") {
            directive.suggestedMoodMode = .neutral
            changes.append("Neutral WB")
        } else if lower.contains("natural mood") {
            directive.suggestedMoodMode = .natural
            changes.append("Natural mood")
        }

        if isGrey {
            if lower.contains("high key") {
                directive.suggestedBWGrade = .highKey
                changes.append("High Key B&W")
            } else if lower.contains("selenium") {
                directive.suggestedBWGrade = .seleniumSplit
                changes.append("Selenium Split")
            } else if lower.contains("3.5") || lower.contains("punch") {
                directive.suggestedBWGrade = .punch35
                changes.append("Grade 3.5 Punch")
            } else if lower.contains("1.5") || lower.contains("soft") {
                directive.suggestedBWGrade = .soft15
                changes.append("Grade 1.5 Soft")
            } else if lower.contains("2.5") || lower.contains("classic") {
                directive.suggestedBWGrade = .classic25
                changes.append("Grade 2.5 Classic")
            }
        } else {
            if lower.contains("warmer") || lower.contains("warm") || lower.contains("golden") {
                directive.redDelta += 15
                directive.blueDelta -= 15
                changes.append("Warm +15R/-15B")
            }
            if lower.contains("cooler") || lower.contains("cool") || lower.contains("bluer") {
                directive.redDelta -= 15
                directive.blueDelta += 15
                changes.append("Cool -15R/+15B")
            }
            if lower.contains("less green") || lower.contains("magenta") {
                directive.greenDelta -= 15
                directive.redDelta += 10
                directive.blueDelta += 5
                changes.append("Reduce green")
            } else if lower.contains("greener") || lower.contains("more green") {
                directive.greenDelta += 15
                directive.redDelta -= 10
                directive.blueDelta -= 5
                changes.append("Add green")
            }
            if lower.contains("vivid") || lower.contains("more sat") || lower.contains("richer color") {
                directive.saturationDelta += 1
                changes.append("Sat +1")
            } else if lower.contains("muted") || lower.contains("desat") || lower.contains("pastel") || lower.contains("less sat") {
                directive.saturationDelta -= 1
                changes.append("Sat -1")
            }
        }

        if lower.contains("brighter") || lower.contains("bright") || lower.contains("exposure up") || lower.contains("lift exposure") {
            directive.brightnessDelta += 25
            changes.append("Density +25")
        } else if lower.contains("darker") || lower.contains("moodier") || lower.contains("denser") || lower.contains("exposure down") {
            directive.brightnessDelta -= 25
            changes.append("Density -25")
        }

        if lower.contains("punch") || lower.contains("more contrast") || lower.contains("crisper") {
            directive.contrastDelta += 35
            changes.append("Contrast +35")
        } else if lower.contains("flatter") || lower.contains("softer") || lower.contains("less contrast") {
            directive.contrastDelta -= 30
            changes.append("Contrast -30")
        }

        if lower.contains("open shadow") || lower.contains("lift shadow") {
            directive.darksDelta += 35
            directive.blacksDelta += 15
            changes.append("Open shadows")
        } else if lower.contains("deep black") || lower.contains("rich black") || lower.contains("crush black") || lower.contains("deepen shadow") {
            directive.darksDelta -= 25
            directive.blacksDelta -= 25
            changes.append("Deepen blacks")
        }

        if lower.contains("recover highlight") || lower.contains("protect highlight") || lower.contains("softer highlight") {
            directive.lightsDelta -= 30
            directive.whitesDelta -= 20
            changes.append("Protect highlights")
        } else if lower.contains("brighter white") || lower.contains("crisper white") || lower.contains("clean white") {
            directive.whitesDelta += 25
            changes.append("Whites +25")
        }

        _ = currentFlavor
        _ = currentMood
        _ = currentBWGrade

        if changes.isEmpty {
            directive.summary = "No specific adjustment matched \"\(prompt)\""
            directive.rationale = ["Try keywords like warmer, cooler, punchier, open shadows, Frontier, Noritsu, or ECN-2."]
            directive.confidence = 0.0
        } else {
            directive.summary = "Applied: \(changes.joined(separator: ", "))"
            directive.rationale = ["Local darkroom intent fallback (WS-3 Apple Intelligence hook pending)."]
        }
        return directive
    }

    private nonisolated static func samplePatchMeanRGB(
        image: ImageU8,
        normalizedX: Double,
        normalizedY: Double
    ) -> (r: Double, g: Double, b: Double)? {
        let w = image.cols
        let h = image.rows
        let ch = image.channels
        guard w > 0, h > 0, ch >= 3, image.data.count >= w * h * ch else { return nil }

        let cx = min(max(Int((normalizedX * Double(w - 1)).rounded()), 0), w - 1)
        let cy = min(max(Int((normalizedY * Double(h - 1)).rounded()), 0), h - 1)
        let radius = max(4, min(w, h) / 24)
        let x0 = max(0, cx - radius)
        let x1 = min(w - 1, cx + radius)
        let y0 = max(0, cy - radius)
        let y1 = min(h - 1, cy + radius)

        var rs: [Double] = []
        var gs: [Double] = []
        var bs: [Double] = []
        let cap = (x1 - x0 + 1) * (y1 - y0 + 1)
        rs.reserveCapacity(cap)
        gs.reserveCapacity(cap)
        bs.reserveCapacity(cap)

        image.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            for y in y0...y1 {
                let rowOff = y * w * ch
                for x in x0...x1 {
                    let off = rowOff + x * ch
                    let r = Double(ptr[off])
                    let g = Double(ptr[off + 1])
                    let b = Double(ptr[off + 2])
                    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    if luma >= 12.0 && luma <= 248.0 {
                        rs.append(r)
                        gs.append(g)
                        bs.append(b)
                    }
                }
            }
        }
        guard !rs.isEmpty else { return nil }
        rs.sort(); gs.sort(); bs.sort()
        let mid = rs.count / 2
        return (r: rs[mid], g: gs[mid], b: bs[mid])
    }

    private nonisolated static func snapZeroCenteredRGB(
        _ r: Double,
        _ g: Double,
        _ b: Double,
        limit: Int32 = 200,
        deadzone: Double = 8.0
    ) -> (Int32, Int32, Int32) {
        let mean = (r + g + b) / 3.0
        let cr = min(max(r - mean, Double(-limit)), Double(limit))
        let cg = min(max(g - mean, Double(-limit)), Double(limit))
        let cb = min(max(b - mean, Double(-limit)), Double(limit))
        let mean2 = (cr + cg + cb) / 3.0
        let zr = cr - mean2
        let zg = cg - mean2
        let zb = cb - mean2
        if max(abs(zr), max(abs(zg), abs(zb))) < deadzone {
            return (0, 0, 0)
        }
        let raw = [zr, zg, zb]
        var snapped: [Int32] = raw.map { v in
            min(max(Int32((v / 5.0).rounded()) * 5, -limit), limit)
        }
        var sum = snapped[0] + snapped[1] + snapped[2]
        var guardCount = 0
        while sum != 0 && guardCount < 16 {
            guardCount += 1
            let step: Int32 = sum > 0 ? -5 : 5
            var bestIdx = -1
            var bestScore = -Double.infinity
            for i in 0..<3 {
                let candidate = snapped[i] + step
                if candidate < -limit || candidate > limit { continue }
                let residual = Double(snapped[i]) - raw[i]
                let score = (step < 0) ? residual : -residual
                if score > bestScore {
                    bestScore = score
                    bestIdx = i
                }
            }
            guard bestIdx >= 0 else { break }
            snapped[bestIdx] += step
            sum += step
        }
        return (snapped[0], snapped[1], snapped[2])
    }

    private nonisolated static func adjustFromResult(
        _ grade: AutoGrade.Result,
        preserving base: Adjust,
        labLook: LabLookKind
    ) -> Adjust {
        Adjust(
            red: clamp500(grade.red),
            green: clamp500(grade.green),
            blue: clamp500(grade.blue),
            brightness: clamp500(grade.brightness),
            contrast: clamp500(grade.contrast),
            sharpness: base.sharpness,
            saturation: clampSat(grade.saturation),
            tone: base.tone,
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

    private nonisolated static func resultFromAdjust(_ adj: Adjust) -> AutoGrade.Result {
        AutoGrade.Result(
            red: adj.red,
            green: adj.green,
            blue: adj.blue,
            brightness: adj.brightness,
            contrast: adj.contrast,
            saturation: adj.saturation,
            lights: adj.lights,
            darks: adj.darks,
            whites: adj.whites,
            blacks: adj.blacks,
            highlightRed: adj.highlightRed,
            highlightGreen: adj.highlightGreen,
            highlightBlue: adj.highlightBlue,
            shadowRed: adj.shadowRed,
            shadowGreen: adj.shadowGreen,
            shadowBlue: adj.shadowBlue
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
