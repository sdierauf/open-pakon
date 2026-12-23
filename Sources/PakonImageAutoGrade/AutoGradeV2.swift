import Foundation
import simd
import PakonImageCore
@_exported import PakonImageContracts

extension AutoGrade {
    // MARK: - V2 Engine (Physics + Color Constancy + Session Graph + Closed-Loop Oklab Solver)

    /// Input frame descriptor for `AutoGrade.solveV2`.
    public struct FrameInputV2: Sendable {
        public var index: Int
        public var stats: FrameStats
        public var image: ImageU8?
        public var semantic: SemanticFrameContext?
        public var postPfdRpd: ImageF32?

        public init(
            index: Int,
            stats: FrameStats,
            image: ImageU8? = nil,
            semantic: SemanticFrameContext? = nil,
            postPfdRpd: ImageF32? = nil
        ) {
            self.index = index
            self.stats = stats
            self.image = image
            self.semantic = semantic
            self.postPfdRpd = postPfdRpd
        }
    }

    /// Convenience overload analyzing thumbnail images (with optional Vision semantic hints).
    /// // INTEGRATION_HOOK: WS-5 RollManager+AutoGrade can pass `frameImageU8` batches directly here.
    public static func solveV2(
        images: [(index: Int, image: ImageU8, semantic: SemanticFrameContext?)],
        options: SolveOptions = SolveOptions()
    ) -> SolveOutputV2 {
        let inputs = images.map { item in
            FrameInputV2(
                index: item.index,
                stats: analyze(image: item.image),
                image: item.image,
                semantic: item.semantic
            )
        }
        return solveV2(frames: inputs, options: options)
    }

    /// Convenience overload accepting stats-only frames (matching legacy `solve` tuple shape).
    public static func solveV2(
        frames: [(index: Int, stats: FrameStats)],
        options: SolveOptions = SolveOptions()
    ) -> SolveOutputV2 {
        let inputs = frames.map { FrameInputV2(index: $0.index, stats: $0.stats) }
        return solveV2(frames: inputs, options: options)
    }

    /// Builds a lighting-session summary without re-running the closed-loop pixel solver.
    /// // INTEGRATION_HOOK: WS-5 can use this to populate `RollManager.autoGradeSessionSummary`.
    public static func buildSessionSummary(
        frames: [FrameInputV2],
        options: SolveOptions = SolveOptions()
    ) -> AutoGradeSessionSummary {
        guard !frames.isEmpty else { return AutoGradeSessionSummary(sessions: []) }
        let p = profile(for: options.flavor)
        let physics = FilmPhysics.analyze(
            input: options.filmPhysics,
            stats: frames.first?.stats,
            fallbackFlavor: options.flavor,
            isGrey: options.isGrey,
            isSlide: options.isSlide
        )
        let effectiveGrey = options.isGrey || physics.emulsionClass == .bwNegative
        let nodes: [RollSessionGraph.FrameNode] = frames.map { f in
            let illum = f.image.map {
                ColorConstancy.estimate(image: $0, stats: f.stats, semantic: f.semantic)
            } ?? ColorConstancy.estimate(from: f.stats)
            let ev = FilmPhysics.estimateEVShift(stats: f.stats, targetMidLuma: p.targetMid)
            return RollSessionGraph.FrameNode(
                index: f.index,
                stats: f.stats,
                illuminant: illum,
                evShift: ev,
                semantic: f.semantic
            )
        }
        return RollSessionGraph.cluster(
            nodes: nodes,
            isGrey: effectiveGrey,
            enabled: options.useSessionGraph,
            anchorFrameIndices: options.anchorFrameIndices
        ).summary
    }

    /// Full Auto Grade V2 pipeline:
    /// 1. Multi-illuminant color constancy (Shades of Grey + Grey Edge + specular anchor + CCT/Duv + skin/sky exclusion)
    /// 2. Film stock & aging physics (`dmin` orange-mask/base-fog score, ECN-2/C-41/B&W/Slide priors, EV shift)
    /// 3. Lighting-session graph clustering & anchor selection (illuminant + EV + optional FeaturePrint/embedding)
    /// 4. Analytical warm-start respecting `MoodMode` & `BWGrade`
    /// 5. Closed-loop Oklab coordinate-descent optimizer matching `Colour.applyZoneAdjust` (including `whites`/`blacks`),
    ///    skin-hue protection, `AutoGradeScope` masking, `TasteBias`, and `-500...500` / `-5...5` safety clamps.
    public static func solveV2(
        frames: [FrameInputV2],
        options: SolveOptions = SolveOptions()
    ) -> SolveOutputV2 {
        guard !frames.isEmpty else { return SolveOutputV2() }

        let n = frames.count
        let p = profile(for: options.flavor)
        let basePhysics = FilmPhysics.analyze(
            input: options.filmPhysics,
            stats: frames[0].stats,
            fallbackFlavor: options.flavor,
            isGrey: options.isGrey,
            isSlide: options.isSlide
        )
        let effectiveGrey = options.isGrey || basePhysics.emulsionClass == .bwNegative
        let mood = options.moodMode
        let scope = options.scope

        // 1. Per-frame illuminant estimation, EV shift, and scene classification
        let illuminants: [ColorConstancy.IlluminantEstimate] = frames.map { f in
            if effectiveGrey {
                return ColorConstancy.IlluminantEstimate(
                    cctKelvin: 5500, tintDuv: 0, confidence: 1.0
                )
            }
            if let img = f.image {
                return ColorConstancy.estimate(image: img, stats: f.stats, semantic: f.semantic)
            }
            return ColorConstancy.estimate(from: f.stats)
        }
        let evShifts: [Double] = frames.map { FilmPhysics.estimateEVShift(stats: $0.stats, targetMidLuma: p.targetMid) }
        let rawScenes: [SceneProfile] = frames.map {
            analyzeScene($0.stats, semantic: $0.semantic, image: $0.image)
        }

        // 2. Roll lighting-session graph clustering
        let graphNodes: [RollSessionGraph.FrameNode] = (0..<n).map { i in
            RollSessionGraph.FrameNode(
                index: frames[i].index,
                stats: frames[i].stats,
                illuminant: illuminants[i],
                evShift: evShifts[i],
                semantic: frames[i].semantic
            )
        }
        let graph = RollSessionGraph.cluster(
            nodes: graphNodes,
            isGrey: effectiveGrey,
            enabled: options.useSessionGraph,
            anchorFrameIndices: options.anchorFrameIndices
        )
        let scenes = poolSceneProfiles(
            rawScenes,
            sessionAssignments: graph.sessionAssignments,
            frameIndices: frames.map(\.index)
        )

        // 3. Analytical warm-start (per lighting-session cluster so each session pools its own exposure/contrast/WB baseline)
        var legacyBase: [Int: Result] = [:]
        legacyBase.reserveCapacity(n)
        let framesBySession = Dictionary(grouping: frames) { graph.sessionAssignments[$0.index] ?? 0 }
        for (_, sessionFrames) in framesBySession {
            let sRes = solve(
                frames: sessionFrames.map { ($0.index, $0.stats) },
                isGrey: effectiveGrey,
                flavor: options.flavor
            )
            for (k, v) in sRes { legacyBase[k] = v }
        }

        let bwGradeMod = bwGradeParameters(options.bwGrade, isGrey: effectiveGrey)
        let selectedLabLook: LabLookKind = (options.useLabLookDNA && !effectiveGrey && !options.isSlide)
            ? options.flavor.labLookKind
            : .none

        var outResults: [Int: AutoGradeResultV2] = [:]
        outResults.reserveCapacity(n)
        var contrastRangeByFrame: [Int: ClosedRange<Int32>] = [:]
        contrastRangeByFrame.reserveCapacity(n)

        var allDeltaEs: [Double] = []
        var allCCTs: [Double] = []
        var maxAging = basePhysics.agingScore
        var maxAgingPhysics = basePhysics
        var skinFrameCount = 0

        for i in 0..<n {
            let f = frames[i]
            let s = f.stats
            let sc = scenes[i]
            let illum = illuminants[i]
            let ev = evShifts[i]
            let sid = graph.sessionAssignments[f.index] ?? 0
            let sessionCast = graph.pooledCastBySession[sid] ?? illum.logCast
            let sessionHiRes = graph.pooledHighlightResBySession[sid] ?? .zero
            let sessionShRes = graph.pooledShadowResBySession[sid] ?? .zero
            let sessionSize = graph.sessions.first(where: { $0.sessionID == sid })?.frameIndices.count ?? 1

            let framePhysics = FilmPhysics.analyze(
                input: options.filmPhysics,
                stats: s,
                fallbackFlavor: options.flavor,
                isGrey: effectiveGrey,
                isSlide: options.isSlide
            )
            if framePhysics.agingScore > maxAging {
                maxAging = framePhysics.agingScore
                maxAgingPhysics = framePhysics
            }

            let hasSkin: Bool
            if effectiveGrey {
                hasSkin = false
            } else if let sem = f.semantic {
                hasSkin = sem.hasFaces && sem.skinFraction >= 0.005
            } else {
                hasSkin = illum.skinExcludedFraction >= 0.10 && illum.skinExcludedFraction <= 0.42
            }
            if hasSkin { skinFrameCount += 1 }

            // Compute mood-adapted illuminant cast (session-pooled with lighting-shift relaxation so fog isn't pulled pink by sky/snow)
            let blendedRawCast: SIMD3<Double>
            if effectiveGrey {
                blendedRawCast = .zero
            } else if sessionSize > 1 {
                let diff = max(
                    abs(illum.logCastR - sessionCast.x),
                    max(abs(illum.logCastG - sessionCast.y), abs(illum.logCastB - sessionCast.z))
                )
                let lightingShiftRelax = min(0.38, max(0.0, (diff - 0.025) * 3.0))
                let poolW = min(0.84, max(0.28, 0.56 + (1.0 - illum.confidence) * 0.22 - lightingShiftRelax * illum.confidence))
                blendedRawCast = sessionCast * poolW + illum.logCast * (1.0 - poolW)
            } else {
                let damp = 0.85 * (0.45 + 0.55 * illum.confidence)
                blendedRawCast = illum.logCast * damp
            }
            let hasConfirmedMagentaShadows = !effectiveGrey && (
                (illum.shadowCast.y < -0.024 && illum.shadowCast.x > 0.015 && illum.shadowConfidence >= 0.20)
                || (sessionSize >= 3 && sessionShRes.y < -0.008 && sessionShRes.x > 0.005)
            )
            // Preserve golden daylight warmth (4800K–6500K) continuously in Natural/Preserve Mood so golden sunlight
            // and autumn larches are not cooled toward sterile D65. Gate on min(frame CCT, session-pooled CCT)
            // so noisy dark frames inside a tungsten session always keep full tungsten correction.
            let cctAxis = SIMD3<Double>(1.0 / 2.0.squareRoot(), 0.0, -1.0 / 2.0.squareRoot())
            let tintAxis = SIMD3<Double>(-1.0 / 6.0.squareRoot(), 2.0 / 6.0.squareRoot(), -1.0 / 6.0.squareRoot())
            var daylightRampT = 0.0
            let daylightBalancedCast: SIMD3<Double>
            if !effectiveGrey && (mood == .natural || mood == .preserveMood) {
                let blendedLinLog = blendedRawCast * 2.2
                let blendedLinRGB = SIMD3<Float>(
                    Float(pow(10.0, blendedLinLog.x)),
                    Float(pow(10.0, blendedLinLog.y)),
                    Float(pow(10.0, blendedLinLog.z))
                )
                let blendedCCT = ColorConstancy.estimateCCTKelvin(fromLinearRGB: blendedLinRGB)
                let effCCT = min(illum.cctKelvin, blendedCCT)
                if framePhysics.isTungstenBalanced, blendedRawCast.x > blendedRawCast.z {
                    // Tungsten-balanced stocks (e.g. 500T/800T) target ~3200K rather than 5500K daylight.
                    // Preserve warm tungsten character near recommendedCCTKelvin while still correcting green/magenta tint.
                    let recCCT = framePhysics.recommendedCCTKelvin ?? 3200.0
                    let tungstenProximity = 1.0 - min(max(abs(effCCT - recCCT) / 1600.0, 0.0), 1.0)
                    let cctScale = 1.0 - 0.65 * tungstenProximity
                    let warmProj = max(0.0, simd_dot(blendedRawCast, cctAxis))
                    let tintProj = simd_dot(blendedRawCast, tintAxis)
                    let recombined = cctAxis * (warmProj * cctScale) + tintAxis * tintProj
                    let m = (recombined.x + recombined.y + recombined.z) / 3.0
                    daylightBalancedCast = SIMD3<Double>(recombined.x - m, recombined.y - m, recombined.z - m)
                } else {
                    if effCCT > 4800.0 {
                        daylightRampT = min(max((effCCT - 4800.0) / 600.0, 0.0), 1.0)
                    }
                    if daylightRampT > 0.0 && blendedRawCast.x > blendedRawCast.z {
                        let t = daylightRampT
                        let warmProj = max(0.0, simd_dot(blendedRawCast, cctAxis))
                        let tintProj = simd_dot(blendedRawCast, tintAxis)
                        let floorFactor = (s.warmSubjectFrac >= 0.28) ? 0.55 : 0.72
                        let baseCctScale = 1.0 - t * (1.0 - floorFactor)
                        let strongWarmT = min(max((warmProj - 0.018) / 0.022, 0.0), 1.0)
                        let cctScale = baseCctScale + (1.0 - baseCctScale) * strongWarmT
                        let tintScale: Double
                        if tintProj < 0.0 && abs(tintProj) < 0.006 && s.warmSubjectFrac >= 0.25 {
                            // Tiny foliage-noise deadzone in daylight — damp smoothly alongside CCT.
                            tintScale = 1.0 - 0.55 * t
                        } else {
                            // Preserve 100% neutralization for real tint casts (magenta or green).
                            tintScale = 1.0
                        }
                        let recombined = cctAxis * (warmProj * cctScale) + tintAxis * (tintProj * tintScale)
                        let m = (recombined.x + recombined.y + recombined.z) / 3.0
                        daylightBalancedCast = SIMD3<Double>(recombined.x - m, recombined.y - m, recombined.z - m)
                    } else {
                        daylightBalancedCast = blendedRawCast
                    }
                }
            } else {
                daylightBalancedCast = blendedRawCast
            }
            let guardedCast: SIMD3<Double>
            if hasConfirmedMagentaShadows && daylightBalancedCast.y > 0.0 && daylightBalancedCast.y < 0.012 {
                let cctProj = simd_dot(daylightBalancedCast, cctAxis)
                let tintProj = min(0.0, simd_dot(daylightBalancedCast, tintAxis))
                let recombined = cctAxis * cctProj + tintAxis * tintProj
                let m = (recombined.x + recombined.y + recombined.z) / 3.0
                guardedCast = SIMD3<Double>(recombined.x - m, recombined.y - m, recombined.z - m)
            } else {
                guardedCast = daylightBalancedCast
            }
            let adaptedCast = effectiveGrey
                ? SIMD3<Double>.zero
                : ColorConstancy.applyMoodAdaptation(logCast: guardedCast, moodMode: mood)

            // Flavor warm bias disabled in neutral/exactMatch modes, damped on neutral fog/snow scenes,
            // and avoided when LabLookDNA already carries the flavor's print-paper color/warmth character.
            let labLookActive = (selectedLabLook != .none)
            let flavorWarmFactor: Double
            if labLookActive {
                switch options.flavor {
                case .nlp, .pakon, .frontier, .carmencita, .ecn2:
                    flavorWarmFactor = 0.0
                case .noritsu:
                    flavorWarmFactor = 0.25
                }
            } else {
                flavorWarmFactor = (options.flavor == .nlp) ? 0.0 : (options.flavor == .pakon ? 0.5 : 1.0)
            }
            let neutralFogDamp = 1.0 - 0.65 * min(max((s.brightNeutralFrac - 0.14) / 0.26, 0.0), 1.0)
            let warmScale: Double = effectiveGrey ? 0.0 : ((mood == .exactMatch || mood == .neutral) ? 0.0 : mood.cctAdaptationFactor * neutralFogDamp * flavorWarmFactor)
            let warmRGB = (
                p.warmBias.r * warmScale,
                p.warmBias.g * warmScale,
                p.warmBias.b * warmScale
            )

            // Avoid double-stacking creative split-toning when LabLookDNA already carries print-paper dye crossover.
            let skipFlavorSplitTone = labLookActive && (
                (options.flavor == .ecn2 && selectedLabLook == .ecn2Cinema)
                || (options.flavor == .frontier && selectedLabLook == .frontier)
                || (options.flavor == .carmencita && selectedLabLook == .carmencita)
            )
            let effectiveHiBias: (r: Double, g: Double, b: Double) = skipFlavorSplitTone ? (r: 0.0, g: 0.0, b: 0.0) : p.highlightBias
            let effectiveShBias: (r: Double, g: Double, b: Double) = skipFlavorSplitTone ? (r: 0.0, g: 0.0, b: 0.0) : p.shadowBias

            // Analytical warm-start anchored on V1's proven filmic curve + session-pooled constancy & anti-green shadow guard
            var warmStart = legacyBase[f.index] ?? Result()
            var frameMaxShadowGreen: Int32 = 5
            let moodCross = mood.tintAdaptationFactor
            var useMeasuredHi = false
            var hiMeasured = SIMD3<Double>.zero
            var useMeasuredSh = false
            var shEffMix = SIMD3<Double>.zero
            let hiGain: Double = 920.0
            let hasHiPrior = simd_length(framePhysics.highlightCrossoverPrior) >= 1e-4
            let hasShadowPrior = simd_length(framePhysics.shadowCrossoverPrior) >= 1e-4
            if !effectiveGrey {
                let wbRGB = snapZeroCenteredRGB(
                    -adaptedCast.x * 1100.0 + warmRGB.0,
                    -adaptedCast.y * 1100.0 + warmRGB.1,
                    -adaptedCast.z * 1100.0 + warmRGB.2,
                    limit: 220
                )
                warmStart.red = wbRGB.0
                warmStart.green = wbRGB.1
                warmStart.blue = wbRGB.2

                // Vision face-only gentle backlit portrait lift (never fires on landscapes/golden foliage)
                if let sem = f.semantic, sem.hasFaces,
                   (sc.backlitWeight >= 0.35 || sc.lowKeyWeight >= 0.45 || s.y50 < 95.0) {
                    warmStart.brightness = snapTo5(Double(warmStart.brightness) + 15.0, deadzone: 5.0, range: -180...240)
                    warmStart.darks = snapTo5(Double(warmStart.darks) + 15.0, deadzone: 5.0, range: -60...35)
                }

                let frameHiRes = (illum.highlightCast - blendedRawCast) * (0.65 * illum.highlightConfidence)
                let hasSessionHi = max(abs(sessionHiRes.x), max(abs(sessionHiRes.y), abs(sessionHiRes.z))) > 1e-6
                let rawHiMeasured = (sessionSize > 1 && hasSessionHi) ? (0.65 * sessionHiRes + 0.35 * frameHiRes) : frameHiRes
                if daylightRampT > 0.5 && max(abs(rawHiMeasured.x), max(abs(rawHiMeasured.y), abs(rawHiMeasured.z))) < 0.012 {
                    hiMeasured = .zero
                } else if daylightRampT > 0.0 && rawHiMeasured.x > rawHiMeasured.z {
                    let warmHiProj = max(0.0, simd_dot(rawHiMeasured, cctAxis))
                    let tintHiProj = simd_dot(rawHiMeasured, tintAxis)
                    let hiCctScale = 1.0 - daylightRampT * 0.78
                    let hiTintScale = 1.0
                    let recombined = cctAxis * (warmHiProj * hiCctScale) + tintAxis * (tintHiProj * hiTintScale)
                    let m = (recombined.x + recombined.y + recombined.z) / 3.0
                    hiMeasured = SIMD3<Double>(recombined.x - m, recombined.y - m, recombined.z - m)
                } else {
                    hiMeasured = rawHiMeasured
                }
                let measuredHiMag = max(abs(hiMeasured.x), max(abs(hiMeasured.y), abs(hiMeasured.z))) * hiGain * moodCross
                useMeasuredHi = measuredHiMag >= 7.0
                let hiMix = (useMeasuredHi ? (hiMeasured * hiGain) : .zero)
                    + (hasHiPrior ? (framePhysics.highlightCrossoverPrior * 2000.0) : .zero)
                let hiRGB = snapZeroCenteredRGB(
                    (-hiMix.x + effectiveHiBias.r) * moodCross,
                    (-hiMix.y + effectiveHiBias.g) * moodCross,
                    (-hiMix.z + effectiveHiBias.b) * moodCross,
                    limit: 90,
                    deadzone: 7.0
                )

                // Session-pooled, heavily damped shadow crossover with anti-green guard to prevent milky green shadows.
                let frameShRes = (illum.shadowCast - blendedRawCast) * illum.shadowConfidence
                let hasSessionSh = max(abs(sessionShRes.x), max(abs(sessionShRes.y), abs(sessionShRes.z))) > 1e-6
                let shPooled = (sessionSize > 1 && hasSessionSh)
                    ? (0.70 * sessionShRes + 0.30 * frameShRes)
                    : (frameShRes * 0.50)
                let measuredShMag = max(abs(shPooled.x), max(abs(shPooled.y), abs(shPooled.z))) * 0.25 * 420.0 * moodCross
                useMeasuredSh = measuredShMag >= 8.0
                shEffMix = (useMeasuredSh ? (shPooled * 0.25) : .zero)
                    + (hasShadowPrior ? framePhysics.shadowCrossoverPrior : .zero)
                if hasConfirmedMagentaShadows && shEffMix.y > -0.014 {
                    useMeasuredSh = true
                    let minMagFloor = SIMD3<Double>(0.012, -0.014, 0.002)
                    shEffMix = SIMD3<Double>(
                        max(shEffMix.x, minMagFloor.x),
                        min(shEffMix.y, minMagFloor.y),
                        shEffMix.z
                    )
                    let sm = (shEffMix.x + shEffMix.y + shEffMix.z) / 3.0
                    shEffMix = SIMD3<Double>(shEffMix.x - sm, shEffMix.y - sm, shEffMix.z - sm)
                }
                let rawShG = (-shEffMix.y * 420.0 + effectiveShBias.g) * moodCross
                let isConfirmedRollMagenta = (sessionSize >= 4 && sessionShRes.y < -0.055)
                    || (sessionSize >= 3 && sessionShRes.y < -0.035 && framePhysics.agingScore >= 0.35)
                frameMaxShadowGreen = isConfirmedRollMagenta ? 15 : 5
                let clampedShG = min(rawShG, Double(frameMaxShadowGreen))
                let shGExcess = rawShG - clampedShG
                var shRGB = snapZeroCenteredRGB(
                    (-shEffMix.x * 420.0 + effectiveShBias.r) * moodCross + shGExcess * 0.5,
                    clampedShG,
                    (-shEffMix.z * 420.0 + effectiveShBias.b) * moodCross + shGExcess * 0.5,
                    limit: 25,
                    deadzone: 8.0
                )
                // Preserve zero-sum invariant if snapping pushed shadowGreen past frameMaxShadowGreen.
                if shRGB.1 > frameMaxShadowGreen {
                    let excess = shRGB.1 - frameMaxShadowGreen
                    shRGB.1 = frameMaxShadowGreen
                    let half = excess / 2
                    shRGB.0 = min(max(shRGB.0 + half, -25), 25)
                    shRGB.2 = min(max(shRGB.2 + (excess - half), -25), 25)
                    let rem = shRGB.0 + shRGB.1 + shRGB.2
                    if rem != 0 {
                        if abs(shRGB.0 - rem) <= 25 { shRGB.0 -= rem }
                        else if abs(shRGB.2 - rem) <= 25 { shRGB.2 -= rem }
                    }
                }
                warmStart.highlightRed = hiRGB.0
                warmStart.highlightGreen = hiRGB.1
                warmStart.highlightBlue = hiRGB.2
                warmStart.shadowRed = shRGB.0
                warmStart.shadowGreen = shRGB.1
                warmStart.shadowBlue = shRGB.2

                if framePhysics.emulsionClass == .ecn2CinemaNegative {
                    warmStart.contrast = snapTo5(Double(warmStart.contrast) * framePhysics.contrastPriorScale, deadzone: 8.0, range: 10...140)
                }
                if sc.backlitWeight >= 0.45 {
                    let blT = min(max((sc.backlitWeight - 0.45) / 0.55, 0.0), 1.0)
                    let minL = snapTo5(-40.0 + p.lightsBias * 0.5, deadzone: 0.0, range: -55...40)
                    let maxD = snapTo5(25.0 + p.darksBias * 0.5, deadzone: 0.0, range: -60...35)
                    let minW = snapTo5(-45.0 + p.whitesBias * 0.5, deadzone: 0.0, range: -60...60)
                    if warmStart.lights < minL {
                        warmStart.lights = snapTo5(
                            Double(warmStart.lights) + (Double(minL) - Double(warmStart.lights)) * blT,
                            deadzone: 0.0,
                            range: -55...40
                        )
                    }
                    if warmStart.darks > maxD {
                        warmStart.darks = snapTo5(
                            Double(warmStart.darks) + (Double(maxD) - Double(warmStart.darks)) * blT,
                            deadzone: 0.0,
                            range: -60...35
                        )
                    }
                    if warmStart.whites < minW {
                        warmStart.whites = snapTo5(
                            Double(warmStart.whites) + (Double(minW) - Double(warmStart.whites)) * blT,
                            deadzone: 0.0,
                            range: -60...60
                        )
                    }
                }
            } else {
                warmStart.contrast = snapTo5(
                    Double(warmStart.contrast) * bwGradeMod.contrastScale + bwGradeMod.contrastOffset,
                    deadzone: 8.0,
                    range: -80...260
                )
                warmStart.brightness = snapTo5(
                    Double(warmStart.brightness) + bwGradeMod.brightnessOffset,
                    deadzone: 8.0,
                    range: -200...240
                )
                warmStart.whites = snapTo5(Double(warmStart.whites) + bwGradeMod.whitesOffset, deadzone: 6.0, range: -200...180)
                warmStart.blacks = snapTo5(Double(warmStart.blacks) + bwGradeMod.blacksOffset, deadzone: 6.0, range: -200...160)
            }

            let finalResult: Result
            let residualDeltaE: Double?
            let skinProtected: Bool
            let crossoverCorrected: Bool

            if options.useClosedLoop {
                let samples: [ClosedLoopSolver.SamplePixel]
                if let img = f.image {
                    samples = ClosedLoopSolver.samplePixels(
                        from: img,
                        postPfdRpd: f.postPfdRpd,
                        semantic: f.semantic,
                        maxSamples: 144
                    )
                } else {
                    samples = ClosedLoopSolver.samplePixels(fromStats: s)
                }

                // Smooth convex blends over continuous scene weights (eliminates discrete threshold cliffs)
                let wHK = sc.highKeyWeight
                let wBL = sc.backlitWeight
                let wLK = sc.lowKeyWeight
                let wFH = sc.flatHazyWeight
                let wStd = max(0.0, 1.0 - (wHK + wBL + wLK + wFH))
                let totalW = max(wHK + wBL + wLK + wFH + wStd, 1e-9)
                let bHK = wHK / totalW
                let bBL = wBL / totalW
                let bLK = wLK / totalW
                let bFH = wFH / totalW
                let bStd = wStd / totalW

                let baseMid = p.targetMid
                let hkMid = max(p.targetMid + 48.0, min(208.0, s.y50 + 6.0))
                let blMid = min(p.targetMid + 8.0, s.y50 + (s.y50 < 35.0 ? 10.0 : 14.0) + (p.targetMid - 138.0) * 0.5)
                let lkMid = min(p.targetMid - 40.0, s.y50 + (s.y50 < 35.0 ? 8.0 : 12.0))
                let rawMidTarget = bHK * hkMid + bBL * blMid + bLK * lkMid + (bStd + bFH) * baseMid

                let midSrgb = min(max((rawMidTarget + bwGradeMod.midOffset) / 255.0, 0.08), 0.85)
                var whtSrgb = min(max((p.targetWhite + 6.0 * bHK + bwGradeMod.whiteOffset) / 255.0, 0.78), 0.98)
                var blkSrgb = min(max((p.targetBlack + bwGradeMod.blackOffset) / 255.0, 0.012), 0.20)
                // Relax endpoint targets smoothly for naturally high-DR frames (bright sky/sun or rich silhouettes)
                // so the closed-loop solver doesn't slam lights/whites/contrast to their floor.
                let origP98 = min(max(s.y98 / 255.0, 0.0), 1.0)
                let origP02 = min(max(s.y02 / 255.0, 0.0), 1.0)
                if origP98 > whtSrgb && bBL > 0.0 {
                    whtSrgb = min(0.985, whtSrgb + (min(origP98, 0.985) - whtSrgb) * 0.75 * bBL)
                }
                if origP02 < blkSrgb {
                    let blkRelax = (s.y98 > 220.0 || (s.darkFrac >= 0.24 && s.y95 >= 195.0)) ? 1.0 : max(bBL, bLK)
                    if blkRelax > 0.0 {
                        blkSrgb = max(0.012, blkSrgb - (blkSrgb - max(origP02, 0.012)) * 0.80 * blkRelax)
                    }
                }
                if (s.darkFrac >= 0.24 && s.y95 >= 195.0) || bBL >= 0.30 || bLK >= 0.30 {
                    blkSrgb = min(blkSrgb, max(0.012, min(origP02, 0.024)))
                }
                var hiSrgb = min(max((min(p.targetWhite, p.hiCeiling - 8.0) - 6.0) / 255.0, 0.72), 0.95)
                let origP95 = min(max(s.y95 / 255.0, 0.0), 1.0)
                let hiRelax = max(bBL, bLK)
                if origP95 > hiSrgb && hiRelax > 0.0 {
                    hiSrgb = min(0.96, hiSrgb + (min(origP95, 0.96) - hiSrgb) * 0.80 * hiRelax)
                }
                // Anchor shadow target near the scene's own lower quartile without crushing open detail.
                // Only pull p25 downward when shadows are genuinely hazy/flat (y25 > 65 or lifted black floor > +12);
                // on already-dark shadow frames, preserve texture (and gently open NLP) while blacks anchor p02 to true black.
                let estPostY25: Double
                let hasFaces = (f.semantic?.hasFaces == true) && (f.semantic?.skinFraction ?? 0.0) >= 0.015
                let baseEstPostY25: Double
                if options.flavor == .nlp && !effectiveGrey && !options.isSlide
                    && s.y02 <= p.targetBlack + 12.0 && s.y25 >= 10.0 && s.y25 <= 70.0 {
                    // Cooperate with LabLookDNA.nlp's blackPin + open-shadow curve: keep p25 open
                    // on both dark low-key/backlit frames (+8) and balanced frames (+14).
                    let moodyT = min(max(max(bBL, bLK) / 0.45, 0.0), 1.0)
                    let openBoost = 14.0 - 6.0 * moodyT
                    let backlitFaceAllowance = hasFaces ? (6.0 * bBL) : 0.0
                    baseEstPostY25 = min(max(min(s.y25 + openBoost, 82.0) + backlitFaceAllowance, 10.0), 115.0)
                } else if s.y02 > p.targetBlack + 4.0 && (s.y25 > 65.0 || s.y02 > p.targetBlack + 12.0) {
                    baseEstPostY25 = min(max(s.y25 - min(10.0, (s.y02 - p.targetBlack) * 0.35) + p.darksBias * 0.18, 6.0), 115.0)
                } else if !effectiveGrey && !options.isSlide && s.y25 >= 12.0 && s.y25 <= 55.0 {
                    let backlitFaceAllowance = hasFaces ? (6.0 * bBL) : 0.0
                    baseEstPostY25 = min(max(s.y25 + p.darksBias * 0.18 + backlitFaceAllowance, 10.0), 115.0)
                } else if s.y02 > p.targetBlack + 4.0 {
                    baseEstPostY25 = min(max(s.y25 + p.darksBias * 0.18, 6.0), 115.0)
                } else {
                    let moodyNoFaceW = hasFaces ? 0.0 : max(bBL, bLK)
                    let groundedLandscapeW = (s.darkFrac >= 0.20 && options.flavor != .nlp && options.flavor != .noritsu) ? bStd : 0.0
                    let brightScale = max(0.0, 1.0 - max(moodyNoFaceW, groundedLandscapeW))
                    let brightTerm = Double(warmStart.brightness) * 0.08 * brightScale
                    let backlitFaceAllowance = hasFaces ? (6.0 * bBL) : 0.0
                    baseEstPostY25 = min(max(s.y25 + brightTerm + p.darksBias * 0.18 + backlitFaceAllowance, 6.0), 115.0)
                }
                if options.flavor == .nlp && s.y25 >= 42.0 && s.y25 < 72.0 && s.darkFrac < 0.22 && bBL < 0.25 && bLK < 0.25 {
                    // Gentle open-midtone lift for NLP only on non-dark frames.
                    let nlpOpen = min(s.y25 + 8.0, 72.0)
                    let openW = bStd + bFH
                    estPostY25 = openW * max(nlpOpen, baseEstPostY25) + (1.0 - openW) * baseEstPostY25
                } else {
                    estPostY25 = baseEstPostY25
                }
                let shSrgb = min(max(estPostY25 / 255.0, 0.025), 0.45)

                var midL = Oklab.srgbToOklab(SIMD3<Float>(Float(midSrgb), Float(midSrgb), Float(midSrgb))).L
                var whtL = Oklab.srgbToOklab(SIMD3<Float>(Float(whtSrgb), Float(whtSrgb), Float(whtSrgb))).L
                var blkL = Oklab.srgbToOklab(SIMD3<Float>(Float(blkSrgb), Float(blkSrgb), Float(blkSrgb))).L
                var hiL = Oklab.srgbToOklab(SIMD3<Float>(Float(hiSrgb), Float(hiSrgb), Float(hiSrgb))).L
                var shL = Oklab.srgbToOklab(SIMD3<Float>(Float(shSrgb), Float(shSrgb), Float(shSrgb))).L

                // Convert mood-adapted log10 correction + warmBias into target Oklab (da, db) shift
                var targetGlobalAB = logCastToOklabShift(
                    SIMD3<Double>(
                        -adaptedCast.x + warmRGB.0 / 1100.0,
                        -adaptedCast.y + warmRGB.1 / 1100.0,
                        -adaptedCast.z + warmRGB.2 / 1100.0
                    )
                )
                let hiBiasLog = SIMD3<Double>(effectiveHiBias.r / 2100.0, effectiveHiBias.g / 2100.0, effectiveHiBias.b / 2100.0)
                let shBiasLog = SIMD3<Double>(effectiveShBias.r / 1860.0, effectiveShBias.g / 1860.0, effectiveShBias.b / 1860.0)
                let hasHiBias = effectiveHiBias.r != 0 || effectiveHiBias.g != 0 || effectiveHiBias.b != 0
                let hasShadowBias = effectiveShBias.r != 0 || effectiveShBias.g != 0 || effectiveShBias.b != 0
                // Evaluate highlight/shadow shift targets at the matching zone probe linear luminance
                // (sRGB 0.80 -> 0.604, ~2100 units/log10; sRGB 0.24 -> 0.0467, ~1860 units/log10)
                // with measured crossover deadzone gated independently of flavor biases.
                let hiMeasuredLog = (useMeasuredHi ? (-hiMeasured * (hiGain / 2100.0)) : .zero)
                    + (hasHiPrior ? (-framePhysics.highlightCrossoverPrior * (2000.0 / 2100.0)) : .zero)
                var targetHiAB: SIMD2<Float>
                if useMeasuredHi || hasHiPrior || hasHiBias {
                    targetHiAB = logCastToOklabShift((hiMeasuredLog + hiBiasLog) * mood.tintAdaptationFactor, base: 0.604)
                } else {
                    targetHiAB = .zero
                }
                let effShLog = ((useMeasuredSh || hasShadowPrior) ? (-shEffMix * (420.0 / 1860.0)) : .zero) + shBiasLog
                var targetShAB: SIMD2<Float>
                if useMeasuredSh || hasShadowPrior || hasShadowBias {
                    targetShAB = logCastToOklabShift(effShLog * mood.tintAdaptationFactor, base: 0.0467)
                } else {
                    targetShAB = .zero
                }

                // Flavor-specific contrast bounds keeping film scans natural and preventing extreme contrast slams.
                var flavorContrastRange: ClosedRange<Int32>
                if effectiveGrey {
                    flavorContrastRange = -60...240
                } else if options.rpdOutputCurve == .linearDensity {
                    let upper = max(p.contrastRange.upperBound, options.flavor == .frontier ? 130 : 95)
                    flavorContrastRange = p.contrastRange.lowerBound...upper
                } else {
                    flavorContrastRange = p.contrastRange
                }
                var preferredContrast: Int32?
                if effectiveGrey {
                    preferredContrast = nil
                } else {
                    let targetPref: Int32
                    if options.rpdOutputCurve == .linearDensity {
                        switch options.flavor {
                        case .nlp:                targetPref = 0
                        case .noritsu, .ecn2:     targetPref = 5
                        case .pakon, .carmencita: targetPref = 15
                        case .frontier:           targetPref = 40
                        }
                    } else {
                        switch options.flavor {
                        case .nlp:                targetPref = -15
                        case .noritsu, .ecn2:     targetPref = -10
                        case .pakon, .carmencita: targetPref = 0
                        case .frontier:           targetPref = 25
                        }
                    }
                    preferredContrast = min(max(targetPref, flavorContrastRange.lowerBound), flavorContrastRange.upperBound)
                }

                // Calibrated saturation targets & bounds per flavor (allows -1 desaturation on vivid/oversaturated frames).
                let isFogOrOvercastMist = s.c85 < 0.14 || s.brightNeutralFrac >= 0.20
                var baseC85: Float
                var prefSat: Int32
                var minSat: Int32
                var maxSat: Int32
                if mood == .exactMatch {
                    baseC85 = Float(max(0.08, s.c85 * 0.35))
                    prefSat = 0
                    minSat = 0
                    maxSat = 1
                } else {
                    let flavorBaseC85: Float = p.baseC85
                    let flavorPrefSat: Int32
                    let flavorMaxSat: Int32
                    switch options.flavor {
                    case .frontier:
                        flavorPrefSat = 2
                        flavorMaxSat = 2
                    case .pakon, .nlp, .carmencita:
                        flavorPrefSat = s.c85 > 0.34 ? 1 : 2
                        flavorMaxSat = 2
                    case .noritsu:
                        flavorPrefSat = 1
                        flavorMaxSat = 2
                    case .ecn2:
                        flavorPrefSat = 1
                        flavorMaxSat = 1
                    }
                    let stockChromaAdj = Float(framePhysics.saturationPriorOffset * 0.025)
                    baseC85 = min(max(flavorBaseC85 + stockChromaAdj, 0.10), 0.21)
                    let effFlavorMax: Int32 = isFogOrOvercastMist ? min(flavorMaxSat, 1) : flavorMaxSat
                    let effFlavorMin: Int32 = -1
                    let stockSatShift = Int32(framePhysics.saturationPriorOffset.rounded())
                    prefSat = min(max(flavorPrefSat + stockSatShift, effFlavorMin), effFlavorMax)
                    minSat = effFlavorMin
                    maxSat = effFlavorMax
                }

                // Fold ALL TasteBias fields safely into TargetSpec (with solver safety rails active).
                if let tb = options.tasteBias {
                    if scope == .all || scope == .toneOnly {
                        midL = min(max(midL + Float(tb.brightnessOffset / 1200.0), 0.22), 0.88)
                        hiL = min(max(hiL + Float(tb.lightsOffset / 1400.0), 0.62), 0.96)
                        shL = min(max(shL + Float(tb.darksOffset / 1400.0), 0.06), 0.55)
                        whtL = min(max(whtL + Float(tb.whitesOffset / 1600.0), 0.72), 0.98)
                        let baseBlkL = blkL
                        let maxBlkL: Float = s.darkFrac >= 0.22 ? max(baseBlkL, 0.035) : 0.25
                        blkL = min(max(blkL + Float(tb.blacksOffset / 1600.0), 0.015), maxBlkL)

                        if tb.contrastOffset != 0 {
                            let shiftedCon = min(max(Int32((Double(preferredContrast ?? 0) + tb.contrastOffset).rounded()), -180), 260)
                            preferredContrast = shiftedCon
                            let lo = max(-180, min(flavorContrastRange.lowerBound, shiftedCon))
                            let hi = min(260, max(flavorContrastRange.upperBound, shiftedCon))
                            flavorContrastRange = lo...hi
                        }
                    }

                    if !effectiveGrey && (scope == .all || scope == .colorOnly || scope == .wbOnly) {
                        let gMean = (tb.redOffset + tb.greenOffset + tb.blueOffset) / 3.0
                        let gLog = SIMD3<Double>(
                            (tb.redOffset - gMean) / 1100.0,
                            (tb.greenOffset - gMean) / 1100.0,
                            (tb.blueOffset - gMean) / 1100.0
                        )
                        if simd_length(gLog) > 1e-9 {
                            targetGlobalAB += logCastToOklabShift(gLog)
                        }
                    }

                    if !effectiveGrey && (scope == .all || scope == .colorOnly || scope == .crossoverOnly) {
                        let hiMean = (tb.highlightRedOffset + tb.highlightGreenOffset + tb.highlightBlueOffset) / 3.0
                        let hiLog = SIMD3<Double>(
                            (tb.highlightRedOffset - hiMean) / 2100.0,
                            (tb.highlightGreenOffset - hiMean) / 2100.0,
                            (tb.highlightBlueOffset - hiMean) / 2100.0
                        )
                        if simd_length(hiLog) > 1e-9 {
                            targetHiAB += logCastToOklabShift(hiLog, base: 0.604)
                        }

                        let shMean = (tb.shadowRedOffset + tb.shadowGreenOffset + tb.shadowBlueOffset) / 3.0
                        let shLog = SIMD3<Double>(
                            (tb.shadowRedOffset - shMean) / 1860.0,
                            (tb.shadowGreenOffset - shMean) / 1860.0,
                            (tb.shadowBlueOffset - shMean) / 1860.0
                        )
                        if simd_length(shLog) > 1e-9 {
                            targetShAB += logCastToOklabShift(shLog, base: 0.0467)
                        }
                    }

                    if !effectiveGrey && (scope == .all || scope == .colorOnly) && tb.saturationOffset != 0 {
                        let shiftedSat = min(max(Int32((Double(prefSat) + tb.saturationOffset).rounded()), -5), 5)
                        prefSat = shiftedSat
                        minSat = max(-5, min(minSat, shiftedSat))
                        if tb.saturationOffset < 0 {
                            maxSat = max(-5, min(maxSat, shiftedSat))
                        } else {
                            maxSat = min(5, max(maxSat, shiftedSat))
                        }
                        baseC85 = min(max(baseC85 + Float(tb.saturationOffset * 0.025), 0.02), 0.32)
                    }
                }
                contrastRangeByFrame[f.index] = flavorContrastRange

                // Separate true-black anchor (`blacks <= p.maxBlacksLift`, capped by `maxSafeShadowLift`)
                // from lower-shadow detail (`darks`) so blacks stay grounded on noisy/thin negatives
                // while open-toe flavors (e.g., Carmencita) can gently lift deep shadows on healthy rolls.
                let maxDarkLift = min(120, framePhysics.maxSafeShadowLift)
                var colorBlacksUpper: Int32 = min(max(p.maxBlacksLift, 0), min(30, maxDarkLift))
                // Density-aware (evShift) highlight/shadow adaptation for open-toe flavors (e.g., Carmencita):
                // - Dense/overexposed frames (ev > +0.35): let midtones breathe and soften highlight shoulder.
                // - Thin/underexposed frames (ev < -0.35): hold blacks firmer and damp chroma grain.
                if p.maxBlacksLift > 0 && !effectiveGrey && !options.isSlide {
                    if ev > 0.35 {
                        let denseT = Float(min(max((ev - 0.35) / 1.15, 0.0), 1.0))
                        midL = min(0.88, midL + 0.018 * denseT)
                        whtL = max(midL + 0.08, whtL - 0.012 * denseT)
                        hiL = max(midL + 0.05, hiL - 0.010 * denseT)
                    } else if ev < -0.35 {
                        let thinT = Float(min(max((-ev - 0.35) / 1.15, 0.0), 1.0))
                        blkL = max(0.03, blkL - 0.022 * thinT)
                        colorBlacksUpper = Int32((Float(colorBlacksUpper) * (1.0 - thinT)).rounded())
                        baseC85 = max(0.10, baseC85 * (1.0 - 0.08 * thinT))
                    }
                }
                let colorDarksUpperBase: Int32
                if sc.backlitWeight >= 0.45 && hasSkin {
                    colorDarksUpperBase = 45
                } else if options.flavor == .nlp {
                    // LabLookDNA.nlp blackPin + asymmetric wBlk anchor true blacks; let darks open shadow detail.
                    colorDarksUpperBase = 30
                } else if !hasFaces && (s.darkFrac >= 0.22 || bBL >= 0.35 || bLK >= 0.35) {
                    colorDarksUpperBase = (options.flavor == .frontier) ? 15 : 20
                } else {
                    colorDarksUpperBase = 25
                }
                let colorDarksLower: Int32 = p.darksLower
                let colorDarksUpper = min(colorDarksUpperBase, maxDarkLift)
                let greyDarksUpper = min(Int32(180), maxDarkLift)
                let darksRange: ClosedRange<Int32> = effectiveGrey
                    ? min(-180, greyDarksUpper)...greyDarksUpper
                    : min(colorDarksLower, colorDarksUpper)...colorDarksUpper

                // Only apply subject priority lightness floor to actual detected faces with skin pixels;
                // never lift dark jackets, hair, or silhouettes via Vision's generic subjectMask.
                let subjectMinL: Float = hasFaces ? 0.42 : 0.0

                let target = ClosedLoopSolver.TargetSpec(
                    targetMidL: midL,
                    targetWhiteL: whtL,
                    targetBlackL: blkL,
                    targetHighL: hiL,
                    targetShadowL: shL,
                    targetNeutralShiftAB: effectiveGrey ? .zero : targetGlobalAB,
                    targetHighlightShiftAB: effectiveGrey ? .zero : targetHiAB,
                    targetShadowShiftAB: effectiveGrey ? .zero : targetShAB,
                    targetChroma85: effectiveGrey ? 0.0 : baseC85,
                    preferredSaturation: effectiveGrey ? 0 : prefSat,
                    minSaturation: effectiveGrey ? 0 : minSat,
                    maxSaturation: effectiveGrey ? 0 : maxSat,
                    preferredSkinHueRadians: Oklab.preferredSkinHueRadians,
                    protectSkin: hasSkin,
                    isGrey: effectiveGrey,
                    scope: scope,
                    moodMode: mood,
                    wbConfidence: Float(illum.confidence),
                    highlightConfidence: Float(illum.highlightConfidence),
                    shadowConfidence: Float(illum.shadowConfidence),
                    contrastRegularization: Float(1.0 / max(framePhysics.contrastPriorScale, 0.7)),
                    contrastRange: flavorContrastRange,
                    lightsRange: effectiveGrey ? -220...180 : -95...45,
                    darksRange: darksRange,
                    whitesRange: effectiveGrey ? -200...180 : -100...55,
                    blacksRange: effectiveGrey ? -200...160 : -85...colorBlacksUpper,
                    shadowCrossLimit: 25,
                    maxShadowGreen: frameMaxShadowGreen,
                    maxToneDeltaFromInitial: (f.postPfdRpd != nil) ? nil : (effectiveGrey ? 75 : 95),
                    preferredContrast: preferredContrast,
                    labLook: selectedLabLook,
                    rpdOutputCurve: options.rpdOutputCurve,
                    subjectMinL: subjectMinL
                )

                let sol = ClosedLoopSolver.solve(
                    samples: samples,
                    initial: warmStart,
                    target: target,
                    tasteBias: nil
                )
                finalResult = sol.result
                residualDeltaE = sol.residualDeltaE
                skinProtected = sol.skinProtected
                crossoverCorrected = sol.crossoverCorrected
                allDeltaEs.append(sol.residualDeltaE)
            } else {
                let biased = ClosedLoopSolver.applyTasteBiasAndClamp(
                    warmStart,
                    bias: options.tasteBias,
                    scope: scope,
                    isGrey: effectiveGrey
                )
                finalResult = biased
                residualDeltaE = nil
                skinProtected = hasSkin
                crossoverCorrected = biased.highlightRed != 0 || biased.highlightGreen != 0 || biased.highlightBlue != 0
                    || biased.shadowRed != 0 || biased.shadowGreen != 0 || biased.shadowBlue != 0
            }

            if !effectiveGrey { allCCTs.append(illum.cctKelvin) }

            let diagnosis = buildFrameDiagnosis(
                result: finalResult,
                scene: sc,
                illuminant: illum,
                physics: framePhysics,
                evShift: ev,
                sessionID: sid,
                mood: mood,
                scope: scope,
                bwGrade: options.bwGrade,
                isGrey: effectiveGrey,
                skinProtected: skinProtected,
                crossoverCorrected: crossoverCorrected,
                residualDeltaE: residualDeltaE,
                semantic: f.semantic
            )
            outResults[f.index] = AutoGradeResultV2(
                result: finalResult,
                labLook: selectedLabLook,
                diagnosis: diagnosis
            )
        }

        // 3.5. Stage 6.5 — Roll-Level Session Tone Consistency Pass
        if options.useSessionGraph && (scope == .all || scope == .toneOnly) {
            let indexToPos = Dictionary(uniqueKeysWithValues: frames.enumerated().map { ($0.element.index, $0.offset) })
            let fallbackConRange: ClosedRange<Int32>
            if effectiveGrey {
                fallbackConRange = -60...240
            } else if options.rpdOutputCurve == .linearDensity {
                let upper = max(p.contrastRange.upperBound, options.flavor == .frontier ? 130 : 95)
                fallbackConRange = p.contrastRange.lowerBound...upper
            } else {
                fallbackConRange = p.contrastRange
            }

            for session in graph.sessions where session.frameIndices.count >= 2 {
                let validIndices = session.frameIndices.filter { outResults[$0] != nil && indexToPos[$0] != nil }
                guard validIndices.count >= 2 else { continue }
                let conSamples: [(Double, Double)] = validIndices.map { idx in
                    let pos = indexToPos[idx]!
                    let w = max(0.2, illuminants[pos].confidence)
                    return (Double(outResults[idx]!.result.contrast), w)
                }
                let baseBrSamples: [(Double, Double)] = validIndices.map { idx in
                    let pos = indexToPos[idx]!
                    let w = max(0.2, illuminants[pos].confidence)
                    let baseBr = Double(outResults[idx]!.result.brightness) + evShifts[pos] * 120.0
                    return (baseBr, w)
                }
                let medC = weightedMedian(conSamples)
                let medBaseBr = weightedMedian(baseBrSamples)

                for idx in validIndices {
                    let pos = indexToPos[idx]!
                    let sc = scenes[pos]
                    guard max(sc.backlitWeight, max(sc.highKeyWeight, sc.lowKeyWeight)) < 0.55 else { continue }
                    guard var entry = outResults[idx] else { continue }
                    let conRange = contrastRangeByFrame[idx] ?? fallbackConRange
                    let targetBr = medBaseBr - evShifts[pos] * 120.0
                    let nextC = 0.75 * Double(entry.result.contrast) + 0.25 * medC
                    let nextBr = 0.80 * Double(entry.result.brightness) + 0.20 * targetBr
                    entry.result.contrast = snapTo5(nextC, deadzone: 0.0, range: conRange)
                    entry.result.brightness = snapTo5(nextBr, deadzone: 0.0, range: -260...260)
                    outResults[idx] = entry
                }
            }
        }

        // 4. Roll-level diagnosis summary
        let medEV = median(evShifts)
        let medCCT: Double? = effectiveGrey || allCCTs.isEmpty ? nil : median(allCCTs)
        let meanDE: Double? = allDeltaEs.isEmpty ? nil : allDeltaEs.reduce(0.0, +) / Double(allDeltaEs.count)
        let sessionCount = graph.sessions.count
        let rollSummaryText: String
        if effectiveGrey {
            rollSummaryText = "B&W \(options.bwGrade.shortName) · \(n) frames across \(sessionCount) \(sessionCount == 1 ? "session" : "sessions")"
        } else {
            let cctStr = medCCT.map { " · ~\(Int(($0 / 50.0).rounded()) * 50)K" } ?? ""
            rollSummaryText = "\(options.flavor.displayName) (\(mood.displayName)) · \(n) frames, \(sessionCount) \(sessionCount == 1 ? "session" : "sessions")\(cctStr)"
        }
        var rollTags: [String] = [options.flavor.displayName, mood.displayName]
        if maxAging >= 0.35 { rollTags.append("Aged Base") }
        if skinFrameCount > 0 { rollTags.append("\(skinFrameCount) Portraits") }
        if options.useClosedLoop { rollTags.append("Closed-Loop") }

        let rollDiag = AutoGradeDiagnosis(
            summary: rollSummaryText,
            exposureNote: formatExposureNote(ev: medEV),
            illuminantNote: medCCT.map { "Median CCT ~\(Int(($0 / 50.0).rounded()) * 50)K across \(sessionCount) lighting \(sessionCount == 1 ? "session" : "sessions")" },
            crossoverNote: nil,
            skinNote: skinFrameCount > 0 ? "Skin hue protection active on \(skinFrameCount)/\(n) frames" : nil,
            stockNote: maxAgingPhysics.stockLabel + (maxAgingPhysics.baseFogNote.map { " · \($0)" } ?? ""),
            detailLines: graph.sessions.map { "\($0.label) (\($0.frameIndices.count) frames)" },
            tags: rollTags,
            confidence: allCCTs.isEmpty ? 0.8 : illuminants.reduce(0.0) { $0 + $1.confidence } / Double(max(n, 1)),
            sessionID: nil,
            estimatedEVShift: medEV,
            estimatedCCTKelvin: medCCT,
            skinProtected: skinFrameCount > 0,
            filmAgingScore: maxAging,
            crossoverCorrected: outResults.values.contains { $0.diagnosis.crossoverCorrected },
            closedLoopResidualDeltaE: meanDE
        )

        let directorNotes: String? = (sessionCount > 1)
            ? "Detected \(sessionCount) lighting sessions: " + graph.sessions.map(\.label).joined(separator: ", ")
            : nil

        return SolveOutputV2(
            results: outResults,
            sessionAssignments: graph.sessionAssignments,
            rollSummary: rollDiag,
            labDirectorNotes: directorNotes,
            sessionSummary: graph.summary
        )
    }

    // MARK: - V2 Helpers

    struct BWGradeModifiers {
        var contrastScale: Double = 1.0
        var contrastOffset: Double = 0.0
        var brightnessOffset: Double = 0.0
        var midOffset: Double = 0.0
        var whiteOffset: Double = 0.0
        var blackOffset: Double = 0.0
        var whitesOffset: Double = 0.0
        var blacksOffset: Double = 0.0
    }

    static func bwGradeParameters(_ grade: BWGrade, isGrey: Bool) -> BWGradeModifiers {
        guard isGrey else { return BWGradeModifiers() }
        switch grade {
        case .soft15:
            return BWGradeModifiers(contrastScale: 0.72, contrastOffset: -15, midOffset: 4, whiteOffset: -4, blackOffset: 4, whitesOffset: -10, blacksOffset: 15)
        case .classic25:
            return BWGradeModifiers()
        case .punch35:
            return BWGradeModifiers(contrastScale: 1.25, contrastOffset: 25, midOffset: -4, whiteOffset: 4, blackOffset: -3, whitesOffset: 15, blacksOffset: -15)
        case .highKey:
            return BWGradeModifiers(contrastScale: 0.90, brightnessOffset: 30, midOffset: 20, whiteOffset: 5, blackOffset: 6, whitesOffset: 15, blacksOffset: 20)
        case .seleniumSplit:
            return BWGradeModifiers(contrastScale: 1.12, contrastOffset: 12, blackOffset: -3, blacksOffset: -12)
        }
    }

    /// Converts a small zero-centered log10 RGB shift into an approximate Oklab `(da, db)` shift around `base` linear reflectance.
    static func logCastToOklabShift(_ logShift: SIMD3<Double>, base: Double = 0.184) -> SIMD2<Float> {
        let r = Float(min(max(base * pow(10.0, logShift.x * 2.2), 0.0), 1.0))
        let g = Float(min(max(base * pow(10.0, logShift.y * 2.2), 0.0), 1.0))
        let b = Float(min(max(base * pow(10.0, logShift.z * 2.2), 0.0), 1.0))
        let lab = Oklab.linearToOklab(SIMD3<Float>(r, g, b))
        return SIMD2<Float>(lab.a, lab.b)
    }

    static func formatExposureNote(ev: Double) -> String {
        let rounded = String(format: "%+.1f EV", ev)
        if ev <= -0.6 {
            return "\(rounded) (underexposed) — lifted midtones while protecting highlights"
        } else if ev >= 0.6 {
            return "\(rounded) (overexposed) — anchored highlights and shadow depth"
        }
        return "\(rounded) (balanced)"
    }

    static func buildFrameDiagnosis(
        result: Result,
        scene: SceneProfile,
        illuminant: ColorConstancy.IlluminantEstimate,
        physics: FilmPhysics.FilmPhysicsProfile,
        evShift: Double,
        sessionID: Int,
        mood: MoodMode,
        scope: AutoGradeScope,
        bwGrade: BWGrade,
        isGrey: Bool,
        skinProtected: Bool,
        crossoverCorrected: Bool,
        residualDeltaE: Double?,
        semantic: SemanticFrameContext?
    ) -> AutoGradeDiagnosis {
        let exposureNote = formatExposureNote(ev: evShift)
        let cctRounded = Int((illuminant.cctKelvin / 50.0).rounded()) * 50
        let tungstenSuffix: String
        if !isGrey, physics.isTungstenBalanced, let recCCT = physics.recommendedCCTKelvin {
            tungstenSuffix = " · stock \(Int(recCCT.rounded()))K"
        } else {
            tungstenSuffix = ""
        }
        let illumNote: String? = isGrey ? nil : String(
            format: "~%dK (Duv %+.003f)%@ · %@ (%.0f%% CCT / %.0f%% tint)",
            cctRounded,
            illuminant.tintDuv,
            tungstenSuffix,
            mood.displayName,
            mood.cctAdaptationFactor * 100.0,
            mood.tintAdaptationFactor * 100.0
        )
        let crossNote: String? = crossoverCorrected
            ? "Corrected highlight/shadow crossover (Hi \(result.highlightRed)/\(result.highlightGreen)/\(result.highlightBlue), Sh \(result.shadowRed)/\(result.shadowGreen)/\(result.shadowBlue))"
            : nil
        let skinNote: String?
        if let faces = semantic?.faceCount, faces > 0 {
            skinNote = "Protected \(faces) \(faces == 1 ? "face" : "faces") from hue/chroma drift"
        } else if skinProtected {
            skinNote = "Protected skin-locus midtones"
        } else {
            skinNote = nil
        }
        let stockNote = physics.baseFogNote.map { "\(physics.stockLabel) · \($0)" } ?? physics.stockLabel

        var tags: [String] = []
        if scope != .all { tags.append(scope.displayName) }
        if isGrey {
            tags.append(bwGrade.shortName)
        } else {
            tags.append(cctRounded < 4000 ? "Tungsten" : (cctRounded > 6500 ? "Cool" : "Daylight"))
            if physics.isTungstenBalanced {
                tags.append("Tungsten \(Int((physics.recommendedCCTKelvin ?? 3200.0).rounded()))K")
            }
        }
        if skinProtected { tags.append("Skin Safe") }
        if physics.agingScore >= 0.35 { tags.append("Aged Base") }
        if crossoverCorrected { tags.append("X-Over") }
        if residualDeltaE != nil { tags.append("Closed-Loop") }

        var details: [String] = [
            "Scene: \(scene.kind.displayName) · Session S\(sessionID + 1)",
            "Endpoints: W \(result.whites >= 0 ? "+" : "")\(result.whites) / B \(result.blacks >= 0 ? "+" : "")\(result.blacks)",
        ]
        if let de = residualDeltaE {
            details.append(String(format: "Oklab residual ΔE OK: %.4f (%.1f ΔE×100)", de, de * 100.0))
        }
        if let fog = physics.baseFogNote {
            details.append(fog)
        }

        let summary: String
        if isGrey {
            summary = "B&W \(bwGrade.shortName) · \(String(format: "%+.1f EV", evShift)) · C \(result.contrast)"
        } else if scope == .wbOnly {
            summary = "WB ~\(cctRounded)K · RGB \(result.red)/\(result.green)/\(result.blue)"
        } else {
            summary = "\(scene.kind.displayName) · \(String(format: "%+.1f EV", evShift)), ~\(cctRounded)K\(skinProtected ? ", skin safe" : "")"
        }

        let confidence: Double
        if let de = residualDeltaE {
            let conv = max(0.0, min(1.0, 1.0 - de * 4.0))
            confidence = min(1.0, max(0.15, 0.55 * illuminant.confidence + 0.45 * conv))
        } else {
            confidence = illuminant.confidence
        }

        return AutoGradeDiagnosis(
            summary: summary,
            exposureNote: exposureNote,
            illuminantNote: illumNote,
            crossoverNote: crossNote,
            skinNote: skinNote,
            stockNote: stockNote,
            detailLines: details,
            tags: tags,
            confidence: confidence,
            sessionID: sessionID,
            estimatedEVShift: evShift,
            estimatedCCTKelvin: isGrey ? nil : illuminant.cctKelvin,
            skinProtected: skinProtected,
            filmAgingScore: physics.agingScore,
            crossoverCorrected: crossoverCorrected,
            closedLoopResidualDeltaE: residualDeltaE
        )
    }

}
