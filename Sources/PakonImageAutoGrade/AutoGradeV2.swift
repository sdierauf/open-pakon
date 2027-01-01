import Foundation
import simd
import PakonImageCore
@_exported import PakonImageContracts

extension AutoGrade {
    /// Input frame descriptor for `AutoGrade.solveV2`.
    public struct FrameInputV2: Sendable {
        public var index: Int
        public var stats: FrameStats
        public var image: ImageU8?
        public var semantic: SemanticFrameContext?
        public var postPfdRpd: ImageF32?
        /// Optional zero-centered RPD color offset that per-frame SBA applied relative to the roll
        /// median (`col_i - rollColour`) when roll color lock is off. Lets `RollSessionGraph` and
        /// `AutoGradeV2` cluster in SBA-invariant roll space and avoid SBA double-cooling.
        public var sbaColorDeltaRPD: SIMD3<Float>?

        public init(
            index: Int, stats: FrameStats, image: ImageU8? = nil,
            semantic: SemanticFrameContext? = nil, postPfdRpd: ImageF32? = nil,
            sbaColorDeltaRPD: SIMD3<Float>? = nil
        ) {
            self.index = index; self.stats = stats; self.image = image
            self.semantic = semantic; self.postPfdRpd = postPfdRpd
            self.sbaColorDeltaRPD = sbaColorDeltaRPD
        }
    }

    public static func solveV2(
        images: [(index: Int, image: ImageU8, semantic: SemanticFrameContext?)],
        options: SolveOptions = SolveOptions()
    ) -> SolveOutputV2 {
        solveV2(frames: images.map {
            FrameInputV2(index: $0.index, stats: analyze(image: $0.image), image: $0.image, semantic: $0.semantic)
        }, options: options)
    }

    public static func solveV2(
        frames: [(index: Int, stats: FrameStats)],
        options: SolveOptions = SolveOptions()
    ) -> SolveOutputV2 {
        solveV2(frames: frames.map { FrameInputV2(index: $0.index, stats: $0.stats) }, options: options)
    }

    public static func buildSessionSummary(
        frames: [FrameInputV2],
        options: SolveOptions = SolveOptions()
    ) -> AutoGradeSessionSummary {
        guard !frames.isEmpty else { return AutoGradeSessionSummary(sessions: []) }
        let physics = FilmPhysics.analyze(
            input: options.filmPhysics, stats: frames.first?.stats,
            isGrey: options.isGrey, isSlide: options.isSlide
        )
        let effectiveGrey = options.isGrey || physics.emulsionClass == .bwNegative
        let effectiveSlide = options.isSlide || physics.emulsionClass == .reversalSlide
        let engineKind = options.filmPhysics?.engineKind ?? .psi3premium
        let printLut = options.filmPhysics?.printLut ?? .kodak
        let usesModernRpd = (!effectiveGrey && !effectiveSlide && engineKind.usesRpdTable && printLut == .modern)
        let ccBaseTable: Table3D? = usesModernRpd
            ? (try? ResourceTableCache.shared.rpdTable(for: engineKind, printLut: .kodak))
            : nil
        let nodes = frames.map { f in
            let illum: ColorConstancy.IlluminantEstimate
            if effectiveGrey {
                illum = ColorConstancy.IlluminantEstimate(cctKelvin: 5500, tintDuv: 0, confidence: 1.0)
            } else {
                let rawIllum = estimateRawIlluminant(for: f, baseRpdTable: ccBaseTable)
                illum = shiftIlluminantToRollSpace(rawIllum, sbaColorDeltaRPD: f.sbaColorDeltaRPD)
            }
            let ev = FilmPhysics.estimateEVShift(stats: f.stats, targetMidLuma: 139)
            return RollSessionGraph.FrameNode(index: f.index, stats: f.stats, illuminant: illum, evShift: ev, semantic: f.semantic)
        }
        return RollSessionGraph.cluster(
            nodes: nodes, isGrey: effectiveGrey, enabled: options.useSessionGraph,
            anchorFrameIndices: options.anchorFrameIndices
        ).summary
    }

    /// Measure, estimate neutral balance, pool roll context, build profile targets, and fit the grade.
    public static func solveV2(
        frames: [FrameInputV2],
        options: SolveOptions = SolveOptions()
    ) -> SolveOutputV2 {
        solveV2(frames: frames, options: options, shadowOpennessOverride: nil)
    }

    static func solveV2(
        frames: [FrameInputV2], options: SolveOptions, shadowOpennessOverride: Double?
    ) -> SolveOutputV2 {
        guard !frames.isEmpty else { return SolveOutputV2() }
        let n = frames.count
        let mood = options.moodMode, scope = options.scope
        let basePhysics = FilmPhysics.analyze(
            input: options.filmPhysics, stats: frames[0].stats,
            isGrey: options.isGrey, isSlide: options.isSlide
        )
        let effectiveGrey = options.isGrey || basePhysics.emulsionClass == .bwNegative
        let effectiveSlide = options.isSlide || basePhysics.emulsionClass == .reversalSlide
        let bwMod = bwGradeParameters(options.bwGrade, isGrey: effectiveGrey)

        let engineKind = options.filmPhysics?.engineKind ?? .psi3premium
        let printLut = options.filmPhysics?.printLut ?? .kodak
        let isFrontier = (engineKind == .frontier && !effectiveGrey && !effectiveSlide)
        let usesModernRpd = (!effectiveGrey && !effectiveSlide && engineKind.usesRpdTable && printLut == .modern)
        // Soft-shoulder Modern LUT safely holds a cleaner luminous white point (239) and airy
        // midtone density (142) without blowing out backlit sun flares or hitting Kodak's hard clip wall.
        let p = usesModernRpd
            ? PrintProfile(
                blackPoint: 3.5, shadowOpenness: 0.0, midtoneBrightness: 142.0, midtoneContrast: 15,
                highlightRolloff: 10.0, whitePoint: 239.0, warmth: 8.0 / 14.0, chroma: 0.190, skinWarmth: 0.10
            )
            : defaultProfile
        // PSI 2.4 C-41 renders through CMM + EBP (framePostPfdRpd is nil), and Frontier renders through
        // Fuji's own FDIA tables, so only load an RPD table for PSI 3 / PSI 3 Premium color-negative rolls.
        let activeRpdTable: Table3D? = (!effectiveGrey && !effectiveSlide && engineKind.usesRpdTable)
            ? (try? ResourceTableCache.shared.rpdTable(for: engineKind, printLut: printLut))
            : nil
        let activeRpdClipKnee: Float = activeRpdTable.map(PrintLutBuilder.rpdClipKnee(for:)) ?? 2300.0

        // 1. Measure & Analyze
        // When grading with the creative Modern LUT, run ColorConstancy on the pre-Stage-B OEM base
        // RPD table rendering so Modern's warm-orange / alpine-blue separation never biases WB
        // into fighting the print look (falling back cleanly to `f.image` when `postPfdRpd` is nil).
        let ccBaseTable: Table3D? = usesModernRpd
            ? (try? ResourceTableCache.shared.rpdTable(for: engineKind, printLut: .kodak))
            : nil
        let sbaLogs: [SIMD3<Double>] = frames.map { effectiveGrey ? .zero : sbaDeltaToLogCast($0.sbaColorDeltaRPD) }
        let illuminants: [ColorConstancy.IlluminantEstimate] = frames.indices.map { i in
            let f = frames[i]
            if effectiveGrey { return ColorConstancy.IlluminantEstimate(cctKelvin: 5500, tintDuv: 0, confidence: 1.0) }
            let raw = estimateRawIlluminant(for: f, baseRpdTable: ccBaseTable)
            return shiftIlluminantToRollSpace(raw, sbaColorDeltaRPD: f.sbaColorDeltaRPD)
        }
        let evShifts = frames.map { FilmPhysics.estimateEVShift(stats: $0.stats, targetMidLuma: 139) }
        let rawScenes = frames.map { analyzeScene($0.stats, semantic: $0.semantic, image: $0.image) }
        let nodes = (0..<n).map {
            RollSessionGraph.FrameNode(index: frames[$0].index, stats: frames[$0].stats, illuminant: illuminants[$0], evShift: evShifts[$0], semantic: frames[$0].semantic)
        }
        let graph = RollSessionGraph.cluster(
            nodes: nodes, isGrey: effectiveGrey, enabled: options.useSessionGraph,
            anchorFrameIndices: options.anchorFrameIndices
        )
        let scenes = poolSceneProfiles(rawScenes, sessionAssignments: graph.sessionAssignments, frameIndices: frames.map(\.index))

        // Pool exposure-normalized analytical seeds before fitting color-negative grades.
        // Strong scene keys keep their own exposure intent.
        // Fit scanner sliders at the neutral toe. The rendered toe is the sole
        // response to the color profile's shadow-openness control.
        let tones = frames.indices.map {
            PrintTone(stats: frames[$0].stats, scene: scenes[$0], profile: p,
                      shadowOpenness: effectiveGrey || options.isSlide ? nil : 0)
        }
        let positions = Dictionary(uniqueKeysWithValues: frames.indices.map { (frames[$0].index, $0) })
        var sessionBrightness: [Int: Double] = [:]
        if !effectiveGrey && options.useSessionGraph && (scope == .all || scope == .toneOnly) {
            for session in graph.sessions where session.frameIndices.count >= 2 {
                let members = session.frameIndices.compactMap { positions[$0] }
                let pooled = weightedMedian(members.map {
                    (Double(tones[$0].initial.brightness) + evShifts[$0] * 120,
                     max(0.2, illuminants[$0].confidence))
                })
                for i in members {
                    let scene = scenes[i]
                    guard max(scene.backlitWeight, scene.highKeyWeight, scene.lowKeyWeight) < 0.55 else { continue }
                    let own = Double(tones[i].initial.brightness)
                    sessionBrightness[i] = min(10, max(-10, 0.2 * (pooled - evShifts[i] * 120 - own)))
                }
            }
        }

        var outResults: [Int: AutoGradeResultV2] = [:]
        outResults.reserveCapacity(n)
        var contrastRangeByFrame: [Int: ClosedRange<Int32>] = [:]
        var allDeltaEs: [Double] = [], allCCTs: [Double] = []
        var maxAging = basePhysics.agingScore, maxAgingPhysics = basePhysics, skinFrameCount = 0

        // Pass 1: Solve pre-saturation WB, crossover, and tone for every frame so we can
        // compute one roll-wide ideal saturation before post-saturation tone polish and shadow toe.
        struct PendingClosedLoopFrame {
            let pos: Int
            let frame: FrameInputV2
            let scene: SceneProfile
            let illum: ColorConstancy.IlluminantEstimate
            let physics: FilmPhysics.FilmPhysicsProfile
            let evShift: Double
            let sessionID: Int
            let hasSkin: Bool
            let isTrueFog: Bool
            let samples: [ClosedLoopSolver.SamplePixel]
            let target: ClosedLoopSolver.TargetSpec
            let preState: ClosedLoopSolver.PreSaturationState
        }

        var pendingCL: [PendingClosedLoopFrame] = []
        if options.useClosedLoop { pendingCL.reserveCapacity(n) }

        for i in 0..<n {
            let f = frames[i], s = f.stats, sc = scenes[i], illum = illuminants[i], ev = evShifts[i]
            let sid = graph.sessionAssignments[f.index] ?? 0
            let sessionSize = graph.sessions.first(where: { $0.sessionID == sid })?.frameIndices.count ?? 1
            let framePhysics = FilmPhysics.analyze(
                input: options.filmPhysics, stats: s,
                isGrey: effectiveGrey, isSlide: options.isSlide
            )
            if framePhysics.agingScore > maxAging { maxAging = framePhysics.agingScore; maxAgingPhysics = framePhysics }

            let hasSkin: Bool = effectiveGrey ? false : (f.semantic.map { $0.hasFaces && $0.skinFraction >= 0.005 }
                ?? (illum.skinExcludedFraction >= 0.10 && illum.skinExcludedFraction <= 0.42))
            if hasSkin { skinFrameCount += 1 }
            let hasFaces = (f.semantic?.hasFaces == true) && (f.semantic?.skinFraction ?? 0) >= 0.015

            // 2. Balance (WB + Crossover) & 3. Profile (PrintTone)
            let bal = computeBalance(
                stats: s, illum: illum, physics: framePhysics, profile: p,
                sessionCast: graph.pooledCastBySession[sid] ?? illum.logCast,
                sessionHiRes: graph.pooledHighlightResBySession[sid] ?? .zero,
                sessionShRes: graph.pooledShadowResBySession[sid] ?? .zero,
                sessionSize: sessionSize, mood: mood,
                effectiveGrey: effectiveGrey,
                sbaLogDelta: sbaLogs[i],
                cleanCoolCast: usesModernRpd
            )
            let printTone = tones[i]
            let sessionBias = sessionBrightness[i] ?? 0
            var warmStart = printTone.initial
            if effectiveGrey {
                warmStart.contrast = snapTo5(Double(warmStart.contrast) * bwMod.contrastScale + bwMod.contrastOffset, range: -80...260)
                warmStart.brightness = snapTo5(Double(warmStart.brightness) + bwMod.brightnessOffset, range: -200...240)
                warmStart.whites = snapTo5(Double(warmStart.whites) + bwMod.whitesOffset, deadzone: 6.0, range: -200...180)
                warmStart.blacks = snapTo5(Double(warmStart.blacks) + bwMod.blacksOffset, deadzone: 6.0, range: -200...160)
            } else if isFrontier {
                (warmStart.red, warmStart.green, warmStart.blue) = AutoGrade.zeroSumQuantize(
                    Double(bal.wbRGB.0) / 0.52,
                    Double(bal.wbRGB.1) / 0.52,
                    Double(bal.wbRGB.2) / 0.52,
                    limit: 420,
                    step: 5
                )
                warmStart.brightness = snapTo5((Double(warmStart.brightness) + sessionBias) / 0.52, range: -250...300)
                warmStart.lights = 0
                warmStart.darks = 0
                warmStart.whites = 0
                warmStart.blacks = 0
                warmStart.highlightRed = 0
                warmStart.highlightGreen = 0
                warmStart.highlightBlue = 0
                warmStart.shadowRed = 0
                warmStart.shadowGreen = 0
                warmStart.shadowBlue = 0
            } else {
                (warmStart.red, warmStart.green, warmStart.blue) = bal.wbRGB
                (warmStart.highlightRed, warmStart.highlightGreen, warmStart.highlightBlue) = bal.hiRGB
                (warmStart.shadowRed, warmStart.shadowGreen, warmStart.shadowBlue) = bal.shRGB
                warmStart.brightness = snapTo5(Double(warmStart.brightness) + sessionBias, range: -130...155)
            }

            // 4. Validate (ClosedLoopSolver — Pass 1 pre-saturation)
            if options.useClosedLoop {
                let samples = f.image.map {
                    ClosedLoopSolver.samplePixels(from: $0, postPfdRpd: f.postPfdRpd, semantic: f.semantic, maxSamples: 144)
                } ?? ClosedLoopSolver.samplePixels(fromStats: s)

                var midL = printTone.mid, whtL = printTone.white, blkL = printTone.black
                var hiL = printTone.high, shL = printTone.shadow
                if !effectiveGrey {
                    let midCode = printTone.curve.evaluateCode(s.y50)
                    midL += PrintTone.lightness(min(255, max(0, midCode + sessionBias * 0.5))) - PrintTone.lightness(midCode)
                } else {
                    midL = min(max(midL + Float(bwMod.midOffset / 255.0), 0.12), 0.90)
                    whtL = min(max(whtL + Float(bwMod.whiteOffset / 255.0), 0.78), 0.985)
                    blkL = min(max(blkL + Float(bwMod.blackOffset / 255.0), 0.012), 0.25)
                }
                var targetGlobalAB = bal.targetGlobalAB
                var targetHiAB: SIMD2<Float> = isFrontier ? .zero : bal.targetHiAB
                var targetShAB: SIMD2<Float> = isFrontier ? .zero : bal.targetShAB
                var flavorContrastRange: ClosedRange<Int32> = effectiveGrey ? -60...240 : -60...110
                var preferredContrast: Int32? = effectiveGrey ? nil : p.midtoneContrast
                let isTrueFog = s.c85 < 0.14 && s.brightNeutralFrac >= 0.20
                var baseC85: Float, prefSat: Int32, minSat: Int32, maxSat: Int32
                if mood == .exactMatch {
                    baseC85 = Float(max(0.08, s.c85 * 0.35)); prefSat = 0; minSat = 0; maxSat = 1
                } else {
                    baseC85 = min(max(Float(p.chroma) + Float(framePhysics.saturationPriorOffset * 0.025), 0.10), 0.22)
                    // With gamut-safe hybrid RPD dye + Oklab saturation, flat/muted frames can safely push
                    // up to +4/+5 while true fog stays restrained (<= +1) and vivid scenes are bounded by C85/gamut.
                    maxSat = isTrueFog ? 1 : 5
                    minSat = -1
                    let styleSat = p.saturationSeed
                    let rawPref = s.c85 > 0.34 ? min(1, styleSat) : (s.c85 > 0.24 ? min(2, styleSat) : styleSat)
                    prefSat = min(max(rawPref + Int32(framePhysics.saturationPriorOffset.rounded()), minSat), maxSat)
                }
                if isFrontier {
                    let satRange = Adjust.frontierSaturationRange
                    prefSat = min(max(prefSat, satRange.lowerBound), satRange.upperBound)
                    minSat = min(max(minSat, satRange.lowerBound), satRange.upperBound)
                    maxSat = min(max(maxSat, satRange.lowerBound), satRange.upperBound)
                }

                if let tb = options.tasteBias {
                    if scope == .all || scope == .toneOnly {
                        midL = min(max(midL + Float(tb.brightnessOffset / 1200.0), 0.22), 0.88)
                        if !isFrontier {
                            hiL = min(max(hiL + Float(tb.lightsOffset / 1400.0), 0.62), 0.96)
                            shL = min(max(shL + Float(tb.darksOffset / 1400.0), 0.06), 0.55)
                            whtL = min(max(whtL + Float(tb.whitesOffset / 1600.0), 0.72), 0.98)
                            blkL = min(max(blkL + Float(tb.blacksOffset / 1600.0), 0.015), s.darkFrac >= 0.22 ? max(blkL, 0.035) : 0.25)
                        }
                        if tb.contrastOffset != 0 {
                            let shifted = min(max(Int32((Double(preferredContrast ?? 0) + tb.contrastOffset).rounded()), -180), 260)
                            preferredContrast = shifted
                            flavorContrastRange = max(-180, min(flavorContrastRange.lowerBound, shifted))...min(260, max(flavorContrastRange.upperBound, shifted))
                        }
                    }
                    func fold(_ r: Double, _ g: Double, _ b: Double, scale: Double, base: Double, into t: inout SIMD2<Float>) {
                        let m = (r + g + b) / 3.0
                        let v = SIMD3<Double>((r - m) / scale, (g - m) / scale, (b - m) / scale)
                        if simd_length(v) > 1e-9 { t += logCastToOklabShift(v, base: base) }
                    }
                    if !effectiveGrey && (scope == .all || scope == .colorOnly || scope == .wbOnly) {
                        fold(tb.redOffset, tb.greenOffset, tb.blueOffset, scale: 1100.0, base: 0.184, into: &targetGlobalAB)
                    }
                    if !effectiveGrey && !isFrontier && (scope == .all || scope == .colorOnly || scope == .crossoverOnly) {
                        fold(tb.highlightRedOffset, tb.highlightGreenOffset, tb.highlightBlueOffset, scale: 2100.0, base: 0.604, into: &targetHiAB)
                        fold(tb.shadowRedOffset, tb.shadowGreenOffset, tb.shadowBlueOffset, scale: 1860.0, base: 0.0467, into: &targetShAB)
                    }
                    if !effectiveGrey && (scope == .all || scope == .colorOnly) && tb.saturationOffset != 0 {
                        let satRange = isFrontier ? Adjust.frontierSaturationRange : Adjust.saturationRange
                        let satLo = satRange.lowerBound
                        let satHi = satRange.upperBound
                        let shifted = min(max(Int32((Double(prefSat) + tb.saturationOffset).rounded()), satLo), satHi)
                        prefSat = shifted; minSat = max(satLo, min(minSat, shifted))
                        maxSat = tb.saturationOffset < 0 ? max(satLo, min(maxSat, shifted)) : min(satHi, max(maxSat, shifted))
                        baseC85 = min(max(baseC85 + Float(tb.saturationOffset * 0.025), 0.02), 0.32)
                    }
                }
                shL = max(shL, blkL); midL = max(midL, shL); hiL = max(hiL, midL); whtL = max(whtL, hiL)
                contrastRangeByFrame[f.index] = flavorContrastRange

                let maxDarkLift = framePhysics.maxSafeShadowLift
                let darksUpper: Int32 = hasFaces ? 45 : (s.darkFrac >= 0.22 ? 20 : 30)
                let target = ClosedLoopSolver.TargetSpec(
                    targetMidL: midL, targetWhiteL: whtL, targetBlackL: blkL, targetHighL: hiL, targetShadowL: shL,
                    targetNeutralShiftAB: effectiveGrey ? .zero : targetGlobalAB,
                    targetHighlightShiftAB: effectiveGrey ? .zero : targetHiAB,
                    targetShadowShiftAB: effectiveGrey ? .zero : targetShAB,
                    targetChroma85: effectiveGrey ? 0.0 : baseC85,
                    preferredSaturation: effectiveGrey ? 0 : prefSat,
                    minSaturation: effectiveGrey ? 0 : minSat, maxSaturation: effectiveGrey ? 0 : maxSat,
                    preferredSkinHueRadians: Oklab.preferredSkinHueRadians + (hasSkin ? Float(p.skinWarmth) * 0.15 : 0),
                    protectSkin: hasSkin, isGrey: effectiveGrey, scope: scope, moodMode: mood,
                    wbConfidence: Float(illum.confidence), highlightConfidence: Float(illum.highlightConfidence),
                    shadowConfidence: Float(illum.shadowConfidence),
                    contrastRegularization: Float(1.0 / max(framePhysics.contrastPriorScale, 0.7)),
                    contrastRange: flavorContrastRange,
                    lightsRange: effectiveGrey ? -220...180 : (usesModernRpd ? -95...120 : -95...45),
                    darksRange: effectiveGrey ? -180...maxDarkLift : -25...min(darksUpper, maxDarkLift),
                    whitesRange: effectiveGrey ? -200...180 : (usesModernRpd ? -100...120 : -100...55),
                    blacksRange: effectiveGrey ? -200...160 : (usesModernRpd ? -115...0 : -85...0),
                    shadowCrossLimit: 25, maxShadowGreen: bal.maxShadowGreen,
                    maxToneDeltaFromInitial: effectiveGrey ? 75 : (isFrontier ? 180 : (usesModernRpd ? 130 : 95)),
                    preferredContrast: preferredContrast,
                    subjectMinL: hasFaces ? 0.42 : 0.0,
                    toeSeparationScale: printTone.toeSeparationScale,
                    shadowSeparationScale: printTone.shadowSeparationScale,
                    targetUpperMidL: printTone.upperMid,
                    rpdTable: activeRpdTable,
                    rpdClipKnee: activeRpdClipKnee,
                    globalOnly: isFrontier,
                    rpdGain: isFrontier ? 0.52 : 1.0,
                    saturationStepScale: isFrontier ? 2.0 : 1.0
                )
                let pre = ClosedLoopSolver.solvePreSaturation(samples: samples, initial: warmStart, target: target)
                pendingCL.append(PendingClosedLoopFrame(
                    pos: i, frame: f, scene: sc, illum: illum, physics: framePhysics,
                    evShift: ev, sessionID: sid, hasSkin: hasSkin, isTrueFog: isTrueFog,
                    samples: samples, target: target, preState: pre
                ))
            } else {
                var finalResult = ClosedLoopSolver.applyTasteBiasAndClamp(
                    warmStart, bias: options.tasteBias, scope: scope, isGrey: effectiveGrey, globalOnly: isFrontier
                )
                let crossoverCorrected = finalResult.highlightRed != 0 || finalResult.highlightGreen != 0 || finalResult.highlightBlue != 0
                    || finalResult.shadowRed != 0 || finalResult.shadowGreen != 0 || finalResult.shadowBlue != 0
                if !effectiveGrey && !options.isSlide && !isFrontier && mood != .exactMatch
                    && (scope == .all || scope == .toneOnly), let image = f.image {
                    let requested = shadowOpennessOverride.flatMap { $0.isFinite ? $0 : nil } ?? p.shadowOpenness
                    let openness = min(max(requested, 0), 20)
                    let noiseDamping = 1 - 0.45 * framePhysics.thinNegativeNoiseFloor
                    let sceneDamping = 1 - 0.30 * max(sc.backlitWeight, sc.lowKeyWeight)
                    let lift = Float(max(0, openness - 7) * 0.65 * noiseDamping * sceneDamping)
                    finalResult.shadowToe = ClosedLoopSolver.fitShadowToe(
                        image: image, postPfdRpd: f.postPfdRpd, result: finalResult,
                        lift: lift, rpdTable: activeRpdTable
                    )
                }
                if !effectiveGrey { allCCTs.append(illum.cctKelvin) }
                outResults[f.index] = AutoGradeResultV2(
                    result: finalResult,
                    diagnosis: buildFrameDiagnosis(
                        result: finalResult, scene: sc, illuminant: illum, physics: framePhysics,
                        evShift: ev, sessionID: sid, mood: mood, scope: scope, bwGrade: options.bwGrade,
                        isGrey: effectiveGrey, skinProtected: hasSkin, crossoverCorrected: crossoverCorrected,
                        residualDeltaE: nil, semantic: f.semantic
                    )
                )
            }
        }

        // Pass 2 (Closed-Loop): Choose ONE ideal saturation for the entire roll so every frame
        // on the same film emulsion shares identical color richness without frame-to-frame shifts,
        // then polish post-saturation tone and shadow toe per frame.
        if !pendingCL.isEmpty {
            let allowSat = !effectiveGrey && (scope == .all || scope == .colorOnly)
            let rollSat: Int32
            if allowSat {
                let satInputs = pendingCL.map {
                    ClosedLoopSolver.RollSaturationInput(
                        samples: $0.samples,
                        baseResult: $0.preState.result,
                        target: $0.target,
                        isTrueFog: $0.isTrueFog
                    )
                }
                rollSat = ClosedLoopSolver.selectRollOptimalSaturation(frames: satInputs)
            } else {
                rollSat = 0
            }

            for item in pendingCL {
                let sol = ClosedLoopSolver.finalizeWithSaturation(
                    item.preState,
                    saturation: rollSat,
                    samples: item.samples,
                    target: item.target,
                    tasteBias: nil
                )
                var finalResult = sol.result
                allDeltaEs.append(sol.residualDeltaE)

                if !effectiveGrey && !options.isSlide && !isFrontier && mood != .exactMatch
                    && (scope == .all || scope == .toneOnly), let image = item.frame.image {
                    let requested = shadowOpennessOverride.flatMap { $0.isFinite ? $0 : nil } ?? p.shadowOpenness
                    let openness = min(max(requested, 0), 20)
                    let noiseDamping = 1 - 0.45 * item.physics.thinNegativeNoiseFloor
                    let sceneDamping = 1 - 0.30 * max(item.scene.backlitWeight, item.scene.lowKeyWeight)
                    let lift = Float(max(0, openness - 7) * 0.65 * noiseDamping * sceneDamping)
                    finalResult.shadowToe = ClosedLoopSolver.fitShadowToe(
                        image: image, postPfdRpd: item.frame.postPfdRpd, result: finalResult,
                        lift: lift, rpdTable: activeRpdTable
                    )
                }

                if !effectiveGrey { allCCTs.append(item.illum.cctKelvin) }
                outResults[item.frame.index] = AutoGradeResultV2(
                    result: finalResult,
                    diagnosis: buildFrameDiagnosis(
                        result: finalResult, scene: item.scene, illuminant: item.illum, physics: item.physics,
                        evShift: item.evShift, sessionID: item.sessionID, mood: mood, scope: scope, bwGrade: options.bwGrade,
                        isGrey: effectiveGrey, skinProtected: sol.skinProtected, crossoverCorrected: sol.crossoverCorrected,
                        residualDeltaE: sol.residualDeltaE, semantic: item.frame.semantic
                    )
                )
            }
        }

        // Preserve the existing non-color fallback behavior.
        if effectiveGrey && options.useSessionGraph && (scope == .all || scope == .toneOnly) {
            let posByIdx = Dictionary(uniqueKeysWithValues: frames.enumerated().map { ($0.element.index, $0.offset) })
            let fallbackRange: ClosedRange<Int32> = -60...240
            for session in graph.sessions where session.frameIndices.count >= 2 {
                let ids = session.frameIndices.filter { outResults[$0] != nil && posByIdx[$0] != nil }
                guard ids.count >= 2 else { continue }
                let medC = weightedMedian(ids.map { (Double(outResults[$0]!.result.contrast), max(0.2, illuminants[posByIdx[$0]!].confidence)) })
                let medBaseBr = weightedMedian(ids.map {
                    (Double(outResults[$0]!.result.brightness) + evShifts[posByIdx[$0]!] * 120.0, max(0.2, illuminants[posByIdx[$0]!].confidence))
                })
                for idx in ids {
                    let pos = posByIdx[idx]!, sc = scenes[pos]
                    guard max(sc.backlitWeight, max(sc.highKeyWeight, sc.lowKeyWeight)) < 0.55, var entry = outResults[idx] else { continue }
                    entry.result.contrast = snapTo5(0.75 * Double(entry.result.contrast) + 0.25 * medC, deadzone: 0, range: contrastRangeByFrame[idx] ?? fallbackRange)
                    entry.result.brightness = snapTo5(0.80 * Double(entry.result.brightness) + 0.20 * (medBaseBr - evShifts[pos] * 120.0), deadzone: 0, range: -260...260)
                    outResults[idx] = entry
                }
            }
        }

        let medEV = median(evShifts), sessionCount = graph.sessions.count
        let medCCT: Double? = (effectiveGrey || allCCTs.isEmpty) ? nil : median(allCCTs)
        let meanDE: Double? = allDeltaEs.isEmpty ? nil : allDeltaEs.reduce(0, +) / Double(allDeltaEs.count)
        let rollSummaryText = effectiveGrey
            ? "B&W \(options.bwGrade.shortName) · \(n) frames across \(sessionCount) \(sessionCount == 1 ? "session" : "sessions")"
            : "Auto (\(mood.displayName)) · \(n) frames, \(sessionCount) \(sessionCount == 1 ? "session" : "sessions")" + (medCCT.map { " · ~\(Int(($0 / 50.0).rounded()) * 50)K" } ?? "")
        var rollTags = [mood.displayName]
        if maxAging >= 0.35 { rollTags.append("Aged Base") }
        if skinFrameCount > 0 { rollTags.append("\(skinFrameCount) Portraits") }
        if options.useClosedLoop { rollTags.append("Closed-Loop") }

        let rollDiag = AutoGradeDiagnosis(
            summary: rollSummaryText, exposureNote: formatExposureNote(ev: medEV),
            illuminantNote: medCCT.map { "Median CCT ~\(Int(($0 / 50.0).rounded()) * 50)K across \(sessionCount) lighting \(sessionCount == 1 ? "session" : "sessions")" },
            crossoverNote: nil,
            skinNote: skinFrameCount > 0 ? "Skin hue protection active on \(skinFrameCount)/\(n) frames" : nil,
            stockNote: maxAgingPhysics.stockLabel + (maxAgingPhysics.baseFogNote.map { " · \($0)" } ?? ""),
            detailLines: graph.sessions.map { "\($0.label) (\($0.frameIndices.count) frames)" }, tags: rollTags,
            confidence: allCCTs.isEmpty ? 0.8 : illuminants.reduce(0) { $0 + $1.confidence } / Double(max(n, 1)),
            sessionID: nil, estimatedEVShift: medEV, estimatedCCTKelvin: medCCT,
            skinProtected: skinFrameCount > 0, filmAgingScore: maxAging,
            crossoverCorrected: outResults.values.contains { $0.diagnosis.crossoverCorrected },
            closedLoopResidualDeltaE: meanDE
        )
        let directorNotes = sessionCount > 1
            ? "Detected \(sessionCount) lighting sessions: " + graph.sessions.map(\.label).joined(separator: ", ") : nil
        return SolveOutputV2(results: outResults, sessionAssignments: graph.sessionAssignments, rollSummary: rollDiag, labDirectorNotes: directorNotes, sessionSummary: graph.summary)
    }

    // MARK: - Balance Helper

    private struct BalanceSeed {
        var wbRGB: (Int32, Int32, Int32) = (0, 0, 0)
        var hiRGB: (Int32, Int32, Int32) = (0, 0, 0)
        var shRGB: (Int32, Int32, Int32) = (0, 0, 0)
        var targetGlobalAB: SIMD2<Float> = .zero
        var targetHiAB: SIMD2<Float> = .zero
        var targetShAB: SIMD2<Float> = .zero
        var maxShadowGreen: Int32 = 5
    }

    /// Converts a zero-centered per-frame SBA RPD color delta (`col_i - rollColour`) to gamma-log10 cast units.
    /// Matches `Adjust.offsets` (`wbRGB * 4096/4000`) and `wbRGB = -adapted * 1100.0` (`1100 * 1.024 = 1126.4`).
    private static func sbaDeltaToLogCast(_ deltaRPD: SIMD3<Float>?) -> SIMD3<Double> {
        guard let d = deltaRPD, d.x.isFinite && d.y.isFinite && d.z.isFinite else { return .zero }
        let v = SIMD3<Double>(Double(d.x), Double(d.y), Double(d.z))
        let z = v - (v.x + v.y + v.z) / 3.0
        let scale = 1.0 / (1100.0 * (4096.0 / 4000.0))
        let scaled = z * scale
        // Guard against pathological blank/leader spikes while covering realistic SBA shifts (±225 RPD).
        let clamped = SIMD3<Double>(
            min(max(scaled.x, -0.20), 0.20),
            min(max(scaled.y, -0.20), 0.20),
            min(max(scaled.z, -0.20), 0.20)
        )
        return clamped - (clamped.x + clamped.y + clamped.z) / 3.0
    }

    private static func shiftIlluminantToRollSpace(
        _ illum: ColorConstancy.IlluminantEstimate,
        sbaColorDeltaRPD: SIMD3<Float>?
    ) -> ColorConstancy.IlluminantEstimate {
        let sbaLog = sbaDeltaToLogCast(sbaColorDeltaRPD)
        guard simd_length(sbaLog) > 1e-7 else { return illum }
        var out = illum
        let rollLog = illum.logCast - sbaLog
        let zRoll = rollLog - (rollLog.x + rollLog.y + rollLog.z) / 3.0
        out.logCastR = zRoll.x
        out.logCastG = zRoll.y
        out.logCastB = zRoll.z
        if illum.highlightConfidence > 0 {
            out.highlightCast = illum.highlightCast - sbaLog
        }
        if illum.shadowConfidence > 0 {
            out.shadowCast = illum.shadowCast - sbaLog
        }
        let linLog = zRoll * 2.2
        let linRGB = SIMD3<Float>(Float(pow(10.0, linLog.x)), Float(pow(10.0, linLog.y)), Float(pow(10.0, linLog.z)))
        out.illuminantRGB = linRGB
        out.cctKelvin = ColorConstancy.estimateCCTKelvin(fromLinearRGB: linRGB)
        out.tintDuv = ColorConstancy.estimateDuv(fromLinearRGB: linRGB)
        return out
    }

    /// Estimates raw preview illuminant, optionally projecting `postPfdRpd` through the neutral OEM
    /// RPD base table when `baseRpdTable` is provided so creative Stage B LUT boosts don't bias WB.
    private static func estimateRawIlluminant(
        for frame: FrameInputV2,
        baseRpdTable: Table3D?
    ) -> ColorConstancy.IlluminantEstimate {
        let dimsMatch: Bool = frame.image.map { img in
            guard let rpd = frame.postPfdRpd else { return false }
            return rpd.rows == img.rows && rpd.cols == img.cols
        } ?? true
        if let tbl = baseRpdTable, tbl.n >= 2, tbl.data4.count >= tbl.n * tbl.n * tbl.n,
           let rpd = frame.postPfdRpd, dimsMatch,
           rpd.rows >= 4, rpd.cols >= 4, rpd.channels >= 3,
           rpd.data.count >= rpd.rows * rpd.cols * rpd.channels {
            let rows = rpd.rows, cols = rpd.cols, ch = rpd.channels
            // Scale sampling stride dynamically for high-res inputs while preserving at least 4x4
            // output dimensions on skinny panoramic strips so ColorConstancy never bails out.
            let targetPixels = 100_000.0
            let rawStep = max(1, Int((Double(rows * cols) / targetPixels).squareRoot().rounded(.up)))
            let maxSafeStep = max(1, min(rows / 4, cols / 4))
            let step = min(rawStep, maxSafeStep)
            let outR = (rows + step - 1) / step
            let outC = (cols + step - 1) / step
            var out = ImageU8(rows: outR, cols: outC, channels: 3)
            let inv4095: Float = 1.0 / 4095.0
            let n = tbl.n
            rpd.data.withUnsafeBufferPointer { src in
                tbl.data4.withUnsafeBufferPointer { lutBuf in
                    guard let lutPtr = lutBuf.baseAddress else { return }
                    out.data.withUnsafeMutableBufferPointer { dst in
                        var dy = 0
                        var sy = 0
                        while sy < rows {
                            let sRow = sy * cols * ch
                            let dRow = dy * outC * 3
                            var dx = 0
                            var sx = 0
                            while sx < cols {
                                let sOff = sRow + sx * ch
                                let rRaw = src[sOff], gRaw = src[sOff + 1], bRaw = src[sOff + 2]
                                let r01: Float = rRaw.isFinite ? min(max(rRaw * inv4095, 0), 1) : 0
                                let g01: Float = gRaw.isFinite ? min(max(gRaw * inv4095, 0), 1) : 0
                                let b01: Float = bRaw.isFinite ? min(max(bRaw * inv4095, 0), 1) : 0
                                let s = Table3D.lookupTetra4(ptr: lutPtr, n: n, r01, g01, b01)
                                let dOff = dRow + dx * 3
                                dst[dOff] = UInt8(clamping: s.0.isFinite ? Int((min(max(s.0, 0), 1) * 255.0).rounded()) : 0)
                                dst[dOff + 1] = UInt8(clamping: s.1.isFinite ? Int((min(max(s.1, 0), 1) * 255.0).rounded()) : 0)
                                dst[dOff + 2] = UInt8(clamping: s.2.isFinite ? Int((min(max(s.2, 0), 1) * 255.0).rounded()) : 0)
                                sx += step; dx += 1
                            }
                            sy += step; dy += 1
                        }
                    }
                }
            }
            let baseStats = analyze(image: out)
            var est = ColorConstancy.estimate(image: out, stats: baseStats, semantic: frame.semantic)
            // Remove the OEM base table's small neutral-diagonal paper tint (e.g. Kodak's ~+2 sRGB
            // red diagonal bias) so the illuminant estimate aligns with Modern's strictly achromatic
            // neutral diagonal instead of introducing a subtle cyan-green offset.
            let mid = tbl.lookupTetra(0.40, 0.40, 0.40)
            let midLog = SIMD3<Double>(
                log10(max(Double(mid.0.isFinite ? mid.0 : 0.5), 1e-4)),
                log10(max(Double(mid.1.isFinite ? mid.1 : 0.5), 1e-4)),
                log10(max(Double(mid.2.isFinite ? mid.2 : 0.5), 1e-4))
            )
            let diagBias = midLog - (midLog.x + midLog.y + midLog.z) / 3.0
            let aligned = est.logCast - diagBias
            let zAligned = aligned - (aligned.x + aligned.y + aligned.z) / 3.0
            est.logCastR = zAligned.x
            est.logCastG = zAligned.y
            est.logCastB = zAligned.z
            if est.highlightConfidence > 0 {
                let hi = est.highlightCast - diagBias
                est.highlightCast = hi - (hi.x + hi.y + hi.z) / 3.0
            }
            if est.shadowConfidence > 0 {
                let sh = est.shadowCast - diagBias
                est.shadowCast = sh - (sh.x + sh.y + sh.z) / 3.0
            }
            let linLog = zAligned * 2.2
            let linRGB = SIMD3<Float>(Float(pow(10.0, linLog.x)), Float(pow(10.0, linLog.y)), Float(pow(10.0, linLog.z)))
            est.illuminantRGB = linRGB
            est.cctKelvin = ColorConstancy.estimateCCTKelvin(fromLinearRGB: linRGB)
            est.tintDuv = ColorConstancy.estimateDuv(fromLinearRGB: linRGB)
            return est
        }
        return frame.image.map { ColorConstancy.estimate(image: $0, stats: frame.stats, semantic: frame.semantic) }
            ?? ColorConstancy.estimate(from: frame.stats)
    }

    private static func computeBalance(
        stats s: FrameStats, illum: ColorConstancy.IlluminantEstimate,
        physics: FilmPhysics.FilmPhysicsProfile, profile p: PrintProfile,
        sessionCast: SIMD3<Double>, sessionHiRes: SIMD3<Double>, sessionShRes: SIMD3<Double>,
        sessionSize: Int, mood: MoodMode, effectiveGrey: Bool,
        sbaLogDelta: SIMD3<Double> = .zero,
        cleanCoolCast: Bool = false
    ) -> BalanceSeed {
        guard !effectiveGrey else { return BalanceSeed() }
        // Session-pooled cast with lighting-shift relaxation.
        // For singletons (`sessionSize == 1`), apply confidence damping `k` AFTER converting back to
        // preview space (`adaptedRoll + sbaLogDelta`) so neutral previews stay neutral in `.neutral`
        // mode instead of undoing `(1 - k)` of SBA with zero peer frames.
        let singletonConfDamp = 0.85 * (0.45 + 0.55 * illum.confidence)
        let blendedRawCast: SIMD3<Double>
        if sessionSize > 1 {
            let diff = max(abs(illum.logCastR - sessionCast.x), max(abs(illum.logCastG - sessionCast.y), abs(illum.logCastB - sessionCast.z)))
            let relax = min(0.70, max(0.0, (diff - 0.018) * 14.0))
            // Keep low-confidence subject-failure frames (`conf <= 0.30`) strongly pooled to the
            // session while allowing genuinely confident lighting shifts to relax cleanly.
            let confGate = min(1.0, max(0.0, (illum.confidence - 0.30) / 0.30))
            let poolW = min(0.84, max(0.15, 0.56 + (1.0 - illum.confidence) * 0.22 - relax * confGate))
            blendedRawCast = sessionCast * poolW + illum.logCast * (1.0 - poolW)
        } else {
            blendedRawCast = illum.logCast
        }

        // Tungsten-stock (~3200K) protection
        var balCast = blendedRawCast
        if (mood == .natural || mood == .preserveMood), physics.isTungstenBalanced, blendedRawCast.x > blendedRawCast.z {
            let linLog = (sessionSize > 1 ? blendedRawCast : blendedRawCast * singletonConfDamp) * 2.2
            let blendedCCT = ColorConstancy.estimateCCTKelvin(fromLinearRGB: SIMD3(Float(pow(10, linLog.x)), Float(pow(10, linLog.y)), Float(pow(10, linLog.z))))
            let effCCT = min(illum.cctKelvin, blendedCCT)
            let prox = 1.0 - min(max(abs(effCCT - (physics.recommendedCCTKelvin ?? 3200.0)) / 1600.0, 0.0), 1.0)
            let delta = (blendedRawCast.x - blendedRawCast.z) * 0.5 * (0.65 * prox)
            balCast = SIMD3(blendedRawCast.x - delta, blendedRawCast.y, blendedRawCast.z + delta)
        }
        var adaptedRoll = ColorConstancy.applyMoodAdaptation(logCast: balCast, moodMode: mood)
        // In Modern `.natural` mode, preserve warm tungsten/golden-hour mood (`0.72`) while
        // cleaning cool/cyan shade & UV casts more completely (`0.95`) so alpine scenes stay warm
        // and natural rather than leaving 28% cyan-blue residual.
        if cleanCoolCast, mood == .natural, balCast.x < balCast.z {
            let cctBasis = SIMD3<Double>(1.0 / 2.0.squareRoot(), 0.0, -1.0 / 2.0.squareRoot())
            let z = balCast - (balCast.x + balCast.y + balCast.z) / 3.0
            let extraCCT = simd_dot(z, cctBasis) * (0.95 - mood.cctAdaptationFactor)
            let adjusted = adaptedRoll + cctBasis * extraCCT
            adaptedRoll = adjusted - (adjusted.x + adjusted.y + adjusted.z) / 3.0
        }
        // Preview pixels already have `+sbaLogDelta` baked in from unlocked per-frame SBA.
        // Adding `+sbaLogDelta` maps the roll-space adaptation back into preview space so
        // AutoGrade avoids SBA double-cooling and cancels spurious single-frame SBA swings.
        let adaptedUnscaled = (mood == .exactMatch) ? adaptedRoll : (adaptedRoll + sbaLogDelta)
        let adapted = sessionSize > 1 ? adaptedUnscaled : (adaptedUnscaled * singletonConfDamp)

        let warmth = (mood == .exactMatch || mood == .neutral) ? 0
            : 14 * p.warmth * mood.cctAdaptationFactor
        let warmRGB = SIMD3(warmth, 0, -warmth)
        let moodCross = mood.tintAdaptationFactor

        // Highlight crossover (single frames compare to the frame's own cast so WB damping never invents crossover)
        let zoneRef = sessionSize > 1 ? blendedRawCast : illum.logCast
        let frameHiRes = (illum.highlightCast - zoneRef) * (0.65 * illum.highlightConfidence)
        let hasSesHi = max(abs(sessionHiRes.x), max(abs(sessionHiRes.y), abs(sessionHiRes.z))) > 1e-6
        let hiMeasured = (sessionSize > 1 && hasSesHi) ? (0.65 * sessionHiRes + 0.35 * frameHiRes) : frameHiRes
        let hiGain = 920.0, hasHiPrior = simd_length(physics.highlightCrossoverPrior) >= 1e-4
        let useHi = max(abs(hiMeasured.x), max(abs(hiMeasured.y), abs(hiMeasured.z))) * hiGain * moodCross >= 7.0
        let hiMix = (useHi ? hiMeasured * hiGain : .zero) + (hasHiPrior ? physics.highlightCrossoverPrior * 2000.0 : .zero)
        let hiRGB = snapZeroCenteredRGB((-hiMix.x) * moodCross, (-hiMix.y) * moodCross, (-hiMix.z) * moodCross, limit: 90, deadzone: 7.0)

        // Shadow crossover (damped with fixed anti-green cap)
        let frameShRes = (illum.shadowCast - zoneRef) * illum.shadowConfidence
        let hasSesSh = max(abs(sessionShRes.x), max(abs(sessionShRes.y), abs(sessionShRes.z))) > 1e-6
        let shPooled = (sessionSize > 1 && hasSesSh) ? (0.70 * sessionShRes + 0.30 * frameShRes) : (frameShRes * 0.50)
        let hasShPrior = simd_length(physics.shadowCrossoverPrior) >= 1e-4
        let useSh = max(abs(shPooled.x), max(abs(shPooled.y), abs(shPooled.z))) * 0.25 * 420.0 * moodCross >= 8.0
        let shMix = (useSh ? shPooled * 0.25 : .zero) + (hasShPrior ? physics.shadowCrossoverPrior : .zero)
        let maxGreen: Int32 = 5
        let rawShG = (-shMix.y * 420.0) * moodCross
        let clampedShG = min(rawShG, Double(maxGreen)), shGExcess = rawShG - clampedShG
        let shRGB = ClosedLoopSolver.clampShadowCrossoverRGB(
            snapZeroCenteredRGB((-shMix.x * 420.0) * moodCross + shGExcess * 0.5, clampedShG, (-shMix.z * 420.0) * moodCross + shGExcess * 0.5, limit: 25, deadzone: 8.0),
            limit: 25, maxGreen: maxGreen
        )

        let wbRGB = snapZeroCenteredRGB(-adapted.x * 1100.0 + warmRGB.x, -adapted.y * 1100.0 + warmRGB.y, -adapted.z * 1100.0 + warmRGB.z, limit: 220)
        let targetGlobalAB = logCastToOklabShift(SIMD3(-adapted.x + warmRGB.x / 1100.0, -adapted.y + warmRGB.y / 1100.0, -adapted.z + warmRGB.z / 1100.0))
        let hiLog = (useHi ? -hiMeasured * (hiGain / 2100.0) : .zero) + (hasHiPrior ? -physics.highlightCrossoverPrior * (2000.0 / 2100.0) : .zero)
        let targetHiAB: SIMD2<Float> = (useHi || hasHiPrior)
            ? logCastToOklabShift(hiLog * moodCross, base: 0.604) : .zero
        let targetShAB: SIMD2<Float> = (useSh || hasShPrior)
            ? logCastToOklabShift(-shMix * (420.0 / 1860.0) * moodCross, base: 0.0467) : .zero

        return BalanceSeed(wbRGB: wbRGB, hiRGB: hiRGB, shRGB: shRGB, targetGlobalAB: targetGlobalAB, targetHiAB: targetHiAB, targetShAB: targetShAB, maxShadowGreen: maxGreen)
    }

    // MARK: - V2 Helpers

    struct BWGradeModifiers {
        var contrastScale = 1.0, contrastOffset = 0.0, brightnessOffset = 0.0
        var midOffset = 0.0, whiteOffset = 0.0, blackOffset = 0.0
        var whitesOffset = 0.0, blacksOffset = 0.0
    }

    static func bwGradeParameters(_ grade: BWGrade, isGrey: Bool) -> BWGradeModifiers {
        guard isGrey else { return BWGradeModifiers() }
        switch grade {
        case .soft15: return BWGradeModifiers(contrastScale: 0.72, contrastOffset: -15, midOffset: 4, whiteOffset: -4, blackOffset: 4, whitesOffset: -10, blacksOffset: 15)
        case .classic25: return BWGradeModifiers()
        case .punch35: return BWGradeModifiers(contrastScale: 1.25, contrastOffset: 25, midOffset: -4, whiteOffset: 4, blackOffset: -3, whitesOffset: 15, blacksOffset: -15)
        case .highKey: return BWGradeModifiers(contrastScale: 0.90, brightnessOffset: 30, midOffset: 20, whiteOffset: 5, blackOffset: 6, whitesOffset: 15, blacksOffset: 20)
        case .seleniumSplit: return BWGradeModifiers(contrastScale: 1.12, contrastOffset: 12, blackOffset: -3, blacksOffset: -12)
        }
    }

    static func logCastToOklabShift(_ logShift: SIMD3<Double>, base: Double = 0.184) -> SIMD2<Float> {
        let lin = SIMD3<Float>(
            Float(min(max(base * pow(10.0, logShift.x * 2.2), 0.0), 1.0)),
            Float(min(max(base * pow(10.0, logShift.y * 2.2), 0.0), 1.0)),
            Float(min(max(base * pow(10.0, logShift.z * 2.2), 0.0), 1.0))
        )
        let lab = Oklab.linearToOklab(lin)
        return SIMD2<Float>(lab.a, lab.b)
    }

    static func formatExposureNote(ev: Double) -> String {
        let rounded = String(format: "%+.1f EV", ev)
        if ev <= -0.6 { return "\(rounded) (underexposed) — lifted midtones while protecting highlights" }
        if ev >= 0.6 { return "\(rounded) (overexposed) — anchored highlights and shadow depth" }
        return "\(rounded) (balanced)"
    }

    static func buildFrameDiagnosis(
        result: Result, scene: SceneProfile, illuminant: ColorConstancy.IlluminantEstimate,
        physics: FilmPhysics.FilmPhysicsProfile, evShift: Double, sessionID: Int,
        mood: MoodMode, scope: AutoGradeScope, bwGrade: BWGrade, isGrey: Bool,
        skinProtected: Bool, crossoverCorrected: Bool, residualDeltaE: Double?,
        semantic: SemanticFrameContext?
    ) -> AutoGradeDiagnosis {
        let cct = Int((illuminant.cctKelvin / 50.0).rounded()) * 50
        let tSuffix = (!isGrey && physics.isTungstenBalanced) ? (physics.recommendedCCTKelvin.map { " · stock \(Int($0.rounded()))K" } ?? "") : ""
        let illumNote = isGrey ? nil : String(format: "~%dK (Duv %+.003f)%@ · %@ (%.0f%% CCT / %.0f%% tint)",
            cct, illuminant.tintDuv, tSuffix, mood.displayName, mood.cctAdaptationFactor * 100, mood.tintAdaptationFactor * 100)
        let crossNote = crossoverCorrected
            ? "Corrected highlight/shadow crossover (Hi \(result.highlightRed)/\(result.highlightGreen)/\(result.highlightBlue), Sh \(result.shadowRed)/\(result.shadowGreen)/\(result.shadowBlue))" : nil
        let skinNote = (semantic?.faceCount).flatMap { $0 > 0 ? "Protected \($0) \($0 == 1 ? "face" : "faces") from hue/chroma drift" : nil }
            ?? (skinProtected ? "Protected skin-locus midtones" : nil)
        var tags: [String] = []
        if scope != .all { tags.append(scope.displayName) }
        if isGrey { tags.append(bwGrade.shortName) } else {
            tags.append(cct < 4000 ? "Tungsten" : (cct > 6500 ? "Cool" : "Daylight"))
            if physics.isTungstenBalanced { tags.append("Tungsten \(Int((physics.recommendedCCTKelvin ?? 3200.0).rounded()))K") }
        }
        if skinProtected { tags.append("Skin Safe") }
        if physics.agingScore >= 0.35 { tags.append("Aged Base") }
        if crossoverCorrected { tags.append("X-Over") }
        if residualDeltaE != nil { tags.append("Closed-Loop") }
        var details = ["Scene: \(scene.kind.displayName) · Session S\(sessionID + 1)",
                       "Endpoints: W \(result.whites >= 0 ? "+" : "")\(result.whites) / B \(result.blacks >= 0 ? "+" : "")\(result.blacks)"]
        if let de = residualDeltaE { details.append(String(format: "Oklab residual ΔE OK: %.4f (%.1f ΔE×100)", de, de * 100)) }
        if let fog = physics.baseFogNote { details.append(fog) }
        let summary = isGrey ? "B&W \(bwGrade.shortName) · \(String(format: "%+.1f EV", evShift)) · C \(result.contrast)"
            : (scope == .wbOnly ? "WB ~\(cct)K · RGB \(result.red)/\(result.green)/\(result.blue)"
            : "\(scene.kind.displayName) · \(String(format: "%+.1f EV", evShift)), ~\(cct)K\(skinProtected ? ", skin safe" : "")")
        let conf = residualDeltaE.map { min(1.0, max(0.15, 0.55 * illuminant.confidence + 0.45 * max(0.0, min(1.0, 1.0 - $0 * 4.0)))) } ?? illuminant.confidence
        return AutoGradeDiagnosis(
            summary: summary, exposureNote: formatExposureNote(ev: evShift), illuminantNote: illumNote,
            crossoverNote: crossNote, skinNote: skinNote,
            stockNote: physics.baseFogNote.map { "\(physics.stockLabel) · \($0)" } ?? physics.stockLabel,
            detailLines: details, tags: tags, confidence: conf, sessionID: sessionID,
            estimatedEVShift: evShift, estimatedCCTKelvin: isGrey ? nil : illuminant.cctKelvin,
            skinProtected: skinProtected, filmAgingScore: physics.agingScore,
            crossoverCorrected: crossoverCorrected, closedLoopResidualDeltaE: residualDeltaE
        )
    }
}
