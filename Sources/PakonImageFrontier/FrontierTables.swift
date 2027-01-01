import Foundation

package typealias FrontierTableUnit = (offset: [Double], gain: [Double])

package struct FrontierTablesParams {
    package var tab: [[Int64]]
    package var res: [(Double, Double)]
    package var units: [FrontierTableUnit]
    package var uo: [[Int64]]?
    package var stat: Bool

    package init(
        tab: [[Int64]],
        res: [(Double, Double)],
        units: [FrontierTableUnit],
        uo: [[Int64]]? = nil,
        stat: Bool = false
    ) {
        self.tab = tab
        self.res = res
        self.units = units
        self.uo = uo
        self.stat = stat
    }
}

package enum FrontierTables {
    @inline(__always)
    private static func coef(_ x: Double, _ o: Double, _ g: Double) -> Double {
        let v = floor(g * x + o + 0.5)
        return v.isNaN ? 0.0 : min(max(v, 0.0), 4095.0)
    }

    package static func tables(_ p: FrontierTablesParams) throws -> (a: [[Double]], b: [[Int64]]) {
        guard p.tab.count == 3, p.res.count == 3 else {
            throw FrontierError.invalidDimensions("tab and res must have 3 channels")
        }
        var a = [[Double]](repeating: [], count: 3)
        var b = [[Int64]](repeating: [], count: 3)
        for c in 0..<3 {
            guard p.tab[c].count == 4096 else {
                throw FrontierError.invalidDimensions("tab must be 3x4096")
            }
            if let uo = p.uo {
                guard uo.count == 3, uo[c].count == 4096 else {
                    throw FrontierError.invalidDimensions("uo must be 3x4096")
                }
            }
            let (ra, rb) = p.res[c]
            var ac = [Double]()
            ac.reserveCapacity(4096)
            for t in p.tab[c] {
                let v = Double(min(max(t, 0), 4095))
                ac.append((ra != 0.0 || rb != 1.0) ? (ra + rb * v) : v)
            }
            a[c] = ac

            var bc = [Int64]()
            bc.reserveCapacity(4096)
            for i in 0..<4096 {
                var w = Double(i)
                for (k, unit) in p.units.enumerated() {
                    let o = unit.offset[c]
                    let g = unit.gain[c]
                    w = p.stat ? (g * w + o) : coef(w, o, g)
                    if k == 0, let uo = p.uo {
                        let idx = Int(w.isNaN ? 0.0 : min(max(floor(w), 0.0), 4095.0))
                        w = Double(uo[c][idx])
                    }
                }
                let finalW = p.stat ? min(max(floor(w), 0.0), 1023.0) : min(w, 1023.0)
                bc.append(finalW.isNaN ? 0 : Int64(finalW.rounded(.towardZero)))
            }
            b[c] = bc
        }
        return (a, b)
    }
}
