import Foundation
import PakonImageCore

private func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    let d = e1 - e0
    guard abs(d) >= 1e-12 else { return x >= e1 ? 1 : 0 }
    let t = min(max((x - e0) / d, 0), 1)
    return t * t * (3 - 2 * t)
}

@inline(__always)
private func rec709Luma(_ img: ImageU8, y: Int, x: Int) -> Double {
    let i = (y * img.cols + x) * img.channels
    guard img.channels >= 3 else { return Double(img.data[i]) }
    return Double((2126 * Int(img.data[i]) + 7152 * Int(img.data[i + 1]) + 722 * Int(img.data[i + 2]) + 5000) / 10000)
}

extension AutoGrade {
    /// Computes continuous, orientation-invariant scene descriptors and blended tone-prior offsets.
    public static func analyzeScene(
        _ s: FrameStats,
        semantic: SemanticFrameContext? = nil,
        image: ImageU8? = nil
    ) -> SceneProfile {
        let span = max(24.0, s.y98 - s.y02)

        // 1. High-key (snow / bright clouds)
        let hkPrimary = smoothstep(0.18, 0.34, s.brightNeutralFrac) * smoothstep(132, 162, s.y50)
            * smoothstep(156, 180, s.y75) * smoothstep(172, 188, s.y95)
        let hkSecondary = smoothstep(0.14, 0.24, s.brightNeutralFrac) * smoothstep(126, 146, s.y50)
            * smoothstep(148, 168, s.y75) * max(smoothstep(0.08, 0.16, s.skyCoolFrac), smoothstep(0.07, 0.14, s.darkFrac))
        var wHK = max(hkPrimary, hkSecondary)
        if let sem = semantic {
            wHK = min(1, max(wHK, wHK + 0.35 * smoothstep(0.18, 0.50, sem.snowOrCloudFraction)
                * smoothstep(125, 160, s.y50) * (1 - wHK)))
            if sem.hasFaces || sem.subjectFraction > 0.35 {
                wHK *= 1 - 0.55 * smoothstep(160, 125, s.y50)
            }
        }

        // 2. Backlit silhouette (single-pass spatial gradient + optional Vision subject/skin mask gap)
        var subjectLumaGap = 0.0, wVision = 0.0
        var grad = max(0.0, s.upperHalfMeanY - s.lowerHalfMeanY)
        if let img = image, img.rows >= 2, img.cols >= 2, img.channels >= 3 || img.channels == 1 {
            let ys = min(img.rows - 1, Int((Double(img.rows) * 0.06).rounded())), ye = max(ys + 1, img.rows - ys)
            let xs = min(img.cols - 1, Int((Double(img.cols) * 0.06).rounded())), xe = max(xs + 1, img.cols - xs)
            let midY = (ys + ye) / 2, midX = (xs + xe) / 2
            let step = max(1, Int(sqrt(Double(max(1, (ye - ys) * (xe - xs))) / 4000.0).rounded()))
            let mask: [Float]? = {
                guard let sem = semantic, sem.maskWidth > 0, sem.maskHeight > 0 else { return nil }
                let n = sem.maskWidth * sem.maskHeight
                if let sm = sem.subjectMask, sm.count == n { return sm }
                if let sk = sem.skinMask, sk.count == n { return sk }
                return nil
            }()
            var uS = 0.0, lS = 0.0, lfS = 0.0, rtS = 0.0, uN = 0, lN = 0, lfN = 0, rtN = 0
            var subS = 0.0, bgS = 0.0, subN = 0, bgN = 0
            for y in stride(from: ys, to: ye, by: step) {
                let my = mask != nil ? min(semantic!.maskHeight - 1, (y * semantic!.maskHeight) / img.rows) : 0
                for x in stride(from: xs, to: xe, by: step) {
                    let yv = rec709Luma(img, y: y, x: x)
                    if y < midY { uS += yv; uN += 1 } else { lS += yv; lN += 1 }
                    if x < midX { lfS += yv; lfN += 1 } else { rtS += yv; rtN += 1 }
                    if let mask, let sem = semantic {
                        let w = mask[my * sem.maskWidth + min(sem.maskWidth - 1, (x * sem.maskWidth) / img.cols)]
                        if w > 0.5 { subS += yv; subN += 1 } else if w < 0.2 { bgS += yv; bgN += 1 }
                    }
                }
            }
            let uM = uN > 0 ? uS / Double(uN) : s.upperHalfMeanY, lM = lN > 0 ? lS / Double(lN) : s.lowerHalfMeanY
            let lfM = lfN > 0 ? lfS / Double(lfN) : 0, rtM = rtN > 0 ? rtS / Double(rtN) : 0
            grad = max(abs(uM - lM), abs(lfM - rtM))
            if subN >= 8 && bgN >= 8 {
                let subM = subS / Double(subN), bgM = bgS / Double(bgN)
                subjectLumaGap = max(0, bgM - subM)
                wVision = smoothstep(42, 95, subjectLumaGap) * smoothstep(192, 230, s.y95) * smoothstep(170, 115, subM)
            }
        }

        let wBimodal = smoothstep(0.24, 0.40, s.darkFrac) * smoothstep(50, 26, s.y25)
            * smoothstep(200, 228, s.y95) * smoothstep(155, 195, s.y95 - s.y25)
        let wGrad = smoothstep(55, 90, grad) * smoothstep(0.22, 0.36, s.darkFrac)
            * smoothstep(48, 28, s.y25) * smoothstep(200, 225, s.y95)
        // Preserve high-key snow/cloud scenes even with a dark subject (e.g., skier in snow).
        let wVisionOverride = wVision * (1 - smoothstep(0.35, 0.65, semantic?.snowOrCloudFraction ?? 0))
        if wVisionOverride > 0 { wHK *= 1 - 0.8 * wVisionOverride }
        let wBL = min(max(max(wVisionOverride, max(wVision, max(wGrad, 0.85 * wBimodal)) * (1 - 0.8 * wHK)), 0), 1)

        // 3. Low-key shadow & 4. Flat / hazy
        var wLK = smoothstep(94, 68, s.y50) * smoothstep(0.28, 0.46, s.darkFrac) * (1 - 0.85 * wBL) * (1 - 0.9 * wHK)
        if semantic?.hasFaces == true { wLK *= 0.60 }
        let wFH = smoothstep(178, 138, span) * smoothstep(0.14, 0.04, s.darkFrac)
            * (1 - 0.75 * wHK) * (1 - 0.75 * wBL) * (1 - 0.75 * wLK)
        let hkDarkT = max(smoothstep(0.08, 0.12, s.darkFrac), smoothstep(14, 10, s.y02))
        return buildSceneProfile(wHK: wHK, wBL: wBL, wLK: wLK, wFH: wFH, subjectLumaGap: subjectLumaGap, hkDarks: -15 - 20 * hkDarkT)
    }

    private static func buildSceneProfile(
        wHK: Double, wBL: Double, wLK: Double, wFH: Double, subjectLumaGap: Double, hkDarks: Double
    ) -> SceneProfile {
        let maxW = max(wHK, max(wBL, wLK))
        let maxCap: Double? = maxW >= 0.35 ? {
            let target = (85 * wHK + 135 * wBL + 145 * wLK) / max(wHK + wBL + wLK, 1e-9)
            return 175 + (target - 175) * min(max((maxW - 0.35) / 0.65, 0), 1)
        }() : nil
        let bestW = max(maxW, wFH)
        let kind: SceneKind = bestW < 0.45 ? .standard
            : (wHK >= wBL && wHK >= wLK && wHK >= wFH) ? .brightCloudOrSnow
            : (wBL >= wLK && wBL >= wFH) ? .backlitSilhouette
            : (wLK >= wFH ? .lowKeyShadow : .flatHazy)
        return SceneProfile(
            kind: kind,
            targetMidOffset: 56 * wHK + 8 * wBL - 40 * wLK,
            targetSpanOffset: -20 * wHK - 4 * wBL - 4 * wLK,
            contrastScale: min(max(1 - 0.55 * wHK - 0.22 * wBL - 0.20 * wLK - 0.08 * wFH, 0.42), 1),
            maxContrastCap: maxCap,
            lightsOffset: 55 * wHK - 20 * wBL + 10 * wLK + 25 * wFH,
            darksOffset: hkDarks * wHK + 25 * wBL + 5 * wLK - 45 * wFH,
            highKeyWeight: wHK, backlitWeight: wBL, lowKeyWeight: wLK, flatHazyWeight: wFH,
            subjectLumaGap: subjectLumaGap
        )
    }

    /// Smoothly pulls per-frame high-key and low-key scene weights 30% toward the session median.
    public static func poolSceneProfiles(
        _ profiles: [SceneProfile], sessionAssignments: [Int: Int], frameIndices: [Int]
    ) -> [SceneProfile] {
        guard profiles.count == frameIndices.count, profiles.count >= 2 else { return profiles }
        var groups: [Int: [Int]] = [:]
        for pos in profiles.indices {
            if let sid = sessionAssignments[frameIndices[pos]] { groups[sid, default: []].append(pos) }
        }
        var out = profiles
        for positions in groups.values where positions.count >= 2 {
            let medHK = median(positions.map { profiles[$0].highKeyWeight })
            let medLK = median(positions.map { profiles[$0].lowKeyWeight })
            for pos in positions {
                let p = profiles[pos]
                let hkDarks = p.highKeyWeight > 1e-6
                    ? min(max((p.darksOffset - 25 * p.backlitWeight - 5 * p.lowKeyWeight + 45 * p.flatHazyWeight) / p.highKeyWeight, -35), -15)
                    : -15
                out[pos] = buildSceneProfile(
                    wHK: 0.70 * p.highKeyWeight + 0.30 * medHK, wBL: p.backlitWeight,
                    wLK: 0.70 * p.lowKeyWeight + 0.30 * medLK, wFH: p.flatHazyWeight,
                    subjectLumaGap: p.subjectLumaGap, hkDarks: hkDarks
                )
            }
        }
        return out
    }
}
