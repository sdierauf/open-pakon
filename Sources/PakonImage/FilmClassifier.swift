import Foundation
import PakonProto
import PakonSidecar
import PakonImageCore
import PakonImageDecode
import PakonImageClean

public enum FilmClassifier {
    private static func sampleRowIndices(_ total: Int) -> [Int] {
        let maxRows = 128
        if total <= maxRows { return Array(0..<total) }
        let start = Int(0.10 * Double(total))
        let end = Int(0.90 * Double(total))
        let span = max(0, end - start)
        if span == 0 {
            return (0..<maxRows).map { $0 * total / maxRows }
        }
        if span <= maxRows {
            return Array(start..<end)
        }
        return (0..<maxRows).map { start + $0 * span / maxRows }
    }

    /// Returns `true` when the IR plane indicates silver-halide absorption rather than
    /// IR-transparent chromogenic C-41 dyes (`.bwc41`).
    ///
    /// Tightened heuristic to prevent flat/foggy/low-contrast silver B&W rolls scanned with
    /// IR on from misclassifying as `.bwc41` (which would auto-enable destructive ICE):
    /// 1. Strong IR spread: `(p90 - p10) > 0.25 * max(p90, 1.0)`.
    /// 2. Low-contrast silver correlation: when visible luminance and IR are moderately
    ///    separated (`(p90 - p10) > 0.06 * max(p90, 1.0)`), positive Pearson correlation
    ///    `r > 0.55` between IR and visible luminance means silver is attenuating both.
    /// 3. Insufficient visible tonal separation: if `(lumP90 - lumP10) <= 0.15 * max(lumP90, 1.0)`,
    ///    a flat/foggy roll cannot safely prove IR-transparent dye behavior, so default to `.bw`.
    private static func irAbsorbs(_ ir: PlaneU16?, rgb: ImageU16? = nil, rows: [Int], cols: [Int]) -> Bool {
        guard let ir = ir else { return false }
        var vals: [Float] = []
        var lums: [Float] = []
        vals.reserveCapacity(rows.count * cols.count)
        if rgb != nil {
            lums.reserveCapacity(rows.count * cols.count)
        }
        for y in rows where y < ir.rows {
            for x in cols where x < ir.cols {
                vals.append(Float(ir[y, x]))
                if let rgb = rgb, y < rgb.rows, x < rgb.cols, rgb.channels >= 3 {
                    let r = Float(rgb[y, x, 0])
                    let g = Float(rgb[y, x, 1])
                    let b = Float(rgb[y, x, 2])
                    lums.append((r + g + b) / 3.0)
                }
            }
        }
        if vals.isEmpty { return false }
        var vCopy = vals
        let p10 = Stats.percentile(&vCopy, 10.0)
        let p90 = Stats.percentile(&vals, 90.0)
        let irSpan = p90 - p10
        let irDen = max(p90, 1.0)
        if irSpan > 0.25 * irDen {
            return true
        }
        guard !lums.isEmpty, lums.count == vals.count else {
            return false
        }
        var lCopy = lums
        let lumP10 = Stats.percentile(&lCopy, 10.0)
        let lumP90 = Stats.percentile(&lums, 90.0)
        let lumSpan = lumP90 - lumP10
        let lumDen = max(lumP90, 1.0)
        if lumSpan <= 0.15 * lumDen {
            return true
        }
        if irSpan > 0.06 * irDen {
            let invN = 1.0 / Double(vals.count)
            var sumX = 0.0, sumY = 0.0
            for i in 0..<vals.count {
                sumX += Double(lums[i])
                sumY += Double(vals[i])
            }
            let meanX = sumX * invN
            let meanY = sumY * invN
            var cov = 0.0, varX = 0.0, varY = 0.0
            for i in 0..<vals.count {
                let dx = Double(lums[i]) - meanX
                let dy = Double(vals[i]) - meanY
                cov += dx * dy
                varX += dx * dx
                varY += dy * dy
            }
            let den = sqrt(varX * varY)
            if den > 0.0 && (cov / den) > 0.55 {
                return true
            }
        }
        return false
    }

    public static func inferFilmKind(rgb: ImageU16, irLane: Bool, ir: PlaneU16?) -> FilmKind {
        let rows = rgb.rows, cols = rgb.cols, ch = rgb.channels
        guard rows > 0, cols > 0, ch >= 3 else { return .c41 }

        let rowIndices = sampleRowIndices(rows)
        let c0 = cols / 8, c1 = (7 * cols) / 8
        let colIndices = c1 > c0 ? stride(from: c0, to: c1, by: 4).map { $0 } : stride(from: 0, to: cols, by: 4).map { $0 }
        guard !colIndices.isEmpty else { return .c41 }

        var validRows: [Int] = []
        var validRowMeans: [Float] = []
        var litPixels: [(Float, Float, Float)] = []
        var lums: [Float] = []

        for y in rowIndices {
            var rowSum: Float = 0
            var rowCount = 0
            var rowLit: [(Float, Float, Float)] = []
            var rowLums: [Float] = []

            for x in colIndices {
                let r = rgb[y, x, 0], g = rgb[y, x, 1], b = rgb[y, x, 2]
                let mx = max(r, max(g, b))
                if mx < 63_500 {
                    let lum = Float(Int(r) + Int(g) + Int(b)) / 3.0
                    rowSum += lum
                    rowCount += 1
                    if lum > 1500.0 && mx < 63_000 {
                        let rf = max(Float(r) - rawBlack, 1.0)
                        let gf = max(Float(g) - rawBlack, 1.0)
                        let bf = max(Float(b) - rawBlack, 1.0)
                        rowLit.append((rf, gf, bf))
                        rowLums.append((rf + gf + bf) / 3.0)
                    }
                }
            }
            if rowCount == 0 { continue }
            let rowMean = rowSum / Float(rowCount)
            if rowMean >= 60_000.0 { continue }
            validRows.append(y)
            validRowMeans.append(rowMean)
            litPixels.append(contentsOf: rowLit)
            lums.append(contentsOf: rowLums)
        }

        if litPixels.isEmpty { return .c41 }

        @inline(__always) func chromaOf(_ p: (Float, Float, Float)) -> Float {
            let hi = max(p.0, max(p.1, p.2))
            let lo = min(p.0, min(p.1, p.2))
            return (hi - lo) / hi
        }

        var chromas = litPixels.map(chromaOf)
        var cCopy = chromas
        let medChroma = Stats.percentile(&cCopy, 50.0)
        let q90Chroma = Stats.percentile(&chromas, 90.0)

        var lumCopy = lums
        let lumQ75 = Stats.percentile(&lumCopy, 75.0)
        var top0: [Float] = [], top1: [Float] = [], top2: [Float] = []
        var all0: [Float] = [], all1: [Float] = [], all2: [Float] = []
        all0.reserveCapacity(litPixels.count); all1.reserveCapacity(litPixels.count); all2.reserveCapacity(litPixels.count)
        for (p, lum) in zip(litPixels, lums) {
            all0.append(p.0); all1.append(p.1); all2.append(p.2)
            if lum >= lumQ75 {
                top0.append(p.0); top1.append(p.1); top2.append(p.2)
            }
        }
        let rMed = Stats.median(&all0), gMed = Stats.median(&all1), bMed = Stats.median(&all2)
        let rHi = top0.isEmpty ? rMed : Stats.median(&top0)
        let gHi = top1.isEmpty ? gMed : Stats.median(&top1)
        let bHi = top2.isEmpty ? bMed : Stats.median(&top2)

        let orangeMask = (rHi > gHi * 1.22 && gHi > bHi * 1.15) || (rMed > gMed * 1.22 && gMed > bMed * 1.15)
        if orangeMask {
            let inv = (1.0 / max(rHi, 1.0), 1.0 / max(gHi, 1.0), 1.0 / max(bHi, 1.0))
            var normC = litPixels.map { chromaOf(($0.0 * inv.0, $0.1 * inv.1, $0.2 * inv.2)) }
            var normCopy = normC
            let normP50 = Stats.percentile(&normCopy, 50.0)
            let normP90 = Stats.percentile(&normC, 90.0)
            if irLane && normP90 < 0.07 && normP50 < 0.035 && !irAbsorbs(ir, rgb: rgb, rows: validRows, cols: colIndices) {
                return .bwc41
            }
            return .c41
        }

        if medChroma < 0.07 && q90Chroma < 0.14 {
            if !irLane || irAbsorbs(ir, rgb: rgb, rows: validRows, cols: colIndices) {
                return .bw
            }
            return .bwc41
        }

        let darkCount = validRowMeans.filter { $0 < 2200.0 }.count
        let darkFrac = Float(darkCount) / Float(validRowMeans.count)
        var meanCopy = validRowMeans
        let gapP05 = Stats.percentile(&meanCopy, 5.0)
        let gapP95 = Stats.percentile(&validRowMeans, 95.0)
        if darkFrac >= 0.03 && gapP05 < 2200.0 && gapP95 > 8000.0 {
            return .slide
        }
        return .c41
    }

    public static func inferFilmKindFromRaw(_ rawURL: URL) -> FilmKind? {
        guard let raw = try? RawFile(url: rawURL), raw.sampleCount > 0 else { return nil }
        let layout: RowLayout? = Flat.flatRowLayout(rawURL).map { RowLayout(rowSamples: $0.0, irLane: $0.1) }
            ?? raw.withSamples { Decode.detectRowLayout($0) }
        guard let layout = layout else { return nil }
        let lw = layout.rowSamples, width = layout.width
        let lines = raw.sampleCount / lw
        guard lines > 0, width > 0 else { return nil }

        let marker = raw.withSamples { samples in
            Decode.markerColumn(samples: samples, lines: min(lines, 500), rowSamples: lw, minFrac: 0.6, sampleRows: min(lines, 500))
                ?? Decode.markerColumn(samples: samples, lines: lines, rowSamples: lw, minFrac: 0.6, sampleRows: 3000)
        }

        let resynced: [Int]? = marker.flatMap { m in
            raw.withBytes { bytes in
                let ro = Decode.buildRowOffsets(rawBytes: bytes, rowBytes: lw * 2, initialMarkerCol: m)
                return (ro.resyncs > 0 && !ro.offsets.isEmpty) ? ro.offsets : nil
            }
        }

        var ch: [PlaneU16]
        var pickedOffsets: [Int]?
        var sampledRows: [UInt16]?
        let mVal = marker ?? 0

        if let offsets = resynced {
            let idxs = sampleRowIndices(offsets.count)
            let picked = idxs.map { offsets[$0] }
            pickedOffsets = picked
            ch = raw.withBytes { Decode.deinterleaveOffsets(rawBytes: $0, offsets: picked[...], width: width) }
        } else {
            let idxs = sampleRowIndices(lines)
            let nS = idxs.count
            var sImg = [UInt16](repeating: 0, count: nS * lw)
            raw.withSamples { samples in
                for (dstY, srcY) in idxs.enumerated() {
                    let sOff = srcY * lw
                    let dOff = dstY * lw
                    for k in 0..<lw { sImg[dOff + k] = samples[sOff + k] }
                }
            }
            sampledRows = sImg
            ch = sImg.withUnsafeBufferPointer { buf in
                Decode.deinterleave(samples: buf, rowRange: 0..<nS, rowSamples: lw, width: width, marker: mVal)
            }
        }

        let nSampled = ch[0].rows
        guard nSampled > 0 else { return nil }
        var rgb = ImageU16(rows: nSampled, cols: width, channels: 3)
        for y in 0..<nSampled {
            for x in 0..<width {
                for c in 0..<3 {
                    rgb[y, x, c] = ch[c][y, x]
                }
            }
        }

        var flatJson: FlatJson?
        if let (_, fj) = Flat.findFlatField(raw: rawURL, eepromDir: nil, width: width),
           let ff = try? Flat.loadFlatField(fj, width: width) {
            Flat.applyFlatField(&rgb, flat: ff)
            flatJson = fj
        }

        var irPlane: PlaneU16?
        if layout.irLane {
            if let picked = pickedOffsets {
                if let fj = flatJson,
                   let p = raw.withBytes({ try? ICE.irPlaneOffsets(rawBytes: $0, offsets: picked, width: width, flat: fj, rows: nSampled, metering: 0.9) }) {
                    irPlane = ICE.irToU16(p)
                } else {
                    var p = PlaneU16(rows: nSampled, cols: width)
                    raw.withBytes { bytes in
                        for y in 0..<nSampled {
                            for x in 0..<width {
                                p[y, x] = Decode.readU16LE(bytes, picked[y] + 2 * (3 * width + x))
                            }
                        }
                    }
                    irPlane = p
                }
            } else if let sImg = sampledRows {
                if let fj = flatJson,
                   let p = sImg.withUnsafeBufferPointer({ try? ICE.irPlane(samples: $0, lines: nSampled, rowSamples: lw, marker: mVal, flat: fj, rows: nSampled, metering: 0.9) }) {
                    irPlane = ICE.irToU16(p)
                } else {
                    var p = PlaneU16(rows: nSampled, cols: width)
                    for y in 0..<nSampled {
                        for x in 0..<width {
                            p[y, x] = sImg[y * lw + ((3 * width + x + mVal) % lw)]
                        }
                    }
                    irPlane = p
                }
            }
        }

        return inferFilmKind(rgb: rgb, irLane: layout.irLane, ir: irPlane)
    }
}
