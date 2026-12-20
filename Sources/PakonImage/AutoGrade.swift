import Foundation

public enum AutoGrade {
    public enum Flavor: String, CaseIterable, Identifiable, Codable, Sendable {
        case pakon
        case frontier
        case noritsu
        case nlp
        case carmencita

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .pakon: return "Pakon"
            case .frontier: return "Frontier"
            case .noritsu: return "Noritsu"
            case .nlp: return "NLP"
            case .carmencita: return "Carmencita"
            }
        }

        public var subtitle: String {
            switch self {
            case .pakon: return "Classic Kodak PSI minilab snap"
            case .frontier: return "Fuji SP-3000 punchy contrast & golden-green pop"
            case .noritsu: return "Noritsu HS-1800 airy open shadows & clean peach"
            case .nlp: return "Negative Lab Pro crisp stretch & Auto-Warm"
            case .carmencita: return "Carmencita Film Lab luminous warm editorial"
            }
        }

        public static func fromStored(_ raw: String?) -> Flavor {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  let found = Flavor(rawValue: raw) else {
                return .pakon
            }
            return found
        }
    }

    private struct FlavorProfile {
        let targetMid: Double
        let hiCeiling: Double
        let brightGain: Double
        let warmBias: (r: Double, g: Double, b: Double)
        let targetSpan: Double
        let baseContrastBoost: Double
        let maxContrast: Double
        let baseSaturation: Int32
        let vividSaturationThreshold: Double
        let mutedSaturationThreshold: Double
    }

    private static func profile(for flavor: Flavor) -> FlavorProfile {
        switch flavor {
        case .pakon:
            return FlavorProfile(
                targetMid: 138.0,
                hiCeiling: 253.0,
                brightGain: 480.0,
                warmBias: (r: 20.0, g: -5.0, b: -15.0),
                targetSpan: 240.0,
                baseContrastBoost: 40.0,
                maxContrast: 210.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.42,
                mutedSaturationThreshold: 0.16
            )
        case .frontier:
            return FlavorProfile(
                targetMid: 136.0,
                hiCeiling: 254.0,
                brightGain: 470.0,
                warmBias: (r: 10.0, g: 10.0, b: -20.0),
                targetSpan: 248.0,
                baseContrastBoost: 85.0,
                maxContrast: 250.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.46,
                mutedSaturationThreshold: 0.22
            )
        case .noritsu:
            return FlavorProfile(
                targetMid: 142.0,
                hiCeiling: 251.0,
                brightGain: 490.0,
                warmBias: (r: 15.0, g: -10.0, b: -5.0),
                targetSpan: 232.0,
                baseContrastBoost: 20.0,
                maxContrast: 150.0,
                baseSaturation: 1,
                vividSaturationThreshold: 0.55,
                mutedSaturationThreshold: 0.24
            )
        case .nlp:
            return FlavorProfile(
                targetMid: 135.0,
                hiCeiling: 252.0,
                brightGain: 475.0,
                warmBias: (r: 15.0, g: 0.0, b: -15.0),
                targetSpan: 244.0,
                baseContrastBoost: 60.0,
                maxContrast: 225.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.38,
                mutedSaturationThreshold: 0.18
            )
        case .carmencita:
            return FlavorProfile(
                targetMid: 144.0,
                hiCeiling: 254.0,
                brightGain: 500.0,
                warmBias: (r: 25.0, g: -5.0, b: -20.0),
                targetSpan: 240.0,
                baseContrastBoost: 50.0,
                maxContrast: 200.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.52,
                mutedSaturationThreshold: 0.20
            )
        }
    }

    public struct FrameStats: Equatable, Sendable {
        public var y01: Double
        public var y02: Double
        public var y05: Double
        public var y25: Double
        public var y50: Double
        public var y75: Double
        public var y95: Double
        public var y98: Double
        public var y99: Double

        public var r50: Double
        public var g50: Double
        public var b50: Double

        public var r98: Double
        public var g98: Double
        public var b98: Double

        public var c50: Double
        public var c85: Double

        /// Estimated zero-centered log10 color cast (positive = channel is currently too strong).
        public var castR: Double
        public var castG: Double
        public var castB: Double

        /// Confidence in `[0.15, 1.0]` proportional to neutral midtone & highlight coverage.
        public var wbConfidence: Double

        public init(
            y01: Double = 0,
            y02: Double = 0,
            y05: Double = 0,
            y25: Double = 0,
            y50: Double = 128,
            y75: Double = 128,
            y95: Double = 255,
            y98: Double = 255,
            y99: Double = 255,
            r50: Double = 128,
            g50: Double = 128,
            b50: Double = 128,
            r98: Double = 255,
            g98: Double = 255,
            b98: Double = 255,
            c50: Double = 0,
            c85: Double = 0,
            castR: Double = 0,
            castG: Double = 0,
            castB: Double = 0,
            wbConfidence: Double = 0.15
        ) {
            self.y01 = y01
            self.y02 = y02
            self.y05 = y05
            self.y25 = y25
            self.y50 = y50
            self.y75 = y75
            self.y95 = y95
            self.y98 = y98
            self.y99 = y99
            self.r50 = r50
            self.g50 = g50
            self.b50 = b50
            self.r98 = r98
            self.g98 = g98
            self.b98 = b98
            self.c50 = c50
            self.c85 = c85
            self.castR = castR
            self.castG = castG
            self.castB = castB
            self.wbConfidence = wbConfidence
        }
    }

    public struct Result: Equatable, Hashable, Sendable {
        public var red: Int32
        public var green: Int32
        public var blue: Int32
        public var brightness: Int32
        public var contrast: Int32
        public var saturation: Int32

        public init(
            red: Int32 = 0,
            green: Int32 = 0,
            blue: Int32 = 0,
            brightness: Int32 = 0,
            contrast: Int32 = 0,
            saturation: Int32 = 0
        ) {
            self.red = red
            self.green = green
            self.blue = blue
            self.brightness = brightness
            self.contrast = contrast
            self.saturation = saturation
        }
    }

    private static func histogramPercentile(_ hist: [Int], total: Int, pct: Double) -> Double {
        guard total > 0 else { return 0 }
        let clampedPct = min(max(pct, 0.0), 100.0)
        let target = clampedPct / 100.0 * Double(total - 1)
        let loRank = Int(floor(target))
        let hiRank = min(total - 1, loRank + 1)
        let frac = target - Double(loRank)

        var cum = 0
        var loVal = 0
        var hiVal = 0
        var gotLo = false
        for v in 0..<hist.count {
            let c = hist[v]
            guard c > 0 else { continue }
            cum += c
            if !gotLo && cum > loRank {
                loVal = v
                gotLo = true
            }
            if cum > hiRank {
                hiVal = v
                break
            }
        }
        return Double(loVal) + frac * Double(hiVal - loVal)
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let mid = s.count / 2
        if s.count % 2 == 1 {
            return s[mid]
        }
        return (s[mid - 1] + s[mid]) * 0.5
    }

    private static func weightedMedian(_ pairs: [(value: Double, weight: Double)]) -> Double {
        guard !pairs.isEmpty else { return 0 }
        let valid = pairs.filter { $0.value.isFinite && $0.weight > 0 }
        guard !valid.isEmpty else { return 0 }
        let sorted = valid.sorted { $0.value < $1.value }
        let totalW = sorted.reduce(0.0) { $0 + $1.weight }
        guard totalW > 0 else { return 0 }
        let half = totalW * 0.5
        var cum = 0.0
        for p in sorted {
            cum += p.weight
            if cum >= half {
                return p.value
            }
        }
        return sorted.last!.value
    }

    private static func snapTo5(_ value: Double, deadzone: Double = 8.0, range: ClosedRange<Int32>) -> Int32 {
        if abs(value) < deadzone { return 0 }
        let snapped = Int32((value / 5.0).rounded()) * 5
        return min(max(snapped, range.lowerBound), range.upperBound)
    }

    private static func snapZeroCenteredRGB(_ r: Double, _ g: Double, _ b: Double, limit: Int32 = 200) -> (Int32, Int32, Int32) {
        let mean = (r + g + b) / 3.0
        let cr = min(max(r - mean, Double(-limit)), Double(limit))
        let cg = min(max(g - mean, Double(-limit)), Double(limit))
        let cb = min(max(b - mean, Double(-limit)), Double(limit))

        // Re-center after clamping
        let mean2 = (cr + cg + cb) / 3.0
        let zr = cr - mean2
        let zg = cg - mean2
        let zb = cb - mean2

        if max(abs(zr), max(abs(zg), abs(zb))) < 8.0 {
            return (0, 0, 0)
        }

        let raw = [zr, zg, zb]
        var snapped: [Int32] = raw.map { v in
            let s = Int32((v / 5.0).rounded()) * 5
            return min(max(s, -limit), limit)
        }

        // Preserve exact zero-sum by adjusting the channel with largest rounding residual in the needed direction.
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

    public static func analyze(image: ImageU8) -> FrameStats {
        let rows = image.rows
        let cols = image.cols
        let ch = image.channels
        guard rows > 0, cols > 0, ch > 0, image.data.count >= rows * cols * ch else {
            return FrameStats()
        }

        let insetX = min(cols / 4, Int((Double(cols) * 0.06).rounded()))
        let insetY = min(rows / 4, Int((Double(rows) * 0.06).rounded()))
        let x0 = insetX
        let x1 = max(x0 + 1, cols - insetX)
        let y0 = insetY
        let y1 = max(y0 + 1, rows - insetY)
        let roiW = x1 - x0
        let roiH = y1 - y0
        let strideStep = (roiW * roiH > 120_000) ? 2 : 1

        var yHist = [Int](repeating: 0, count: 256)
        var rHist = [Int](repeating: 0, count: 256)
        var gHist = [Int](repeating: 0, count: 256)
        var bHist = [Int](repeating: 0, count: 256)
        var cHist = [Int](repeating: 0, count: 256)

        var sumMidLogR = 0.0
        var sumMidLogG = 0.0
        var sumMidLogB = 0.0
        var sumMidW = 0.0

        var sumHighLogR = 0.0
        var sumHighLogG = 0.0
        var sumHighLogB = 0.0
        var sumHighW = 0.0

        var samples = 0
        let inv255 = 1.0 / 255.0

        image.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            var y = y0
            while y < y1 {
                let rowOff = y * cols * ch
                var x = x0
                while x < x1 {
                    let off = rowOff + x * ch
                    let r: Int
                    let g: Int
                    let b: Int
                    let luma: Int
                    let chroma: Int
                    if ch >= 3 {
                        r = Int(ptr[off])
                        g = Int(ptr[off + 1])
                        b = Int(ptr[off + 2])
                        luma = min(255, (54 * r + 183 * g + 19 * b) >> 8)
                        let mx = max(r, max(g, b))
                        let mn = min(r, min(g, b))
                        chroma = mx - mn

                        let relChroma = Double(chroma) / Double(max(mx, 24))
                        let inMid = (luma >= 35 && luma <= 225)
                        let inHigh = (luma >= 185 && luma <= 248 && mx < 252)
                        if inMid || inHigh {
                            let lr = log10(max(Double(r), 2.0) * inv255)
                            let lg = log10(max(Double(g), 2.0) * inv255)
                            let lb = log10(max(Double(b), 2.0) * inv255)
                            if inMid {
                                let t = relChroma / 0.22
                                let w = exp(-(t * t))
                                sumMidLogR += w * lr
                                sumMidLogG += w * lg
                                sumMidLogB += w * lb
                                sumMidW += w
                            }
                            if inHigh {
                                let th = relChroma / 0.26
                                let wh = exp(-(th * th))
                                sumHighLogR += wh * lr
                                sumHighLogG += wh * lg
                                sumHighLogB += wh * lb
                                sumHighW += wh
                            }
                        }
                    } else {
                        let v = Int(ptr[off])
                        r = v
                        g = v
                        b = v
                        luma = v
                        chroma = 0
                    }
                    yHist[luma] += 1
                    rHist[r] += 1
                    gHist[g] += 1
                    bHist[b] += 1
                    cHist[chroma] += 1
                    samples += 1
                    x += strideStep
                }
                y += strideStep
            }
        }

        guard samples > 0 else { return FrameStats() }

        let y01 = histogramPercentile(yHist, total: samples, pct: 1.0)
        let y02 = histogramPercentile(yHist, total: samples, pct: 2.0)
        let y05 = histogramPercentile(yHist, total: samples, pct: 5.0)
        let y25 = histogramPercentile(yHist, total: samples, pct: 25.0)
        let y50 = histogramPercentile(yHist, total: samples, pct: 50.0)
        let y75 = histogramPercentile(yHist, total: samples, pct: 75.0)
        let y95 = histogramPercentile(yHist, total: samples, pct: 95.0)
        let y98 = histogramPercentile(yHist, total: samples, pct: 98.0)
        let y99 = histogramPercentile(yHist, total: samples, pct: 99.0)

        let r50 = histogramPercentile(rHist, total: samples, pct: 50.0)
        let g50 = histogramPercentile(gHist, total: samples, pct: 50.0)
        let b50 = histogramPercentile(bHist, total: samples, pct: 50.0)

        let r98 = histogramPercentile(rHist, total: samples, pct: 98.0)
        let g98 = histogramPercentile(gHist, total: samples, pct: 98.0)
        let b98 = histogramPercentile(bHist, total: samples, pct: 98.0)

        let c50 = histogramPercentile(cHist, total: samples, pct: 50.0) * inv255
        let c85 = histogramPercentile(cHist, total: samples, pct: 85.0) * inv255

        let castR: Double
        let castG: Double
        let castB: Double
        let wbConfidence: Double

        if ch >= 3 {
            let midFrac = sumMidW / Double(samples)
            let highFrac = sumHighW / Double(samples)
            let midValid = midFrac >= 0.02
            let highValid = highFrac >= 0.008

            if midValid && highValid {
                let mr = sumMidLogR / sumMidW
                let mg = sumMidLogG / sumMidW
                let mb = sumMidLogB / sumMidW
                let mMean = (mr + mg + mb) / 3.0

                let hr = sumHighLogR / sumHighW
                let hg = sumHighLogG / sumHighW
                let hb = sumHighLogB / sumHighW
                let hMean = (hr + hg + hb) / 3.0

                castR = 0.60 * (mr - mMean) + 0.40 * (hr - hMean)
                castG = 0.60 * (mg - mMean) + 0.40 * (hg - hMean)
                castB = 0.60 * (mb - mMean) + 0.40 * (hb - hMean)
                wbConfidence = min(1.0, max(0.15, min(1.0, midFrac / 0.22) * 0.70 + min(1.0, highFrac / 0.05) * 0.30))
            } else if midValid {
                let mr = sumMidLogR / sumMidW
                let mg = sumMidLogG / sumMidW
                let mb = sumMidLogB / sumMidW
                let mMean = (mr + mg + mb) / 3.0
                castR = mr - mMean
                castG = mg - mMean
                castB = mb - mMean
                wbConfidence = min(1.0, max(0.15, min(1.0, midFrac / 0.22) * 0.70 + min(1.0, highFrac / 0.05) * 0.30))
            } else if highValid {
                let hr = sumHighLogR / sumHighW
                let hg = sumHighLogG / sumHighW
                let hb = sumHighLogB / sumHighW
                let hMean = (hr + hg + hb) / 3.0
                castR = hr - hMean
                castG = hg - hMean
                castB = hb - hMean
                wbConfidence = min(1.0, max(0.15, min(1.0, midFrac / 0.22) * 0.70 + min(1.0, highFrac / 0.05) * 0.30))
            } else {
                let lr = log10(max(r50, 4.0) * inv255)
                let lg = log10(max(g50, 4.0) * inv255)
                let lb = log10(max(b50, 4.0) * inv255)
                let mean = (lr + lg + lb) / 3.0
                castR = (lr - mean) * 0.5
                castG = (lg - mean) * 0.5
                castB = (lb - mean) * 0.5
                wbConfidence = 0.15
            }
        } else {
            castR = 0
            castG = 0
            castB = 0
            wbConfidence = 0.15
        }

        return FrameStats(
            y01: y01,
            y02: y02,
            y05: y05,
            y25: y25,
            y50: y50,
            y75: y75,
            y95: y95,
            y98: y98,
            y99: y99,
            r50: r50,
            g50: g50,
            b50: b50,
            r98: r98,
            g98: g98,
            b98: b98,
            c50: c50,
            c85: c85,
            castR: castR,
            castG: castG,
            castB: castB,
            wbConfidence: wbConfidence
        )
    }

    public static func solve(
        frames: [(index: Int, stats: FrameStats)],
        isGrey: Bool,
        flavor: Flavor = .pakon
    ) -> [Int: Result] {
        guard !frames.isEmpty else { return [:] }
        let n = frames.count
        let p = profile(for: flavor)

        // Pooled White Balance (color only)
        let pooledCastR: Double
        let pooledCastG: Double
        let pooledCastB: Double
        if !isGrey && n > 1 {
            let pr = weightedMedian(frames.map { ($0.stats.castR, $0.stats.wbConfidence) })
            let pg = weightedMedian(frames.map { ($0.stats.castG, $0.stats.wbConfidence) })
            let pb = weightedMedian(frames.map { ($0.stats.castB, $0.stats.wbConfidence) })
            let pMean = (pr + pg + pb) / 3.0
            pooledCastR = pr - pMean
            pooledCastG = pg - pMean
            pooledCastB = pb - pMean
        } else {
            pooledCastR = 0
            pooledCastG = 0
            pooledCastB = 0
        }

        // Pooled Contrast — brighter, punchier lab curves (mild clipping OK)
        let targetSpan = isGrey ? max(p.targetSpan, 240.0) : p.targetSpan
        let maxContrast = isGrey ? max(p.maxContrast, 230.0) : p.maxContrast
        var rawContrasts = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let s = frames[i].stats
            let span = max(24.0, s.y98 - s.y02)
            let spanStretch = (span < targetSpan) ? ((targetSpan / span) - 1.0) * 580.0 : 0.0
            var rawC = p.baseContrastBoost + spanStretch
            if s.y02 <= 2.0 && s.y98 >= 254.0 {
                rawC = min(rawC, p.baseContrastBoost * 0.5)
            }
            rawContrasts[i] = min(max(rawC, -60.0), maxContrast)
        }
        let pooledC = (n > 1) ? median(rawContrasts) : 0.0

        var solvedContrasts = [Int32](repeating: 0, count: n)
        for i in 0..<n {
            let effC = (n > 1) ? (0.38 * pooledC + 0.62 * rawContrasts[i]) : rawContrasts[i]
            solvedContrasts[i] = snapTo5(effC, deadzone: 8.0, range: -60...Int32(maxContrast))
        }

        // Pooled Density (brightness) — brighter target midtone, relaxed highlight guardrail (mild clipping OK)
        var rawBrights = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let s = frames[i].stats
            let effC = solvedContrasts[i]
            let slopeApprox = 1.0 + 0.65 * (Double(effC) / 2000.0)
            let estY02 = min(max(124.0 + (s.y02 - 124.0) * slopeApprox, 1.0), 254.0)
            let estY95 = min(max(124.0 + (s.y95 - 124.0) * slopeApprox, 2.0), 255.0)
            let estY98 = min(max(124.0 + (s.y98 - 124.0) * slopeApprox, 2.0), 255.0)
            let estMid = min(max(124.0 + (s.y50 - 124.0) * slopeApprox, 4.0), 250.0)

            let sceneMid = 0.65 * estMid + 0.35 * ((estY02 + estY98) * 0.5)
            var rawB = 2.2 * log10(p.targetMid / max(sceneMid, 16.0)) * p.brightGain

            let maxSafeB = 2.2 * log10(p.hiCeiling / max(estY95, 24.0)) * p.brightGain + 45.0
            if rawB > maxSafeB {
                rawB = maxSafeB
            }
            if s.y99 >= 253.0 && estMid > 175.0 {
                rawB = min(rawB, -20.0)
            }
            if rawB < 0.0 && estY02 < 14.0 {
                rawB *= 0.45
            }
            rawBrights[i] = min(max(rawB, -180.0), 240.0)
        }
        let pooledB = (n > 1) ? median(rawBrights) : 0.0

        // Pooled saturation metric
        let pooledC85 = (!isGrey && n > 1) ? median(frames.map(\.stats.c85)) : 0.0

        var results: [Int: Result] = [:]
        results.reserveCapacity(n)
        for i in 0..<n {
            let item = frames[i]
            let s = item.stats

            let red: Int32
            let green: Int32
            let blue: Int32
            if isGrey {
                red = 0
                green = 0
                blue = 0
            } else {
                let effCastR: Double
                let effCastG: Double
                let effCastB: Double
                if n == 1 {
                    let damping = 0.80 * (0.45 + 0.55 * s.wbConfidence)
                    effCastR = s.castR * damping
                    effCastG = s.castG * damping
                    effCastB = s.castB * damping
                } else {
                    let basePool = min(0.76, 0.48 + 0.056 * Double(min(n - 1, 5)))
                    let diff = max(
                        abs(s.castR - pooledCastR),
                        max(abs(s.castG - pooledCastG), abs(s.castB - pooledCastB))
                    )
                    let lightingShiftRelax = min(0.32, max(0.0, (diff - 0.035) * 2.6))
                    let poolWeight = min(
                        0.92,
                        max(0.38, basePool + (1.0 - s.wbConfidence) * 0.22 - lightingShiftRelax * s.wbConfidence)
                    )
                    let bR = poolWeight * pooledCastR + (1.0 - poolWeight) * s.castR
                    let bG = poolWeight * pooledCastG + (1.0 - poolWeight) * s.castG
                    let bB = poolWeight * pooledCastB + (1.0 - poolWeight) * s.castB
                    effCastR = bR * 0.80
                    effCastG = bG * 0.80
                    effCastB = bB * 0.80
                }
                let rgb = snapZeroCenteredRGB(
                    -effCastR * 1100.0 + p.warmBias.r,
                    -effCastG * 1100.0 + p.warmBias.g,
                    -effCastB * 1100.0 + p.warmBias.b,
                    limit: 200
                )
                red = rgb.0
                green = rgb.1
                blue = rgb.2
            }

            let effC = solvedContrasts[i]
            let effB = (n > 1) ? (0.30 * pooledB + 0.70 * rawBrights[i]) : rawBrights[i]
            let brightness = snapTo5(effB, deadzone: 8.0, range: -180...240)

            let saturation: Int32
            if isGrey {
                saturation = 0
            } else {
                let effC85 = (n > 1) ? (0.5 * pooledC85 + 0.5 * s.c85) : s.c85
                let rawSat: Int32
                if effC85 < p.mutedSaturationThreshold {
                    rawSat = min(3, p.baseSaturation + 1)
                } else if effC85 > p.vividSaturationThreshold {
                    rawSat = max(1, p.baseSaturation - 1)
                } else {
                    rawSat = p.baseSaturation
                }
                saturation = min(max(rawSat, 0), 3)
            }

            results[item.index] = Result(
                red: red,
                green: green,
                blue: blue,
                brightness: brightness,
                contrast: effC,
                saturation: saturation
            )
        }
        return results
    }
}
