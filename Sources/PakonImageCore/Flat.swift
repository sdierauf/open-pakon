import Foundation
import PakonSidecar

package struct FlatJson: Codable, Equatable {
    package var line_px: Int
    package var px0: Int
    package var black_px: Int
    package var dark: [[Double]]
    package var bright: [[Double]]
    package var film: String?
    package var duties: [Double]?
    package var scan_duties: [Double]?
    package var row_samples: Int?
    package var ir_lane: Bool?

    package init(
        line_px: Int,
        px0: Int,
        black_px: Int,
        dark: [[Double]],
        bright: [[Double]],
        film: String? = nil,
        duties: [Double]? = nil,
        scan_duties: [Double]? = nil,
        row_samples: Int? = nil,
        ir_lane: Bool? = nil
    ) {
        self.line_px = line_px
        self.px0 = px0
        self.black_px = black_px
        self.dark = dark
        self.bright = bright
        self.film = film
        self.duties = duties
        self.scan_duties = scan_duties
        self.row_samples = row_samples
        self.ir_lane = ir_lane
    }

    package static func read(url: URL) throws -> FlatJson {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(FlatJson.self, from: data)
    }

    package static func from(sidecarValue v: Any) throws -> FlatJson {
        let data = try JSONSerialization.data(withJSONObject: v, options: [])
        return try JSONDecoder().decode(FlatJson.self, from: data)
    }
}

package struct FlatField: Equatable {
    package let width: Int
    /// (width * 3) dark offsets: `dark[x * 3 + c]`
    package let dark: [Float]
    /// (width * 3) gains: `gain[x * 3 + c]`
    package let gain: [Float]
    /// (width * 3) precomputed fused bias: `rawBlack + 0.5 - dark[i] * gain[i]`
    package let bias: [Float]

    package init(width: Int, dark: [Float], gain: [Float]) {
        self.width = width
        self.dark = dark
        self.gain = gain
        let n = min(dark.count, gain.count)
        self.bias = [Float](unsafeUninitializedCapacity: n) { buf, initializedCount in
            for i in 0..<n {
                buf[i] = rawBlack + 0.5 - dark[i] * gain[i]
            }
            initializedCount = n
        }
    }
}

package enum Flat {
    package static func ownFlat(_ raw: URL) -> Result<FlatJson, Error>? {
        guard let v = Sidecar.get(raw, section: .flat) else { return nil }
        do {
            return .success(try FlatJson.from(sidecarValue: v))
        } catch {
            return .failure(error)
        }
    }

    package static func findFlatField(raw: URL, sidecarFlat: Result<FlatJson, Error>?, eepromDir: URL?, width: Int?) -> (URL, FlatJson)? {
        switch sidecarFlat {
        case .some(.success(let f)):
            return (Sidecar.path(for: raw), f)
        case .some(.failure(let e)):
            fputs("flat field not used: \(e.localizedDescription)\n", stderr)
        case .none:
            break
        }
        guard let dir = eepromDir else { return nil }
        for name in ["flatfield.json", "flatfield-base8.json", "flatfield-base4.json"] {
            let candidate = dir.appendingPathComponent(name)
            if let f = try? FlatJson.read(url: candidate) {
                if width == nil || (f.line_px - f.px0) == width {
                    return (candidate, f)
                }
            }
        }
        return nil
    }

    package static func findFlatField(raw: URL, eepromDir: URL?, width: Int?) -> (URL, FlatJson)? {
        findFlatField(raw: raw, sidecarFlat: ownFlat(raw), eepromDir: eepromDir, width: width)
    }

    package static func irGainAndBias(width w: Int, flat: FlatJson, metering: Double, caller: String) throws -> (gain: [Float], bias: [Float]) {
        let rowSamples = 4 * w
        guard (flat.row_samples ?? rowSamples) == rowSamples, (flat.ir_lane ?? true) else {
            throw PakonImageError.message("\(caller): the raw has no IR lane (scanned with IR off?)")
        }
        guard flat.bright.count > 3 else {
            throw PakonImageError.message("\(caller): no IR table")
        }
        let bright = flat.bright[3]
        guard flat.px0 >= 0, w >= 0 else {
            throw PakonImageError.message("\(caller): invalid flat field bounds (px0=\(flat.px0), width=\(w))")
        }
        guard flat.px0 <= bright.count, w <= bright.count - flat.px0 else {
            throw PakonImageError.message("\(caller): IR bright table too short (\(bright.count) < \(flat.px0.addingReportingOverflow(w).partialValue))")
        }
        let ratio: Float?
        if let d = flat.duties, let s = flat.scan_duties, d.count > 3, s.count > 3, d[3] > 0.0 && s[3] > 0.0 {
            ratio = Float(d[3] / s[3])
        } else {
            ratio = nil
        }
        let num = Float(metering * 65535.0)
        var gain = [Float](unsafeUninitializedCapacity: w) { _, initializedCount in initializedCount = w }
        var bias = [Float](unsafeUninitializedCapacity: w) { _, initializedCount in initializedCount = w }
        for x in 0..<w {
            let b = Float(bright[flat.px0 + x]) - rawBlack
            let g0 = b > 0 ? num / max(b, 1.0) : 0.0
            let g = ratio.map { g0 * $0 } ?? g0
            gain[x] = g
            bias[x] = 0.5 - rawBlack * g
        }
        return (gain, bias)
    }

    package static func flatRowLayout(_ raw: URL) -> (Int, Bool)? {
        guard case .some(.success(let f)) = ownFlat(raw), let rs = f.row_samples else {
            return nil
        }
        return (rs, f.ir_lane ?? true)
    }

    private static func mean(_ v: ArraySlice<Double>) -> Double {
        v.isEmpty ? 0.0 : v.reduce(0.0, +) / Double(v.count)
    }

    package static func loadFlatField(_ ff: FlatJson, width: Int) throws -> FlatField {
        let lp = ff.line_px
        let px0 = ff.px0
        let nb = ff.black_px
        guard px0 >= 0, nb >= 0, width >= 0 else {
            throw PakonImageError.message("flat field has negative bounds (px0=\(px0), black_px=\(nb), width=\(width))")
        }
        guard lp >= px0, lp - px0 == width else {
            throw PakonImageError.message("flat field covers \(lp - px0) columns, the scan has \(width)")
        }
        guard nb <= lp else {
            throw PakonImageError.message("flat field black_px (\(nb)) exceeds line_px (\(lp))")
        }
        guard ff.dark.count >= 3, ff.bright.count >= 3,
              (0..<3).allSatisfy({ ff.dark[$0].count == lp && ff.bright[$0].count == lp }) else {
            throw PakonImageError.message("flat field tables are not 3 x \(lp)")
        }

        var scale: [Double] = [1.0, 1.0, 1.0]
        if ff.film == "slide",
           let cal = ff.duties, let scan = ff.scan_duties,
           cal.count >= 3, scan.count >= 3,
           (0..<3).allSatisfy({ cal[$0] > 0.0 && scan[$0] > 0.0 }) {
            scale = (0..<3).map { cal[$0] / scan[$0] }
        }

        var dark = [Float](repeating: 0, count: width * 3)
        var gain = [Float](repeating: 0, count: width * 3)
        let maxGain = Double(0x3FFFF) / 65536.0
        for c in 0..<3 {
            let d = ff.dark[c]
            let b = ff.bright[c]
            let drift = nb == 0 ? 0.0 : (mean(b[..<nb]) - mean(d[..<nb]))
            for x in 0..<width {
                let i = px0 + x
                let den = (b[i] - d[i]) - drift
                let g0 = den > 0.0 ? 64000.0 / max(den, 1e-9) : 0.0
                let g = min(g0, maxGain) * scale[c]
                dark[x * 3 + c] = Float(d[i])
                gain[x * 3 + c] = Float(g)
            }
        }
        return FlatField(width: width, dark: dark, gain: gain)
    }

    package static func applyFlatField(_ rgb: inout ImageU16, flat: FlatField) {
        precondition(rgb.cols == flat.width, "flat field width \(flat.width) != image width \(rgb.cols)")
        precondition(rgb.channels == 3, "expected 3 channels, got \(rgb.channels)")
        let cols = rgb.cols
        let rows = rgb.rows
        let rowLen = cols * 3
        guard rows > 0, rowLen > 0 else { return }
        let limit = rowLen & ~3
        let zero4 = SIMD4<Float>.zero
        let max4 = SIMD4<Float>(repeating: 65535.0)

        rgb.data.withUnsafeMutableBufferPointer { buf in
            flat.gain.withUnsafeBufferPointer { gBuf in
                flat.bias.withUnsafeBufferPointer { bBuf in
                    guard let base = buf.baseAddress,
                          let gainPtr = gBuf.baseAddress,
                          let biasPtr = bBuf.baseAddress else { return }
                    parallelRows(rows) { y in
                        let rowPtr = base.advanced(by: y * rowLen)
                        var i = 0
                        while i < limit {
                            let raw4 = UnsafeRawPointer(rowPtr.advanced(by: i)).loadUnaligned(as: SIMD4<UInt16>.self)
                            let vf = SIMD4<Float>(raw4)
                            let g4 = UnsafeRawPointer(gainPtr.advanced(by: i)).loadUnaligned(as: SIMD4<Float>.self)
                            let b4 = UnsafeRawPointer(biasPtr.advanced(by: i)).loadUnaligned(as: SIMD4<Float>.self)
                            let res = b4.addingProduct(vf, g4).clamped(lowerBound: zero4, upperBound: max4)
                            let out4 = SIMD4<UInt16>(res)
                            UnsafeMutableRawPointer(rowPtr.advanced(by: i)).storeBytes(of: out4, as: SIMD4<UInt16>.self)
                            i += 4
                        }
                        while i < rowLen {
                            let v = min(max(biasPtr[i].addingProduct(Float(rowPtr[i]), gainPtr[i]), 0.0), 65535.0)
                            rowPtr[i] = UInt16(v)
                            i += 1
                        }
                    }
                }
            }
        }
    }
}
