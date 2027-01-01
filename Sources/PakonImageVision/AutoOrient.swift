import Foundation
import CoreGraphics
import Vision
import PakonImageCore

/// Suggested upright orientation expressed as clockwise 90° quarter turns in `0...3`.
public struct AutoOrientSuggestion: Codable, Equatable, Hashable, Sendable {
    public var quarterTurnsCW: Int
    public var confidence: Double
    public var reason: String

    public init(quarterTurnsCW: Int, confidence: Double, reason: String) {
        self.quarterTurnsCW = posMod(quarterTurnsCW, 4)
        self.confidence = VisionPixelUtils.clamp01(confidence)
        self.reason = reason
    }
}

/// Evaluates `0 / 90 / 180 / 270°` CW candidate rotations using Vision faces/text/horizon
/// plus a deterministic pixel sky-over-ground and vertical luminance gradient heuristic.
package enum AutoOrientDetector {
    /// Rotates an `ImageU8` clockwise by `quarterTurnsCW * 90°`.
    /// Note: `ImageTransform.rot90U8(..., k: 1)` is 90° CCW, so CW uses `posMod(-k, 4)`.
    package static func rotateClockwise(_ image: ImageU8, quarterTurnsCW: Int) -> ImageU8 {
        let turnsCW = posMod(quarterTurnsCW, 4)
        guard turnsCW != 0 else { return image }
        return ImageTransform.rot90U8(image, k: posMod(4 - turnsCW, 4))
    }

    /// Full 4-way candidate evaluation combining Vision face uprightness, horizontal text,
    /// horizon alignment, and pixel sky-over-ground / gradient heuristics.
    package static func detect(image: ImageU8, maxWorkingDimension: Int = 512) async -> AutoOrientSuggestion {
        guard image.rows > 0, image.cols > 0, image.channels > 0,
              image.data.count >= image.rows * image.cols * image.channels else {
            return AutoOrientSuggestion(quarterTurnsCW: 0, confidence: 0.0, reason: "Empty image")
        }

        let workBase = VisionPixelUtils.downsample(image, maxDimension: max(64, maxWorkingDimension))

        struct CandidateScore {
            let quarterTurnsCW: Int
            let total: Double
            let faceScore: Double
            let textScore: Double
            let horizonScore: Double
            let pixelScore: Double
        }

        var scores: [CandidateScore] = []
        scores.reserveCapacity(4)

        for turnsCW in 0..<4 {
            let candidate = rotateClockwise(workBase, quarterTurnsCW: turnsCW)
            let pixelScore = pixelOrientationScore(for: candidate)

            var faceScore = 0.0
            var textScore = 0.0
            var horizonScore = 0.0

            if let cgImage = VisionPixelUtils.makeOwnedRGBACGImage(from: candidate) {
                let handler = ImageRequestHandler(cgImage)
                var textReq = RecognizeTextRequest()
                textReq.recognitionLevel = .fast
                textReq.usesLanguageCorrection = false

                let requests: [any VisionRequest] = [
                    DetectFaceLandmarksRequest(.revision4),
                    textReq,
                    DetectHorizonRequest(),
                ]

                for await result in handler.performAll(requests) {
                    switch result {
                    case .detectFaceLandmarks(_, let faces):
                        for face in faces {
                            let rollRad = face.roll.converted(to: .radians).value
                            let rollDeg = abs(rollRad * 180.0 / .pi)
                            let upright = rollRad.isFinite ? max(0.0, cos(rollRad)) : 0.5
                            let flipped = face.boundingBox.verticallyFlipped()
                            let centerY = Double(flipped.origin.y + flipped.height * 0.5)
                            let upperBonus = centerY <= 0.65 ? 1.10 : 0.90
                            let tiltBonus = rollDeg < 35.0 ? 1.15 : 0.50
                            faceScore += Double(VisionPixelUtils.clamp01(face.confidence)) * upright * upperBonus * tiltBonus * 1.8
                        }

                    case .recognizeText(_, let observations):
                        for obs in observations {
                            let conf = Double(VisionPixelUtils.clamp01(obs.confidence))
                            guard conf >= 0.40 else { continue }
                            guard obs.transcript.count >= 2 else { continue }
                            if obs.textDirection == .rightToLeft { continue }
                            let dx = Double(obs.topRight.x - obs.topLeft.x)
                            let dy = Double(obs.topRight.y - obs.topLeft.y)
                            let horizontal = dx > 0.0 && abs(dy) < dx * 0.45
                            let uprightBonus = horizontal ? 1.0 : 0.15
                            textScore += conf * uprightBonus * 0.65
                        }

                    case .detectHorizon(_, let obs):
                        if let h = obs, h.confidence >= 0.25 {
                            let angleDeg = abs(h.angle.converted(to: .degrees).value)
                            if angleDeg.isFinite && angleDeg <= 22.0 {
                                let levelness = 1.0 - (angleDeg / 22.0)
                                horizonScore = max(horizonScore, Double(h.confidence) * levelness * 0.25)
                            }
                        }

                    case .error:
                        break

                    default:
                        break
                    }
                }
            }

            let clampedFace = min(faceScore, 4.0)
            let clampedText = min(textScore, 3.0)
            let total = clampedFace + clampedText + horizonScore + pixelScore
            scores.append(
                CandidateScore(
                    quarterTurnsCW: turnsCW,
                    total: total,
                    faceScore: clampedFace,
                    textScore: clampedText,
                    horizonScore: horizonScore,
                    pixelScore: pixelScore
                )
            )
        }

        let sorted = scores.sorted {
            if abs($0.total - $1.total) > 1e-6 { return $0.total > $1.total }
            return $0.quarterTurnsCW < $1.quarterTurnsCW
        }
        guard let best = sorted.first else {
            return AutoOrientSuggestion(quarterTurnsCW: 0, confidence: 0.0, reason: "No strong orientation cues")
        }
        let secondTotal = sorted.count > 1 ? sorted[1].total : 0.0
        let gap = max(0.0, best.total - secondTotal)

        if best.total < 0.08 || gap < 0.025 {
            return AutoOrientSuggestion(quarterTurnsCW: 0, confidence: 0.0, reason: "No strong orientation cues")
        }

        let confidence = VisionPixelUtils.clamp01((gap / max(best.total, 0.25)) * min(1.0, best.total / 0.70))
        let reason: String
        if best.faceScore >= 0.35 && best.faceScore >= best.textScore {
            reason = best.quarterTurnsCW == 0 ? "Face already upright" : "Upright face detected at \(best.quarterTurnsCW * 90)° CW"
        } else if best.textScore >= 0.25 {
            reason = best.quarterTurnsCW == 0 ? "Text already upright" : "Horizontal text detected at \(best.quarterTurnsCW * 90)° CW"
        } else if best.pixelScore >= 0.10 {
            reason = best.quarterTurnsCW == 0 ? "Sky/light gradient aligned upright" : "Sky above ground at \(best.quarterTurnsCW * 90)° CW"
        } else if best.horizonScore >= 0.10 {
            reason = "Horizon alignment"
        } else {
            reason = "Subtle upright gradient"
        }

        return AutoOrientSuggestion(
            quarterTurnsCW: best.quarterTurnsCW,
            confidence: min(confidence, 0.99),
            reason: reason
        )
    }

    /// Constant-time orientation hint using already-computed face roll angles and
    /// sky-over-ground pixel heuristics (used inside `VisionSemanticsAnalyzer`).
    static func fastHeuristic(workRGB: ImageU8?, faceRollsDegrees: [Double]) -> AutoOrientSuggestion {
        // Vision roll is CCW-positive in [-180, 180). Rotating CW by round(roll / 90) uprights the face.
        let validRolls = faceRollsDegrees.filter(\.isFinite)
        if !validRolls.isEmpty {
            var sumSin = 0.0
            var sumCos = 0.0
            for deg in validRolls {
                let rad = deg * .pi / 180.0
                sumSin += sin(rad)
                sumCos += cos(rad)
            }
            let meanRad = atan2(sumSin, sumCos)
            let meanDeg = meanRad * 180.0 / .pi
            let rMag = min(1.0, hypot(sumSin, sumCos) / Double(validRolls.count))
            let turnsCW = posMod(Int((meanDeg / 90.0).rounded()), 4)
            let nearestRightAngle = Double(Int((meanDeg / 90.0).rounded())) * 90.0
            let residual = abs(meanDeg - nearestRightAngle)
            let conf = VisionPixelUtils.clamp01(rMag * max(0.0, 1.0 - residual / 45.0) * 0.90)
            let reason = turnsCW == 0 ? "Face already upright" : "Face roll suggests \(turnsCW * 90)° CW"
            return AutoOrientSuggestion(quarterTurnsCW: turnsCW, confidence: conf, reason: reason)
        }

        guard let rgb = workRGB, rgb.rows > 0, rgb.cols > 0 else {
            return AutoOrientSuggestion(quarterTurnsCW: 0, confidence: 0.0, reason: "No strong orientation cues")
        }

        var bestTurns = 0
        var bestScore = -Double.infinity
        var secondScore = -Double.infinity
        for turnsCW in 0..<4 {
            let rotated = rotateClockwise(rgb, quarterTurnsCW: turnsCW)
            let s = pixelOrientationScore(for: rotated)
            if s > bestScore {
                secondScore = bestScore
                bestScore = s
                bestTurns = turnsCW
            } else if s > secondScore {
                secondScore = s
            }
        }
        let gap = max(0.0, bestScore - max(0.0, secondScore))
        guard bestScore >= 0.12 && gap >= 0.04 else {
            return AutoOrientSuggestion(quarterTurnsCW: 0, confidence: 0.0, reason: "No strong orientation cues")
        }
        let conf = VisionPixelUtils.clamp01((gap / max(bestScore, 0.25)) * 0.65)
        let reason = bestTurns == 0 ? "Sky/light gradient aligned upright" : "Sky above ground at \(bestTurns * 90)° CW"
        return AutoOrientSuggestion(quarterTurnsCW: bestTurns, confidence: conf, reason: reason)
    }

    /// Deterministic spatial pixel heuristic in `[0, 0.60]` favoring:
    /// - Blue/cyan/bright overcast sky concentrated in the upper 38% band.
    /// - Foliage/darker/ground tones concentrated in the lower 38% band.
    /// - Gentle brighter-top / darker-bottom vertical luminance gradient.
    static func pixelOrientationScore(for image: ImageU8) -> Double {
        let h = image.rows
        let w = image.cols
        let ch = image.channels
        guard h >= 4, w >= 4, ch > 0, image.data.count >= h * w * ch else {
            return 0.0
        }

        let topEnd = max(1, Int((Double(h) * 0.38).rounded()))
        let botStart = min(h - 1, Int((Double(h) * 0.62).rounded()))
        let strideY = max(1, h / 48)
        let strideX = max(1, w / 48)

        var topY = 0.0, botY = 0.0
        var topSky = 0.0, botSky = 0.0
        var topGround = 0.0, botGround = 0.0
        var topCount = 0, botCount = 0

        image.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            var y = 0
            while y < h {
                let inTop = y < topEnd
                let inBot = y >= botStart
                if inTop || inBot {
                    let rowOff = y * w * ch
                    var x = 0
                    while x < w {
                        let off = rowOff + x * ch
                        let px = VisionPixelUtils.unpackRGBNormalized(ptr, offset: off, channels: ch)
                        let luma = ch >= 3 ? VisionPixelUtils.luma(r: px.r, g: px.g, b: px.b) : px.r
                        var sky = 0.0
                        var ground = 0.0
                        if ch >= 3 {
                            sky = VisionPixelUtils.blueSkyStrength(
                                r: px.r, g: px.g, b: px.b,
                                requireGreenAboveRed: false,
                                bias: 0.0,
                                scale: 0.25
                            )
                            let fol = VisionPixelUtils.foliageStrength(
                                r: px.r, g: px.g, b: px.b,
                                luma: luma,
                                minBlueGap: 0.04,
                                minLuma: -1.0,
                                maxLuma: 0.75,
                                exclusiveMaxLuma: true,
                                scale: 0.16
                            )
                            if fol > 0.0 {
                                ground = fol
                            } else if luma < 0.30 {
                                ground = max(ground, (0.30 - luma) / 0.30 * 0.6)
                            }
                        }

                        if inTop {
                            topY += luma
                            topSky += sky
                            topGround += ground
                            topCount += 1
                        } else {
                            botY += luma
                            botSky += sky
                            botGround += ground
                            botCount += 1
                        }
                        x += strideX
                    }
                }
                y += strideY
            }
        }

        guard topCount > 0, botCount > 0 else { return 0.0 }
        let topMeanY = topY / Double(topCount)
        let botMeanY = botY / Double(botCount)
        let skyAdvantage = max(0.0, (topSky / Double(topCount)) - (botSky / Double(botCount)))
        let groundAdvantage = max(0.0, (botGround / Double(botCount)) - (topGround / Double(topCount)))
        let lumaAdvantage = max(0.0, topMeanY - botMeanY)

        return min(0.60, skyAdvantage * 0.32 + groundAdvantage * 0.22 + lumaAdvantage * 0.16)
    }
}
