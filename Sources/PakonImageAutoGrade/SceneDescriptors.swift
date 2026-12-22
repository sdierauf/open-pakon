import Foundation
import PakonImageCore

private func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    let denom = e1 - e0
    guard abs(denom) >= 1e-12 else { return x >= e1 ? 1.0 : 0.0 }
    let t = min(max((x - e0) / denom, 0.0), 1.0)
    return t * t * (3.0 - 2.0 * t)
}

@inline(__always)
private func rec709Luma(_ img: ImageU8, y: Int, x: Int) -> Int {
    let base = (y * img.cols + x) * img.channels
    if img.channels >= 3 {
        let r = Int(img.data[base])
        let g = Int(img.data[base + 1])
        let b = Int(img.data[base + 2])
        return (2126 * r + 7152 * g + 722 * b + 5000) / 10000
    } else {
        return Int(img.data[base])
    }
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
        let primaryHK = smoothstep(0.18, 0.34, s.brightNeutralFrac)
            * smoothstep(132.0, 162.0, s.y50)
            * smoothstep(156.0, 180.0, s.y75)
            * smoothstep(172.0, 188.0, s.y95)
        let secondaryHK = smoothstep(0.14, 0.24, s.brightNeutralFrac)
            * smoothstep(126.0, 146.0, s.y50)
            * smoothstep(148.0, 168.0, s.y75)
            * max(smoothstep(0.08, 0.16, s.skyCoolFrac), smoothstep(0.07, 0.14, s.darkFrac))
        var wHK = max(primaryHK, secondaryHK)

        if let sem = semantic {
            wHK = min(
                1.0,
                max(
                    wHK,
                    wHK + 0.35 * smoothstep(0.18, 0.50, sem.snowOrCloudFraction)
                        * smoothstep(125.0, 160.0, s.y50)
                        * (1.0 - wHK)
                )
            )
        }
        if semantic?.hasFaces == true || (semantic?.subjectFraction ?? 0.0) > 0.35 {
            wHK *= (1.0 - 0.55 * smoothstep(160.0, 125.0, s.y50))
        }

        // 2. Backlit silhouette (orientation-invariant)
        var subjectLumaGap = 0.0
        var wVision = 0.0

        if let img = image,
           img.rows >= 1, img.cols >= 1,
           img.channels >= 3 || img.channels == 1,
           let sem = semantic,
           sem.maskWidth > 0, sem.maskHeight > 0 {
            let expectedCount = sem.maskWidth * sem.maskHeight
            let activeMask: [Float]?
            if let sm = sem.subjectMask, sm.count == expectedCount {
                activeMask = sm
            } else if let sk = sem.skinMask, sk.count == expectedCount {
                activeMask = sk
            } else {
                activeMask = nil
            }

            if let mask = activeMask {
                let targetSamples = 4000.0
                let strideF = max(1.0, sqrt(Double(expectedCount) / targetSamples))
                let step = max(1, Int(strideF.rounded()))

                var subjSum = 0.0
                var subjCount = 0
                var bgSum = 0.0
                var bgCount = 0

                var my = 0
                while my < sem.maskHeight {
                    let iy = min(img.rows - 1, (my * img.rows) / sem.maskHeight)
                    let rowOffset = my * sem.maskWidth
                    var mx = 0
                    while mx < sem.maskWidth {
                        let w = mask[rowOffset + mx]
                        if w > 0.5 || w < 0.2 {
                            let ix = min(img.cols - 1, (mx * img.cols) / sem.maskWidth)
                            let luma = Double(rec709Luma(img, y: iy, x: ix))
                            if w > 0.5 {
                                subjSum += luma
                                subjCount += 1
                            } else {
                                bgSum += luma
                                bgCount += 1
                            }
                        }
                        mx += step
                    }
                    my += step
                }

                if subjCount >= 8 && bgCount >= 8 {
                    let subjMeanY = subjSum / Double(subjCount)
                    let bgMeanY = bgSum / Double(bgCount)
                    subjectLumaGap = max(0.0, bgMeanY - subjMeanY)
                    wVision = smoothstep(42.0, 95.0, subjectLumaGap)
                        * smoothstep(192.0, 230.0, s.y95)
                        * smoothstep(170.0, 115.0, subjMeanY)
                }
            }
        }

        let wBimodal = smoothstep(0.24, 0.40, s.darkFrac)
            * smoothstep(50.0, 26.0, s.y25)
            * smoothstep(200.0, 228.0, s.y95)
            * smoothstep(155.0, 195.0, s.y95 - s.y25)

        let grad: Double
        if let img = image,
           img.rows >= 2, img.cols >= 2,
           img.channels >= 3 || img.channels == 1 {
            let yStart = min(img.rows - 1, Int((Double(img.rows) * 0.06).rounded()))
            let yEnd = max(yStart + 1, img.rows - yStart)
            let xStart = min(img.cols - 1, Int((Double(img.cols) * 0.06).rounded()))
            let xEnd = max(xStart + 1, img.cols - xStart)
            let midY = (yStart + yEnd) / 2
            let midX = (xStart + xEnd) / 2

            let roiPixels = Double(max(1, (yEnd - yStart) * (xEnd - xStart)))
            let step = max(1, Int(sqrt(roiPixels / 4000.0).rounded()))

            var upperSum = 0.0
            var upperCount = 0
            var lowerSum = 0.0
            var lowerCount = 0
            var leftSum = 0.0
            var leftCount = 0
            var rightSum = 0.0
            var rightCount = 0

            var y = yStart
            while y < yEnd {
                var x = xStart
                while x < xEnd {
                    let luma = Double(rec709Luma(img, y: y, x: x))
                    if y < midY {
                        upperSum += luma
                        upperCount += 1
                    } else {
                        lowerSum += luma
                        lowerCount += 1
                    }
                    if x < midX {
                        leftSum += luma
                        leftCount += 1
                    } else {
                        rightSum += luma
                        rightCount += 1
                    }
                    x += step
                }
                y += step
            }

            let upperMean = upperCount > 0 ? upperSum / Double(upperCount) : s.upperHalfMeanY
            let lowerMean = lowerCount > 0 ? lowerSum / Double(lowerCount) : s.lowerHalfMeanY
            let leftMean = leftCount > 0 ? leftSum / Double(leftCount) : 0.0
            let rightMean = rightCount > 0 ? rightSum / Double(rightCount) : 0.0
            grad = max(abs(upperMean - lowerMean), abs(leftMean - rightMean))
        } else {
            grad = max(0.0, s.upperHalfMeanY - s.lowerHalfMeanY)
        }

        let wGrad = smoothstep(55.0, 90.0, grad)
            * smoothstep(0.22, 0.36, s.darkFrac)
            * smoothstep(48.0, 28.0, s.y25)
            * smoothstep(200.0, 225.0, s.y95)

        // Only let Vision subject-vs-surround override high-key classification when the frame
        // does not show overwhelming snow/cloud dominance (e.g., skier in snow stays high-key,
        // while a backlit portrait against a bright window/wall switches to backlitSilhouette).
        let snowCloudDamp = smoothstep(0.35, 0.65, semantic?.snowOrCloudFraction ?? 0.0)
        let wVisionOverride = wVision * (1.0 - snowCloudDamp)
        if wVisionOverride > 0.0 {
            wHK *= (1.0 - 0.8 * wVisionOverride)
        }
        let nonOverrideBL = max(wVision, max(wGrad, 0.85 * wBimodal)) * (1.0 - 0.8 * wHK)
        let wBL = min(max(max(wVisionOverride, nonOverrideBL), 0.0), 1.0)

        // 3. Low-key shadow
        var wLK = smoothstep(94.0, 68.0, s.y50)
            * smoothstep(0.28, 0.46, s.darkFrac)
            * (1.0 - 0.85 * wBL)
            * (1.0 - 0.9 * wHK)
        if semantic?.hasFaces == true {
            wLK *= 0.60
        }

        // 4. Flat / hazy
        let wFH = smoothstep(178.0, 138.0, span)
            * smoothstep(0.14, 0.04, s.darkFrac)
            * (1.0 - 0.75 * wHK)
            * (1.0 - 0.75 * wBL)
            * (1.0 - 0.75 * wLK)

        return buildSceneProfile(
            wHK: wHK,
            wBL: wBL,
            wLK: wLK,
            wFH: wFH,
            subjectLumaGap: subjectLumaGap,
            darkFrac: s.darkFrac,
            y02: s.y02
        )
    }

    static func buildSceneProfile(
        wHK: Double,
        wBL: Double,
        wLK: Double,
        wFH: Double,
        subjectLumaGap: Double,
        darkFrac: Double,
        y02: Double
    ) -> SceneProfile {
        let hkDarkT = max(smoothstep(0.08, 0.12, darkFrac), smoothstep(14.0, 10.0, y02))
        let hkDarks = -15.0 - 20.0 * hkDarkT
        return buildSceneProfile(
            wHK: wHK,
            wBL: wBL,
            wLK: wLK,
            wFH: wFH,
            subjectLumaGap: subjectLumaGap,
            hkDarks: hkDarks
        )
    }

    private static func buildSceneProfile(
        wHK: Double,
        wBL: Double,
        wLK: Double,
        wFH: Double,
        subjectLumaGap: Double,
        hkDarks: Double
    ) -> SceneProfile {
        let targetMidOffset = 56.0 * wHK + 8.0 * wBL - 40.0 * wLK
        let targetSpanOffset = -20.0 * wHK - 4.0 * wBL - 4.0 * wLK
        let contrastScale = min(max(1.0 - 0.55 * wHK - 0.22 * wBL - 0.20 * wLK - 0.08 * wFH, 0.42), 1.0)
        let lightsOffset = 55.0 * wHK - 20.0 * wBL + 10.0 * wLK + 25.0 * wFH
        let darksOffset = hkDarks * wHK + 25.0 * wBL + 5.0 * wLK - 45.0 * wFH

        let maxW = max(wHK, max(wBL, wLK))
        let maxContrastCap: Double?
        if maxW >= 0.35 {
            let weightSum = max(wHK + wBL + wLK, 1e-9)
            let targetCap = (85.0 * wHK + 135.0 * wBL + 145.0 * wLK) / weightSum
            let t = min(max((maxW - 0.35) / 0.65, 0.0), 1.0)
            maxContrastCap = 175.0 + (targetCap - 175.0) * t
        } else {
            maxContrastCap = nil
        }

        let kind: SceneKind
        let bestW = max(max(wHK, wBL), max(wLK, wFH))
        if bestW < 0.45 {
            kind = .standard
        } else if wHK >= wBL && wHK >= wLK && wHK >= wFH {
            kind = .brightCloudOrSnow
        } else if wBL >= wLK && wBL >= wFH {
            kind = .backlitSilhouette
        } else if wLK >= wFH {
            kind = .lowKeyShadow
        } else {
            kind = .flatHazy
        }

        return SceneProfile(
            kind: kind,
            targetMidOffset: targetMidOffset,
            targetSpanOffset: targetSpanOffset,
            contrastScale: contrastScale,
            maxContrastCap: maxContrastCap,
            lightsOffset: lightsOffset,
            darksOffset: darksOffset,
            highKeyWeight: wHK,
            backlitWeight: wBL,
            lowKeyWeight: wLK,
            flatHazyWeight: wFH,
            subjectLumaGap: subjectLumaGap
        )
    }

    /// Smoothly pulls per-frame high-key and low-key scene weights 30% toward the session median.
    public static func poolSceneProfiles(
        _ profiles: [SceneProfile],
        sessionAssignments: [Int: Int],
        frameIndices: [Int]
    ) -> [SceneProfile] {
        guard profiles.count == frameIndices.count, profiles.count >= 2 else {
            return profiles
        }

        var groups: [Int: [Int]] = [:]
        for pos in 0..<profiles.count {
            if let sessionID = sessionAssignments[frameIndices[pos]] {
                groups[sessionID, default: []].append(pos)
            }
        }

        var out = profiles
        for (_, positions) in groups where positions.count >= 2 {
            let medHK = median(positions.map { profiles[$0].highKeyWeight })
            let medLK = median(positions.map { profiles[$0].lowKeyWeight })

            for pos in positions {
                let p = profiles[pos]
                let newHK = 0.70 * p.highKeyWeight + 0.30 * medHK
                let newLK = 0.70 * p.lowKeyWeight + 0.30 * medLK
                let hkDarks: Double
                if p.highKeyWeight > 1e-6 {
                    let residual = p.darksOffset - 25.0 * p.backlitWeight - 5.0 * p.lowKeyWeight + 45.0 * p.flatHazyWeight
                    hkDarks = min(max(residual / p.highKeyWeight, -35.0), -15.0)
                } else {
                    hkDarks = -15.0
                }
                out[pos] = buildSceneProfile(
                    wHK: newHK,
                    wBL: p.backlitWeight,
                    wLK: newLK,
                    wFH: p.flatHazyWeight,
                    subjectLumaGap: p.subjectLumaGap,
                    hkDarks: hkDarks
                )
            }
        }

        return out
    }
}
