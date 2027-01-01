import Foundation

package enum FrontierFloatTables {
    package static let smoothN: Int = 9

    package struct Params {
        /// FILM_END codes, 4096 per channel (clipped here).
        package var tab: [[Int64]]
        /// `pipeline_params` `resA`, `resB` per channel.
        package var res: [(Double, Double)]
        /// `fast.SETUP_UNITS` in order (see `unitsOf`).
        package var units: [FrontierTableUnit]
        /// `UNDER_OVER` table per channel (any length >= 1), or `nil`.
        package var uo: [[Double]]?
        /// `engine.tables(..., stat: false)`'s `B`. `nil`: built here with `FrontierTables.tables` (`uo` must then hold integers).
        package var bint: [[Int64]]?
        package var smooth: Bool
        package var analytic: Bool

        package init(
            tab: [[Int64]],
            res: [(Double, Double)],
            units: [FrontierTableUnit],
            uo: [[Double]]? = nil,
            bint: [[Int64]]? = nil,
            smooth: Bool,
            analytic: Bool = false
        ) {
            self.tab = tab
            self.res = res
            self.units = units
            self.uo = uo
            self.bint = bint
            self.smooth = smooth
            self.analytic = analytic
        }
    }

    package static func unitsOf(
        off: Double,
        coff: Double,
        g: Double,
        gb: [Double]? = nil,
        blsl: [Double]? = nil,
        dcmy: [Double]? = nil,
        ckey: Double = 0.0
    ) -> [FrontierTableUnit] {
        let one = [1.0, 1.0, 1.0]
        let zero = [0.0, 0.0, 0.0]
        func nz(_ v: [Double]?) -> FrontierTableUnit {
            if let b = v, b.contains(where: { $0 != 0.0 }) {
                return (b, one)
            }
            return (zero, one)
        }
        let ck: FrontierTableUnit
        if ckey != 0.0 {
            let (o, gg) = FrontierUnits.contrastKey(ckey)
            ck = ([o, o, o], [gg, gg, gg])
        } else {
            ck = (zero, one)
        }
        return [
            (gb ?? [-512.0, -512.0, -512.0], one),
            ([off, off, off], one),
            nz(blsl),
            nz(dcmy),
            ([coff, coff, coff], [g, g, g]),
            ck,
            ([64.0, 64.0, 64.0], [0.875, 0.875, 0.875]),
        ]
    }

    @inline(__always)
    private static func clipNp(_ a: Double, _ lo: Double, _ hi: Double) -> Double {
        let m = (a.isNaN || a >= lo) ? a : lo
        return (m.isNaN || m <= hi) ? m : hi
    }

    package static func median(_ values: [Double]) -> Double {
        if values.isEmpty || values.contains(where: \.isNaN) {
            return .nan
        }
        let sorted = values.sorted { a, b in
            a < b
        }
        let n = sorted.count
        if n % 2 == 1 {
            return sorted[n / 2]
        } else {
            return (sorted[n / 2 - 1] + sorted[n / 2]) / 2.0
        }
    }

    package static func floatTables(_ p: Params) throws -> (a: [[Double]], b: [[Double]]) {
        guard p.tab.count == 3, p.res.count == 3 else {
            throw FrontierError.invalidDimensions("floatTables: tab and res must have 3 channels")
        }
        for c in 0..<3 {
            guard p.tab[c].count == 4096 else {
                throw FrontierError.invalidDimensions("floatTables: tab must be 3x4096, channel \(c) has \(p.tab[c].count)")
            }
        }

        let bint: [[Int64]]
        if let provided = p.bint {
            guard provided.count == 3, provided.allSatisfy({ $0.count == 4096 }) else {
                throw FrontierError.invalidDimensions("floatTables: bint must be 3x4096")
            }
            bint = provided
        } else {
            let uoInt: [[Int64]]?
            if let u = p.uo {
                guard u.count == 3 else {
                    throw FrontierError.invalidDimensions("floatTables: uo must have 3 channels")
                }
                var conv = [[Int64]](repeating: [], count: 3)
                for c in 0..<3 {
                    var ch = [Int64]()
                    ch.reserveCapacity(u[c].count)
                    for v in u[c] {
                        if !v.isFinite || v.truncatingRemainder(dividingBy: 1.0) != 0.0 {
                            throw FrontierError.invalidData("floatTables: uo must hold integers to build bint")
                        }
                        let clamped = v >= 9223372036854775808.0 ? Int64.max : (v <= Double(Int64.min) ? Int64.min : Int64(v.rounded(.towardZero)))
                        ch.append(clamped)
                    }
                    conv[c] = ch
                }
                uoInt = conv
            } else {
                uoInt = nil
            }
            bint = try FrontierTables.tables(
                FrontierTablesParams(tab: p.tab, res: p.res, units: p.units, uo: uoInt, stat: false)
            ).b
        }

        var a = [[Double]](repeating: [], count: 3)
        var b = [[Double]](repeating: [], count: 3)

        for c in 0..<3 {
            var v = p.tab[c].map { Double(min(max($0, 0), 4095)) }
            if p.smooth {
                v = try FrontierSmooth.dequantize(v, n: smoothN)
            }
            let (ra, rb) = p.res[c]
            if ra != 0.0 || rb != 1.0 {
                a[c] = v.map { ra + rb * $0 }
            } else {
                a[c] = v
            }

            let bc = bint[c].map { Double($0) }
            if !(p.smooth || p.analytic) {
                b[c] = bc
                continue
            }

            let uoLut: FrontierLut?
            if let u = p.uo {
                guard u.count == 3, !u[c].isEmpty else {
                    throw FrontierError.invalidData("floatTables: empty uo table")
                }
                let uTable = p.smooth ? try FrontierSmooth.dequantize(u[c], n: smoothN) : u[c]
                uoLut = try FrontierLut(uTable)
            } else {
                uoLut = nil
            }

            var w = [Double](repeating: 0.0, count: 4096)
            for i in 0..<4096 {
                var val = Double(i)
                for (k, unit) in p.units.enumerated() {
                    val = clipNp(unit.gain[c] * val + unit.offset[c], 0.0, 4095.0)
                    if k == 0, let lut = uoLut {
                        val = lut.at(val)
                    }
                }
                w[i] = (val.isNaN || val <= 1023.0) ? val : 1023.0
            }

            if p.analytic {
                b[c] = w
                continue
            }

            var diffs = [Double]()
            for i in 0..<4096 {
                if bc[i] > 0.0 && bc[i] < 1023.0 && w[i] > 0.0 && w[i] < 1023.0 {
                    diffs.append(bc[i] - w[i])
                }
            }
            let sh = diffs.isEmpty ? 0.0 : median(diffs)
            var bOut = [Double](repeating: 0.0, count: 4096)
            for i in 0..<4096 {
                bOut[i] = clipNp(clipNp(w[i] + sh, 0.0, 1023.0), bc[i] - 0.5, bc[i] + 0.5)
            }
            b[c] = bOut
        }

        return (a, b)
    }
}
